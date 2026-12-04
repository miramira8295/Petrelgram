import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { wantAgent } from '@kit.AbilityKit';
import { NotificationPublisher, LocalNotice } from './NotificationService';
import { avatarPixelMap } from '../util/avatarPixelMap';
import { logE } from '../util/log';
import { NOTIFY_QUEUE_MAX, publishDelayMs } from '../util/notifyRate';

interface QueuedNotice {
  notice: LocalNotice;
  updateOnly: boolean;
  cancelled: boolean;
}

// One publisher for the application. A slot stays attached to its notice even
// when TDLib changes runtime while the notification is waiting for its turn.
export class SystemNotificationPublisher implements NotificationPublisher {
  private bundleName: string;
  private abilityName: string;
  private queue: QueuedNotice[] = [];
  private pendingCancels: Array<() => Promise<void>> = [];
  private sending: QueuedNotice | null = null;
  private busy: boolean = false;
  private lastPublishAt: number = 0;
  private drainTimer: number = -1;
  private idleResolvers: Array<() => void> = [];

  constructor(bundleName: string, abilityName: string) {
    this.bundleName = bundleName;
    this.abilityName = abilityName;
  }

  async restoreMessages(slotId: string): Promise<LocalNotice[]> {
    const notices: LocalNotice[] = [];
    const groupName = `messages_${slotId}`;
    const prefix = `message/${slotId}/`;
    const active = await notificationManager.getActiveNotifications();
    const legacy: Array<Promise<LocalNotice | null>> = [];
    for (const request of active) {
      const label = request.label ?? '';
      if (label === '' && deviceInfo.sdkApiVersion >= 24) {
        if (this.isLegacyCandidate(request, groupName)) { legacy.push(this.legacyMessage(slotId, request)); }
        continue;
      }
      if (request.groupName !== groupName || !label.startsWith(prefix)) { continue; }
      const chatId = Number(label.substring(prefix.length));
      if (!Number.isSafeInteger(chatId) || chatId === 0 || request.id === undefined) { continue; }
      const extra = request.extraInfo as Record<string, Object> | undefined;
      const uri = extra?.['ohos.notificationManager.wantUri'];
      const uriPrefix = `petrel-notice://${label}/`;
      const messageId = typeof uri === 'string' && uri.startsWith(uriPrefix)
        ? Number(uri.substring(uriPrefix.length)) : 0;
      notices.push({
        slotId: slotId, label: label, id: request.id, chatId: chatId, groupName: groupName,
        messageId: Number.isSafeInteger(messageId) ? messageId : 0, isCall: false, avatarPath: '',
        title: request.content?.normal?.title ?? '', text: request.content?.normal?.text ?? ''
      });
    }
    for (const old of await Promise.all(legacy)) { if (old !== null) { notices.push(old); } }
    return notices;
  }

  private isLegacyCandidate(request: notificationManager.NotificationRequest, groupName: string): boolean {
    const id = request.id ?? 0;
    const group = request.groupName ?? '';
    const slot = request.notificationSlotType ?? request.slotType;
    return slot === notificationManager.SlotType.SOCIAL_COMMUNICATION && id >= 1000 && id < 901000 &&
      (group === '' || group === groupName);
  }

  private legacyChatId(chatId: number): number {
    let hash = 5381;
    const text = String(chatId);
    for (let i = 0; i < text.length; i++) { hash = ((hash * 33) ^ text.charCodeAt(i)) >>> 0; }
    return 1000 + (hash % 898000);
  }

  // Older builds set notify* Want parameters but no URI or label. Only API 24+
  // exposes those parameters. Leave unrelated or ambiguous rows in the tray.
  private async legacyMessage(slotId: string, request: notificationManager.NotificationRequest): Promise<LocalNotice | null> {
    const id = request.id ?? 0;
    const group = request.groupName ?? '';
    try {
      const info = await notificationManager.getNotificationParameters(id);
      const params = info.wantParameters;
      const chat = params?.['notifyChatId'];
      const message = params?.['notifyMessageId'];
      if (params?.['notifySlotId'] !== slotId || typeof chat !== 'number' || !Number.isSafeInteger(chat) || chat === 0 ||
        typeof message !== 'number' || !Number.isSafeInteger(message) || message <= 0) { return null; }
      const expectedId = group === '' ? 1000 + Math.abs(Math.floor(message / 1048576)) % 900000 : this.legacyChatId(chat);
      if (id !== expectedId) { return null; }
      return {
        slotId: slotId, label: '', id: id, chatId: chat, groupName: group, messageId: message,
        isCall: false, avatarPath: '', title: request.content?.normal?.title ?? '', text: request.content?.normal?.text ?? ''
      };
    } catch (_) { return null; }
  }

  publish(notice: LocalNotice, updateOnly: boolean = false): void {
    const pending = this.queue.find((item: QueuedNotice): boolean => item.notice.label === notice.label && item.notice.id === notice.id);
    if (pending !== undefined) {
      pending.notice = notice;
      // An edit before the first publication supplies its latest text, but
      // still needs the opening publication to create and alert the user.
      pending.updateOnly = pending.updateOnly && updateOnly;
      return;
    }
    if (this.queue.length >= NOTIFY_QUEUE_MAX) { this.queue.shift(); }
    this.queue.push({ notice: notice, updateOnly: updateOnly, cancelled: false });
    this.drain();
  }

  cancel(id: number, label: string, legacy?: LocalNotice): void {
    this.remove((notice: LocalNotice): boolean => notice.id === id && notice.label === label &&
      (legacy === undefined || (notice.slotId === legacy.slotId && notice.chatId === legacy.chatId &&
        notice.messageId === legacy.messageId)),
      async (): Promise<void> => {
        if (legacy !== undefined && !await this.stillOwnsLegacy(legacy)) { return; }
        await notificationManager.cancel(id, label);
      });
  }

  private async stillOwnsLegacy(notice: LocalNotice): Promise<boolean> {
    if (deviceInfo.sdkApiVersion < 24) { return false; }
    try {
      const info = await notificationManager.getNotificationParameters(notice.id);
      return info.wantParameters?.['notifySlotId'] === notice.slotId &&
        info.wantParameters?.['notifyChatId'] === notice.chatId &&
        info.wantParameters?.['notifyMessageId'] === notice.messageId;
    } catch (_) { return false; }
  }

  cancelMessages(slotId: string): void {
    const groupName = `messages_${slotId}`;
    const labelPrefix = `message/${slotId}/`;
    this.remove((notice: LocalNotice): boolean => notice.groupName === groupName && notice.label.startsWith(labelPrefix),
      async (): Promise<void> => {
        // Early versions could also put unlabeled cards in this group. They
        // require Want parameter verification before an individual cancellation.
        const active = await notificationManager.getActiveNotifications();
        const cancels: Promise<void>[] = [];
        for (const request of active) {
          const label = request.label ?? '';
          if (request.groupName === groupName && label.startsWith(labelPrefix) && request.id !== undefined) {
            cancels.push(notificationManager.cancel(request.id, label).catch((error: BusinessError): void => {
              if (error.code !== 1600007) { logE(`Cancel message notification: ${error.message}`); }
            }));
          }
        }
        await Promise.all(cancels);
      });
  }

  private remove(matches: (notice: LocalNotice) => boolean, operation: () => Promise<void>): void {
    this.queue = this.queue.filter((item: QueuedNotice): boolean => !matches(item.notice));
    if (this.sending !== null && matches(this.sending.notice)) { this.sending.cancelled = true; }
    // The delete must run *after* an OS publish that is already in flight,
    // and before a subsequent new message is allowed to recreate this row.
    this.pendingCancels.push(operation);
    if (this.drainTimer !== -1) {
      clearTimeout(this.drainTimer);
      this.drainTimer = -1;
    }
    this.drain();
  }

  // 等待当前排队与在途的发布/撤销全部完成（HeadlessSync 退出前用来排干 110ms 限频队列）。
  whenIdle(): Promise<void> {
    if (!this.busy && this.drainTimer === -1 && this.queue.length === 0 && this.pendingCancels.length === 0) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void): void => {
      this.idleResolvers.push(resolve);
    });
  }

  private notifyIdle(): void {
    if (this.busy || this.drainTimer !== -1 || this.queue.length > 0 || this.pendingCancels.length > 0) {
      return;
    }
    if (this.idleResolvers.length === 0) {
      return;
    }
    const resolvers = this.idleResolvers;
    this.idleResolvers = [];
    for (const resolve of resolvers) {
      resolve();
    }
  }

  private drain(): void {
    if (this.busy || this.drainTimer !== -1) { return; }
    const cancel = this.pendingCancels.shift();
    if (cancel !== undefined) {
      this.run(cancel());
      return;
    }
    if (this.queue.length === 0) {
      this.notifyIdle();
      return;
    }
    const delay = publishDelayMs(this.lastPublishAt, Date.now());
    if (delay > 0) {
      this.drainTimer = setTimeout((): void => { this.drainTimer = -1; this.drain(); }, delay);
      return;
    }
    const next = this.queue.shift();
    if (next !== undefined) {
      this.lastPublishAt = Date.now();
      this.sending = next;
      this.run(this.sendNow(next));
    }
  }

  private run(operation: Promise<void>): void {
    this.busy = true;
    operation.catch((error: BusinessError): void => {
      // Cancellation/only-update after the user dismissed the card.
      if (error.code !== 1600007) { logE(`Local notification failed: ${error.message}`); }
    }).finally((): void => {
      this.busy = false;
      this.sending = null;
      this.drain();
    });
  }

  private async sendNow(item: QueuedNotice): Promise<void> {
    const notice = item.notice;
    const messageId: number = notice.messageId ?? 0;
    if (notice.label === '' && !await this.stillOwnsLegacy(notice)) { return; }
    const params: Record<string, Object> = {
      'notifyChatId': notice.chatId, 'notifyMessageId': messageId, 'notifySlotId': notice.slotId
    };
    const routeLabel = notice.label || `message/${notice.slotId}/${notice.chatId}`;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: this.bundleName, abilityName: this.abilityName, parameters: params,
        uri: `petrel-notice://${routeLabel}/${messageId}`
      }],
      actionType: wantAgent.OperationType.START_ABILITY, requestCode: notice.id,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent = await wantAgent.getWantAgent(info);
    if (item.cancelled) { return; }
    const request: notificationManager.NotificationRequest = {
      id: notice.id, label: notice.label, groupName: notice.groupName,
      notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
      updateOnly: item.updateOnly, isAlertOnce: item.updateOnly,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: notice.title, text: notice.text }
      },
      wantAgent: agent
    };
    const avatar = avatarPixelMap(notice.avatarPath);
    if (avatar !== undefined) {
      request.largeIcon = avatar;
      request.overlayIcon = avatar;
    }
    await notificationManager.publish(request);
  }
}
