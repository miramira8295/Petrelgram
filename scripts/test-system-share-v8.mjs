#!/usr/bin/env node
// Petrel-System-Share-UED-20261223 静态契约、P0修复与 API20/性能红线回归检查
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

const checks = [];
function assert(cond, msg) {
  checks.push({ ok: Boolean(cond), msg });
}

const sheet = read('entry/src/main/ets/pages/share/ShareTargetSheet.ets');
const subViews = read('entry/src/main/ets/pages/share/ShareSheetSubViews.ets');
const model = read('entry/src/main/ets/util/shareSheetModel.ets');
const sharedContent = read('entry/src/main/ets/util/sharedContent.ets');
const shareArrival = read('entry/src/main/ets/util/shareArrival.ets');
const snapshot = read('entry/src/main/ets/services/ShareTargetSnapshot.ets');
const shareInbox = read('entry/src/main/ets/services/ShareInbox.ets');
const directShare = read('entry/src/main/ets/services/DirectShareSend.ets');
const extensionAbility = read('entry/src/main/ets/shareextension/ShareTargetAbility.ets');
const entryAbility = read('entry/src/main/ets/entryability/EntryAbility.ets');
const indexPage = read('entry/src/main/ets/pages/Index.ets');
const chatPage = read('entry/src/main/ets/pages/chat/ChatPage.ets');
const targetAvatar = read('entry/src/main/ets/pages/common/TargetAvatarCell.ets');

// 1. P0 修复验证
assert(/isLocalFileUri/.test(sharedContent), 'sharedContent must classify local file URIs with text UTD as file');
assert(/finally\s*\{\s*try\s*\{\s*fs\.closeSync\(file\)/.test(snapshot) || /finally[\s\S]*?fs\.closeSync\(file\)/.test(snapshot), 'ShareTargetSnapshot must close fd in finally');
assert(/str\('cp_pending_media_full',\s*PENDING_MEDIA_MAX,\s*plan\.dropped\)/.test(shareArrival), 'shareArrival must pass PENDING_MEDIA_MAX and plan.dropped to cp_pending_media_full');
assert(/sendDocsChain/.test(shareArrival) || /chain\s*=\s*chain\.then/.test(shareArrival), 'shareArrival must serialize immediate file/audio sending in order');
assert(/storage\.set\('sharePayload',\s*empty\)/.test(extensionAbility) && /storage\.set\('shareSession',\s*session\)/.test(extensionAbility), 'ShareTargetAbility must overwrite warm LocalStorage keys via set()');
assert(/notifyShareTargeted\s*\([\s\S]*?chatId:\s*number,\s*autoSend:\s*boolean\s*=\s*false/.test(shareInbox), 'ShareInbox.notifyShareTargeted must propagate autoSend');
assert(/markQuickShareRecovery\(true\)/.test(directShare), 'DirectShareSend must mark quick-share recovery when stashing remaining payload');

// 2. 四大子视图与完整状态机接线
assert(/ShareContentPreviewSubView/.test(sheet) && /ShareSelectedChatsSubView/.test(sheet), 'ShareTargetSheet must wire Preview and SelectedChats subviews');
assert(/ShareCapacityConfirmSubView/.test(sheet) && /ShareProgressSubView/.test(sheet), 'ShareTargetSheet must wire CapacityConfirm and Progress subviews');
assert(/computeSharePrimaryAction/.test(model) && /computeSharePrimaryAction/.test(sheet), 'ShareTargetSheet must use dynamic 9-state primary CTA model');
assert(/upgradeLivePhotos/.test(sheet), 'ShareTargetSheet must prepare media geometry/live photos before multi-target fanout');

// 3. 动效、手势、键盘避让与切号安全
assert(/PanGesture/.test(sheet) && /interpolatingSpring/.test(sheet), 'ShareTargetSheet must support drag-handle PanGesture with spring snapback');
assert(/NumericTextTransition/.test(sheet), 'ShareTargetSheet must use API 20 NumericTextTransition for selected counter');
assert(/keyboardHeightVp/.test(sheet), 'ShareTargetSheet must lift bottom CTA above IME under KeyboardAvoidMode.NONE');
assert(/TD_SESSION_EPOCH/.test(sheet) && /TD_ACCOUNT_SWITCHING/.test(sheet), 'ShareTargetSheet must observe account switching');
assert(/shareReadFailureEpoch/.test(entryAbility) && /shareReadFailureEpoch/.test(indexPage), 'EntryAbility and Index must wire read-failure recovery sheet');
assert(/shareSheetBackHandler/.test(indexPage), 'Index must wire layered back handler for ShareTargetSheet subviews');
assert(/reportChatStagedMediaCount/.test(chatPage) && /clearChatStagedMediaCount/.test(chatPage), 'ChatPage must report and clear active staged media count');
assert(/threadRootId === 0 && this\.forumTopicId === 0 &&\s+this\.directMessagesTopicId === 0 && this\.composer\.editingId === 0/.test(chatPage), 'ChatPage onShareTargeted must guard against topic/thread/editing mismatch');

// 4. API 20 与性能红线
assert(!/Circle\s*\([^)]*\)\s*\.fill\s*\(/.test(sheet) && !/Circle\s*\([^)]*\)\s*\.fill\s*\(/.test(subViews), 'System Share UI must not use SDK 26 Circle().fill()');
assert(!/\.animation\s*\(/.test(targetAvatar), 'TargetAvatarCell must keep zero standing implicit animations');
const beforeStyles = sheet.split('  @Styles')[0];
assert(!/NumericTextTransition/.test(beforeStyles), 'ShareTargetSheet pre-@Styles VM slice must not reference HarmonyOS-only NumericTextTransition');

// 5. Petrel-System-Share-Review-20261223 走查闭环门禁（§§02–11）
const donation = read('entry/src/main/ets/services/ShareContactDonation.ets');
const staging = read('entry/src/main/ets/util/shareStaging.ets');
const msgStore = read('entry/src/main/ets/store/MessageStore.ets');
assert(/Promise\.all\(\[parseShareWant/.test(entryAbility), '§02: EntryAbility must await both parseShareWant and contact resolution atomically');
assert(/parseShareContactId/.test(shareInbox) && /pendingShareBatchId/.test(shareInbox), '§02: ShareInbox must bind batchId and accountSlot to pending share');
assert(/getActiveTdAccountSlot/.test(donation), '§02: ShareContactDonation must tag donated entityId with account slot');
assert(/summaryGeneration\s*!==\s*liveGen/.test(sheet), '§03: ShareTargetSheet must refresh summary by batch generation, not just count/caption');
assert(/lockedAutoSend/.test(chatPage) && /lockedBatchId/.test(chatPage), '§03: ChatPage must freeze autoSend/batchId before async live photo upgrade');
assert(/activeStagedByOwner/.test(model), '§04: shareSheetModel must isolate staged counts by page instance ownerId');
assert(/pendingShareCapacityChatId/.test(chatPage) && /pendingShareCapacityChatId/.test(indexPage), '§04: ChatPage must bounce back to capacity confirmation before sending files if slots shrink');
assert(/isLockedTarget/.test(sheet) && /pendingRetryTargets/.test(sheet), '§05: ShareTargetSheet must preserve progress across toggles and lock submitted/uncertain rows');
assert(/remainingFromSteps\(steps,\s*progress\)/.test(shareArrival), '§06: sendShareDirectly must check permissions only for remaining uncompleted steps');
assert(/onImmediateFailure/.test(shareArrival) && /options\.active/.test(msgStore), '§06: single-target immediate send must halt on timeout/error and propagate active token to MessageStore');
assert(/immediate:\s*ImmediateShareItem\[\]/.test(staging) && /appendDraft/.test(chatPage), '§07: preserve original attachment order and existing rich draft entities');
assert(/registerShareSheetDismiss/.test(indexPage) && /shareSheetSuspended/.test(indexPage), '§08: re-register back dismiss on inner consumption and suspend sheet while inspecting chat');
assert(/selectedMetaCache/.test(sheet) && /searchHasMoreLocal/.test(sheet), '§09: cache selected cold contact metadata and support continued search pagination');
assert(/@StorageProp\(KEY_APP_DARK\)/.test(sheet), '§10: ShareTargetSheet must bind KEY_APP_DARK instead of stale appDark string');
assert(/horizontalInsetVp:\s*28/.test(sheet) && /ss_all_submitted_headline/.test(subViews), '§11: match 28vp sheet inset and keep completion results with Done button');

const failed = checks.filter((c) => !c.ok);
if (failed.length > 0) {
  for (const f of failed) {
    console.error(`FAIL: ${f.msg}`);
  }
  process.exit(1);
}
console.log(`SYSTEM SHARE V8 CONTRACT: PASS (${checks.length} checks)`);
