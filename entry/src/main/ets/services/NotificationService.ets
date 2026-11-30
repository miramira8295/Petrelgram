import { TdClient } from '../tdkit/TdClient';
import { power } from '@kit.BasicServicesKit';
import { isVisibleNoticeChat } from '../util/notificationPresence';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { ChatStore } from '../store/ChatStore';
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

// 来电通知固定 id（TDLib notification id 为正整数，取远离区间的常量）。
export const CALL_NOTIFICATION_ID: number = 999001;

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

  constructor(client: TdClient, chats: ChatStore, publisher: NotificationPublisher,
    isForeground: () => boolean, slotId: string, inbox: AccountMessageNotices,
    isScreenActive: () => boolean = (): boolean => power.isActive()) {
    this.slotId = slotId;
    this.inbox = inbox;
    this.isScreenActive = isScreenActive;
    this.client = client;
    this.chats = chats;
    this.publisher = publisher;
    this.isForeground = isForeground;
    // TDLib 的通知组 ID 与本地发布的 ID 无法对应，使用消息、已读和删除更新。
    this.unsubs.push(client.onUpdate('updateNewMessage', (u: TdObject): void => inbox.whenReady((): void => {
      const message = u['message'] as TdObject | undefined;
      const chatId: number = message !== undefined
        ? ((message['chat_id'] as number | undefined) ?? 0) : 0;
      const outgoing: boolean = message !== undefined
        ? ((message['is_outgoing'] as boolean | undefined) ?? false) : false;
      this.considerFallbackNotice(message, chatId, outgoing);
    })));
    // 消息被编辑（含媒体 caption 改写）→ 如果改的正是通知上那条，就地更新正文。
    // 官方 NotificationsController 同样把编辑视为通知生命周期的更新，不另起一条。
    this.unsubs.push(client.onUpdate('updateMessageContent', (u: TdObject): void => inbox.whenReady((): void => {
      this.considerEditedMessage((u['chat_id'] as number | undefined) ?? 0,
        (u['message_id'] as number | undefined) ?? 0,
        u['new_content'] as TdObject | undefined);
    })));
    // 删除/撤回 → 通知上那条没了就撤销；否则保留（同会话还有别的未读）。
    this.unsubs.push(client.onUpdate('updateDeleteMessages', (u: TdObject): void => inbox.whenReady((): void => {
      if (u['from_cache'] === true && u['is_permanent'] !== true) { return; }
      this.considerDeletedMessages((u['chat_id'] as number | undefined) ?? 0,
        u['message_ids'] as number[] | undefined);
    })));
    this.unsubs.push(client.onUpdate('updateAuthorizationState', (u: TdObject): void => inbox.whenReady((): void => {
      const state = u['authorization_state'] as TdObject | undefined;
      if (state?.['@type'] === 'authorizationStateLoggingOut') {
        this.loggedOut = true;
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
        const settings = u['notification_settings'] as TdObject | undefined;
        const muted: boolean = settings !== undefined
          ? (((settings['mute_for'] as number | undefined) ?? 0) > 0) : false;
        // 写进共享缓存，会话列表和资料页读的是同一份——本服务自己判断"要不要
        // 弹通知"用的也是它，两边不会再各算各的（issue #110）。
        const scopeKey: string = scopeOfTdType(typeName);
        if (scopeKey !== '') {
          setScopeMuted(scopeKey, muted);
          // 「消息预览」开关。以前这里只取 mute_for，show_preview 拿到手就扔了，
          // 于是本地通知从来不遵守它（见 store/ScopePreviewStore 的说明）。
          setScopePreview(scopeKey, settings !== undefined
            ? ((settings['show_preview'] as boolean | undefined) ?? true) : true);
        }
      }));
    // 会话级通知设置：记录它是否覆盖了分类默认。
    this.unsubs.push(client.onUpdate('updateChatNotificationSettings',
      (u: TdObject): void => {
        this.trackChatNotificationSettings(
          (u['chat_id'] as number | undefined) ?? 0,
          u['notification_settings'] as TdObject | undefined);
      }));
    this.unsubs.push(client.onUpdate('updateNewChat', (u: TdObject): void => {
      const chat = u['chat'] as TdObject | undefined;
      if (chat === undefined) {
        return;
      }
      this.trackChatNotificationSettings(
        (chat['id'] as number | undefined) ?? 0,
        chat['notification_settings'] as TdObject | undefined);
    }));
    // 会话读完（在本机或其他设备）→ 撤掉它已弹出的通知。TDLib 通知组的
    // removed_notification_ids 用的是它自己的 id，与我们发布的 id 无法映射，
    // 因此改用已读水位驱动撤销。
    this.unsubs.push(client.onUpdate('updateChatReadInbox', (u: TdObject): void => inbox.whenReady((): void => {
      const unread: number = (u['unread_count'] as number | undefined) ?? 0;
      const chatId: number = (u['chat_id'] as number | undefined) ?? 0;
      const readId = (u['last_read_inbox_message_id'] as number | undefined) ?? 0;
      this.inbox.removeLegacy(chatId, this.publisher, (id: number): boolean => unread === 0 || id <= readId);
      const shownId = this.inbox.rows.get(chatId)?.messageId ?? 0;
      if (unread > 0 && (shownId === 0 || shownId > readId)) {
        return;
      }
      this.cancelNoticeForChat(chatId);
    })));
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
  // 铃铛）。留在服务实例里的那份别人拿不到，结果就是"通知不弹、列表却显示
  // 未静音"这种自相矛盾。
  // chatId → 该会话是否使用分类默认值 / 自身 mute_for（来自 updateChat*）。
  private chatUsesDefaultMute: Map<number, boolean> = new Map();
  private chatOwnMuted: Map<number, boolean> = new Map();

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
    if (this.chats.entryOf(chatId) === undefined) {
      return true;
    }
    return this.chats.inAnyChatList(chatId);
  }

  private scopeKeyOf(chatId: number): string {
    const entry = this.chats.entryOf(chatId);
    const kind: string = entry !== undefined ? entry.kind : 'private';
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

  // 会话是否应当静音：优先会话自身设置，未覆盖时回落到分类默认。
  private isChatMuted(chatId: number): boolean {
    const usesDefault: boolean = this.chatUsesDefaultMute.get(chatId) ?? true;
    if (!usesDefault) {
      return this.chatOwnMuted.get(chatId) ?? false;
    }
    return scopeMuted(this.scopeKeyOf(chatId));
  }

  private trackChatNotificationSettings(chatId: number, settings: TdObject | undefined): void {
    if (settings === undefined || chatId === 0) {
      return;
    }
    const usesDefault: boolean =
      (settings['use_default_mute_for'] as boolean | undefined) ?? true;
    this.chatUsesDefaultMute.set(chatId, usesDefault);
    this.chatOwnMuted.set(chatId, ((settings['mute_for'] as number | undefined) ?? 0) > 0);
  }

  private refreshScopeMute(): void {
    const scopes: string[] = ['private', 'group', 'channel'];
    const typeNames: string[] = [
      'notificationSettingsScopePrivateChats',
      'notificationSettingsScopeGroupChats',
      'notificationSettingsScopeChannelChats'
    ];
    for (let i = 0; i < scopes.length; i++) {
      const req: TdRequest = { '@type': 'getScopeNotificationSettings' };
      req['scope'] = { '@type': typeNames[i] } as TdObject;
      const key: string = scopes[i];
      this.client.send(req).then((res: TdObject): void => {
        if (this.closed || this.loggedOut) { return; }
        const muted: boolean = ((res['mute_for'] as number | undefined) ?? 0) > 0;
        setScopeMuted(key, muted);
        setScopePreview(key, (res['show_preview'] as boolean | undefined) ?? true);
      }).catch((e: TdError): void => {
        logE(`NotificationService.getScopeNotificationSettings(${key}): ${e.message}`);
      });
    }
  }

  // 这个会话的通知能不能带内容。按会话类型落到对应的分类开关上
  // （单会话覆盖暂不支持，理由见 store/ScopePreviewStore）。
  // 会话还不认识时按"能"——与 TDLib 默认一致。
  private previewAllowed(chatId: number): boolean {
    const entry = this.chats.entryOf(chatId);
    return entry === undefined ? true : scopePreviewForKind(entry.kind);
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

  // 官方语义：只有「屏幕亮着 + 应用在前台 + 当前打开的正是这个会话」才不打扰。
  // 应用在前台但停在设置页/别的会话时照常通知。power.isActive() 失败时按亮屏处理
  // （前台且正停在该会话，漏一条通知的代价小于打扰）。
  private shouldSuppress(chatId: number): boolean {
    if (!this.isForeground() || !isVisibleNoticeChat(this.slotId, chatId)) {
      return false;
    }
    try {
      return this.isScreenActive();
    } catch (e) {
      return true;
    }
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
    const shown = this.inbox.rows.get(chatId);
    if (shown === undefined || (shown.messageId ?? 0) !== messageId) {
      return;
    }
    const draft: TdObject = { '@type': 'message', 'content': newContent };
    const title = this.chats.entryOf(chatId)?.title || str('ns_new_message');
    const body = notificationBody(title, shown.senderPrefix ?? '', formatPreview(draft),
      this.previewAllowed(chatId), str('ns_new_message'), str('ns_new_message_body'));
    if (shown.title === body.title && shown.text === body.text) { return; }
    const edited: LocalNotice = {
      id: shown.id, label: shown.label, slotId: shown.slotId, chatId: chatId, messageId: messageId,
      title: body.title, text: body.text, isCall: false, avatarPath: shown.avatarPath,
      groupName: shown.groupName, senderPrefix: shown.senderPrefix
    };
    this.inbox.rows.set(chatId, edited);
    this.publisher.publish(edited, true);
  }

  private considerDeletedMessages(chatId: number, messageIds: number[] | undefined): void {
    if (chatId === 0 || messageIds === undefined) {
      return;
    }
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

  private considerFallbackNotice(message: TdObject | undefined, chatId: number,
    outgoing: boolean): void {
    if (this.loggedOut || message === undefined || outgoing || chatId === 0) {
      return;
    }
    if (this.shouldSuppress(chatId)) {
      return;
    }
    // 判定顺序：会话在不在我的列表里 → 本机类型开关 → 服务端（会话/分类）静音。
    if (!this.inMyChatList(chatId) || !this.typeAllowed(chatId) || this.isChatMuted(chatId)) {
      return;
    }
    const entry = this.chats.entryOf(chatId);
    const messageId: number = (message['id'] as number | undefined) ?? 0;
    if (messageId <= (this.inbox.rows.get(chatId)?.messageId ?? 0)) {
      return;
    }
    const preview: string = formatPreview(message);
    const who: string = this.senderPrefix(message, chatId);
    const body: NotificationBody = notificationBody(
      entry !== undefined && entry.title !== '' ? entry.title : str('ns_new_message'),
      who, preview, this.previewAllowed(chatId),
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
      avatarPath: this.senderAvatarPath(message, chatId),
      groupName: this.groupName(),
      senderPrefix: who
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
    const kind: string = entry !== undefined ? entry.kind : 'private';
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
    const entry = this.chats.entryOf(chatId);
    const kind: string = entry !== undefined ? entry.kind : 'private';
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
      const senderEntry = this.chats.entryOf(senderChatId);
      return senderEntry !== undefined ? senderEntry.title : '';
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
