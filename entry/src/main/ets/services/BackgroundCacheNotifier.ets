import { notificationManager } from '@kit.NotificationKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { DownloadNotificationRow } from './DownloadNotificationRow';
import { util } from '@kit.ArkTS';
import { accountRegistry } from '../tdkit/AccountRegistry';
import {
  allocateDownloadNotificationId, DOWNLOAD_PROGRESS_TEMPLATE, downloadProgressTemplateSupported,
  markDownloadNotificationLive
} from './DownloadSaveNotification';
import {
  aggregateCachePercent, BG_WAIT_NETWORK, BG_WAIT_WIFI, CacheProgressSample
} from '../util/backgroundCacheModel';
import { DOWNLOAD_CENTER_WANT_KEY } from '../util/downloadCenterWant';
import { DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS } from '../util/downloadNotify';
import { str } from '../util/strings';
import { logE } from '../util/log';

// 后台缓存的通知栏（2026-09-15）。
//
// 进行中的合并成**一行**：一条时标题是文件名、多条时是「后台缓存 3 个」，正文是汇总进度（全在等 Wi‑Fi / 等网络时
// 写明）。汇总提供全部暂停或继续，正文和按钮发送同一个操作。最后一项完成或失败时原位显示结果，几秒后撤。
// id 走下载通知的号段并登记为「活着」，启动清扫和 ability 销毁时的撤销都认得它们（services/DownloadSaveNotification）。

const TERMINAL_CLEAR_DELAY_MS: number = 5000;
const OPEN_CENTER_REQUEST_CODE: number = 8302;
const EVENT_SUFFIX: string = '.bgcache.action';
const OP_PAUSE_ALL: string = 'pauseAll';
const OP_RESUME_ALL: string = 'resumeAll';

export interface CacheNotifyEntry {
  title: string;
  downloaded: number;
  size: number;
  waiting: string;
  paused?: boolean;
}

// 每条消息一个 requestCode：同一个 requestCode + UPDATE_PRESENT_FLAG 会复用同一个 WantAgent、替换参数，
// 几条同时完成就都跳到最后那条（SystemNotificationPublisher 踩过同一个坑）。
function requestCodeForMessage(chatId: number, messageId: number): number {
  let hash: number = 9173;
  const text: string = `${chatId}_${messageId}`;
  for (let i = 0; i < text.length; i++) {
    hash = ((hash * 31) + text.charCodeAt(i)) % 0x7FFFFFFF;
  }
  return hash;
}

class BackgroundCacheNotifier {
  private context: common.UIAbilityContext | null = null;
  private onPauseAll: () => void = (): void => {};
  private entries: Map<number, CacheNotifyEntry> = new Map<number, CacheNotifyEntry>();
  private summary: DownloadNotificationRow | null = null;
  private terminals: Map<number, DownloadNotificationRow> = new Map<number, DownloadNotificationRow>();
  private publishTimer: number = -1;
  private lastPublishAt: number = 0;
  private publishSeq: number = 0;
  private lastTitle: string = '';
  private lastText: string = '';
  private lastPaused: boolean = false;
  private subscriber: commonEventManager.CommonEventSubscriber | null = null;
  private openCenterAgent: Promise<WantAgent> | null = null;
  private controlAgents: Map<boolean, WantAgent> = new Map<boolean, WantAgent>();
  private token: string = '';
  private onResume: (ids: number[]) => void = (_ids: number[]): void => {};

  bind(context: common.UIAbilityContext, onPauseAll: () => void, onResume: (ids: number[]) => void): void {
    this.context = context;
    this.onPauseAll = onPauseAll;
    this.onResume = onResume;
    this.ensureSubscriber(context);
  }

  afterFileRemoval(fileId: number): () => void {
    const terminal = this.terminals.get(fileId);
    const current = this.entries.get(fileId);
    return (): void => {
      if (terminal !== undefined) { this.closeTerminal(fileId, terminal); }
      if (current !== undefined && this.entries.get(fileId) === current) { this.remove(fileId); }
    };
  }

  reset(): void {
    this.entries.clear();
    this.clearTimer();
    this.cancelSummary();
    this.terminals.forEach((row: DownloadNotificationRow, id: number): void => { this.closeTerminal(id, row); });
    const sub = this.subscriber;
    this.subscriber = null;
    if (sub !== null) { commonEventManager.unsubscribe(sub, (_e: BusinessError): void => {}); }
    this.openCenterAgent = null;
    this.context = null;
  }

  paused(fileId: number): void {
    const entry = this.entries.get(fileId);
    if (entry !== undefined && !entry.paused) { entry.paused = true; this.schedule(true); }
  }

  update(fileId: number, entry: CacheNotifyEntry): void {
    const previous = this.entries.get(fileId);
    const stateChanged = previous === undefined || previous.title !== entry.title ||
      previous.waiting !== entry.waiting || !!previous.paused !== !!entry.paused;
    const downloaded = Math.max(previous?.downloaded ?? 0, entry.downloaded);
    if (previous !== undefined && !stateChanged && previous.downloaded === downloaded &&
      previous.size === entry.size && this.lastText !== '') { return; }
    this.entries.set(fileId, {
      title: entry.title, downloaded: downloaded, size: entry.size, waiting: entry.waiting, paused: entry.paused
    });
    this.schedule(stateChanged);
  }

  remove(fileId: number): void {
    if (this.entries.delete(fileId)) {
      this.schedule(true);
    }
  }

  completed(fileId: number, title: string, chatId: number, messageId: number): void {
    this.publishTerminal(fileId, title, str('dc_background_cache_done'), chatId, messageId, true);
  }

  failed(fileId: number, title: string): void {
    this.publishTerminal(fileId, title, str('dc_background_cache_failed'), 0, 0, false);
  }

  private schedule(immediate: boolean): void {
    if (this.entries.size === 0) {
      this.clearTimer();
      this.cancelSummary();
      return;
    }
    const elapsed: number = Date.now() - this.lastPublishAt;
    if (immediate || elapsed >= DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS) {
      this.clearTimer();
      this.publishSummary();
      return;
    }
    if (this.publishTimer === -1) {
      this.publishTimer = setTimeout((): void => {
        this.publishTimer = -1;
        this.publishSummary();
      }, DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS - elapsed);
    }
  }

  private clearTimer(): void {
    if (this.publishTimer !== -1) {
      clearTimeout(this.publishTimer);
      this.publishTimer = -1;
    }
  }

  private publishSummary(): void {
    const context: common.UIAbilityContext | null = this.context;
    if (context === null || this.entries.size === 0) {
      return;
    }
    if (this.summary === null) {
      this.summary = new DownloadNotificationRow(allocateDownloadNotificationId());
      this.lastText = '';
      this.token = util.generateRandomUUID(true);
      this.controlAgents.clear();
      markDownloadNotificationLive(this.summary.id, true);
    }
    this.lastPublishAt = Date.now();
    const id: number = this.summary.id;
    const samples: CacheProgressSample[] = [];
    let firstTitle: string = '';
    let waitingWifi: number = 0;
    let waitingNetwork: number = 0;
    this.entries.forEach((e: CacheNotifyEntry): void => {
      samples.push({ downloaded: e.downloaded, size: e.size });
      if (firstTitle === '') {
        firstTitle = e.title;
      }
      if (e.waiting === BG_WAIT_WIFI) {
        waitingWifi++;
      } else if (e.waiting === BG_WAIT_NETWORK) {
        waitingNetwork++;
      }
    });
    const count: number = this.entries.size;
    const percent: number = aggregateCachePercent(samples);
    const title: string = count === 1 ? firstTitle : str('dc_notify_title', count);
    let text: string = str('dc_notify_caching', percent);
    if (waitingNetwork === count) {
      text = str('dc_status_waiting_network', percent);
    } else if (waitingWifi + waitingNetwork === count) {
      text = str('dc_status_waiting_wifi', percent);
    }
    const paused = Array.from(this.entries.values()).every((e: CacheNotifyEntry): boolean => e.paused === true);
    const label = str(paused ? 'gs_action_resume_all' : 'dc_pause_all');
    if (paused) { text = str('gs_paused') + ' · ' + percent + '%'; }
    text = str('dc_notify_tap_for_controls', label) + ' · ' + text;
    if (title === this.lastTitle && text === this.lastText && paused === this.lastPaused) { return; }
    this.lastTitle = title;
    this.lastText = text;
    this.lastPaused = paused;
    const seq = ++this.publishSeq;
    this.publishSummaryAsync(context, this.summary, seq, title, text, label, paused).catch((e: Error): void => {
      if (seq === this.publishSeq) { this.lastText = ''; }
      logE(`BackgroundCacheNotifier.summary(${id}): ${e.message}`);
    });
  }

  private async publishSummaryAsync(context: common.UIAbilityContext, row: DownloadNotificationRow, seq: number,
    title: string, text: string, label: string, paused: boolean): Promise<void> {
    let agent = this.controlAgents.get(paused);
    if (agent === undefined) {
      agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: context.abilityInfo.bundleName, action: this.eventName(context),
          parameters: { op: paused ? OP_RESUME_ALL : OP_PAUSE_ALL, token: this.token } }],
        actionType: wantAgent.OperationType.SEND_COMMON_EVENT,
        requestCode: row.id + (paused ? 100000000 : 0),
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      if (this.summary !== row) { return; }
      this.controlAgents.set(paused, agent);
    }
    if (seq !== this.publishSeq || this.summary !== row) { return; }
    await row.publish({
      id: row.id, notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      content: { notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: title, text: text } },
      wantAgent: agent, actionButtons: [{ title: label, wantAgent: agent }], isAlertOnce: true, tapDismissed: false
    });
  }

  private cancelSummary(): void {
    const row = this.summary;
    if (row === null) { return; }
    this.summary = null;
    this.token = '';
    this.publishSeq++;
    markDownloadNotificationLive(row.id, false);
    row.cancel().catch((e: Error): void => { logE(`BackgroundCacheNotifier.cancel(${row.id}): ${e.message}`); });
  }

  private closeTerminal(fileId: number, row: DownloadNotificationRow): void {
    if (this.terminals.get(fileId) === row) { this.terminals.delete(fileId); }
    markDownloadNotificationLive(row.id, false);
    row.cancel().catch((e: Error): void => { logE(`BackgroundCacheNotifier.terminal(${row.id}): ${e.message}`); });
  }

  private publishTerminal(fileId: number, title: string, text: string, chatId: number,
    messageId: number, succeeded: boolean): void {
    const context = this.context;
    const previous = this.terminals.get(fileId);
    if (previous !== undefined) { this.closeTerminal(fileId, previous); }
    this.entries.delete(fileId);
    if (this.entries.size > 0) { this.schedule(true); return; }
    if (context === null) { return; }
    // All updates in a group, including its last completion, use the original ID.
    const row = this.summary ?? new DownloadNotificationRow(allocateDownloadNotificationId());
    this.summary = null;
    this.token = '';
    this.publishSeq++;
    this.clearTimer();
    this.terminals.set(fileId, row);
    markDownloadNotificationLive(row.id, true);
    this.publishTerminalAsync(context, row, title, text, chatId, messageId, succeeded)
      .then((shown: boolean): void => {
        if (!shown) { this.closeTerminal(fileId, row); return; }
        setTimeout((): void => { this.closeTerminal(fileId, row); }, TERMINAL_CLEAR_DELAY_MS);
      }).catch((e: Error): void => {
        this.closeTerminal(fileId, row);
        logE(`BackgroundCacheNotifier.terminal(${row.id}): ${e.message}`);
      });
  }

  private async publishTerminalAsync(context: common.UIAbilityContext, row: DownloadNotificationRow, title: string, text: string,
    chatId: number, messageId: number, succeeded: boolean): Promise<boolean> {
    const supported: boolean = succeeded ? await downloadProgressTemplateSupported() : false;
    const agent: WantAgent = chatId !== 0 && messageId !== 0
      ? await this.messageAgent(context, chatId, messageId) : await this.centerAgent(context);
    const request: notificationManager.NotificationRequest = {
      id: row.id,
      notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: title, text: text }
      },
      wantAgent: agent,
      tapDismissed: true
    };
    if (supported) {
      request.template = {
        name: DOWNLOAD_PROGRESS_TEMPLATE,
        data: { title: text, fileName: title, progressValue: 100 }
      };
    }
    return row.publish(request);
  }

  private centerAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    if (this.openCenterAgent === null) {
      const params: Record<string, Object> = {};
      params[DOWNLOAD_CENTER_WANT_KEY] = true;
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: context.abilityInfo.bundleName,
          abilityName: context.abilityInfo.name,
          parameters: params
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: OPEN_CENTER_REQUEST_CODE,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const pending: Promise<WantAgent> = wantAgent.getWantAgent(info);
      this.openCenterAgent = pending;
      pending.catch((_e: Object): void => { this.openCenterAgent = null; });
    }
    return this.openCenterAgent;
  }

  private messageAgent(context: common.UIAbilityContext, chatId: number, messageId: number): Promise<WantAgent> {
    const params: Record<string, Object> = {
      'notifyChatId': chatId, 'notifyMessageId': messageId, 'notifySlotId': accountRegistry.activeSlotId()
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
        parameters: params
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: requestCodeForMessage(chatId, messageId),
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return wantAgent.getWantAgent(info);
  }

  private ensureSubscriber(context: common.UIAbilityContext): void {
    if (this.subscriber !== null) { return; }
    const bundle = context.abilityInfo.bundleName;
    try {
      const sub = commonEventManager.createSubscriberSync({ events: [this.eventName(context)], publisherBundleName: bundle });
      this.subscriber = sub;
      commonEventManager.subscribe(sub, (error: BusinessError, data: commonEventManager.CommonEventData): void => {
        if (this.subscriber !== sub || error?.code) { return; }
        const params = data.parameters as Record<string, Object> | undefined;
        if (this.token === '' || params?.['token'] !== this.token) { return; }
        const paused = Array.from(this.entries.values()).every((e: CacheNotifyEntry): boolean => e.paused === true);
        if (params['op'] === OP_PAUSE_ALL && !paused) { this.onPauseAll(); }
        if (params['op'] === OP_RESUME_ALL && paused) { this.onResume(Array.from(this.entries.keys())); }
      });
    } catch (e) {
      this.subscriber = null;
      logE(`BackgroundCacheNotifier subscribe failed: ${e}`);
    }
  }

  private eventName(context: common.UIAbilityContext): string {
    return `${context.abilityInfo.bundleName}${EVENT_SUFFIX}`;
  }
}

export const backgroundCacheNotifier: BackgroundCacheNotifier = new BackgroundCacheNotifier();
