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

const enStrings = new Map(
  JSON.parse(fs.readFileSync(path.join(resRoot, 'en_US/element/string.json'), 'utf8')).string.map((s) => [s.name, s.value])
);
const nonZhEnLocales = locales.filter((l) => l !== 'base' && l !== 'zh_Hant' && l !== 'en_US');
const multiWordEnRe = /\b[A-Za-z]{2,}\b.*\b[A-Za-z]{2,}\b/;
for (const loc of locales) {
  const parsed = JSON.parse(fs.readFileSync(path.join(resRoot, loc, 'element/string.json'), 'utf8'));
  const entries = new Map(parsed.string.map((s) => [s.name, s.value]));
  for (const key of checkedKeys) {
    assert.ok(entries.has(key), `locale ${loc} missing string key ${key}`);
  }
  if (nonZhEnLocales.includes(loc)) {
    const untranslatedMulti = checkedKeys.filter((key) => {
      const val = entries.get(key);
      const enVal = enStrings.get(key);
      if (val !== enVal || typeof val !== 'string') { return false; }
      const stripped = val.replace(/%(?:\d+\$)?[sd]/g, '');
      return multiWordEnRe.test(stripped);
    });
    assert.equal(untranslatedMulti.length, 0,
      `locale ${loc} has untranslated multi-word ga/dm keys: ${untranslatedMulti.join(', ')}`);
  }
}

// 6. ChatHeaderMenu must preserve swappingPanel & onWillDisappear
const menuSrc = read('entry/src/main/ets/pages/chat/ChatHeaderMenu.ets');
assert.match(menuSrc, /swappingPanel/, 'ChatHeaderMenu must preserve swappingPanel');
assert.match(menuSrc, /onWillDisappear/, 'ChatHeaderMenu must preserve onWillDisappear');

// 7. Admin Review 2026-12-21 regressions
const mmsSrc = read('entry/src/main/ets/pages/groupadmin/MemberManageSheet.ets');
assert.doesNotMatch(mmsSrc, /this\.target\.chatId\s*>\s*0/, 'MemberManageSheet must not reject negative chatId');
assert.match(mmsSrc, /this\.target\.chatId\s*(?:===|!==)\s*0/, 'MemberManageSheet must check chatId against 0');
const tagSrc = read('entry/src/main/ets/pages/groupadmin/MemberTagPage.ets');
assert.doesNotMatch(tagSrc, /this\.chatId\s*>\s*0/, 'MemberTagPage must not reject negative chatId');
assert.match(tagSrc, /this\.chatId\s*(?:===|!==)\s*0/, 'MemberTagPage must check chatId against 0');
const membersSrc = read('entry/src/main/ets/pages/groupadmin/GroupMembersManagePage.ets');
const bindSheetCount = (membersSrc.match(/\.bindSheet\(/g) || []).length;
assert.equal(bindSheetCount, 1, `GroupMembersManagePage must have exactly 1 .bindSheet, found ${bindSheetCount}`);
const eventModelSrc = read('entry/src/main/ets/util/groupEventModel.ets');
assert.match(eventModelSrc, /member_tag_changes/, 'groupEventModel must include member_tag_changes');
assert.match(eventModelSrc, /extraReactions/, 'groupEventModel must preserve extraReactions');
const delDlgSrc = read('entry/src/main/ets/pages/chat/DeleteMessagesDialog.ets');
assert.match(delDlgSrc, /messageDeleteRevoke\(this\.scope,\s*this\.revoke,\s*this\.deleteAll\)/, 'DeleteMessagesDialog must use messageDeleteRevoke');
const ownerSrc = read('entry/src/main/ets/pages/groupadmin/GroupOwnershipPage.ets');
assert.match(ownerSrc, /canBeDeletedForAllUsers/, 'GroupOwnershipPage must gate dissolve on canBeDeletedForAllUsers');
assert.match(ownerSrc, /isBot\(/, 'GroupOwnershipPage must filter bots');
const rightsSrc = read('entry/src/main/ets/util/adminRights.ets');
assert.match(rightsSrc, /RIGHT_MANAGE_DIRECT_MESSAGES/, 'adminRights must define RIGHT_MANAGE_DIRECT_MESSAGES');

// 8. System symbol validity check across group-admin pages
const gaDir = path.join(root, 'entry/src/main/ets/pages/groupadmin');
const gaSymbolFiles = fs.readdirSync(gaDir)
  .filter((f) => f.endsWith('.ets'))
  .map((f) => path.join('entry/src/main/ets/pages/groupadmin', f))
  .concat([
    'entry/src/main/ets/pages/main/GroupAdminPage.ets',
    'entry/src/main/ets/pages/profile/MemberPromotePage.ets'
  ]);
const bannedSymbols = new Set(['tag', 'person_crop_circle_badge_minus', 'number']);
const sysResPath = '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/sysResource.js';
let validOhSymbols = null;
if (fs.existsSync(sysResPath)) {
  const ohMod = await import(`file://${sysResPath}`);
  const ohSymObj = (ohMod.default?.sys?.symbol) || (ohMod.sys?.symbol) || {};
  validOhSymbols = new Set(Object.keys(ohSymObj));
}
for (const rel of gaSymbolFiles) {
  const src = read(rel);
  for (const m of src.matchAll(/sys\.symbol\.([A-Za-z0-9_]+)/g)) {
    const sym = m[1];
    assert.ok(!bannedSymbols.has(sym), `${rel} uses invalid sys.symbol.${sym}`);
    if (validOhSymbols !== null && validOhSymbols.size > 0) {
      assert.ok(validOhSymbols.has(sym), `${rel} uses sys.symbol.${sym} missing from OpenHarmony SDK sysResource.js`);
    }
  }
}

console.log(`GROUP ADMIN V8 CONTRACT: PASS (${expectedRoutes.length} routes, ${locales.length} locales, ${checkedKeys.length} keys)`);
