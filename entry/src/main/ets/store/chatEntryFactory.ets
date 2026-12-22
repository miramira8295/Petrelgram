// ChatEntry 的生产：TDLib 的 chat 对象 → 我们自己的行模型。
//
// 【为什么单独成一个纯函数】第二层 B4 要把「实体生产」搬进 worker。搬之前它必须
// 先是一个**不依赖 store 实例**的纯函数：只吃 chat / 上一条 entry / selfId，外加
// 一个 senderName 回调（worker 侧将来接它自己的 UserStore）。
//
// 【什么留在这里、什么留在 ChatStore】
//   · 这里：字段怎么算（未读抑制、预览、Saved Messages、能力位、封面）。
//   · ChatStore：副作用——写进 chats 表、置顶纪元、群通话登记、位置应用、通知。
// 两者分开之后，worker 可以跑同一份字段计算，而"何时发布"仍由使用方决定。

import { TdObject } from '../tdkit/TdTypes';
import {
  ChatEntry, ChatKind, chatKindOf, computeInitials, isMutedFrom, lastMessageSendStateFrom,
  usesDefaultMuteFrom
} from './ChatEntry';
import { formatPreview, previewThumbOf, LabelResolver } from '../util/formatPreview';
import { actionBarCanUnarchiveOf, actionBarKindOf } from '../util/chatActionBar';
import { logW } from '../util/log';

export interface ChatEntryBuildInput {
  chat: TdObject;
  // 同一条会话的上一版。为空 = 第一次见到它。
  previous: ChatEntry | undefined;
  // 自己的 user id；0 = 还不知道（Saved Messages 判定依赖它）。
  selfId: number;
  // 最后一条消息的发送者显示名。注入而不是自己查 UserStore：worker 侧要能用
  // 它自己那份用户表。
  senderName: (message: TdObject | undefined) => string;
  // 预览文案的本地化解析器。缺省 = UI 线程的 str()；worker 传自己的译文表。
  label?: LabelResolver;
}

export function messageIdOf(message: TdObject | null): number {
  return message !== null ? ((message['id'] as number | undefined) ?? 0) : 0;
}

export function smallPhotoIdOf(photo: TdObject | undefined): number {
  if (photo === undefined) {
    return 0;
  }
  const small = photo['small'] as TdObject | undefined;
  if (small === undefined) {
    return 0;
  }
  return (small['id'] as number | undefined) ?? 0;
}

export function videoChatIdOf(videoChat: TdObject | undefined): number {
  return videoChat !== undefined
    ? ((videoChat['group_call_id'] as number | undefined) ?? 0) : 0;
}

export function videoChatHasParticipantsOf(videoChat: TdObject | undefined): boolean {
  return videoChat !== undefined
    ? ((videoChat['has_participants'] as boolean | undefined) ?? false) : false;
}

export function backgroundOf(value: Object | null | undefined): TdObject | null {
  return value !== undefined && value !== null ? value as TdObject : null;
}

// TDLib 的 unread_count 会「幽灵未读」：读水位已经越过最后一条，计数还没清。
// 展示值在这里抹平，原始值仍留在 rawUnreadCount 里供重算。
export function effectiveUnread(unread: number, lastReadInboxId: number, lastMessageId: number): number {
  const suppressed: boolean = unread > 0 && lastMessageId > 0 && lastReadInboxId >= lastMessageId;
  if (suppressed) {
    // 诊断：反馈过"有些会话不显示未读数"。这里是**唯一**会把非零未读抹成 0
    // 的地方（另外两处是本地摘角标和 TDLib 自己下发），三个数一起打才判断
    // 得出是真幽灵未读还是误伤。只在真抹掉时打。
    logW(`effectiveUnread suppressed unread=${unread}` +
      ` lastRead=${lastReadInboxId} lastMsg=${lastMessageId}`);
    return 0;
  }
  return unread;
}

export function buildChatEntry(input: ChatEntryBuildInput): ChatEntry {
  const chat: TdObject = input.chat;
  const previous: ChatEntry | undefined = input.previous;
  const id: number = chat['id'] as number;
  const title: string = (chat['title'] as string | undefined) ?? '';
  const rawLastMessage = chat['last_message'];
  const lastMsg: TdObject | null = rawLastMessage !== undefined && rawLastMessage !== null
    ? rawLastMessage as TdObject : null;
  const photoFileId: number = smallPhotoIdOf(chat['photo'] as TdObject | undefined);
  // 头像已经落地过时保留解析结果：getChat/updateNewChat 可能在图片完成之后
  // 才把它推过来，照片没变就不该把路径清空。
  const samePhoto: boolean = previous !== undefined && previous.photoFileId === photoFileId;
  const groupCallId: number = videoChatIdOf(chat['video_chat'] as TdObject | undefined);
  const hasParticipants: boolean = videoChatHasParticipantsOf(chat['video_chat'] as TdObject | undefined);
  const sameGroupCall: boolean = previous !== undefined && previous.liveGroupCallId === groupCallId;
  const lastReadOutboxId: number = (chat['last_read_outbox_message_id'] as number | undefined) ?? 0;
  const isSavedMessages: boolean = input.selfId !== 0 && id === input.selfId;
  const kind: ChatKind = chatKindOf(chat['type'] as TdObject | undefined);
  const lastMessageId: number = messageIdOf(lastMsg);
  const sender = lastMsg?.['sender_id'] as TdObject | undefined;
  const senderIsUser = sender?.['@type'] !== 'messageSenderChat';
  const rawPending = chat['pending_join_requests'] as TdObject | undefined;
  const pendingJoinRequestsCount: number = (rawPending?.['total_count'] as number | undefined) ?? 0;
  const pendingJoinRequestUserIds: number[] = (rawPending?.['user_ids'] as number[] | undefined) ?? [];
  const entry: ChatEntry = {
    id,
    revision: previous !== undefined ? previous.revision + 1 : 0,
    title,
    isMuted: isMutedFrom(chat['notification_settings'] as TdObject | undefined),
    usesDefaultMute: usesDefaultMuteFrom(chat['notification_settings'] as TdObject | undefined),
    unreadCount: effectiveUnread(
      (chat['unread_count'] as number | undefined) ?? 0,
      (chat['last_read_inbox_message_id'] as number | undefined) ?? 0,
      lastMessageId),
    unreadMentionCount: (chat['unread_mention_count'] as number | undefined) ?? 0,
    rawUnreadCount: (chat['unread_count'] as number | undefined) ?? 0,
    lastReadInboxId: (chat['last_read_inbox_message_id'] as number | undefined) ?? 0,
    lastReadOutboxId,
    lastMessageSendState: lastMessageSendStateFrom(lastMsg, lastReadOutboxId, isSavedMessages, kind),
    typingText: previous !== undefined ? previous.typingText : '',
    lastMessageText: formatPreview(lastMsg, input.label),
    lastMessageThumb: previewThumbOf(lastMsg),
    lastMessageDate: lastMsg !== null ? ((lastMsg['date'] as number | undefined) ?? 0) : 0,
    lastMessageId,
    lastSenderName: isSavedMessages ? '' : input.senderName(lastMsg ?? undefined),
    lastSenderId: (sender?.[senderIsUser ? 'user_id' : 'chat_id'] as number | undefined) ?? 0,
    lastSenderIsUser: senderIsUser,
    lastMessageOutgoing: lastMsg?.['is_outgoing'] === true,
    photoFileId,
    avatarPath: samePhoto ? previous!.avatarPath : '',
    initials: computeInitials(title),
    autoDeleteTime: (chat['message_auto_delete_time'] as number | undefined) ?? 0,
    kind,
    isMarkedUnread: (chat['is_marked_as_unread'] as boolean | undefined) ?? false,
    actionBar: actionBarKindOf(chat['action_bar'] as TdObject | undefined),
    actionBarCanUnarchive: actionBarCanUnarchiveOf(chat['action_bar'] as TdObject | undefined),
    // deleteChatHistory 的两个前置能力位。TDLib 没有针对它们的增量 update，
    // 只随完整 chat 对象到达；缺省取 false —— 宁可少给一个入口，也不要给一个
    // 必然报 "Can't delete history of X only for self" 的入口。
    canDeleteOnlyForSelf: (chat['can_be_deleted_only_for_self'] as boolean | undefined) ?? false,
    canDeleteForAllUsers: (chat['can_be_deleted_for_all_users'] as boolean | undefined) ?? false,
    isSavedMessages,
    background: backgroundOf(chat['background']),
    themeName: (chat['theme_name'] as string | undefined) ?? '',
    liveGroupCallId: groupCallId,
    liveHasParticipants: hasParticipants,
    isLive: sameGroupCall ? previous!.isLive : false,
    isRtmpLive: sameGroupCall ? previous!.isRtmpLive : false,
    pendingJoinRequestsCount,
    pendingJoinRequestUserIds
  };
  return entry;
}

// 第二层 B4b 的对账判据：两份 ChatEntry 逐字段比。
//
// 【哪些字段不比】它们是「各算各的」，不是同一条规则：
//   revision     —— 两边各自递增，本来就不该相等；
//   lastSenderName —— worker 侧还没有用户表；
//   avatarPath   —— UI 侧异步解析头像路径，worker 不知道；
//   typingText   —— UI 侧的暂存事务产物；
//   isLive / isRtmpLive —— 来自通话状态，不在这条数据链上。
// 其余字段必须逐字相同，否则说明工厂在两边的输入或规则分叉了。
export function compareChatEntries(local: ChatEntry, remote: ChatEntry): string {
  if ((local.isDeletedUser ?? false) !== (remote.isDeletedUser ?? false)) { return 'isDeletedUser'; }
  if (local.title !== remote.title) { return `title local=${local.title} worker=${remote.title}`; }
  if (local.isMuted !== remote.isMuted) { return 'isMuted'; }
  if (local.usesDefaultMute !== remote.usesDefaultMute) { return 'usesDefaultMute'; }
  if (local.unreadCount !== remote.unreadCount) {
    return `unread local=${local.unreadCount} worker=${remote.unreadCount}`;
  }
  if (local.unreadMentionCount !== remote.unreadMentionCount) { return 'unreadMentionCount'; }
  if (local.rawUnreadCount !== remote.rawUnreadCount) { return 'rawUnreadCount'; }
  if (local.lastReadInboxId !== remote.lastReadInboxId) { return 'lastReadInboxId'; }
  if ((local.lastReadOutboxId ?? 0) !== (remote.lastReadOutboxId ?? 0)) { return 'lastReadOutboxId'; }
  if ((local.lastMessageSendState ?? '') !== (remote.lastMessageSendState ?? '')) {
    return 'lastMessageSendState';
  }
  if ((local.lastSenderId ?? 0) !== (remote.lastSenderId ?? 0) ||
    (local.lastSenderIsUser ?? true) !== (remote.lastSenderIsUser ?? true) ||
    (local.lastMessageOutgoing ?? false) !== (remote.lastMessageOutgoing ?? false)) { return 'lastSender'; }
  if (local.lastMessageText !== remote.lastMessageText) { return 'lastMessageText'; }
  if (local.lastMessageThumb !== remote.lastMessageThumb) { return 'lastMessageThumb'; }
  if (local.lastMessageDate !== remote.lastMessageDate) { return 'lastMessageDate'; }
  if (local.lastMessageId !== remote.lastMessageId) { return 'lastMessageId'; }
  if (local.photoFileId !== remote.photoFileId) { return 'photoFileId'; }
  if (local.initials !== remote.initials) { return 'initials'; }
  if (local.autoDeleteTime !== remote.autoDeleteTime) { return 'autoDeleteTime'; }
  if (local.kind !== remote.kind) { return 'kind'; }
  if (local.isMarkedUnread !== remote.isMarkedUnread) { return 'isMarkedUnread'; }
  if (local.actionBar !== remote.actionBar) { return 'actionBar'; }
  if (local.actionBarCanUnarchive !== remote.actionBarCanUnarchive) { return 'actionBarCanUnarchive'; }
  if (local.canDeleteOnlyForSelf !== remote.canDeleteOnlyForSelf) { return 'canDeleteOnlyForSelf'; }
  if (local.canDeleteForAllUsers !== remote.canDeleteForAllUsers) { return 'canDeleteForAllUsers'; }
  if (local.isSavedMessages !== remote.isSavedMessages) { return 'isSavedMessages'; }
  if (local.themeName !== remote.themeName) { return 'themeName'; }
  if (local.liveGroupCallId !== remote.liveGroupCallId) { return 'liveGroupCallId'; }
  if ((local.liveHasParticipants ?? false) !== (remote.liveHasParticipants ?? false)) {
    return 'liveHasParticipants';
  }
  if ((local.pendingJoinRequestsCount ?? 0) !== (remote.pendingJoinRequestsCount ?? 0)) {
    return 'pendingJoinRequestsCount';
  }
  return '';
}
