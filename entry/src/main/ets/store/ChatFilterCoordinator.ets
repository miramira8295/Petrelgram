// Coordinates local message filtering across ChatStore list rows, unread counts,
// 1-page history fallback probes, and Option A silent viewMessages receipts.
import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { ChatEntry, ChatKind, lastMessageSendStateFrom } from './ChatEntry';
import { effectiveUnread } from './chatEntryFactory';
import { UserStore } from './UserStore';
import { getMessageFilterStore } from './MessageFilterStore';
import {
  CompiledChatFilter, FilterableMessage, isFilterableChatKind, messageMatchesFilter
} from '../util/messageFilter';
import {
  FilteredHistoryAnalysis, FilteredHistoryItem, analyzeFilteredChatHistory,
  computeFilteredUnreadCount, extractFilterableFromSummary, extractFilterableFromTdMessage,
  shouldSilentReadLiveBlocked
} from '../util/chatFilterState';
import { formatPreview, previewThumbOf } from '../util/formatPreview';
import { topicIdOfMessage } from '../util/forumTopicModel';
import { noteForumTopicRead } from '../util/forumReadWatermark';
import { SOURCE_CHAT_HISTORY } from '../util/viewMessageSource';
import { str } from '../util/strings';
import { logE } from '../util/log';

const PROBE_HISTORY_LIMIT: number = 30;

interface RawChatTailSnapshot {
  lastMessageId: number;
  lastMessageText: string;
  lastMessageThumb: string;
  lastMessageDate: number;
  lastSenderId: number;
  lastSenderIsUser: boolean;
  lastMessageOutgoing: boolean;
  lastMessageSendState: string;
  rawUnreadCount: number;
  rawUnreadMentionCount: number;
}

interface NormalPreviewSnapshot {
  messageId: number;
  text: string;
  thumb: string;
  date: number;
  senderId: number;
  senderIsUser: boolean;
  senderName: string;
  isOutgoing: boolean;
  sendState: string;
}

interface PerChatFilterState {
  lastNormalPreview: NormalPreviewSnapshot | null;
  latestNormalMessageId: number;
  blockedUnreadIds: Set<number>;
  blockedUnreadMentionIds: Set<number>;
  knownNormalUnreadCount: number;
  allUnreadConfirmedBlocked: boolean;
  maxBlockedUnreadId: number;
  probedSignature: string;
  lastMessageBlocked: boolean;
}

export interface ChatFilterHost {
  client: TdClient;
  users: UserStore;
  selfUserId: () => number;
  chatTitleOf: (chatId: number) => string;
  mirrorEntryOf: (chatId: number) => ChatEntry | undefined;
  allMirroredChatIds: () => number[];
  isForumSupergroup: (chatId: number) => boolean;
  onChatsAffected: (chatIds: number[]) => void;
}

function emptyChatFilterState(): PerChatFilterState {
  return {
    lastNormalPreview: null,
    latestNormalMessageId: 0,
    blockedUnreadIds: new Set<number>(),
    blockedUnreadMentionIds: new Set<number>(),
    knownNormalUnreadCount: 0,
    allUnreadConfirmedBlocked: false,
    maxBlockedUnreadId: 0,
    probedSignature: '',
    lastMessageBlocked: false
  };
}

export class ChatFilterCoordinator {
  private host: ChatFilterHost;
  private rawEntries: Map<number, RawChatTailSnapshot> = new Map<number, RawChatTailSnapshot>();
  private rawLastMessages: Map<number, TdObject> = new Map<number, TdObject>();
  private states: Map<number, PerChatFilterState> = new Map<number, PerChatFilterState>();
  private probingChats: Set<number> = new Set<number>();
  private silentReadSentUpTo: Map<number, number> = new Map<number, number>();
  private unsubFilter: (() => void) | null = null;
  private closed: boolean = false;

  constructor(host: ChatFilterHost) {
    this.host = host;
    this.unsubFilter = getMessageFilterStore().subscribe((): void => {
      this.onFilterRulesChanged();
    });
  }

  close(): void {
    this.closed = true;
    if (this.unsubFilter !== null) {
      this.unsubFilter();
      this.unsubFilter = null;
    }
    this.rawEntries.clear();
    this.rawLastMessages.clear();
    this.states.clear();
    this.probingChats.clear();
    this.silentReadSentUpTo.clear();
  }

  private getOrCreateState(chatId: number): PerChatFilterState {
    let state = this.states.get(chatId);
    if (state === undefined) {
      state = emptyChatFilterState();
      this.states.set(chatId, state);
    }
    return state;
  }

  private senderNameForTdMessage(message: TdObject): string {
    const sender = message['sender_id'] as TdObject | undefined;
    if (sender === undefined) {
      return message['is_outgoing'] === true ? str('sm_you') : '';
    }
    if (sender['@type'] === 'messageSenderUser') {
      const uid: number = (sender['user_id'] as number | undefined) ?? 0;
      const selfId: number = this.host.selfUserId();
      if (message['is_outgoing'] === true || (selfId > 0 && uid === selfId)) {
        return str('sm_you');
      }
      return uid > 0 ? this.host.users.displayName(uid) : '';
    }
    if (sender['@type'] === 'messageSenderChat') {
      const cid: number = (sender['chat_id'] as number | undefined) ?? 0;
      return cid !== 0 ? this.host.chatTitleOf(cid) : '';
    }
    return '';
  }

  private matchesCompiled(message: TdObject, compiled: CompiledChatFilter): boolean {
    const sender = message['sender_id'] as TdObject | undefined;
    const isUserSender: boolean = sender !== undefined && sender['@type'] === 'messageSenderUser';
    const uid: number = isUserSender ? ((sender!['user_id'] as number | undefined) ?? 0) : 0;
    const senderName: string = this.senderNameForTdMessage(message);
    const usernames: string[] = uid > 0 ? this.host.users.usernamesOf(uid) : [];
    const item: FilterableMessage | null = extractFilterableFromTdMessage(message, senderName, usernames);
    if (item === null) {
      return false;
    }
    return messageMatchesFilter(item, compiled);
  }

  isMessageFiltered(chatId: number, kind: ChatKind | undefined, message: TdObject | undefined): boolean {
    if (this.closed || chatId === 0 || message === undefined) {
      return false;
    }
    if (kind !== undefined && !isFilterableChatKind(kind)) {
      return false;
    }
    const compiled: CompiledChatFilter | null = getMessageFilterStore().compiledForChat(chatId);
    if (compiled === null) {
      return false;
    }
    return this.matchesCompiled(message, compiled);
  }

  private captureRawEntry(entry: ChatEntry): void {
    this.rawEntries.set(entry.id, {
      lastMessageId: entry.lastMessageId,
      lastMessageText: entry.lastMessageText,
      lastMessageThumb: entry.lastMessageThumb,
      lastMessageDate: entry.lastMessageDate,
      lastSenderId: entry.lastSenderId ?? 0,
      lastSenderIsUser: entry.lastSenderIsUser ?? true,
      lastMessageOutgoing: entry.lastMessageOutgoing ?? false,
      lastMessageSendState: entry.lastMessageSendState ?? 'none',
      rawUnreadCount: entry.rawUnreadCount,
      rawUnreadMentionCount: entry.unreadMentionCount
    });
  }

  recordWorkerEntry(incoming: ChatEntry): void {
    if (!isFilterableChatKind(incoming.kind)) {
      return;
    }
    this.captureRawEntry(incoming);
  }

  restoreRawIntoEntry(entry: ChatEntry): void {
    const raw: RawChatTailSnapshot | undefined = this.rawEntries.get(entry.id);
    if (raw === undefined) {
      return;
    }
    entry.lastMessageText = raw.lastMessageText;
    entry.lastMessageThumb = raw.lastMessageThumb;
    entry.lastMessageDate = raw.lastMessageDate;
    entry.lastSenderId = raw.lastSenderId;
    entry.lastSenderIsUser = raw.lastSenderIsUser;
    entry.lastMessageOutgoing = raw.lastMessageOutgoing;
    entry.lastMessageSendState = raw.lastMessageSendState;
    entry.unreadCount = effectiveUnread(raw.rawUnreadCount, entry.lastReadInboxId, entry.lastMessageId);
    entry.unreadMentionCount = raw.rawUnreadMentionCount;
  }

  onNewChat(chatId: number, kind: ChatKind, lastMessage: TdObject | undefined): void {
    if (chatId === 0 || !isFilterableChatKind(kind)) {
      return;
    }
    if (lastMessage !== undefined && lastMessage !== null) {
      this.rawLastMessages.set(chatId, lastMessage);
    } else {
      this.rawLastMessages.delete(chatId);
    }
  }

  onChatLastMessage(chatId: number, lastMessage: TdObject | undefined): void {
    if (chatId === 0) {
      return;
    }
    const existingEntry: ChatEntry | undefined = this.host.mirrorEntryOf(chatId);
    if (existingEntry !== undefined && !isFilterableChatKind(existingEntry.kind)) {
      return;
    }
    if (lastMessage === undefined || lastMessage === null) {
      this.rawLastMessages.delete(chatId);
      const state = this.states.get(chatId);
      if (state !== undefined) {
        state.lastMessageBlocked = false;
        state.probedSignature = '';
      }
      return;
    }
    this.rawLastMessages.set(chatId, lastMessage);
  }

  private buildPreviewFromTdMessage(message: TdObject, kind: ChatKind, lastReadOutboxId: number): NormalPreviewSnapshot {
    const id: number = (message['id'] as number | undefined) ?? 0;
    const isOutgoing: boolean = message['is_outgoing'] === true;
    const sender = message['sender_id'] as TdObject | undefined;
    const senderIsUser: boolean = sender?.['@type'] !== 'messageSenderChat';
    const senderId: number = sender !== undefined
      ? ((sender[senderIsUser ? 'user_id' : 'chat_id'] as number | undefined) ?? 0) : 0;
    const selfId: number = this.host.selfUserId();
    const effectiveOutgoing: boolean = isOutgoing || (selfId > 0 && senderIsUser && senderId === selfId);
    const sendState: string = lastMessageSendStateFrom(message, lastReadOutboxId, false, kind);
    return {
      messageId: id,
      text: formatPreview(message),
      thumb: previewThumbOf(message),
      date: (message['date'] as number | undefined) ?? 0,
      senderId,
      senderIsUser,
      senderName: effectiveOutgoing ? str('sm_you') : this.senderNameForTdMessage(message),
      isOutgoing: effectiveOutgoing,
      sendState
    };
  }

  onNewMessage(message: TdObject): void {
    if (this.closed) {
      return;
    }
    const chatId: number = (message['chat_id'] as number | undefined) ?? 0;
    const msgId: number = (message['id'] as number | undefined) ?? 0;
    if (chatId === 0 || msgId <= 0) {
      return;
    }
    const compiled: CompiledChatFilter | null = getMessageFilterStore().compiledForChat(chatId);
    if (compiled === null) {
      return;
    }
    const entry: ChatEntry | undefined = this.host.mirrorEntryOf(chatId);
    if (entry !== undefined && !isFilterableChatKind(entry.kind)) {
      return;
    }
    const existingRaw: TdObject | undefined = this.rawLastMessages.get(chatId);
    const existingRawId: number = existingRaw !== undefined ? ((existingRaw['id'] as number | undefined) ?? 0) : 0;
    if (msgId >= existingRawId) {
      this.rawLastMessages.set(chatId, message);
    }

    const state: PerChatFilterState = this.getOrCreateState(chatId);
    const blocked: boolean = this.matchesCompiled(message, compiled);
    const isOutgoing: boolean = message['is_outgoing'] === true;
    const kind: ChatKind = entry !== undefined ? entry.kind : 'supergroup';
    const lastReadOutboxId: number = entry !== undefined ? (entry.lastReadOutboxId ?? 0) : 0;

    if (!blocked) {
      if (state.lastNormalPreview === null || msgId >= state.lastNormalPreview.messageId) {
        state.lastNormalPreview = this.buildPreviewFromTdMessage(message, kind, lastReadOutboxId);
      }
      if (!isOutgoing) {
        if (msgId > state.latestNormalMessageId) {
          state.latestNormalMessageId = msgId;
        }
        state.allUnreadConfirmedBlocked = false;
      }
      return;
    }

    if (entry === undefined) {
      state.blockedUnreadIds.add(msgId);
      if (message['contains_unread_mention'] === true) {
        state.blockedUnreadMentionIds.add(msgId);
      }
      state.lastMessageBlocked = true;
      state.probedSignature = '';
      return;
    }

    if (msgId > entry.lastReadInboxId) {
      state.blockedUnreadIds.add(msgId);
      if (message['contains_unread_mention'] === true) {
        state.blockedUnreadMentionIds.add(msgId);
      }
      // Adjust for worker entries that already landed with this message counted.
      const prevRawUnread: number = entry.lastMessageId === msgId
        ? Math.max(0, entry.rawUnreadCount - 1) : entry.rawUnreadCount;
      const prevLastMessageId: number = entry.lastMessageId === msgId && prevRawUnread === 0
        ? entry.lastReadInboxId : entry.lastMessageId;
      const canSilentLive: boolean = !this.host.isForumSupergroup(chatId) &&
        (shouldSilentReadLiveBlocked(
          prevRawUnread, entry.lastReadInboxId, prevLastMessageId, state.latestNormalMessageId, msgId) ||
          (state.allUnreadConfirmedBlocked && state.latestNormalMessageId <= entry.lastReadInboxId));
      if (canSilentLive) {
        state.allUnreadConfirmedBlocked = true;
        if (msgId > state.maxBlockedUnreadId) {
          state.maxBlockedUnreadId = msgId;
        }
        this.sendSilentRead(
          chatId, state.maxBlockedUnreadId, Array.from(state.blockedUnreadMentionIds),
          topicIdOfMessage(message));
      } else {
        state.allUnreadConfirmedBlocked = false;
        state.probedSignature = '';
      }
      state.lastMessageBlocked = true;
      this.host.onChatsAffected([chatId]);
    }
  }

  onDeleteMessages(chatId: number, messageIds: number[]): void {
    if (this.closed || chatId === 0 || messageIds.length === 0) {
      return;
    }
    const state: PerChatFilterState | undefined = this.states.get(chatId);
    if (state === undefined) {
      return;
    }
    let changed: boolean = false;
    for (const id of messageIds) {
      if (state.blockedUnreadIds.delete(id)) {
        changed = true;
      }
      if (state.blockedUnreadMentionIds.delete(id)) {
        changed = true;
      }
      if (state.lastNormalPreview !== null && state.lastNormalPreview.messageId === id) {
        state.lastNormalPreview = null;
        state.probedSignature = '';
        changed = true;
      }
    }
    if (changed) {
      this.host.onChatsAffected([chatId]);
    }
  }

  private pruneStateByReadWatermark(state: PerChatFilterState, lastReadInboxId: number): void {
    if (lastReadInboxId <= 0) {
      return;
    }
    const keepBlocked: number[] = [];
    state.blockedUnreadIds.forEach((id: number): void => {
      if (id > lastReadInboxId) {
        keepBlocked.push(id);
      }
    });
    if (keepBlocked.length !== state.blockedUnreadIds.size) {
      state.blockedUnreadIds = new Set<number>(keepBlocked);
    }
    const keepMentions: number[] = [];
    state.blockedUnreadMentionIds.forEach((id: number): void => {
      if (id > lastReadInboxId) {
        keepMentions.push(id);
      }
    });
    if (keepMentions.length !== state.blockedUnreadMentionIds.size) {
      state.blockedUnreadMentionIds = new Set<number>(keepMentions);
    }
    if (state.maxBlockedUnreadId > 0 && lastReadInboxId >= state.maxBlockedUnreadId) {
      state.allUnreadConfirmedBlocked = false;
      state.maxBlockedUnreadId = 0;
      state.knownNormalUnreadCount = 0;
    }
  }

  private evaluateEntryLastMessageBlocked(entry: ChatEntry, compiled: CompiledChatFilter): boolean {
    if (entry.lastMessageId <= 0) {
      return false;
    }
    const rawMsg: TdObject | undefined = this.rawLastMessages.get(entry.id);
    if (rawMsg !== undefined && ((rawMsg['id'] as number | undefined) ?? 0) === entry.lastMessageId) {
      return this.matchesCompiled(rawMsg, compiled);
    }
    const senderId: number = entry.lastSenderIsUser === false ? 0 : (entry.lastSenderId ?? 0);
    const usernames: string[] = senderId > 0 ? this.host.users.usernamesOf(senderId) : [];
    const summary: FilterableMessage = extractFilterableFromSummary(
      entry.lastMessageOutgoing === true,
      senderId,
      entry.lastSenderName,
      usernames,
      entry.lastMessageText
    );
    return messageMatchesFilter(summary, compiled);
  }

  private resolvePreviewSenderName(preview: NormalPreviewSnapshot): string {
    if (preview.isOutgoing) {
      return str('sm_you');
    }
    if (preview.senderIsUser && preview.senderId > 0) {
      if (this.host.users.knows(preview.senderId)) {
        return this.host.users.displayName(preview.senderId);
      }
      this.host.users.ensure(preview.senderId);
      return preview.senderName;
    }
    if (!preview.senderIsUser && preview.senderId !== 0) {
      const title: string = this.host.chatTitleOf(preview.senderId);
      return title !== '' ? title : preview.senderName;
    }
    return preview.senderName;
  }

  applyToEntry(entry: ChatEntry): void {
    if (this.closed || !isFilterableChatKind(entry.kind)) {
      return;
    }
    if (!this.rawEntries.has(entry.id)) {
      this.captureRawEntry(entry);
    }
    const compiled: CompiledChatFilter | null = getMessageFilterStore().compiledForChat(entry.id);
    if (compiled === null) {
      if (this.states.has(entry.id)) {
        this.states.delete(entry.id);
        this.silentReadSentUpTo.delete(entry.id);
      }
      return;
    }

    const state: PerChatFilterState = this.getOrCreateState(entry.id);
    this.pruneStateByReadWatermark(state, entry.lastReadInboxId);

    const lastBlocked: boolean = this.evaluateEntryLastMessageBlocked(entry, compiled);
    state.lastMessageBlocked = lastBlocked;

    if (entry.lastMessageId > 0) {
      if (!lastBlocked) {
        const selfId: number = this.host.selfUserId();
        const senderId: number = entry.lastSenderId ?? 0;
        const senderIsUser: boolean = entry.lastSenderIsUser !== false;
        const isOutgoing: boolean = entry.lastMessageOutgoing === true ||
          (selfId > 0 && senderIsUser && senderId === selfId);
        state.lastNormalPreview = {
          messageId: entry.lastMessageId,
          text: entry.lastMessageText,
          thumb: entry.lastMessageThumb,
          date: entry.lastMessageDate,
          senderId,
          senderIsUser,
          senderName: entry.lastSenderName,
          isOutgoing,
          sendState: entry.lastMessageSendState ?? 'none'
        };
        if (!isOutgoing && entry.lastMessageId > state.latestNormalMessageId) {
          state.latestNormalMessageId = entry.lastMessageId;
        }
      } else {
        if (entry.lastMessageId > entry.lastReadInboxId) {
          state.blockedUnreadIds.add(entry.lastMessageId);
        }
        const fallback: NormalPreviewSnapshot | null = state.lastNormalPreview;
        if (fallback !== null && fallback.messageId !== entry.lastMessageId) {
          entry.lastMessageText = fallback.text;
          entry.lastMessageThumb = fallback.thumb;
          entry.lastMessageDate = fallback.date;
          entry.lastSenderId = fallback.senderId;
          entry.lastSenderIsUser = fallback.senderIsUser;
          entry.lastMessageOutgoing = fallback.isOutgoing;
          entry.lastMessageSendState = fallback.sendState;
          entry.lastSenderName = this.resolvePreviewSenderName(fallback);
        } else {
          entry.lastMessageText = '';
          entry.lastMessageThumb = '';
          entry.lastSenderName = '';
          entry.lastMessageSendState = 'none';
        }
      }
    }

    const baselineUnread: number = entry.unreadCount;
    if (baselineUnread > 0) {
      if (state.allUnreadConfirmedBlocked && entry.lastMessageId <= state.maxBlockedUnreadId) {
        entry.unreadCount = 0;
        entry.unreadMentionCount = 0;
      } else if (state.blockedUnreadIds.size > 0) {
        entry.unreadCount = computeFilteredUnreadCount(
          baselineUnread, state.blockedUnreadIds.size, state.knownNormalUnreadCount);
        entry.unreadMentionCount = Math.max(
          0, entry.unreadMentionCount - state.blockedUnreadMentionIds.size);
      }
    }

    const needsPreviewProbe: boolean = state.lastMessageBlocked && state.lastNormalPreview === null;
    const needsUnreadProbe: boolean = baselineUnread > 0 && !state.allUnreadConfirmedBlocked &&
      (state.lastMessageBlocked || state.blockedUnreadIds.size > 0);
    if (needsPreviewProbe || needsUnreadProbe) {
      const sig: string = `${getMessageFilterStore().getVersion()}:${entry.lastMessageId}:${entry.lastReadInboxId}:${entry.rawUnreadCount}`;
      if (state.probedSignature !== sig && !this.probingChats.has(entry.id)) {
        this.probeChatHistory(entry.id, sig);
      }
    }
  }

  private probeChatHistory(chatId: number, sig: string): void {
    if (this.closed || this.probingChats.has(chatId)) {
      return;
    }
    this.probingChats.add(chatId);
    const filterVersion: number = getMessageFilterStore().getVersion();
    const req: TdRequest = { '@type': 'getChatHistory' };
    req['chat_id'] = chatId;
    req['from_message_id'] = 0;
    req['offset'] = 0;
    req['limit'] = PROBE_HISTORY_LIMIT;
    req['only_local'] = false;
    this.host.client.send(req, 10000).then((res: TdObject): void => {
      this.probingChats.delete(chatId);
      if (this.closed || getMessageFilterStore().getVersion() !== filterVersion) {
        return;
      }
      const compiled: CompiledChatFilter | null = getMessageFilterStore().compiledForChat(chatId);
      if (compiled === null) {
        return;
      }
      const entry: ChatEntry | undefined = this.host.mirrorEntryOf(chatId);
      if (entry === undefined || !isFilterableChatKind(entry.kind)) {
        return;
      }
      const messages: TdObject[] = (res['messages'] as TdObject[] | undefined) ?? [];
      const items: FilteredHistoryItem[] = [];
      for (const msg of messages) {
        const sender = msg['sender_id'] as TdObject | undefined;
        if (sender !== undefined && sender['@type'] === 'messageSenderUser') {
          const uid: number = (sender['user_id'] as number | undefined) ?? 0;
          if (uid > 0 && !this.host.users.knows(uid)) {
            this.host.users.ensure(uid);
          }
        }
        items.push({
          id: (msg['id'] as number | undefined) ?? 0,
          isOutgoing: msg['is_outgoing'] === true,
          blocked: this.matchesCompiled(msg, compiled),
          containsUnreadMention: msg['contains_unread_mention'] === true
        });
      }
      const analysis: FilteredHistoryAnalysis = analyzeFilteredChatHistory(
        items, entry.lastReadInboxId, entry.rawUnreadCount, PROBE_HISTORY_LIMIT);
      const state: PerChatFilterState = this.getOrCreateState(chatId);
      state.probedSignature = sig;
      if (analysis.firstNormalIndex >= 0 && analysis.firstNormalIndex < messages.length) {
        const normalMsg: TdObject = messages[analysis.firstNormalIndex];
        state.lastNormalPreview = this.buildPreviewFromTdMessage(
          normalMsg, entry.kind, entry.lastReadOutboxId ?? 0);
        if (normalMsg['is_outgoing'] !== true) {
          const normalId: number = (normalMsg['id'] as number | undefined) ?? 0;
          if (normalId > state.latestNormalMessageId) {
            state.latestNormalMessageId = normalId;
          }
        }
      }
      state.blockedUnreadIds = new Set<number>(analysis.blockedUnreadIds);
      state.blockedUnreadMentionIds = new Set<number>(analysis.blockedUnreadMentionIds);
      state.knownNormalUnreadCount = analysis.normalUnreadCount;
      state.maxBlockedUnreadId = analysis.maxBlockedUnreadId;
      state.allUnreadConfirmedBlocked = analysis.canSilentRead;

      if (analysis.canSilentRead && analysis.maxBlockedUnreadId > 0) {
        this.sendSilentRead(chatId, analysis.maxBlockedUnreadId, analysis.blockedUnreadMentionIds, 0);
      }
      this.host.onChatsAffected([chatId]);
    }).catch((_err: TdError): void => {
      this.probingChats.delete(chatId);
    });
  }

  private sendSilentRead(
    chatId: number, readThroughId: number, mentionIds: number[], forumTopicId: number
  ): void {
    if (this.closed || chatId === 0 || readThroughId <= 0) {
      return;
    }
    const prevSent: number = this.silentReadSentUpTo.get(chatId) ?? 0;
    if (readThroughId <= prevSent) {
      return;
    }
    this.silentReadSentUpTo.set(chatId, readThroughId);
    const uniqueIds: number[] = [readThroughId];
    for (const mid of mentionIds) {
      if (mid > 0 && uniqueIds.indexOf(mid) < 0) {
        uniqueIds.push(mid);
      }
    }
    const req: TdRequest = { '@type': 'viewMessages' };
    req['chat_id'] = chatId;
    req['message_ids'] = uniqueIds;
    req['source'] = { '@type': SOURCE_CHAT_HISTORY } as TdObject;
    req['force_read'] = true;
    this.host.client.send(req).then((): void => {
      if (!this.closed && forumTopicId > 0) {
        noteForumTopicRead(chatId, forumTopicId, readThroughId);
      }
    }).catch((err: TdError): void => {
      if (this.silentReadSentUpTo.get(chatId) === readThroughId) {
        if (prevSent > 0) {
          this.silentReadSentUpTo.set(chatId, prevSent);
        } else {
          this.silentReadSentUpTo.delete(chatId);
        }
      }
      logE(`ChatFilterCoordinator.silentRead failed: ${err.message}`);
    });
  }

  onFilterRulesChanged(): void {
    if (this.closed) {
      return;
    }
    const filterStore = getMessageFilterStore();
    const affected: Set<number> = new Set<number>();
    this.states.forEach((state: PerChatFilterState, chatId: number): void => {
      affected.add(chatId);
      state.probedSignature = '';
      state.allUnreadConfirmedBlocked = false;
      state.blockedUnreadIds.clear();
      state.blockedUnreadMentionIds.clear();
      state.knownNormalUnreadCount = 0;
      state.maxBlockedUnreadId = 0;
      state.lastNormalPreview = null;
      state.lastMessageBlocked = false;
    });
    for (const chatId of this.host.allMirroredChatIds()) {
      const entry: ChatEntry | undefined = this.host.mirrorEntryOf(chatId);
      if (entry !== undefined && isFilterableChatKind(entry.kind) &&
        filterStore.compiledForChat(chatId) !== null) {
        affected.add(chatId);
      }
    }
    if (affected.size > 0) {
      this.host.onChatsAffected(Array.from(affected));
    }
  }

  collectChatsForUser(uid: number, out: Set<number>): void {
    if (uid <= 0) {
      return;
    }
    this.rawEntries.forEach((raw: RawChatTailSnapshot, chatId: number): void => {
      if (raw.lastSenderIsUser && raw.lastSenderId === uid) {
        out.add(chatId);
      }
    });
    this.states.forEach((state: PerChatFilterState, chatId: number): void => {
      if (state.lastNormalPreview !== null && state.lastNormalPreview.senderIsUser &&
        state.lastNormalPreview.senderId === uid) {
        out.add(chatId);
      }
    });
  }
}
