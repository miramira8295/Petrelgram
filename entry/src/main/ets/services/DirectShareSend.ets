import { showToast } from '../util/toast';
import { SendPermissionError } from '../store/SendPermissionApi';
import { ShareArrivalHost, sendShareDirectly, remainingDirectShare, applyShareArrival } from '../util/shareArrival';
import { SendProgress } from '../util/sendProgress';
import { UpgradedShare } from '../util/shareLivePhoto';
import { SharedItem, SharedPayload } from '../util/sharedContent';
import { PENDING_MEDIA_MAX } from '../util/pendingMedia';
import {
  peekPendingShare, stashPendingShare, pendingShareGeneration, markQuickShareRecovery
} from './ShareInbox';
import { logE } from '../util/log';

export async function sendDirectShareWithRecovery(upgraded: UpgradedShare, host: ShareArrivalHost,
  active: () => boolean, expectedBatchId: number = 0, accountSlot: string = ''): Promise<boolean> {
  const progress = new SendProgress();
  const generation: number = expectedBatchId > 0 ? expectedBatchId : pendingShareGeneration();
  const current = (): boolean => active() && pendingShareGeneration() === generation;
  try {
    await sendShareDirectly(upgraded.payload, host, upgraded.geometry, progress, current);
    return current();
  } catch (error) {
    logE(`Direct share failed: ${error}`);
    if (!current()) { return false; }
    if (progress.hasUncertain()) {
      showToast($r('app.string.share_result_unknown'), 3000);
      return false;
    }
    showToast(error instanceof SendPermissionError ? error.message : $r('app.string.ss_send_failed'), 2200);
    // 另一份分享已经到达时，旧失败任务不能覆盖它。
    if (peekPendingShare() === null) {
      const remaining: SharedPayload = remainingDirectShare(upgraded.payload, progress);
      if (remaining.media.length > 0 || remaining.caption !== '') {
        const nextBatchId: number = stashPendingShare(remaining, accountSlot);
        markQuickShareRecovery(true);
        AppStorage.setOrCreate('pendingShareCapacityChatId', 0);
        AppStorage.setOrCreate('pendingShareBatchId', nextBatchId);
        AppStorage.setOrCreate('pendingShareAccountSlot', accountSlot);
        AppStorage.setOrCreate('pendingShareAutoSend', false);
        AppStorage.setOrCreate('pendingShareChatId', 0);
        AppStorage.setOrCreate('pendingShareEpoch', 0);
        AppStorage.setOrCreate('pendingShareEpoch', Date.now());
      }
    }
    return false;
  }
}

export async function stageShareWithPermissions(upgraded: UpgradedShare, host: ShareArrivalHost,
  alreadyStaged: number, active: () => boolean,
  expectedBatchId: number = 0,
  accountSlot: string = '',
  liveAlreadyStaged?: () => number,
  onCapacityChanged?: (payload: SharedPayload, currentStaged: number) => void): Promise<void> {
  const generation: number = expectedBatchId > 0 ? expectedBatchId : pendingShareGeneration();
  const current = (): boolean => active() && pendingShareGeneration() === generation;
  try {
    await host.checkPermissions?.(upgraded.payload);
    if (!current()) { return; }
    const actualStaged: number = liveAlreadyStaged !== undefined ? liveAlreadyStaged() : alreadyStaged;
    const incomingStageable: number = upgraded.payload.media.filter(
      (item: SharedItem): boolean => item.kind === 'image' || item.kind === 'video'
    ).length;
    const liveRoom: number = Math.max(0, PENDING_MEDIA_MAX - actualStaged);
    // 发送任何文件前复核真实余量：若可暂存项被截断或配文去向将变化，绝不擅自发出文件/配文，交回容量确认页。
    if (incomingStageable > 0 && liveRoom < incomingStageable && onCapacityChanged !== undefined) {
      onCapacityChanged(upgraded.payload, actualStaged);
      return;
    }
    applyShareArrival(upgraded.payload, host, actualStaged, upgraded.geometry, current);
  } catch (error) {
    if (!current()) { return; }
    showToast(error instanceof SendPermissionError ? error.message : $r('app.string.ss_send_failed'), 2500);
    if (peekPendingShare() === null) {
      const nextBatchId: number = stashPendingShare(upgraded.payload, accountSlot);
      markQuickShareRecovery(true);
      AppStorage.setOrCreate('pendingShareCapacityChatId', 0);
      AppStorage.setOrCreate('pendingShareBatchId', nextBatchId);
      AppStorage.setOrCreate('pendingShareAccountSlot', accountSlot);
      AppStorage.setOrCreate('pendingShareAutoSend', false);
      AppStorage.setOrCreate('pendingShareChatId', 0);
      AppStorage.setOrCreate('pendingShareEpoch', 0);
      AppStorage.setOrCreate('pendingShareEpoch', Date.now());
    }
  }
}
