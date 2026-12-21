import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

// 1. All 17 Group Admin routes must exist in router_map.json and old 3 must be absent from main_pages.json
const routerMap = JSON.parse(read('entry/src/main/resources/base/profile/router_map.json'));
const routeNames = new Set(routerMap.routerMap.map((r) => r.name));
const expectedRoutes = [
  'GroupAdminPage',
  'GroupJoinRequestsPage',
  'GroupMembersManagePage',
  'GroupPermissionsPage',
  'GroupAdminsListPage',
  'GroupInviteLinksPage',
  'GroupInfoEditPage',
  'GroupAutoDeletePage',
  'GroupPinnedManagePage',
  'MemberTagPage',
  'MemberPromotePage',
  'MemberRestrictPage',
  'GroupEventLogPage',
  'GroupSafetyPage',
  'GroupReactionsPage',
  'GroupTopicsDiscussionPage',
  'GroupOwnershipPage'
];
for (const name of expectedRoutes) {
  assert.ok(routeNames.has(name), `router_map.json missing ${name}`);
}

const mainPages = JSON.parse(read('entry/src/main/resources/base/profile/main_pages.json'));
const mainSet = new Set(mainPages.src);
for (const migrated of ['pages/main/GroupAdminPage', 'pages/profile/MemberPromotePage', 'pages/profile/MemberRestrictPage']) {
  assert.ok(!mainSet.has(migrated), `main_pages.json must not retain migrated ${migrated}`);
}

// 2. GroupAdminPage must NOT call broken deleteChatMessagesByDate or keep deleteTodayMessages
const hubSrc = read('entry/src/main/ets/pages/main/GroupAdminPage.ets');
assert.doesNotMatch(hubSrc, /deleteChatMessagesByDate/, 'GroupAdminPage must not call deleteChatMessagesByDate');
assert.doesNotMatch(hubSrc, /deleteTodayMessages/, 'GroupAdminPage must not keep deleteTodayMessages');
assert.match(hubSrc, /HdsNavDestination/, 'GroupAdminPage must use HdsNavDestination');

// 3. ChatAdminApi must resolve creator_user_id via getMe and expose A1/A2/A3 TDLib methods
const apiSrc = read('entry/src/main/ets/store/ChatAdminApi.ets');
assert.doesNotMatch(apiSrc, /\['creator_user_id'\]\s*=\s*0/, 'ChatAdminApi must not hardcode creator_user_id = 0');
for (const method of [
  'setChatMemberTag',
  'processChatJoinRequests',
  'replacePrimaryChatInviteLink',
  'getChatInviteLinkMembers',
  'deleteRevokedChatInviteLink',
  'deleteAllRevokedChatInviteLinks',
  'toggleGeneralForumTopicIsHidden',
  'setPinnedForumTopics',
  'upgradeBasicGroupChatToSupergroupChat',
  'getChatEventLog',
  'reportSupergroupAntiSpamFalsePositive',
  'toggleSupergroupHasHiddenMembers',
  'toggleSupergroupHasAggressiveAntiSpamEnabled',
  'toggleChatHasProtectedContent',
  'toggleSupergroupIsForum',
  'toggleSupergroupJoinToSendMessages',
  'setChatAvailableReactions',
  'getSuitableDiscussionChats',
  'setChatDiscussionGroup',
  'canTransferOwnership',
  'transferChatOwnership',
  'deleteChat'
]) {
  assert.match(apiSrc, new RegExp(method), `ChatAdminApi missing TDLib method ${method}`);
}

// 3b. GroupInfoEditPage upgrade flow & MemberPromotePage sendWelcomeMessages
const infoSrc = read('entry/src/main/ets/pages/groupadmin/GroupInfoEditPage.ets');
assert.match(infoSrc, /upgradeBasicGroupToSupergroup/, 'GroupInfoEditPage must call upgradeBasicGroupToSupergroup');
assert.match(infoSrc, /replaceChatStackForUpgradedGroup/, 'GroupInfoEditPage must call replaceChatStackForUpgradedGroup');
const promoteSrc = read('entry/src/main/ets/pages/profile/MemberPromotePage.ets');
assert.match(promoteSrc, /RIGHT_SEND_WELCOME_MESSAGES/, 'MemberPromotePage must expose RIGHT_SEND_WELCOME_MESSAGES');

// 4. MemberPromotePage & MemberRestrictPage HdsNavDestination + test-appearance-v8 floating-header Stack invariant
for (const rel of ['entry/src/main/ets/pages/profile/MemberPromotePage.ets', 'entry/src/main/ets/pages/profile/MemberRestrictPage.ets']) {
  const src = read(rel);
  assert.match(src, /import\s*\{\s*HdsNavDestination\s*\}\s*from\s*'@kit\.UIDesignKit'/, `${rel} must import HdsNavDestination`);
  const buildIdx = src.indexOf('build() {');
  const loadingIdx = src.indexOf("if (this.loadState === 'loading')", buildIdx);
  assert.ok(buildIdx > 0 && loadingIdx > buildIdx, `${rel} missing build()/loading branch`);
  const head = src.slice(buildIdx, loadingIdx);
  assert.match(head, /Stack\(\{\s*alignContent:\s*Alignment\.Top\s*\}\)\s*\{/, `${rel} must keep floating-header Stack`);
  assert.doesNotMatch(head, /this\.header\(\);/, `${rel} must not call this.header() before loading branch`);
}

// 5. All 20 locales must have full parity on ga_* / dm_review_* / ft_*_general / mm_one_hour keys
const resRoot = path.join(root, 'entry/src/main/resources');
const locales = fs.readdirSync(resRoot).filter((d) => fs.existsSync(path.join(resRoot, d, 'element/string.json')));
assert.equal(locales.length, 20, `expected 20 locales, found ${locales.length}`);
const baseStrings = JSON.parse(fs.readFileSync(path.join(resRoot, 'base/element/string.json'), 'utf8')).string;
const checkedKeys = baseStrings
  .map((s) => s.name)
  .filter((n) => n.startsWith('ga_') || n.startsWith('dm_review_') || n === 'dm_back_edit' ||
    n === 'dm_confirm_execute' || n === 'dm_irreversible_note' ||
    n === 'ft_hide_general' || n === 'ft_show_general' || n === 'mm_one_hour');
assert.ok(checkedKeys.length >= 330, `expected >=330 checked keys, got ${checkedKeys.length}`);

for (const loc of locales) {
  const parsed = JSON.parse(fs.readFileSync(path.join(resRoot, loc, 'element/string.json'), 'utf8'));
  const names = new Set(parsed.string.map((s) => s.name));
  for (const key of checkedKeys) {
    assert.ok(names.has(key), `locale ${loc} missing string key ${key}`);
  }
}

// 6. ChatHeaderMenu must preserve swappingPanel & onWillDisappear
const menuSrc = read('entry/src/main/ets/pages/chat/ChatHeaderMenu.ets');
assert.match(menuSrc, /swappingPanel/, 'ChatHeaderMenu must preserve swappingPanel');
assert.match(menuSrc, /onWillDisappear/, 'ChatHeaderMenu must preserve onWillDisappear');

console.log(`GROUP ADMIN V8 CONTRACT: PASS (${expectedRoutes.length} routes, ${locales.length} locales, ${checkedKeys.length} keys)`);
