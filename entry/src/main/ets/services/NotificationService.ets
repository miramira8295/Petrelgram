import { TdClient } from '../tdkit/TdClient';
import { power } from '@kit.BasicServicesKit';
import { isVisibleNoticeChat, isVisibleNoticeScope } from '../util/notificationPresence';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { ChatStore } from '../store/ChatStore';
import { ChatKind, chatKindOf, computeInitials } from '../store/ChatEntry';
import { listKeyOf } from '../store/ListKey';
import { UserStore } from '../store/UserStore';
import { FileService } from './FileService';
import { CallSession, CallSnapshot } from './CallSession';
import { formatPreview } from '../util/formatPreview';
import { systemCallUi } from './SystemCallUi';
import {
  KEY_NOTIFY_PRIVATE, KEY_NOTIFY_GROUP, KEY_NOTIFY_CHANNEL
} from '../store/AppSettings';
import { str } from '../util/strings';
import { logE } from '../util/log';
import { scopeMuted, scopeOfTdType, setScopeMuted } from '../store/ScopeMuteStore';
import { scopePreviewForKind, setScopePreview } from '../store/ScopePreviewStore';
import { NotificationBody, notificationBody } from '../util/notificationText';
import {
  MessageTopicScopeInfo, extractMessageTopicScope, forumTopicIdOfMessage,
  hasSpoilerOrExpiredInContent, isMentionNoticeMessage, isNotifiableIncomingMessage,
  isSpoilerOrProtectedMessage, muteUntilMsFrom, shouldNotifyUnderSettings
} from '../util/notificationFilter';
import { InAppBannerIncoming, InAppBannerKind, InAppBannerRoute } from '../util/inAppBannerModel';
import {
  currentInAppBannerSink, registerBannerEligibilityChecker, registerBannerPreviewChecker
} from '../util/inAppBannerSink';

// 来电通知固定 id（TDLib notification id 为正整数，取远离区间的常量）。
export const CALL_NOTIFICATION_ID: number = 999001;
// 冷启动 / 后台补收等三类分类通知设置返回的最长缓冲时间；超时放行避免消息永久积压。
const SCOPE_SETTINGS_WAIT_MS: number = 3000;

export interface LocalNotice {
  id: number;
  label: string;
  slotId: string;
  chatId: number;
  title: string;
  text: string;
  isCall: boolean;
  avatarPath: string; // 会话头像本地路径（''=无，发布方回退默认图标）
  // 系统通知分组名。同一账号的消息放一组（官方是 messages + account），
  // 来电不带分组。
  groupName?: string;
  senderPrefix?: string;
  // 论坛话题消息保留话题 id，编辑就地更新时沿用同一话题的预览覆盖策略。
  forumTopicId?: number;
  // 点击通知要定位到的那条消息（0 / 缺省 = 只打开会话）。以前通知只带会话 id，
  // 落点是会话的默认落点——默认落点改成未读锚点 + 小窗口之后，通知那条（最新的）
  // 常常不在窗口里，用户点了通知看不到那条消息。带上 id 走 jumpTo 才是真定位。
  messageId?: number;
}

export interface NotificationPublisher {
  publish(notice: LocalNotice, updateOnly?: boolean): void;
  cancel(id: number, label: string, legacy?: LocalNotice): void;
  cancelMessages(slotId: string): void;
}

// 同步跟踪 TDLib 原始会话元数据（来自 updateNewChat / updateChatTitle /
// updateChatPosition / updateChatLastMessage）：当 ChatStore 的 worker 镜像
// 尚未到达或降级到直连桥时，通知层仍能拿到准确的标题、会话类型与列表归属，
// 避免标题退化成「新消息」或把群/频道误按私聊处理。
interface TrackedChatMeta {
  title: string;
  kind: ChatKind;
  listKeys: Set<string>;
  positionsKnown: boolean;
  hasProtectedContent: boolean;
}

interface TrackedBannerMessageMeta {
  protectedContent: boolean;
  mediaKindLabel: string;
  senderPrefix: string;
  isMention: boolean;
}

// 会话级与论坛话题级通知设置（与 TDLib chatNotificationSettings 字段对齐）。
interface TrackedNotificationSettings {
  usesDefaultMute: boolean;
  mutedUntilMs: number;
  usesDefaultPreview: boolean;
  showPreview: boolean;
  usesDefaultDisableMentions: boolean;
  disableMentions: boolean;
  usesDefaultDisablePinned: boolean;
  disablePinned: boolean;
}

// A TDLib runtime is replaced on account switches. Its notification rows remain
// in the tray and still belong to the same account on return or process restart.
export class AccountMessageNotices {
  readonly rows: Map<number, LocalNotice> = new Map();
  private pending: Array<() => void> | null = null;
  private legacy: Map<number, LocalNotice[]> = new Map();
  private discarded: boolean = false;

  constructor(restore?: Promise<LocalNotice[]>) {
    if (restore === undefined) { return; }
    this.pending = [];
    restore.then((notices: LocalNotice[]): void => {
      for (const notice of notices) {
        if (notice.label === '') {
          const previous = this.legacy.get(notice.chatId) ?? [];
          previous.push(notice);
          this.legacy.set(notice.chatId, previous);
        }
        const latest = this.rows.get(notice.chatId);
        if (latest === undefined || notice.label !== '' ||
          (latest.label === '' && (latest.messageId ?? 0) < (notice.messageId ?? 0))) {
          this.rows.set(notice.chatId, notice);
        }
      }
    }).catch((error: Error): void => {
      logE(`Restore message notifications: ${error.message}`);
    }).finally((): void => {
      const pending = this.pending ?? [];
      this.pending = null;
      for (const apply of pending) { apply(); }
    });
  }

  // Before per-chat labels, several message notifications could coexist in a chat.
  removeLegacy(chatId: number, publisher: NotificationPublisher, matches: (id: number) => boolean): void {
    const old = this.legacy.get(chatId);
    if (old === undefined) { return; }
    const kept: LocalNotice[] = [];
    for (const notice of old) {
      if (matches(notice.messageId ?? 0)) { publisher.cancel(notice.id, '', notice); } else { kept.push(notice); }
    }
    if (kept.length > 0) { this.legacy.set(chatId, kept); } else { this.legacy.delete(chatId); }
    const latest = this.rows.get(chatId);
    if (latest?.label === '' && matches(latest.messageId ?? 0)) {
      this.rows.delete(chatId);
      for (const notice of kept) {
        if ((this.rows.get(chatId)?.messageId ?? 0) < (notice.messageId ?? 0)) { this.rows.set(chatId, notice); }
      }
    }
  }

  clear(publisher: NotificationPublisher): void {
    for (const old of this.legacy.values()) {
      for (const notice of old) { publisher.cancel(notice.id, '', notice); }
    }
    this.legacy.clear();
    this.rows.clear();
  }

  discard(publisher: NotificationPublisher, slotId: string): void {
    this.discarded = true;
    publisher.cancelMessages(slotId);
    if (this.pending === null) { this.clear(publisher); } else {
      // Active-notification discovery can already be in flight. Drop queued TD
      // updates and retire any legacy rows that lookup may still return.
      this.pending = [(): void => this.clear(publisher)];
    }
  }

  whenReady(apply: () => void): void {
    if (this.discarded) { return; }
    if (this.pending === null) { apply(); } else { this.pending.push(apply); }
  }
}

// 本地通知渲染层：消费 TDLib 内置通知管理器的事件（静音/例外/预览隐藏等
// 规则均由 TDLib 处理），把结果翻译成系统通知。前台时不打扰。
export class NotificationService {
  private slotId: string;
  private inbox: AccountMessageNotices;
  private isScreenActive: () => boolean;
  private now: () => number;
  private client: TdClient;
  private chats: ChatStore;
  private publisher: NotificationPublisher;
  private isForeground: () => boolean;
  // 群/频道消息的发信人头像要经这两个：UserStore 给 file id，FileService 给
  // 本地路径。可选 —— 测试里不传，退回会话头像。
  private users: UserStore | null = null;
  private files: FileService | null = null;
  private unsubs: Array<() => void> = [];
  private unsubCall: (() => void) | null = null;
  private callNoticeShown: boolean = false;
  private loggedOut: boolean = false;
  private closed: boolean = false;
  // enable() 拉取三类分类通知设置期间暂存待处理事件，避免空窗期内已整类静音或
  // 隐藏预览的会话漏弹/泄露正文。未调用 enable() 时为 null（直接执行）。
  private scopeSettingsPending: Array<() => void> | null = null;
  private scopeSettingsTimer: number = -1;
  private scopeSettingsSeq: number = 0;
  private scopeSettingsGateArmed: boolean = false;

  constructor(client: TdClient, chats: ChatStore, publisher: NotificationPublisher,
    isForeground: () => boolean, slotId: string, inbox: AccountMessageNotices,
    isScreenActive: () => boolean = (): boolean => power.isActive(),
    now: () => number = (): number => Date.now()) {
    this.slotId = slotId;
    this.inbox = inbox;
    this.isScreenActive = isScreenActive;
    this.now = now;
    this.client = client;
    this.chats = chats;
    this.publisher = publisher;
    this.isForeground = isForeground;
    registerBannerEligibilityChecker(this.slotId, (route: InAppBannerRoute): boolean => {
      if (this.closed || this.loggedOut) { return false; }
      if (!this.inMyChatList(route.chatId) || !this.typeAllowed(route.chatId)) { return false; }
      const topicId: number = route.forumTopicId;
      if (this.isChatMuted(route.chatId, topicId)) {
        const meta = this.bannerMsgMeta.get(this.msgMetaKey(route.chatId, route.messageId));
        if (meta === undefined || !meta.isMention || this.disableMentionsFor(route.chatId, topicId)) {
          return false;
        }
      }
      return true;
    });
    registerBannerPreviewChecker(this.slotId, (route: InAppBannerRoute): boolean => {
      if (this.chatKindOfId(route.chatId) === 'secret') { return false; }
      return this.previewAllowed(route.chatId, route.forumTopicId);
    });
    // TDLib 的通知组 ID 与本地发布的 ID 无法对应，使用消息、已读和删除更新。
    // 在进入 whenNoticeReady 等待队列前即固化入站时间、前台周期与通道，避免等待超时后误当新一轮实时来信。
    this.unsubs.push(client.onUpdate('updateNewMessage', (u: TdObject): void => {
      const inboundReceivedAtMs: number = this.now();
      const inboundFgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
      const inboundWasFg: boolean = this.isForeground();
      this.whenNoticeReady((): void => {
        const message = u['message'] as TdObject | undefined;
        const chatId: number = message !== undefined
          ? ((message['chat_id'] as number | undefined) ?? 0) : 0;
        const outgoing: boolean = message !== undefined
          ? ((message['is_outgoing'] as boolean | undefined) ?? false) : false;
        this.considerFallbackNotice(
          message, chatId, outgoing, inboundReceivedAtMs, inboundFgEpoch, inboundWasFg
        );
      });
    }));
    // 消息被编辑（含媒体 caption 改写）→ 如果改的正是通知上那条，就地更新正文。
    // 官方 NotificationsController 同样把编辑视为通知生命周期的更新，不另起一条。
    this.unsubs.push(client.onUpdate('updateMessageContent', (u: TdObject): void => this.whenNoticeReady((): void => {
      this.considerEditedMessage((u['chat_id'] as number | undefined) ?? 0,
        (u['message_id'] as number | undefined) ?? 0,
        u['new_content'] as TdObject | undefined);
    })));
    // 删除/撤回 → 通知上那条没了就撤销；否则保留（同会话还有别的未读）。
    this.unsubs.push(client.onUpdate('updateDeleteMessages', (u: TdObject): void => this.whenNoticeReady((): void => {
      if (u['from_cache'] === true && u['is_permanent'] !== true) { return; }
      this.considerDeletedMessages((u['chat_id'] as number | undefined) ?? 0,
        u['message_ids'] as number[] | undefined);
    })));
    this.unsubs.push(client.onUpdate('updateAuthorizationState', (u: TdObject): void => this.whenNoticeReady((): void => {
      const state = u['authorization_state'] as TdObject | undefined;
      if (state?.['@type'] === 'authorizationStateLoggingOut') {
        this.loggedOut = true;
        this.clearScopeSettingsGate();
        this.inbox.clear(this.publisher);
        this.publisher.cancelMessages(this.slotId);
      } else if (state?.['@type'] === 'authorizationStateReady') {
        this.loggedOut = false;
      }
    })));
    // 分类通知设置变更（通知设置页或其他设备修改）→ 刷新缓存。
    this.unsubs.push(client.onUpdate('updateScopeNotificationSettings',
      (u: TdObject): void => {
        const scope = u['scope'] as TdObject | undefined;
        const typeName: string = scope !== undefined
          ? ((scope['@type'] as string | undefined) ?? '') : '';
        const scopeKey: string = scopeOfTdType(typeName);
        if (scopeKey !== '') {
          this.applyScopeNotificationSettings(scopeKey, u['notification_settings'] as TdObject | undefined);
        }
      }));
    // 会话级通知设置：记录静音、预览、置顶与提及覆盖。
    this.unsubs.push(client.onUpdate('updateChatNotificationSettings',
      (u: TdObject): void => {
        this.trackChatNotificationSettings(
          (u['chat_id'] as number | undefined) ?? 0,
          u['notification_settings'] as TdObject | undefined);
      }));
    // 论坛话题元信息（实际名称来自 updateForumTopicInfo.info.name）。
    this.unsubs.push(client.onUpdate('updateForumTopicInfo', (u: TdObject): void => {
      const info = u['info'] as TdObject | undefined;
      if (info === undefined) { return; }
      const chatId: number = (info['chat_id'] as number | undefined) ?? 0;
      const topicId: number = (info['forum_topic_id'] as number | undefined) ?? 0;
      const name: string = (info['name'] as string | undefined) ?? '';
      if (chatId !== 0 && topicId > 0 && name !== '') {
        this.topicNames.set(this.topicKey(chatId, topicId), name);
      }
    }));
    // 频道私信话题已读水位（及时撤销已读的频道私信横幅）。
    this.unsubs.push(client.onUpdate('updateDirectMessagesChatTopic', (u: TdObject): void => {
      const topic = u['topic'] as TdObject | undefined;
      if (topic === undefined) { return; }
      const chatId: number = (topic['chat_id'] as number | undefined) ?? 0;
      const dmId: number = (topic['id'] as number | undefined) ?? 0;
      const readId: number = (topic['last_read_inbox_message_id'] as number | undefined) ?? 0;
      const unread: number = (topic['unread_count'] as number | undefined) ?? 0;
      if (chatId !== 0 && dmId !== 0) {
        if (readId > 0) {
          this.noteDmTopicReadInbox(this.topicKey(chatId, dmId), readId);
        }
        currentInAppBannerSink()?.onReadWatermark(
          this.slotId, chatId, `direct:${dmId}`, readId, unread
        );
      }
    }));
    // 受保护群/频道内容保护开关变更。
    this.unsubs.push(client.onUpdate('updateChatHasProtectedContent', (u: TdObject): void => {
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      if (chatId === 0) { return; }
      const isProtected: boolean = u['has_protected_content'] === true;
      this.chatProtectedContent.set(chatId, isProtected);
      const tracked = this.trackedChats.get(chatId);
      if (tracked !== undefined) {
        tracked.hasProtectedContent = isProtected;
      }
    }));
    // 论坛话题级通知设置与已读水位：话题独立静音/覆盖优先于会话默认。
    this.unsubs.push(client.onUpdate('updateForumTopic', (u: TdObject): void => {
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const topicId: number = (u['forum_topic_id'] as number | undefined) ?? 0;
      if (chatId === 0 || topicId <= 0) {
        return;
      }
      const key: string = this.topicKey(chatId, topicId);
      const readId: number = (u['last_read_inbox_message_id'] as number | undefined) ?? 0;
      const unread: number = (u['unread_count'] as number | undefined) ?? 0;
      const info = u['info'] as TdObject | undefined;
      const topicName: string = info !== undefined ? ((info['name'] as string | undefined) ?? '') : '';
      if (topicName !== '') {
        this.topicNames.set(key, topicName);
      }
      if (readId > 0) {
        this.noteTopicReadInbox(key, readId);
        currentInAppBannerSink()?.onReadWatermark(this.slotId, chatId, `forum:${topicId}`, readId, unread);
      }
      const settings = u['notification_settings'] as TdObject | undefined;
      if (settings !== undefined) {
        const beforeAllowed: boolean = this.previewAllowed(chatId, topicId);
        const parsed: TrackedNotificationSettings = this.parseNotificationSettings(settings);
        this.topicSettings.set(key, parsed);
        const afterAllowed: boolean = this.previewAllowed(chatId, topicId);
        if (beforeAllowed && !afterAllowed) {
          currentInAppBannerSink()?.onPreviewDisabled(this.slotId, chatId, '');
        }
        currentInAppBannerSink()?.onEligibilityChanged?.();
      }
    }));
    this.unsubs.push(client.onUpdate('updateNewChat', (u: TdObject): void => {
      const chat = u['chat'] as TdObject | undefined;
      if (chat === undefined) {
        return;
      }
      const chatId: number = (chat['id'] as number | undefined) ?? 0;
      this.trackChatNotificationSettings(
        chatId,
        chat['notification_settings'] as TdObject | undefined);
      const readId: number = (chat['last_read_inbox_message_id'] as number | undefined) ?? 0;
      if (chatId !== 0 && readId > 0) {
        this.noteChatReadInbox(chatId, readId);
      }
      this.trackNewChat(chatId, chat);
    }));
    this.unsubs.push(client.onUpdate('updateChatTitle', (u: TdObject): void => {
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const tracked = this.trackedChats.get(chatId);
      if (tracked !== undefined) {
        tracked.title = (u['title'] as string | undefined) ?? '';
      }
    }));
    this.unsubs.push(client.onUpdate('updateChatPosition', (u: TdObject): void => {
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const position = u['position'] as TdObject | undefined;
      const tracked = this.trackedChats.get(chatId);
      if (tracked !== undefined && position !== undefined) {
        tracked.positionsKnown = true;
        this.applyTrackedPosition(tracked, position);
      }
    }));
    this.unsubs.push(client.onUpdate('updateChatLastMessage', (u: TdObject): void => {
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const positions = u['positions'] as TdObject[] | undefined;
      const tracked = this.trackedChats.get(chatId);
      if (tracked !== undefined && positions !== undefined && Array.isArray(positions)) {
        tracked.positionsKnown = true;
        for (const p of positions) {
          this.applyTrackedPosition(tracked, p);
        }
      }
    }));
    // 会话读完（在本机或其他设备）→ 撤掉它已弹出的通知。TDLib 通知组的
    // removed_notification_ids 用的是它自己的 id，与我们发布的 id 无法映射，
    // 因此改用已读水位驱动撤销。
    this.unsubs.push(client.onUpdate('updateChatReadInbox', (u: TdObject): void => {
      const unread: number = (u['unread_count'] as number | undefined) ?? 0;
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const readId = (u['last_read_inbox_message_id'] as number | undefined) ?? 0;
      // 立刻记录最新已读水位：如果此刻正处于启动缓冲期，随后放行的旧消息会被
      // lastReadInboxId 直接拦截，不再先弹再撤。
      if (chatId !== 0 && readId > 0) {
        this.noteChatReadInbox(chatId, readId);
      }
      this.whenNoticeReady((): void => {
        currentInAppBannerSink()?.onReadWatermark(this.slotId, chatId, 'chat', readId, unread);
        this.inbox.removeLegacy(chatId, this.publisher, (id: number): boolean => unread === 0 || id <= readId);
        const shown = this.inbox.rows.get(chatId);
        if (shown === undefined) {
          return;
        }
        const shownId: number = shown.messageId ?? 0;
        const shownTopicId: number = shown.forumTopicId ?? 0;
        // 跨论坛话题保护：群内仍有未读且已展示通知属于特定话题时，优先对照该话题已读水位，避免误撤其他话题通知。
        if (unread > 0 && shownTopicId > 0) {
          const topicRead: number = this.topicReadInboxId.get(this.topicKey(chatId, shownTopicId)) ?? 0;
          if (shownId > 0 && (topicRead === 0 || shownId > topicRead)) {
            return;
          }
        }
        if (unread > 0 && (shownId === 0 || shownId > readId)) {
          return;
        }
        this.cancelNoticeForChat(chatId);
      });
    }));
  }

  // 启用 TDLib 通知管理器。必须在 td_init 完成（Auth Ready）后调用 ——
  // 构造时 td 还没初始化，setOption 会 "tdSend before tdInit" 失败，
  // 之后 TDLib 就不推 updateNotificationGroup。
  enable(): void {
    this.enableTdNotifications();
    this.refreshScopeMute();
  }

  // 群消息通知要显示发信人头像/名字，需要这两个来源。构造函数不带它们是为了
  // 不动既有测试装配 —— 不挂就是原来的行为（会话头像、无前缀）。
  attachSenderSources(users: UserStore, files: FileService): void {
    this.users = users;
    this.files = files;
  }

  attachCallSession(session: CallSession): void {
    this.unsubCall = session.subscribe((s: CallSnapshot): void => this.onCallSnapshot(s));
  }

  close(): void {
    this.closed = true;
    registerBannerEligibilityChecker(this.slotId, null);
    registerBannerPreviewChecker(this.slotId, null);
    this.clearScopeSettingsGate();
    for (const un of this.unsubs) {
      un();
    }
    this.unsubs = [];
    if (this.callNoticeShown) {
      this.callNoticeShown = false;
      this.publisher.cancel(CALL_NOTIFICATION_ID, this.callLabel());
    }
    if (this.unsubCall !== null) {
      this.unsubCall();
      this.unsubCall = null;
    }
  }

  private whenNoticeReady(apply: () => void): void {
    this.inbox.whenReady((): void => {
      if (this.closed) {
        return;
      }
      if (this.scopeSettingsPending === null) {
        apply();
      } else {
        this.scopeSettingsPending.push(apply);
      }
    });
  }

  private clearScopeSettingsGate(): void {
    this.scopeSettingsSeq++;
    if (this.scopeSettingsTimer !== -1) {
      clearTimeout(this.scopeSettingsTimer);
      this.scopeSettingsTimer = -1;
    }
    this.scopeSettingsPending = null;
  }

  private releaseScopeSettingsGate(seq: number): void {
    if (seq !== this.scopeSettingsSeq) {
      return;
    }
    if (this.scopeSettingsTimer !== -1) {
      clearTimeout(this.scopeSettingsTimer);
      this.scopeSettingsTimer = -1;
    }
    const queued = this.scopeSettingsPending;
    this.scopeSettingsPending = null;
    if (queued === null || this.closed) {
      return;
    }
    for (const apply of queued) {
      if (this.closed) {
        break;
      }
      apply();
    }
  }

  // TDLib 只有在这两个 option 非 0 时才会推 updateNotificationGroup。
  private enableTdNotifications(): void {
    this.setOption('notification_group_count_max', 5);
    this.setOption('notification_group_size_max', 10);
  }

  private setOption(name: string, value: number): void {
    const optionValue: TdObject = { '@type': 'optionValueInteger' };
    optionValue['value'] = `${value}`;
    const req: TdRequest = { '@type': 'setOption' };
    req['name'] = name;
    req['value'] = optionValue;
    this.client.send(req).catch((e: TdError): void => {
      logE(`NotificationService.setOption(${name}) failed: ${e.message}`);
    });
  }

  // 分类默认静音已搬到 store/ScopeMuteStore——界面也要读它（会话列表画不画
  // 铃铛）。这里同时保留定时静音到期时间与提及策略，配合会话/话题覆盖使用。
  private scopeMutedUntilMs: Map<string, number> = new Map();
  private scopeDisableMentions: Map<string, boolean> = new Map();
  private scopeDisablePinned: Map<string, boolean> = new Map();
  private scopeSettingsLoaded: Set<string> = new Set();
  private chatSettings: Map<number, TrackedNotificationSettings> = new Map();
  private topicSettings: Map<string, TrackedNotificationSettings> = new Map();
  private topicNames: Map<string, string> = new Map();
  private chatReadInboxId: Map<number, number> = new Map();
  private topicReadInboxId: Map<string, number> = new Map();
  private dmTopicReadInboxId: Map<string, number> = new Map();
  private trackedChats: Map<number, TrackedChatMeta> = new Map();
  private chatProtectedContent: Map<number, boolean> = new Map();
  private bannerMsgMeta: Map<string, TrackedBannerMessageMeta> = new Map();
  private bannerMsgMetaOrder: string[] = [];
  private deliveredNoticeKeys: Set<string> = new Set();
  private deliveredNoticeOrder: string[] = [];

  private topicKey(chatId: number, topicId: number): string {
    return `${chatId}:${topicId}`;
  }

  private msgMetaKey(chatId: number, messageId: number): string {
    return `${chatId}:${messageId}`;
  }

  private localNoticeDedupKey(chatId: number, messageId: number): string {
    return `${this.slotId}|${chatId}|${messageId}`;
  }

  private rememberDeliveredNotice(key: string): void {
    if (this.deliveredNoticeKeys.has(key)) { return; }
    this.deliveredNoticeKeys.add(key);
    this.deliveredNoticeOrder.push(key);
    if (this.deliveredNoticeOrder.length > 512) {
      const oldest: string | undefined = this.deliveredNoticeOrder.shift();
      if (oldest !== undefined) { this.deliveredNoticeKeys.delete(oldest); }
    }
  }

  private rememberBannerMsgMeta(chatId: number, messageId: number, meta: TrackedBannerMessageMeta): void {
    if (chatId === 0 || messageId <= 0) { return; }
    const key: string = this.msgMetaKey(chatId, messageId);
    if (!this.bannerMsgMeta.has(key)) {
      this.bannerMsgMetaOrder.push(key);
      if (this.bannerMsgMetaOrder.length > 256) {
        const oldest: string | undefined = this.bannerMsgMetaOrder.shift();
        if (oldest !== undefined) { this.bannerMsgMeta.delete(oldest); }
      }
    }
    this.bannerMsgMeta.set(key, meta);
  }

  private noteDmTopicReadInbox(key: string, readId: number): void {
    const prev: number = this.dmTopicReadInboxId.get(key) ?? 0;
    if (readId > prev) {
      this.dmTopicReadInboxId.set(key, readId);
    }
  }

  private isChatProtected(chatId: number): boolean {
    if (this.chatProtectedContent.get(chatId) === true) { return true; }
    const tracked = this.trackedChats.get(chatId);
    return tracked !== undefined && tracked.hasProtectedContent;
  }

  private noteChatReadInbox(chatId: number, readId: number): void {
    const prev: number = this.chatReadInboxId.get(chatId) ?? 0;
    if (readId > prev) {
      this.chatReadInboxId.set(chatId, readId);
    }
  }

  private noteTopicReadInbox(key: string, readId: number): void {
    const prev: number = this.topicReadInboxId.get(key) ?? 0;
    if (readId > prev) {
      this.topicReadInboxId.set(key, readId);
    }
  }

  private lastReadInboxIdOf(chatId: number, topicId: number = 0): number {
    let readId: number = this.chatReadInboxId.get(chatId) ?? 0;
    const entry = this.chats.entryOf(chatId);
    if (entry !== undefined && entry.lastReadInboxId > readId) {
      readId = entry.lastReadInboxId;
    }
    if (topicId > 0) {
      const topicRead: number = this.topicReadInboxId.get(this.topicKey(chatId, topicId)) ?? 0;
      if (topicRead > readId) {
        readId = topicRead;
      }
    }
    return readId;
  }

  private parseNotificationSettings(settings: TdObject): TrackedNotificationSettings {
    const muteFor: number = (settings['mute_for'] as number | undefined) ?? 0;
    return {
      usesDefaultMute: (settings['use_default_mute_for'] as boolean | undefined) ?? true,
      mutedUntilMs: muteUntilMsFrom(muteFor, this.now()),
      usesDefaultPreview: (settings['use_default_show_preview'] as boolean | undefined) ?? true,
      showPreview: (settings['show_preview'] as boolean | undefined) ?? true,
      usesDefaultDisableMentions:
        (settings['use_default_disable_mention_notifications'] as boolean | undefined) ?? true,
      disableMentions: (settings['disable_mention_notifications'] as boolean | undefined) ?? false,
      usesDefaultDisablePinned:
        (settings['use_default_disable_pinned_message_notifications'] as boolean | undefined) ?? true,
      disablePinned: (settings['disable_pinned_message_notifications'] as boolean | undefined) ?? false
    };
  }

  private applyScopeNotificationSettings(scopeKey: string, settings: TdObject | undefined): void {
    const muteFor: number = settings !== undefined ? ((settings['mute_for'] as number | undefined) ?? 0) : 0;
    const untilMs: number = muteUntilMsFrom(muteFor, this.now());
    this.scopeMutedUntilMs.set(scopeKey, untilMs);
    this.scopeSettingsLoaded.add(scopeKey);
    // 写进共享缓存，会话列表和资料页读的是同一份——本服务自己判断"要不要
    // 弹通知"用的也是它，两边不会再各算各的（issue #110）。
    setScopeMuted(scopeKey, untilMs > this.now());
    // 「消息预览」开关。以前这里只取 mute_for，show_preview 拿到手就扔了，
    // 于是本地通知从来不遵守它（见 store/ScopePreviewStore 的说明）。
    const showPreview: boolean = settings !== undefined
      ? ((settings['show_preview'] as boolean | undefined) ?? true) : true;
    setScopePreview(scopeKey, showPreview);
    this.scopeDisableMentions.set(scopeKey, settings !== undefined
      ? ((settings['disable_mention_notifications'] as boolean | undefined) ?? false) : false);
    this.scopeDisablePinned.set(scopeKey, settings !== undefined
      ? ((settings['disable_pinned_message_notifications'] as boolean | undefined) ?? false) : false);
    if (!showPreview) {
      const sk: 'private' | 'group' | 'channel' | '' =
        scopeKey === 'group' ? 'group' : (scopeKey === 'channel' ? 'channel' : (scopeKey === 'private' ? 'private' : ''));
      currentInAppBannerSink()?.onPreviewDisabled(this.slotId, 0, sk);
    }
    currentInAppBannerSink()?.onEligibilityChanged?.();
  }

  private applyTrackedPosition(meta: TrackedChatMeta, position: TdObject): void {
    const list = position['list'] as TdObject | undefined;
    if (list === undefined) {
      return;
    }
    const key: string = listKeyOf(list);
    if (key === '') {
      return;
    }
    const order: string = (position['order'] as string | undefined) ?? '0';
    if (order !== '' && order !== '0') {
      meta.listKeys.add(key);
    } else {
      meta.listKeys.delete(key);
    }
  }

  private trackNewChat(chatId: number, chat: TdObject): void {
    if (chatId === 0) {
      return;
    }
    const positions = chat['positions'] as TdObject[] | undefined;
    const positionsKnown: boolean = positions !== undefined && Array.isArray(positions);
    const hasProtected: boolean = chat['has_protected_content'] === true;
    if (chat['has_protected_content'] !== undefined) {
      this.chatProtectedContent.set(chatId, hasProtected);
    }
    const meta: TrackedChatMeta = {
      title: (chat['title'] as string | undefined) ?? '',
      kind: chatKindOf(chat['type'] as TdObject | undefined),
      listKeys: new Set<string>(),
      positionsKnown: positionsKnown,
      hasProtectedContent: hasProtected
    };
    if (positionsKnown && positions !== undefined) {
      for (const p of positions) {
        this.applyTrackedPosition(meta, p);
      }
    }
    this.trackedChats.set(chatId, meta);
  }

  private chatTitleOf(chatId: number): string {
    const entry = this.chats.entryOf(chatId);
    if (entry !== undefined && entry.title !== '') {
      return entry.title;
    }
    const tracked = this.trackedChats.get(chatId);
    return tracked !== undefined ? tracked.title : '';
  }

  private chatKindOfId(chatId: number): ChatKind | undefined {
    const entry = this.chats.entryOf(chatId);
    if (entry !== undefined) {
      return entry.kind;
    }
    const tracked = this.trackedChats.get(chatId);
    return tracked !== undefined ? tracked.kind : undefined;
  }

  // 这个会话在不在我的会话列表里。
  //
  // 路过点进去看了一眼、**没有加入**的公开群，TDLib 照样会把新消息推过来
  // （chat 是打开过的），于是我们一直给它发通知——用户实测：「路过点进去的群
  // 没有加入，但是之后有新消息也会推送过来」。判据是**它一个 position 都没有**
  // （见 ChatStore.inAnyChatList）。
  //
  // **会话还不认识时放行**：那时只是 chat 对象还没到，按"不在列表里"处理会
  // 把真正该响的通知吞掉。宁可多响一次，不可漏一条。
  private inMyChatList(chatId: number): boolean {
    // 列表快照还没到（冷启动头几百毫秒）时 workerLists 为空，不能用空的 inAnyChatList
    // 下结论；顺延落到 trackedChats（已知 positions=[] 仍挡掉未加入群，其余放行）。
    if (this.chats.entryOf(chatId) !== undefined && this.chats.hasChatLists()) {
      return this.chats.inAnyChatList(chatId);
    }
    const tracked = this.trackedChats.get(chatId);
    if (tracked !== undefined && tracked.positionsKnown) {
      return tracked.listKeys.size > 0;
    }
    return true;
  }

  private scopeKeyOf(chatId: number): string {
    const kind: ChatKind = this.chatKindOfId(chatId) ?? 'private';
    if (kind === 'channel') {
      return 'channel';
    }
    if (kind === 'basicGroup' || kind === 'supergroup') {
      return 'group';
    }
    return 'private';
  }

  // 本机按类型的通知开关（设置 → 通知）。关掉即不弹，优先于服务端设置。
  private typeAllowed(chatId: number): boolean {
    const scope: string = this.scopeKeyOf(chatId);
    if (scope === 'group') {
      return AppStorage.get<boolean>(KEY_NOTIFY_GROUP) ?? true;
    }
    if (scope === 'channel') {
      return AppStorage.get<boolean>(KEY_NOTIFY_CHANNEL) ?? true;
    }
    return AppStorage.get<boolean>(KEY_NOTIFY_PRIVATE) ?? true;
  }

  private isScopeMuted(scopeKey: string): boolean {
    const until = this.scopeMutedUntilMs.get(scopeKey);
    if (until !== undefined) {
      return until > this.now();
    }
    return scopeMuted(scopeKey);
  }

  // 会话/话题是否应当静音：话题覆盖 → 会话覆盖 → 分类默认。
  private isChatMuted(chatId: number, topicId: number = 0): boolean {
    if (topicId > 0) {
      const topic = this.topicSettings.get(this.topicKey(chatId, topicId));
      if (topic !== undefined && !topic.usesDefaultMute) {
        return topic.mutedUntilMs > this.now();
      }
    }
    const chat = this.chatSettings.get(chatId);
    if (chat !== undefined && !chat.usesDefaultMute) {
      return chat.mutedUntilMs > this.now();
    }
    return this.isScopeMuted(this.scopeKeyOf(chatId));
  }

  private disableMentionsFor(chatId: number, topicId: number = 0): boolean {
    if (topicId > 0) {
      const topic = this.topicSettings.get(this.topicKey(chatId, topicId));
      if (topic !== undefined && !topic.usesDefaultDisableMentions) {
        return topic.disableMentions;
      }
    }
    const chat = this.chatSettings.get(chatId);
    if (chat !== undefined && !chat.usesDefaultDisableMentions) {
      return chat.disableMentions;
    }
    return this.scopeDisableMentions.get(this.scopeKeyOf(chatId)) ?? false;
  }

  private disablePinnedFor(chatId: number, topicId: number = 0): boolean {
    if (topicId > 0) {
      const topic = this.topicSettings.get(this.topicKey(chatId, topicId));
      if (topic !== undefined && !topic.usesDefaultDisablePinned) {
        return topic.disablePinned;
      }
    }
    const chat = this.chatSettings.get(chatId);
    if (chat !== undefined && !chat.usesDefaultDisablePinned) {
      return chat.disablePinned;
    }
    return this.scopeDisablePinned.get(this.scopeKeyOf(chatId)) ?? false;
  }

  private trackChatNotificationSettings(chatId: number, settings: TdObject | undefined): void {
    if (settings === undefined || chatId === 0) {
      return;
    }
    const beforeAllowed: boolean = this.previewAllowed(chatId);
    const parsed: TrackedNotificationSettings = this.parseNotificationSettings(settings);
    this.chatSettings.set(chatId, parsed);
    const afterAllowed: boolean = this.previewAllowed(chatId);
    if (beforeAllowed && !afterAllowed) {
      currentInAppBannerSink()?.onPreviewDisabled(this.slotId, chatId, '');
    }
    currentInAppBannerSink()?.onEligibilityChanged?.();
  }

  private refreshScopeMute(): void {
    this.scopeSettingsGateArmed = true;
    const scopes: string[] = ['private', 'group', 'channel'];
    const typeNames: string[] = [
      'notificationSettingsScopePrivateChats',
      'notificationSettingsScopeGroupChats',
      'notificationSettingsScopeChannelChats'
    ];
    // 缓冲启动/补收初期涌入的消息，直到三类默认设置落定（或超时兜底），
    // 避免默认未静音/显示预览的空窗期误弹静音群或泄露预览内容。
    const seq: number = ++this.scopeSettingsSeq;
    if (this.scopeSettingsTimer !== -1) {
      clearTimeout(this.scopeSettingsTimer);
    }
    if (this.scopeSettingsPending === null) {
      this.scopeSettingsPending = [];
    }
    this.scopeSettingsTimer = setTimeout((): void => {
      this.releaseScopeSettingsGate(seq);
    }, SCOPE_SETTINGS_WAIT_MS);
    const fetches: Promise<void>[] = [];
    for (let i = 0; i < scopes.length; i++) {
      const req: TdRequest = { '@type': 'getScopeNotificationSettings' };
      req['scope'] = { '@type': typeNames[i] } as TdObject;
      const key: string = scopes[i];
      fetches.push(this.client.send(req).then((res: TdObject): void => {
        if (this.closed || this.loggedOut) { return; }
        this.applyScopeNotificationSettings(key, res);
      }).catch((e: TdError): void => {
        logE(`NotificationService.getScopeNotificationSettings(${key}): ${e.message}`);
      }));
    }
    Promise.all(fetches).finally((): void => {
      this.releaseScopeSettingsGate(seq);
    });
  }

  // 这个会话/话题的通知能不能带内容：话题覆盖 → 会话覆盖 → 分类默认。
  // 会话还不认识时按"能"——与 TDLib 默认一致。
  private previewAllowed(chatId: number, topicId: number = 0): boolean {
    if (topicId > 0) {
      const topic = this.topicSettings.get(this.topicKey(chatId, topicId));
      if (topic !== undefined && !topic.usesDefaultPreview) {
        return topic.showPreview;
      }
    }
    const chat = this.chatSettings.get(chatId);
    if (chat !== undefined && !chat.usesDefaultPreview) {
      return chat.showPreview;
    }
    const kind = this.chatKindOfId(chatId);
    return kind === undefined ? true : scopePreviewForKind(kind);
  }

  // HarmonyOS 按 (id,label) 标识一行。label 带完整槽位/会话；即使数值哈希碰撞也互不覆盖。
  private noticeIdFor(chatId: number): number {
    let hash: number = 5381;
    const text: string = this.chatLabel(chatId);
    for (let i = 0; i < text.length; i++) {
      hash = ((hash * 33) ^ text.charCodeAt(i)) >>> 0;
    }
    return 1000 + (hash % 898000);
  }

  private previewPermissionKnown(chatId: number, topicId: number = 0): boolean {
    if (topicId > 0) {
      const topic = this.topicSettings.get(this.topicKey(chatId, topicId));
      if (topic !== undefined && !topic.usesDefaultPreview) {
        return true;
      }
    }
    const chat = this.chatSettings.get(chatId);
    if (chat !== undefined && !chat.usesDefaultPreview) {
      return true;
    }
    if (!this.scopeSettingsGateArmed) {
      return true;
    }
    return this.scopeSettingsLoaded.has(this.scopeKeyOf(chatId));
  }

  private isScreenLit(): boolean {
    try {
      return this.isScreenActive();
    } catch (_e) {
      return true;
    }
  }

  private isInteractiveForeground(): boolean {
    const fg: boolean = this.isForeground();
    const lit: boolean = this.isScreenLit();
    const sink = currentInAppBannerSink();
    if (sink !== null) {
      return sink.isInteractiveForeground(this.slotId, fg, lit);
    }
    return fg && lit;
  }

  private isForegroundUnfocused(): boolean {
    const fg: boolean = this.isForeground();
    const lit: boolean = this.isScreenLit();
    const sink = currentInAppBannerSink();
    if (sink !== null && sink.isForegroundUnfocused !== undefined) {
      return sink.isForegroundUnfocused(this.slotId, fg, lit);
    }
    return false;
  }

  // 兼容旧单测：按类型化范围检查是否已被当前阅读页覆盖。
  private shouldSuppress(chatId: number, scopeKey: string = 'chat', rawThreadRootId: number = 0): boolean {
    if (!this.isForeground() || !this.isScreenLit()) {
      return false;
    }
    if (isVisibleNoticeScope(this.slotId, chatId, scopeKey)) {
      return true;
    }
    if (rawThreadRootId > 0 && isVisibleNoticeScope(this.slotId, chatId, `thread:${rawThreadRootId}`)) {
      return true;
    }
    return isVisibleNoticeChat(this.slotId, chatId) && scopeKey === 'chat';
  }

  private groupName(): string {
    return `messages_${this.slotId}`;
  }

  private chatLabel(chatId: number): string {
    return `message/${this.slotId}/${chatId}`;
  }

  private callLabel(): string {
    return `call/${this.slotId}`;
  }

  private cancelNoticeForChat(chatId: number): void {
    const shown = this.inbox.rows.get(chatId);
    if (shown === undefined) {
      return;
    }
    this.inbox.rows.delete(chatId);
    this.publisher.cancel(shown.id, shown.label);
  }

  private considerEditedMessage(chatId: number, messageId: number,
    newContent: TdObject | undefined): void {
    if (chatId === 0 || messageId === 0 || newContent === undefined) {
      return;
    }
    const draft: TdObject = { '@type': 'message', 'content': newContent };
    const editedPreview: string = formatPreview(draft);
    const metaKey: string = this.msgMetaKey(chatId, messageId);
    const meta = this.bannerMsgMeta.get(metaKey);
    const contentProtected: boolean = hasSpoilerOrExpiredInContent(newContent) || this.isChatProtected(chatId);
    // 复用原消息安全判定：原消息有剧透/自毁/群保护或新内容含剧透，均仅显示类型词；
    // 若找不到原安全元数据（无法确认原始保护态），对横幅编辑采取保守类型词回退，杜绝明文泄露。
    const effectiveBannerProtected: boolean = meta !== undefined ? (meta.protectedContent || contentProtected) : true;
    const effectiveMediaKind: string = meta !== undefined && meta.mediaKindLabel !== ''
      ? meta.mediaKindLabel : this.mediaKindLabelOf(draft);
    if (meta !== undefined) {
      meta.protectedContent = effectiveBannerProtected;
      meta.mediaKindLabel = effectiveMediaKind;
    }
    currentInAppBannerSink()?.onMessageEdited(
      this.slotId, chatId, messageId, editedPreview, effectiveBannerProtected, effectiveMediaKind
    );
    const shown = this.inbox.rows.get(chatId);
    if (shown === undefined || (shown.messageId ?? 0) !== messageId) {
      return;
    }
    const chatTitle: string = this.chatTitleOf(chatId);
    const title: string = chatTitle !== '' ? chatTitle : str('ns_new_message');
    const topicId: number = shown.forumTopicId ?? 0;
    const allowPreview: boolean = this.previewAllowed(chatId, topicId) && this.chatKindOfId(chatId) !== 'secret';
    const effectiveOsProtected: boolean = meta !== undefined ? (meta.protectedContent || contentProtected) : contentProtected;
    const osPreview: string = effectiveOsProtected ? effectiveMediaKind : editedPreview;
    const body = notificationBody(title, allowPreview ? (shown.senderPrefix ?? '') : '', osPreview,
      allowPreview, str('ns_new_message'), str('ns_new_message_body'));
    if (shown.title === body.title && shown.text === body.text) { return; }
    const edited: LocalNotice = {
      id: shown.id, label: shown.label, slotId: shown.slotId, chatId: chatId, messageId: messageId,
      title: body.title, text: body.text, isCall: false, avatarPath: allowPreview ? shown.avatarPath : '',
      groupName: shown.groupName, senderPrefix: allowPreview ? shown.senderPrefix : '',
      forumTopicId: shown.forumTopicId
    };
    this.inbox.rows.set(chatId, edited);
    this.publisher.publish(edited, true);
  }

  private considerDeletedMessages(chatId: number, messageIds: number[] | undefined): void {
    if (chatId === 0 || messageIds === undefined) {
      return;
    }
    currentInAppBannerSink()?.onMessagesDeleted(this.slotId, chatId, messageIds);
    this.inbox.removeLegacy(chatId, this.publisher, (id: number): boolean => messageIds.indexOf(id) >= 0);
    const shown = this.inbox.rows.get(chatId);
    if (shown === undefined) {
      return;
    }
    const last: number = shown.messageId ?? 0;
    if (last !== 0 && messageIds.indexOf(last) >= 0) {
      // 通知展示的那条被删了。保留一条指向已删除消息的通知只会点空。
      this.cancelNoticeForChat(chatId);
    }
  }

  private mediaKindLabelOf(message: TdObject): string {
    const content = message['content'] as TdObject | undefined;
    const contentType: string = content !== undefined ? ((content['@type'] as string | undefined) ?? '') : '';
    if (contentType === 'messagePhoto' || contentType === 'messageExpiredPhoto') { return str('storage_photo'); }
    if (contentType === 'messageVideo' || contentType === 'messageVideoNote' ||
      contentType === 'messageExpiredVideo' || contentType === 'messageExpiredVideoNote') {
      return str('storage_video');
    }
    if (contentType === 'messageVoiceNote' || contentType === 'messageExpiredVoiceNote') { return str('storage_voice'); }
    if (contentType === 'messageAudio') { return str('storage_audio'); }
    if (contentType === 'messageDocument') { return str('storage_file'); }
    if (contentType === 'messageSticker') { return str('storage_sticker'); }
    if (contentType === 'messageAnimation') { return 'GIF'; }
    return str('ns_new_message');
  }

  private bannerKindOf(chatId: number, scope: MessageTopicScopeInfo): InAppBannerKind {
    const chatKind: ChatKind = this.chatKindOfId(chatId) ?? 'private';
    if (chatKind === 'secret') { return 'secret'; }
    if (scope.directMessagesTopicId !== 0) { return 'directMessages'; }
    if (scope.forumTopicId > 0) { return 'forum'; }
    if (scope.threadRootId > 0) { return 'thread'; }
    if (chatKind === 'channel') { return 'channel'; }
    if (chatKind === 'basicGroup' || chatKind === 'supergroup') { return 'group'; }
    return 'private';
  }

  private isAnonymousSenderMessage(message: TdObject, chatId: number): boolean {
    const sender = message['sender_id'] as TdObject | undefined;
    if (sender === undefined || (sender['@type'] as string | undefined) !== 'messageSenderChat') {
      return false;
    }
    const senderChatId: number = (sender['chat_id'] as number | undefined) ?? 0;
    return senderChatId === chatId;
  }

  private considerFallbackNotice(
    message: TdObject | undefined, chatId: number, outgoing: boolean,
    inboundReceivedAtMs: number = this.now(),
    inboundFgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0,
    inboundWasFg: boolean = this.isForeground()
  ): void {
    if (this.loggedOut || message === undefined || outgoing || chatId === 0) {
      return;
    }
    const selfId: number = typeof this.chats.selfUserId === 'function' ? this.chats.selfUserId() : 0;
    if (!isNotifiableIncomingMessage(message, selfId)) {
      return;
    }
    if (typeof this.chats.isMessageFiltered === 'function' && this.chats.isMessageFiltered(chatId, message)) {
      return;
    }
    const scope: MessageTopicScopeInfo = extractMessageTopicScope(message);
    const topicId: number = scope.forumTopicId;
    // 判定顺序：会话在不在我的列表里 → 本机类型开关 → 服务端（话题/会话/分类）静音、提及与置顶规则。
    if (!this.inMyChatList(chatId) || !this.typeAllowed(chatId)) {
      return;
    }
    if (!shouldNotifyUnderSettings(
      message,
      this.isChatMuted(chatId, topicId),
      this.disableMentionsFor(chatId, topicId),
      this.disablePinnedFor(chatId, topicId)
    )) {
      return;
    }
    const messageId: number = (message['id'] as number | undefined) ?? 0;
    let readId: number = this.lastReadInboxIdOf(chatId, topicId);
    if (scope.directMessagesTopicId !== 0) {
      const dmRead: number = this.dmTopicReadInboxId.get(
        this.topicKey(chatId, scope.directMessagesTopicId)
      ) ?? 0;
      if (dmRead > readId) { readId = dmRead; }
    }
    if (messageId > 0 && readId > 0 && messageId <= readId) {
      return;
    }
    // 共享本地通道去重：同一账号同一消息在前后台任一通道已提醒过，跨前后台重投不重复弹窗。
    const dedupKey: string = messageId > 0 ? this.localNoticeDedupKey(chatId, messageId) : '';
    if (dedupKey !== '' && this.deliveredNoticeKeys.has(dedupKey)) {
      return;
    }

    const chatKind: ChatKind = this.chatKindOfId(chatId) ?? 'private';
    const isSecret: boolean = chatKind === 'secret';
    const allowPreview: boolean = !isSecret && this.previewAllowed(chatId, topicId);
    const preview: string = formatPreview(message);
    const who: string = this.senderPrefix(message, chatId);
    const chatTitle: string = this.chatTitleOf(chatId);
    const mediaKind: string = this.mediaKindLabelOf(message);
    const spoilerOrProtected: boolean = isSpoilerOrProtectedMessage(message, this.isChatProtected(chatId));
    const isMention: boolean = isMentionNoticeMessage(message);

    // 亮屏且应用在前台、但仅窗口失焦（如拉下控制中心/通知中心）→ 仅更新未读，不弹横幅也不发系统通知。
    if (this.isForegroundUnfocused()) {
      return;
    }

    // 前台与系统通道严格互斥（UED §03）：
    // 当前账号处于前台亮屏可交互态 → 只交应用内横幅通道判定，绝不写入 inbox.rows 或发本地系统通知。
    if (this.isInteractiveForeground()) {
      // 入站已跨前台周期或等待资格超 2 秒边界 → 放弃本次前台展示，不重放积压。
      const curFgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
      if (inboundWasFg && inboundFgEpoch > 0 && curFgEpoch > 0 && inboundFgEpoch !== curFgEpoch) {
        return;
      }
      if (this.now() - inboundReceivedAtMs > 2000) {
        return;
      }
      // 补收历史消息边界：若消息时间戳明显早于入站时刻（> 120s），视为历史补收而非实时前台新消息。
      const msgDateSec: number = (message['date'] as number | undefined) ?? 0;
      const nowSec: number = Math.floor(inboundReceivedAtMs / 1000);
      const isRealClock: boolean = inboundReceivedAtMs >= 1000000000000;
      const dateComparable: boolean = isRealClock ? msgDateSec >= 1000000000 : msgDateSec > 0;
      if (dateComparable && nowSec - msgDateSec > 120) {
        return;
      }
      if (this.shouldSuppress(chatId, scope.scopeKey, scope.rawThreadRootId)) {
        return;
      }
      const sink = currentInAppBannerSink();
      if (sink !== null) {
        if (dedupKey !== '') {
          this.rememberDeliveredNotice(dedupKey);
        }
        this.rememberBannerMsgMeta(chatId, messageId, {
          protectedContent: spoilerOrProtected,
          mediaKindLabel: mediaKind,
          senderPrefix: allowPreview ? who : '',
          isMention
        });
        const entry = this.chats.entryOf(chatId);
        const chatAvatarPath: string = entry !== undefined ? entry.avatarPath : '';
        const senderAvatarPath: string = allowPreview ? this.senderAvatarPath(message, chatId) : '';
        const sk: 'private' | 'group' | 'channel' =
          this.scopeKeyOf(chatId) === 'group' ? 'group'
            : (this.scopeKeyOf(chatId) === 'channel' ? 'channel' : 'private');
        const incoming: InAppBannerIncoming = {
          route: {
            slotId: this.slotId,
            chatId,
            threadRootId: 0,
            rawThreadRootId: scope.rawThreadRootId,
            forumTopicId: scope.forumTopicId,
            directMessagesTopicId: scope.directMessagesTopicId,
            messageId
          },
          kind: this.bannerKindOf(chatId, scope),
          scopeKind: sk,
          chatTitle: chatTitle !== '' ? chatTitle : str('ns_new_message'),
          topicTitle: topicId > 0 ? (this.topicNames.get(this.topicKey(chatId, topicId)) ?? '') : '',
          senderName: allowPreview ? who : '',
          senderAvatarPath,
          chatAvatarPath: allowPreview ? chatAvatarPath : '',
          initials: allowPreview ? (entry?.initials ?? computeInitials(chatTitle)) : '',
          previewText: allowPreview ? preview : '',
          mediaKindLabel: mediaKind,
          isMention,
          allowPreview,
          previewKnown: this.previewPermissionKnown(chatId, topicId),
          isSecret,
          spoilerOrProtected,
          isAnonymousSender: this.isAnonymousSenderMessage(message, chatId),
          receivedAtMs: inboundReceivedAtMs,
          foregroundEpoch: inboundFgEpoch
        };
        sink.postIncoming(incoming);
      }
      return;
    }

    // 后台 / 熄屏 / 非当前账号 → 走原有系统通知通道（同步修复隐私关闭与受保护/剧透脱敏）。
    if (messageId <= (this.inbox.rows.get(chatId)?.messageId ?? 0)) {
      return;
    }
    if (dedupKey !== '') {
      this.rememberDeliveredNotice(dedupKey);
    }
    this.rememberBannerMsgMeta(chatId, messageId, {
      protectedContent: spoilerOrProtected,
      mediaKindLabel: mediaKind,
      senderPrefix: allowPreview ? who : '',
      isMention
    });
    const osPreviewText: string = spoilerOrProtected ? mediaKind : preview;
    const body: NotificationBody = notificationBody(
      chatTitle !== '' ? chatTitle : str('ns_new_message'),
      allowPreview ? who : '', osPreviewText, allowPreview,
      str('ns_new_message'), str('ns_new_message_body'));
    const notice: LocalNotice = {
      id: this.noticeIdFor(chatId),
      label: this.chatLabel(chatId),
      slotId: this.slotId,
      chatId: chatId,
      title: body.title,
      text: body.text,
      isCall: false,
      messageId: messageId,
      avatarPath: allowPreview ? this.senderAvatarPath(message, chatId) : '',
      groupName: this.groupName(),
      senderPrefix: allowPreview ? who : '',
      forumTopicId: topicId > 0 ? topicId : undefined
    };
    this.inbox.removeLegacy(chatId, this.publisher, (): boolean => true);
    this.inbox.rows.set(chatId, notice);
    this.publisher.publish(notice);
  }

  // 群/频道消息的头像应该是发信人的，不是会话的 —— 官方客户端就是这样，
  // 一屏全是同一个群头像根本认不出谁在说话。私聊里 chatId 就是对方，两者
  // 本来就同一张图，不必绕。
  //
  // 取不到发信人头像时回退会话头像，并顺手把它拉下来，下一条通知就有了。
  // 不为它推迟发布：通知的时效性比头像重要。
  private senderAvatarPath(message: TdObject, chatId: number): string {
    const entry = this.chats.entryOf(chatId);
    const chatPath: string = entry !== undefined ? entry.avatarPath : '';
    const kind: ChatKind = this.chatKindOfId(chatId) ?? 'private';
    if (kind === 'private' || kind === 'secret') {
      return chatPath;
    }
    const files = this.files;
    if (files === null) {
      return chatPath;
    }
    const fileId: number = this.senderPhotoFileId(message);
    if (fileId === 0) {
      return chatPath;
    }
    const path: string = files.avatarPathOf(fileId);
    if (path !== '') {
      return path;
    }
    files.prefetchAvatar(fileId);
    return chatPath;
  }

  private senderPhotoFileId(message: TdObject): number {
    const sender = message['sender_id'] as TdObject | undefined;
    if (sender === undefined) {
      return 0;
    }
    const senderType: string = (sender['@type'] as string | undefined) ?? '';
    if (senderType === 'messageSenderUser') {
      const userId: number = (sender['user_id'] as number | undefined) ?? 0;
      const users = this.users;
      if (userId === 0 || users === null) {
        return 0;
      }
      // TDLib 没推过这个用户时 photoFileId 是 0；ensure 拉一次，下条通知能用。
      users.ensure(userId);
      return users.photoFileId(userId);
    }
    if (senderType === 'messageSenderChat') {
      const senderChatId: number = (sender['chat_id'] as number | undefined) ?? 0;
      return senderChatId !== 0 ? this.chats.photoFileIdOf(senderChatId) : 0;
    }
    return 0;
  }

  // 群里换成发信人头像后，正文得点出是谁 —— 否则只剩一张陌生的脸。
  // 频道以自己身份发帖（messageSenderChat 且就是本会话）时不加前缀。
  private senderPrefix(message: TdObject, chatId: number): string {
    const kind: ChatKind = this.chatKindOfId(chatId) ?? 'private';
    if (kind === 'private' || kind === 'secret') {
      return '';
    }
    const sender = message['sender_id'] as TdObject | undefined;
    if (sender === undefined) {
      return '';
    }
    const senderType: string = (sender['@type'] as string | undefined) ?? '';
    if (senderType === 'messageSenderUser') {
      const userId: number = (sender['user_id'] as number | undefined) ?? 0;
      const users = this.users;
      const name: string = userId !== 0 && users !== null ? users.displayName(userId) : '';
      return name;
    }
    if (senderType === 'messageSenderChat') {
      const senderChatId: number = (sender['chat_id'] as number | undefined) ?? 0;
      if (senderChatId === chatId || senderChatId === 0) {
        return ''; // 频道以自己的身份发帖
      }
      return this.chatTitleOf(senderChatId);
    }
    return '';
  }

  private onCallSnapshot(s: CallSnapshot): void {
    const ringing: boolean = s.phase === 'ringing' && !s.isOutgoing;
    // 尝试交给系统来电界面（锁屏也能显示）；不被接受时下面的通知照常兜底。
    if (ringing) {
      // 私聊 chatId 即对端 userId，头像由 ChatStore 同步下载后给出本地路径。
      const peer = this.chats.entryOf(s.peerUserId);
      systemCallUi.reportIncoming(s.callId, s.peerName, s.isVideo,
        peer !== undefined ? peer.avatarPath : '');
    } else if (s.phase === 'dialing' && s.isOutgoing) {
      const peer = this.chats.entryOf(s.peerUserId);
      systemCallUi.reportOutgoing(s.callId, s.peerName, s.isVideo,
        peer !== undefined ? peer.avatarPath : '');
    } else if (s.phase === 'active') {
      systemCallUi.reportActive();
    } else if (s.phase === 'ended' || s.phase === 'idle') {
      systemCallUi.reportEnded();
    }
    if (ringing && !this.isForeground()) {
      this.callNoticeShown = true;
      const caller = this.chats.entryOf(s.peerUserId);
      this.publisher.publish({
        id: CALL_NOTIFICATION_ID, label: this.callLabel(), slotId: this.slotId, chatId: s.peerUserId,
        title: s.peerName !== '' ? s.peerName : str('ns_incoming_call'),
        text: s.isVideo ? str('ns_incoming_video_call') : str('ns_incoming_voice_call'), isCall: true,
        avatarPath: caller !== undefined ? caller.avatarPath : ''
      });
      return;
    }
    if (!ringing && this.callNoticeShown) {
      this.callNoticeShown = false;
      this.publisher.cancel(CALL_NOTIFICATION_ID, this.callLabel());
    }
  }
}
