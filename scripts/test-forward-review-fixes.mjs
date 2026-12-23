#!/usr/bin/env node
// Petrel-Forward-Review-20261223 全量 P0/P1 走查修复静态契约与回归验证
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

const checks = [];
function assert(cond, msg) {
  checks.push({ ok: Boolean(cond), msg });
}

const sheet = read('entry/src/main/ets/pages/chat/ForwardSheet.ets');
const subViews = read('entry/src/main/ets/pages/chat/ForwardSubViews.ets');
const model = read('entry/src/main/ets/util/forwardTargetModel.ets');
const inspector = read('entry/src/main/ets/services/ForwardTargetInspector.ets');
const sendTask = read('entry/src/main/ets/util/forwardSendTask.ets');
const reqUtil = read('entry/src/main/ets/util/forwardMessagesRequest.ets');
const direct = read('entry/src/main/ets/store/ForwardDirect.ets');
const coord = read('entry/src/main/ets/pages/chat/ChatMessageActionCoordinator.ets');
const targetGrid = read('entry/src/main/ets/pages/common/TargetGrid.ets');
const kbRuntime = read('entry/src/main/ets/util/keyboardAvoidRuntime.ets');
const viewer = read('entry/src/main/ets/pages/chat/MediaViewerOverlay.ets');
const downloadPage = read('entry/src/main/ets/pages/main/DownloadCenterPage.ets');
const musicPage = read('entry/src/main/ets/pages/music/MusicCenterPage.ets');
const profilePage = read('entry/src/main/ets/pages/profile/ChatProfilePage.ets');
const searchPage = read('entry/src/main/ets/pages/search/GlobalSearchPage.ets');
const chatPage = read('entry/src/main/ets/pages/chat/ChatPage.ets');

// §02 提交互斥、不可变快照、关闭零请求、联系人取消竞态
assert(/preflightBusy/.test(sheet) && /captureSubmissionSnapshot/.test(sheet), 'ForwardSheet must lock submission with preflightBusy and immutable ForwardSubmissionSnapshot');
assert(/sheetClosed/.test(sheet) && /if \(this\.sheetClosed \|\| !this\.show\) \{ return false; \}/.test(sheet), 'ForwardSheet.isSessionValid must reject closed/disappeared sheets');
assert(/contactVerifySeq/.test(sheet) && /cancelContactVerifyOverlay/.test(sheet), 'ForwardSheet must invalidate cancelled contact verification via contactVerifySeq');
assert(/missing_snapshot/.test(model), 'evaluateForwardPreflight must reject missing snapshots');

// §03 仅媒体不静默降级、来源核验门禁、重查回主面板、论坛识别失败、普通评论串
assert(/copy_restricted/.test(sheet) && /onAcceptAttributedFallback/.test(subViews), 'ForwardSheet must pause with copy_restricted confirmation instead of silently resetting sendCopy/removeCaption');
assert(/sourceVerifyState/.test(sheet) && /sourceVerifyState !== 'loading'/.test(sheet), 'ForwardSheet must gate send button and submission on source verification');
assert(/capabilitiesUnknown/.test(inspector) && /needs_topic/.test(model), 'Forum lookup failure must not silently drop topic_id');
assert(/isUnsupportedForwardCommentThread/.test(reqUtil) && /unsupported_thread/.test(direct) && /fw_comment_thread_unsupported/.test(coord), 'Ordinary comment thread repeat must be blocked with user notice');

// §04 逐目标价格授权快照、重试复核、本人应付价优先、定时过期拦截
assert(/ForwardPriceQuote/.test(model) && /isPriceQuoteStillValid/.test(sheet), 'Price authorization must bind per-target quote snapshot');
assert(/onRetryRemaining: \(\): void => \{\s*this\.submitForwardFlow\(false, true, false\)/.test(sheet), 'Retry buttons must re-run preflight/price/schedule checks');
assert(/outgoing_paid_message_star_count'] !== undefined/.test(inspector) && /hasActualPaidPrice/.test(inspector), 'Inspector must prefer actual user outgoing_paid_message_star_count (including 0 exemption)');
assert(/schedule_expired/.test(model) && /isScheduleExpired\(baseSnapshot\.sendOptions/.test(sheet), 'Schedule expiry during preflight must return to send_options instead of sending immediately');

// §05 复合回执键、早期回执缓冲、逐批即时登记、回执失败回写、附言超时与防重发、submitted不误报成功
assert(/receiptCompositeKey/.test(sheet) && /if \(p\.chatId !== chatId\) \{ return p; \}/.test(sheet), 'Receipts must match by (accountEpoch, chatId, tempId)');
assert(/earlyReceipts/.test(sheet) && /onBatchDispatched/.test(sendTask), 'Batch dispatch must register temp IDs immediately and drain early receipts');
assert(/requeueFailedFromReceipt/.test(sendTask) && /requeueFailedFromReceipt/.test(sheet), 'Receipt failures must sync back into ForwardSendTask pending queue');
assert(/isCommentCompletedOrUncertain/.test(sendTask) && /cRes\.uncertain/.test(sheet), 'Comments must track uncertain timeouts and never duplicate confirmed comments');
assert(/!hasAnyPendingReceipt\(this\.progressList\)/.test(sheet) && /fw_saved_submitted/.test(coord), 'Submitted (pending receipt) state must not prematurely toast completed');

// §06 核对后返回、发送中行点击不旁路、全宿主分层返回栈
assert(/inspectingChat/.test(sheet) && /fw_return_to_results/.test(sheet), 'Inspecting target chat must preserve ForwardSheet session with return pill');
assert(/if \(this\.sending\) \{\s*this\.onCloseRequest\(\);/.test(subViews), 'Row tap while sending must route through stop confirmation');
assert(/onRegisterBackHandler/.test(viewer) && /onInspectTargetChat/.test(viewer), 'MediaViewerOverlay must wire back handler and inspect chat callback');
assert(/forwardBackHandler/.test(chatPage) && /forwardBackHandler/.test(downloadPage) && /forwardBackHandler/.test(musicPage) && /forwardBackHandler/.test(profilePage) && /forwardBackHandler/.test(searchPage), 'All host pages must delegate Back to ForwardSheet handler');

// §07 非管理员频道私信、频道私信持久化缓存、论坛分页与查询序号、换词清旧联系人、首聊 canSendMessageToUser
assert(/is_administered_direct_messages_group/.test(inspector) && /canManageDirectMessages/.test(sheet), 'Non-admin channel DM must not open topic picker');
assert(/dmTopicBuckets/.test(inspector) && /loadDirectMessagesTopicOptionsPage/.test(sheet), 'Channel DM topics must reuse per-(epoch,chatId) cache with incremental updates');
assert(/topicLoadSeq/.test(sheet) && /loadForumTopicOptionsPage/.test(sheet), 'Forum topic search must guard stale replies with topicLoadSeq and support pagination');
assert(/canSendMessageToUser/.test(inspector), 'Unchatted contact verification must check canSendMessageToUser');

// §08 深色主题 KEY_APP_DARK、402vp 承载宽度 4 列、键盘防重复避让、真实来源会话名
assert(/KEY_APP_DARK/.test(sheet) && !/@StorageProp\('appDark'\)/.test(sheet), 'ForwardSheet must subscribe to KEY_APP_DARK (appIsDark), not appDark');
assert(/hostWidthVp/.test(targetGrid) && /sheetHostWidthVp/.test(sheet), 'TargetGrid must compute columns from host width so 390/402/414vp render 4 columns');
assert(/isKeyboardAvoidNoneActive/.test(kbRuntime) && /isKeyboardAvoidNoneActive/.test(sheet), 'ForwardSheet must avoid double keyboard padding under RESIZE mode');
assert(/getChatStore\(\)\.entryOf\(it\.chatId\)\?\.title/.test(downloadPage) && /getChatStore\(\)\.entryOf\(track\.chatId\)\?\.title/.test(musicPage), 'Download and Music pages must pass real source chat title, not file/song title');

const failed = checks.filter((c) => !c.ok);
if (failed.length > 0) {
  for (const f of failed) {
    console.error(`FAIL: ${f.msg}`);
  }
  process.exit(1);
}
console.log(`FORWARD REVIEW 20261223 CONTRACT: PASS (${checks.length} checks)`);
