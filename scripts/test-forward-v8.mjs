#!/usr/bin/env node
// Petrel-Forward-UED-20261222 静态契约与安全/性能/API20 回归检查
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

const checks = [];
function assert(cond, msg) {
  checks.push({ ok: Boolean(cond), msg });
}

const forwardSheet = read('entry/src/main/ets/pages/chat/ForwardSheet.ets');
const forwardSubViews = read('entry/src/main/ets/pages/chat/ForwardSubViews.ets');
const forwardReq = read('entry/src/main/ets/util/forwardMessagesRequest.ets');
const forwardTask = read('entry/src/main/ets/util/forwardSendTask.ets');
const forwardDirect = read('entry/src/main/ets/store/ForwardDirect.ets');
const coordinator = read('entry/src/main/ets/pages/chat/ChatMessageActionCoordinator.ets');
const selectionHeader = read('entry/src/main/ets/pages/chat/SelectionHeader.ets');
const targetAvatar = read('entry/src/main/ets/pages/common/TargetAvatarCell.ets');
const targetGrid = read('entry/src/main/ets/pages/common/TargetGrid.ets');
const downloadList = read('entry/src/main/ets/pages/main/DownloadCenterList.ets');
const musicPlayer = read('entry/src/main/ets/pages/music/MusicPlayerView.ets');
const chatProfile = read('entry/src/main/ets/pages/profile/ChatProfilePage.ets');
const globalSearch = read('entry/src/main/ets/pages/search/GlobalSearchPage.ets');

// 1. P0 TDLib 1.8.72 topic_id（不再往 forwardMessages 写旧 message_thread_id）
assert(!/req\['message_thread_id'\]/.test(forwardReq), 'forwardMessagesRequest must use topic_id, not legacy message_thread_id');
assert(!/req\['message_thread_id'\]/.test(forwardDirect), 'ForwardDirect must use buildForwardMessagesRequests with topic_id');
assert(/applyMessageTopicScope/.test(forwardReq), 'forwardMessagesRequest must apply topic_id via applyMessageTopicScope');
assert(/sliceForwardMessageBatches/.test(forwardReq), 'forwardMessagesRequest must preserve album boundaries across 100-item batches');

// 2. P0 结果严格判读（拒绝 null / messageSendingStateFailed；直达路径走 forwardDirectDetailed）
assert(/messageSendingStateFailed/.test(forwardTask), 'forwardSendTask must reject messageSendingStateFailed entries');
assert(/forwardDirectDetailed/.test(forwardDirect) && /forwardDirectDetailed/.test(coordinator), 'ChatMessageActionCoordinator must use forwardDirectDetailed');

// 3. P0 源消息统一权限校验与多子视图闭环
assert(/verifyForwardSources/.test(forwardSheet), 'ForwardSheet must run unified getMessageProperties verification');
assert(/ForwardPreviewSubView/.test(forwardSheet) && /ForwardTopicPickerSubView/.test(forwardSheet), 'ForwardSheet must wire Preview and TopicPicker subviews');
assert(/ForwardSelectedTargetsSubView/.test(forwardSheet) && /ForwardSendOptionsSubView/.test(forwardSheet), 'ForwardSheet must wire SelectedTargets and SendOptions subviews');
assert(/ForwardCostConfirmSubView/.test(forwardSheet) && /ForwardResultSubView/.test(forwardSheet), 'ForwardSheet must wire CostConfirm and Result subviews');
assert(/ForwardSourceReviewSubView/.test(forwardSheet), 'ForwardSheet must wire SourceReview subview');

// 4. 键盘避让、下拉把手、切号隔离、附言/定时/付费/首次联系
assert(/keyboardH > 0 \? Math\.max\(this\.keyboardH/.test(forwardSheet), 'ForwardSheet bottomInset must lift above IME under KeyboardAvoidMode.NONE');
assert(/PanGesture/.test(forwardSheet) && /interpolatingSpring/.test(forwardSheet), 'ForwardSheet must support drag-to-dismiss with spring snapback');
assert(/TD_SESSION_EPOCH/.test(forwardSheet) && /onSessionChanged/.test(forwardSheet), 'ForwardSheet must observe account switching');
assert(/updateMessageSendSucceeded/.test(forwardSheet) && /updateMessageSendFailed/.test(forwardSheet), 'ForwardSheet must track real TDLib send confirmation updates');
assert(/showDatePickerDialog/.test(forwardSheet) && /showTimePickerDialog/.test(forwardSheet), 'ForwardSheet must support custom local date/time schedule picker');
assert(/verifyAndResolveContactTarget/.test(forwardSheet), 'ForwardSheet must verify unchatted contacts before adding');

// 5. API 20 与性能红线（零 Circle().fill()，零 TargetAvatarCell 常驻 .animation，容器自适应列数）
assert(!/Circle\s*\([^)]*\)\s*\.fill\s*\(/.test(forwardSheet) && !/Circle\s*\([^)]*\)\s*\.fill\s*\(/.test(forwardSubViews), 'Forward UI must not use SDK 26 Circle().fill()');
assert(!/\.animation\s*\(/.test(targetAvatar), 'TargetAvatarCell must keep zero standing implicit animations');
assert(/useContainerColumns/.test(targetGrid) && /forwardSheetGridColumns/.test(targetGrid), 'TargetGrid must support container-width responsive columns for ForwardSheet');

// 6. 全入口覆盖（多选窄屏收拢更多 + 4 大聚合页转发原消息）
assert(/overflowMenu/.test(selectionHeader) && /fw_save_to_device/.test(selectionHeader), 'SelectionHeader must collapse secondary items cleanly on narrow screens');
assert(/DC_ACTION_FORWARD/.test(downloadList), 'DownloadCenterList must expose Forward Original');
assert(/onForwardOriginal/.test(musicPlayer), 'MusicPlayerView must expose Forward Original');
assert(/fw_forward_original/.test(chatProfile) && /fw_forward_original/.test(globalSearch), 'ChatProfilePage and GlobalSearchPage must expose Forward Original');

const failed = checks.filter((c) => !c.ok);
if (failed.length > 0) {
  for (const f of failed) {
    console.error(`FAIL: ${f.msg}`);
  }
  process.exit(1);
}
console.log(`FORWARD V8 CONTRACT: PASS (${checks.length} checks)`);
