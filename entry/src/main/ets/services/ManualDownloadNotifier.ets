import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { formatBytes } from '../store/StorageApi';
import { progressPercent } from '../util/downloadCenterModel';
import { DOWNLOAD_CENTER_WANT_KEY } from '../util/downloadCenterWant';
import { displayFileName } from '../util/fileMessage';
import { logE } from '../util/log';
import { str } from '../util/strings';
import { allocateDownloadNotificationId, markDownloadNotificationLive } from './DownloadSaveNotification';
import { DownloadNotificationRow } from './DownloadNotificationRow';
import { downloadActionAgent, MANUAL_DOWNLOAD_EVENT_SUFFIX as ACTION_EVENT_SUFFIX } from './DownloadNotificationAction';

export const MANUAL_DOWNLOAD_EVENT_SUFFIX: string = ACTION_EVENT_SUFFIX;
const OPEN_CENTER_REQUEST_CODE: number = 8304;

export interface ManualDownloadNotice {
  fileId: number;
  fileName: string;
  downloaded: number;
  total: number;
  paused: boolean;
  completed: boolean;
  token: string;
}

interface NoticeRow {
  delivery: DownloadNotificationRow;
  token: string;
  revision: number;
  buttons: Map<string, WantAgent>;
}

export function manualDownloadProgressText(downloaded: number, total: number, completed: boolean): string {
  if (completed && total === 0 && downloaded === 0) { return ''; }
  const bytes = completed ? Math.max(downloaded, total) : downloaded;
  const amount = `${formatBytes(bytes)} / ${total > 0 ? formatBytes(total) : str('file_unknown_size')}`;
  return total > 0 || completed ? `${amount} · ${progressPercent(downloaded, total, completed)}%` : amount;
}

function noticeText(notice: ManualDownloadNotice, actionTitle: string): string {
  const state: string = notice.completed ? str('music_downloaded') :
    (notice.paused ? str('gs_paused') : str('downloading'));
  const progress = manualDownloadProgressText(notice.downloaded, notice.total, notice.completed);
  if (progress === '') { return state; }
  return notice.completed ? `${state} · ${progress}` : `${str('dc_notify_tap_for_controls', actionTitle)} · ${state} · ${progress}`;
}

class ManualDownloadNotifier {
  private context: common.UIAbilityContext | null = null;
  private centerAgent: Promise<WantAgent> | null = null;
  private rows: Map<number, NoticeRow> = new Map<number, NoticeRow>();

  bind(context: common.UIAbilityContext): void {
    if (this.context !== context) { this.centerAgent = null; }
    this.context = context;
  }

  async show(notice: ManualDownloadNotice): Promise<void> {
    const context = this.context;
    if (context === null || notice.fileId <= 0 || notice.token === '') { return; }
    let row = this.rows.get(notice.fileId);
    if (row !== undefined && row.token !== notice.token) {
      this.remove(notice.fileId).catch((e: Error): void => { logE(`Manual download notification removal failed: ${e.message}`); });
      row = undefined;
    }
    if (row === undefined) {
      row = {
        delivery: new DownloadNotificationRow(allocateDownloadNotificationId()), token: notice.token, revision: 0,
        buttons: new Map<string, WantAgent>()
      };
      this.rows.set(notice.fileId, row);
      markDownloadNotificationLive(row.delivery.id, true);
    }
    await this.publish(context, row, notice, ++row.revision);
  }

  async remove(fileId: number): Promise<void> {
    const row = this.rows.get(fileId);
    if (row === undefined) { return; }
    this.rows.delete(fileId);
    row.revision++;
    try { await row.delivery.cancel(); } finally { markDownloadNotificationLive(row.delivery.id, false); }
  }

  private async publish(context: common.UIAbilityContext, row: NoticeRow, notice: ManualDownloadNotice,
    revision: number): Promise<void> {
    const bodyAgent = notice.completed ? await this.openCenter(context) : await this.actionAgent(context, row, notice);
    const buttons: notificationManager.NotificationActionButton[] = [];
    const actionTitle = notice.paused ? str('dc_action_resume') : str('dc_action_pause');
    if (!notice.completed) {
      buttons.push({ title: actionTitle, wantAgent: bodyAgent });
    }
    if (row.revision !== revision) { return; }
    const name: string = displayFileName(notice.fileName);
    const text: string = noticeText(notice, actionTitle);
    // On Mate 70 Pro+ a basic card with the same event on its body and button
    // exposes the action when expanded. The progress template hides the button.
    const request: notificationManager.NotificationRequest = {
      id: row.delivery.id,
      notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: name, text: text }
      },
      isAlertOnce: true, tapDismissed: notice.completed, actionButtons: buttons, wantAgent: bodyAgent
    };
    await row.delivery.publish(request);
  }

  private openCenter(context: common.UIAbilityContext): Promise<WantAgent> {
    if (this.centerAgent !== null) { return this.centerAgent; }
    const parameters: Record<string, Object> = {};
    parameters[DOWNLOAD_CENTER_WANT_KEY] = true;
    const pending: Promise<WantAgent> = wantAgent.getWantAgent({
      wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: context.abilityInfo.name, parameters: parameters }],
      actionType: wantAgent.OperationType.START_ABILITY, requestCode: OPEN_CENTER_REQUEST_CODE,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
    this.centerAgent = pending;
    pending.catch((): void => { if (this.centerAgent === pending) { this.centerAgent = null; } });
    return pending;
  }

  private async actionAgent(context: common.UIAbilityContext, row: NoticeRow, notice: ManualDownloadNotice): Promise<WantAgent> {
    const action: string = notice.paused ? 'resume' : 'pause';
    const cached = row.buttons.get(action);
    if (cached !== undefined) { return cached; }
    const agent = await downloadActionAgent(context, row.delivery.id, notice.fileId, notice.token, notice.paused);
    row.buttons.set(action, agent);
    return agent;
  }
}

export const manualDownloadNotifier: ManualDownloadNotifier = new ManualDownloadNotifier();
