#!/usr/bin/env node
// Petrel-Create-UED-20261222 静态契约与性能/安全回归检查
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

const checks = [];
function assert(cond, msg) {
  checks.push({ ok: Boolean(cond), msg });
}

const newGroupPage = read('entry/src/main/ets/pages/main/NewGroupPage.ets');
const newGroupLogic = read('entry/src/main/ets/util/newGroupLogic.ets');
const chatListPage = read('entry/src/main/ets/pages/chatlist/ChatListPage.ets');
const openLink = read('entry/src/main/ets/util/openTelegramLink.ets');
const chatPage = read('entry/src/main/ets/pages/chat/ChatPage.ets');
const noticeBanner = read('entry/src/main/ets/pages/chat/CreateResultNoticeBanner.ets');
const chromeGeometry = read('entry/src/main/ets/util/ChatChromeGeometry.ets');
const groupMembersManage = read('entry/src/main/ets/pages/groupadmin/GroupMembersManagePage.ets');

// 1. API 20 兼容：零 Circle().fill()，零遗留分段器
assert(!/Circle\s*\([^)]*\)\s*\.fill\s*\(/.test(newGroupPage), 'NewGroupPage must not use SDK 26 Circle().fill()');
assert(!/kindSegment\s*\(/.test(newGroupPage), 'NewGroupPage must replace top segmented control with header bindMenu');
assert(/bindMenu\s*\(\s*this\.kindMenuOpen/.test(newGroupPage), 'NewGroupPage must wire header type switcher via bindMenu');

// 2. 键盘焦点不丢失 + 性能红线：搜索框单实例常驻，build 内不重复调用过滤计算
assert((newGroupPage.match(/this\.searchBox\(\)/g) || []).length === 1, 'NewGroupPage must mount searchBox in a single persistent branch');
assert(!/this\.filteredContacts\(\)/.test(newGroupPage), 'NewGroupPage must not recompute filteredContacts() inside build()');
assert(/this\.filteredCount\s*>\s*0/.test(newGroupPage), 'NewGroupPage must branch list/empty using precomputed filteredCount');
assert(/cachedCount\(\s*6\s*\)/.test(newGroupPage), 'NewGroupPage LazyForEach List must set cachedCount(6)');

// 3. 推荐流程入口：首页菜单并列新建群组/新建频道 + 深链
assert(/ct_new_channel/.test(chatListPage) && /'initialKind':\s*'channel'/.test(chatListPage), 'ChatListPage moreMenu must include parallel New Channel entry');
assert(/internalLinkTypeNewChannelChat/.test(openLink), 'openTelegramLink must handle internalLinkTypeNewChannelChat');

// 4. 频道 100 人上限不静默截断 + 调整模式快照回滚
assert(!/selectedSnapshot\.slice\(\s*0\s*,\s*100\s*\)/.test(newGroupPage), 'NewGroupPage must never silently slice channel invites to 100');
assert(/adjustSnapshot/.test(newGroupPage) && /cancelAdjustMembers/.test(newGroupPage), 'NewGroupPage must support adjust mode snapshot & cancel rollback');
assert(/CHANNEL_INVITE_SHORT_WINDOW_MS/.test(newGroupPage), 'NewGroupPage must implement 3A short-window channel invite flow');

// 5. 创建后会话内可关闭结果条（V2 组件，按 chatId 与 sessionEpoch 归属，不吞子按钮点击且计入顶栏几何）
assert(/@ComponentV2/.test(noticeBanner), 'CreateResultNoticeBanner must be @ComponentV2 for ChatPage');
assert(!/\.hitTestBehavior\s*\(\s*HitTestMode\.Block\s*\)/.test(noticeBanner) && /\.hitTestBehavior\s*\(\s*HitTestMode\.Default\s*\)/.test(noticeBanner), 'CreateResultNoticeBanner must not use HitTestMode.Block on container');
assert(/onMeasuredHeight/.test(noticeBanner), 'CreateResultNoticeBanner must report measured height');
assert(/CreateResultNoticeBanner/.test(chatPage) && /subscribeCreateResultNotice/.test(chatPage), 'ChatPage must subscribe and render CreateResultNoticeBanner');
assert(/createNoticeHeight/.test(chromeGeometry) && /chatCreateNoticeHeight/.test(chromeGeometry), 'ChatChromeGeometry must include createNoticeHeight');

// 6. 已有会话加人：>=200 频道拦截态、分批增量结算、已有成员去重传递
assert(/blockedChannelEmptyState/.test(newGroupPage) && /inviteCanManageLinks/.test(newGroupPage), 'NewGroupPage must gate blocked channel invite-links CTA by inviteCanManageLinks');
assert(/submitMemberInvitesDetailed/.test(newGroupPage), 'NewGroupPage must use submitMemberInvitesDetailed for batch-safe invite settlement');
assert(/existingUserIds/.test(groupMembersManage), 'GroupMembersManagePage must pass existingUserIds to NewGroupPage');

// 7. 走查安全与交互回归：切号守卫、搜索清旧结果、解析回包校验、返回栈轨迹、小屏可滚动空态
assert(/TD_SESSION_EPOCH/.test(newGroupPage) && /onAccountSessionChanged/.test(newGroupPage), 'NewGroupPage must observe account switch and guard async callbacks');
assert(/this\.remoteUsers\s*=\s*\[\]/.test(newGroupPage), 'NewGroupPage must clear stale remoteUsers immediately on query change');
assert(/parseChannelInviteResult/.test(newGroupPage), 'NewGroupPage must validate channel invite response via parseChannelInviteResult');
assert(/visitedPickerStep/.test(newGroupPage), 'NewGroupPage must track visitedPickerStep for back navigation');
assert(/memberContentEmpty[\s\S]{0,200}Scroll\s*\(/.test(newGroupPage), 'NewGroupPage empty state must be scrollable for small screens with keyboard');

// 8. 纯逻辑导出齐备
for (const fn of ['createTitleError', 'createBioError', 'createErrorText', 'channelInviteOverflowCount', 'canSubmitCreate', 'matchContactByQuery', 'parseChannelInviteResult', 'isRateLimitErrorMessage']) {
  assert(new RegExp(`export function ${fn}\\b`).test(newGroupLogic), `newGroupLogic must export ${fn}`);
}

const failed = checks.filter((c) => !c.ok);
if (failed.length > 0) {
  for (const f of failed) {
    console.error(`FAIL: ${f.msg}`);
  }
  process.exit(1);
}
console.log(`CREATE V8 CONTRACT: PASS (${checks.length} checks)`);
