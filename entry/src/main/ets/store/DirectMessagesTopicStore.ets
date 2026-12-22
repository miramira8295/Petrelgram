import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { compareOrderDesc, computeInitials } from './ChatEntry';
import { formatPreview } from '../util/formatPreview';
import { str } from '../util/strings';
import { logE } from '../util/log';

const TOPIC_PAGE_SIZE: number = 30;
const AVATAR_PRIORITY: number = 16;
const MAX_RETURN_REFRESH_TOPICS: number = 12;

export interface DirectMessagesLoadMeta {
  state: string; // loading | ready | error
  loadingMore: boolean;
  allLoaded: boolean;
  loadMoreError: boolean;
  revoked?: boolean;
}

export interface DirectMessagesTopicRow {
  id: number;
  revision: number;
  senderType: string; // user | chat
  senderId: number;
  title: string;
  initials: string;
  avatarPath: string;
  avatarFileId: number;
  order: string;
  unreadCount: number;
  isMarkedUnread: boolean;
  lastMessageText: string;
  lastMessageMediaKind: string; // '' | photo | video | file | voice | audio
  lastMessageDate: number;
}

interface TopicPreviewInfo {
  text: string;
  mediaKind: string;
}

type TopicListener = (rows: DirectMessagesTopicRow[], state: string, meta?: DirectMessagesLoadMeta) => void;

function contentCaption(content: TdObject): string {
  const cap = content['caption'] as TdObject | undefined;
  const text = cap !== undefined ? ((cap['text'] as string | undefined) ?? '') : '';
  return text.replace(/\r?\n+/g, ' ').trim();
}

function extractTopicPreview(lastMessage: TdObject | undefined): TopicPreviewInfo {
  if (lastMessage === undefined) {
    return { text: '', mediaKind: '' };
  }
  const content = lastMessage['content'] as TdObject | undefined;
  if (content === undefined) {
    return { text: '', mediaKind: '' };
  }
  const type = (content['@type'] as string | undefined) ?? '';
  if (type === 'messagePhoto' || type === 'messageExpiredPhoto') {
    const cap = contentCaption(content);
    const fallback = str(type === 'messageExpiredPhoto' ? 'preview_photo_expired' : 'preview_photo');
    return { text: cap !== '' ? cap : fallback, mediaKind: 'photo' };
  }
  if (type === 'messageVideo' || type === 'messageVideoNote' ||
    type === 'messageExpiredVideo' || type === 'messageExpiredVideoNote') {
    const cap = contentCaption(content);
    let fallbackKey: string = 'preview_video';
    if (type === 'messageVideoNote') {
      fallbackKey = 'preview_video_note';
    } else if (type === 'messageExpiredVideo') {
      fallbackKey = 'preview_video_expired';
    } else if (type === 'messageExpiredVideoNote') {
      fallbackKey = 'preview_video_note_expired';
    }
    return { text: cap !== '' ? cap : str(fallbackKey), mediaKind: 'video' };
  }
  if (type === 'messageDocument') {
    const cap = contentCaption(content);
    const doc = content['document'] as TdObject | undefined;
    const fileName = doc !== undefined ? ((doc['file_name'] as string | undefined) ?? '') : '';
    const text = cap !== '' ? cap : (fileName !== '' ? fileName : str('preview_file'));
    return { text, mediaKind: 'file' };
  }
  if (type === 'messageVoiceNote' || type === 'messageExpiredVoiceNote') {
    const key = type === 'messageExpiredVoiceNote' ? 'preview_voice_expired' : 'preview_voice';
    return { text: str(key), mediaKind: 'voice' };
  }
  if (type === 'messageAudio') {
    const cap = contentCaption(content);
    const audio = content['audio'] as TdObject | undefined;
    const title = audio !== undefined ? ((audio['title'] as string | undefined) ?? '') : '';
    const fileName = audio !== undefined ? ((audio['file_name'] as string | undefined) ?? '') : '';
    const text = cap !== '' ? cap : (title !== '' ? title : (fileName !== '' ? fileName : str('preview_music')));
    return { text, mediaKind: 'audio' };
  }
  return { text: formatPreview(lastMessage), mediaKind: '' };
}

function stringInt64(value: Object | undefined): string {
  if (typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number') {
    return `${value}`;
  }
  return '0';
}

function senderKey(senderType: string, senderId: number): string {
  return `${senderType}:${senderId}`;
}

function smallPhotoFile(photo: TdObject | undefined): TdObject | undefined {
  return photo !== undefined ? (photo['small'] as TdObject | undefined) : undefined;
}

function completedFilePath(file: TdObject | undefined): string {
  if (file === undefined) {
    return '';
  }
  const local = file['local'] as TdObject | undefined;
  if (local === undefined ||
    !((local['is_downloading_completed'] as boolean | undefined) ?? false)) {
    return '';
  }
  return (local['path'] as string | undefined) ?? '';
}

function fileId(file: TdObject | undefined): number {
  return file !== undefined ? ((file['id'] as number | undefined) ?? 0) : 0;
}

function cloneRow(row: DirectMessagesTopicRow): DirectMessagesTopicRow {
  return {
    id: row.id,
    revision: row.revision + 1,
    senderType: row.senderType,
    senderId: row.senderId,
    title: row.title,
    initials: row.initials,
    avatarPath: row.avatarPath,
    avatarFileId: row.avatarFileId,
    order: row.order,
    unreadCount: row.unreadCount,
    isMarkedUnread: row.isMarkedUnread,
    lastMessageText: row.lastMessageText,
    lastMessageMediaKind: row.lastMessageMediaKind,
    lastMessageDate: row.lastMessageDate
  };
}

export class DirectMessagesTopicStore {
  private client: TdClient;
  private hubManaged: boolean;
  private chatId: number = 0;
  private rows: Map<number, DirectMessagesTopicRow> = new Map();
  private knownReadInbox: Map<number, number> = new Map();
  private topicPushVersion: Map<number, number> = new Map();
  private topicRefreshGen: Map<number, number> = new Map();
  private resetGen: number = 0;
  private listeners: TopicListener[] = [];
  private uiUnsubs: Array<() => void> = [];
  private topicUnsub: (() => void) | null = null;
  private identityRequested: Set<string> = new Set();
  private avatarRequested: Set<number> = new Set();
  private avatarTargets: Map<number, string[]> = new Map();
  private active: boolean = false;
  private loading: boolean = false;
  private hasLoadedOnce: boolean = false;
  private initialPageLoaded: boolean = false;
  private allLoaded: boolean = false;
  private loadMoreError: boolean = false;
  private adminRevoked: boolean = false;
  private state: string = 'loading'; // loading | ready | error

  constructor(client: TdClient, hubManaged: boolean = false) {
    this.client = client;
    this.hubManaged = hubManaged;
  }

  initPassive(chatId: number): void {
    if (chatId === 0) {
      return;
    }
    if (this.chatId === 0) {
      this.chatId = chatId;
    }
  }

  private currentMeta(): DirectMessagesLoadMeta {
    return {
      state: this.state,
      loadingMore: this.loading && !this.adminRevoked && (this.rows.size > 0 || this.hasLoadedOnce),
      allLoaded: this.allLoaded,
      loadMoreError: this.loadMoreError,
      revoked: this.adminRevoked
    };
  }

  subscribe(listener: TopicListener): () => void {
    this.listeners = [...this.listeners, listener];
    listener(this.snapshot(), this.state, this.currentMeta());
    return (): void => {
      this.listeners = this.listeners.filter((item: TopicListener): boolean => item !== listener);
    };
  }

  open(chatId: number): void {
    if (chatId === 0) {
      this.state = 'error';
      this.loadMoreError = false;
      this.notify();
      return;
    }
    if (this.chatId !== chatId) {
      this.reset(chatId);
    }
    this.adminRevoked = false;
    if (!this.active) {
      this.active = true;
      this.subscribeUiUpdates();
    }
    if (!this.hubManaged && this.topicUnsub === null) {
      this.subscribeTopicUpdates();
    }
    for (const row of this.rows.values()) {
      this.ensureIdentity(row.senderType, row.senderId);
      if (row.avatarFileId > 0 && row.avatarPath === '') {
        this.requestAvatar(row.avatarFileId, senderKey(row.senderType, row.senderId));
      }
    }
    if (this.rows.size > 0 && !this.initialPageLoaded && !this.allLoaded) {
      this.state = 'ready';
      this.notify();
      this.loadMore();
    } else if (this.rows.size > 0 || this.allLoaded) {
      this.state = 'ready';
      this.notify();
    } else {
      this.loadMore();
    }
  }

  retryInitial(): void {
    if (this.chatId === 0) {
      return;
    }
    this.adminRevoked = false;
    if (!this.active) {
      this.active = true;
      this.subscribeUiUpdates();
    }
    if (!this.hubManaged && this.topicUnsub === null) {
      this.subscribeTopicUpdates();
    }
    this.allLoaded = false;
    this.loadMoreError = false;
    this.hasLoadedOnce = false;
    this.initialPageLoaded = false;
    this.state = 'loading';
    this.loadMore();
  }

  detachUi(): void {
    this.active = false;
    for (const unsubscribe of this.uiUnsubs) {
      unsubscribe();
    }
    this.uiUnsubs = [];
    if (!this.hubManaged && this.topicUnsub !== null) {
      this.topicUnsub();
      this.topicUnsub = null;
    }
  }

  close(): void {
    this.detachUi();
    if (this.topicUnsub !== null) {
      this.topicUnsub();
      this.topicUnsub = null;
    }
  }

  markAdminRevoked(): void {
    this.adminRevoked = true;
    this.resetGen++;
    this.rows.clear();
    this.knownReadInbox.clear();
    this.topicPushVersion.clear();
    this.topicRefreshGen.clear();
    this.identityRequested.clear();
    this.avatarRequested.clear();
    this.avatarTargets.clear();
    this.loading = false;
    this.loadMoreError = false;
    this.allLoaded = true;
    this.state = 'error';
    this.notify();
    this.close();
  }

  ingestPushTopic(topic: TdObject): void {
    if (((topic['chat_id'] as number | undefined) ?? 0) !== this.chatId) {
      return;
    }
    const id = (topic['id'] as number | undefined) ?? 0;
    if (id === 0) {
      return;
    }
    const prevVer = this.topicPushVersion.get(id) ?? 0;
    this.topicPushVersion.set(id, prevVer + 1);
    this.applyTopic(topic, this.active);
  }

  loadMore(isEmptyProbe: boolean = false): void {
    if (!this.active || this.loading || this.allLoaded || this.chatId === 0 || this.adminRevoked) {
      return;
    }
    this.loadMoreError = false;
    this.loading = true;
    if (this.rows.size === 0 && !this.hasLoadedOnce) {
      this.state = 'loading';
    }
    this.notify();
    const requestedChatId = this.chatId;
    const requestedResetGen = this.resetGen;
    const beforeCount = this.rows.size;
    const request: TdRequest = { '@type': 'loadDirectMessagesChatTopics' };
    request['chat_id'] = this.chatId;
    request['limit'] = TOPIC_PAGE_SIZE;
    this.client.send(request).then((): void => {
      if (requestedChatId !== this.chatId || requestedResetGen !== this.resetGen) {
        return;
      }
      this.loading = false;
      this.loadMoreError = false;
      this.hasLoadedOnce = true;
      this.initialPageLoaded = true;
      if (!this.active || this.adminRevoked) {
        return;
      }
      if (beforeCount === 0 && this.rows.size === 0 && !this.allLoaded && !isEmptyProbe) {
        this.loadMore(true);
        return;
      }
      this.state = 'ready';
      this.notify();
    }).catch((error: TdError): void => {
      if (requestedChatId !== this.chatId || requestedResetGen !== this.resetGen) {
        return;
      }
      this.loading = false;
      if (!this.active || this.adminRevoked) {
        return;
      }
      if (error.code === 404) {
        this.allLoaded = true;
        this.loadMoreError = false;
        this.hasLoadedOnce = true;
        this.initialPageLoaded = true;
        this.state = 'ready';
      } else if (this.rows.size > 0 || this.hasLoadedOnce) {
        this.state = 'ready';
        this.loadMoreError = true;
        logE(`DirectMessagesTopicStore.loadMore failed: ${error.message}`);
      } else {
        this.state = 'error';
        this.loadMoreError = false;
        logE(`DirectMessagesTopicStore.load failed: ${error.message}`);
      }
      this.notify();
    });
  }

  refreshVisible(openedTopicId: number, visibleIds: number[]): Promise<void> {
    if (!this.active || this.chatId === 0 || this.adminRevoked) {
      return Promise.resolve();
    }
    const seen: Set<number> = new Set<number>();
    const targets: number[] = [];
    if (openedTopicId !== 0) {
      seen.add(openedTopicId);
      targets.push(openedTopicId);
    }
    for (let i = 0; i < visibleIds.length && targets.length < MAX_RETURN_REFRESH_TOPICS; i++) {
      const id = visibleIds[i];
      if (id !== 0 && !seen.has(id)) {
        seen.add(id);
        targets.push(id);
      }
    }
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < targets.length; i++) {
      tasks.push(this.refreshTopic(targets[i]));
    }
    return Promise.all(tasks).then((): void => {});
  }

  refreshTopic(topicId: number): Promise<void> {
    if (!this.active || topicId === 0 || this.chatId === 0 || this.adminRevoked) {
      return Promise.resolve();
    }
    const requestedChatId = this.chatId;
    const requestedResetGen = this.resetGen;
    const pushVersion = this.topicPushVersion.get(topicId) ?? 0;
    const refreshGen = (this.topicRefreshGen.get(topicId) ?? 0) + 1;
    this.topicRefreshGen.set(topicId, refreshGen);
    const request: TdRequest = { '@type': 'getDirectMessagesChatTopic' };
    request['chat_id'] = this.chatId;
    request['topic_id'] = topicId;
    return this.client.send(request).then((topic: TdObject): void => {
      if (!this.active || this.adminRevoked ||
        requestedChatId !== this.chatId ||
        requestedResetGen !== this.resetGen ||
        (this.topicRefreshGen.get(topicId) ?? 0) !== refreshGen ||
        (this.topicPushVersion.get(topicId) ?? 0) !== pushVersion) {
        return;
      }
      this.applyTopic(topic, true);
    }).catch((error: TdError): void => {
      if (error.code !== 404) {
        logE(`DirectMessagesTopicStore.refresh(${topicId}) failed: ${error.message}`);
      }
    });
  }

  private reset(chatId: number): void {
    this.close();
    this.resetGen++;
    this.chatId = chatId;
    this.rows.clear();
    this.knownReadInbox.clear();
    this.topicPushVersion.clear();
    this.topicRefreshGen.clear();
    this.identityRequested.clear();
    this.avatarRequested.clear();
    this.avatarTargets.clear();
    this.loading = false;
    this.hasLoadedOnce = false;
    this.initialPageLoaded = false;
    this.allLoaded = false;
    this.loadMoreError = false;
    this.adminRevoked = false;
    this.state = 'loading';
  }

  private subscribeTopicUpdates(): void {
    this.topicUnsub = this.client.onUpdate('updateDirectMessagesChatTopic',
      (update: TdObject): void => {
        const topic = update['topic'] as TdObject | undefined;
        if (topic !== undefined) {
          this.ingestPushTopic(topic);
        }
      });
  }

  private subscribeUiUpdates(): void {
    this.uiUnsubs.push(this.client.onUpdate('updateUser', (update: TdObject): void => {
      const user = update['user'] as TdObject | undefined;
      if (user !== undefined) {
        this.applyUser(user);
      }
    }));
    this.uiUnsubs.push(this.client.onUpdate('updateNewChat', (update: TdObject): void => {
      const chat = update['chat'] as TdObject | undefined;
      if (chat !== undefined) {
        this.applyChat(chat);
      }
    }));
    this.uiUnsubs.push(this.client.onUpdate('updateChatTitle',
      (update: TdObject): void => this.applyChatTitle(update)));
    this.uiUnsubs.push(this.client.onUpdate('updateChatPhoto',
      (update: TdObject): void => this.applyChatPhoto(update)));
    this.uiUnsubs.push(this.client.onUpdate('updateFile', (update: TdObject): void => {
      const file = update['file'] as TdObject | undefined;
      if (file !== undefined) {
        this.applyFile(file);
      }
    }));
  }

  private applyTopic(topic: TdObject, resolveAndNotify: boolean = true): void {
    if (((topic['chat_id'] as number | undefined) ?? 0) !== this.chatId) {
      return;
    }
    const id = (topic['id'] as number | undefined) ?? 0;
    if (id === 0) {
      return;
    }
    const order = stringInt64(topic['order']);
    if (order === '0') {
      const prevRemoved = this.rows.get(id);
      if (this.rows.delete(id)) {
        if (prevRemoved !== undefined) {
          this.cleanupSenderIfUnused(senderKey(prevRemoved.senderType, prevRemoved.senderId));
        }
        if (resolveAndNotify) {
          this.notify();
        }
      }
      return;
    }
    const sender = topic['sender_id'] as TdObject | undefined;
    const senderObjectType = (sender?.['@type'] as string | undefined) ?? '';
    const senderType = senderObjectType === 'messageSenderChat' ? 'chat' : 'user';
    const senderId = senderType === 'chat'
      ? ((sender?.['chat_id'] as number | undefined) ?? 0)
      : ((sender?.['user_id'] as number | undefined) ?? 0);
    const previous = this.rows.get(id);
    const lastMessage = topic['last_message'] as TdObject | undefined;
    const lastMessageId: number = lastMessage !== undefined
      ? ((lastMessage['id'] as number | undefined) ?? 0) : 0;
    const reportedReadInbox: number = (topic['last_read_inbox_message_id'] as number | undefined) ?? 0;
    const prevReadInbox: number = this.knownReadInbox.get(id) ?? 0;
    const effectiveReadInbox: number = Math.max(prevReadInbox, reportedReadInbox);
    if (effectiveReadInbox > prevReadInbox) {
      this.knownReadInbox.set(id, effectiveReadInbox);
    }
    const rawUnread: number = (topic['unread_count'] as number | undefined) ?? 0;
    const effectiveUnreadCount: number = (lastMessageId > 0 && effectiveReadInbox >= lastMessageId)
      ? 0 : Math.max(0, rawUnread);
    const fallbackTitle = senderType === 'chat'
      ? str('chat_header_kind_channel') : str('chat_header_kind_user');
    const preview = extractTopicPreview(lastMessage);
    const sameSender = previous !== undefined &&
      previous.senderType === senderType && previous.senderId === senderId;
    const row: DirectMessagesTopicRow = {
      id: id,
      revision: previous !== undefined ? previous.revision + 1 : 0,
      senderType: senderType,
      senderId: senderId,
      title: sameSender ? previous.title : fallbackTitle,
      initials: sameSender ? previous.initials : computeInitials(fallbackTitle),
      avatarPath: sameSender ? previous.avatarPath : '',
      avatarFileId: sameSender ? previous.avatarFileId : 0,
      order: order,
      unreadCount: effectiveUnreadCount,
      isMarkedUnread: (topic['is_marked_as_unread'] as boolean | undefined) ?? false,
      lastMessageText: preview.text,
      lastMessageMediaKind: preview.mediaKind,
      lastMessageDate: lastMessage !== undefined
        ? ((lastMessage['date'] as number | undefined) ?? 0) : 0
    };
    this.rows.set(id, row);
    if (previous !== undefined && !sameSender) {
      this.cleanupSenderIfUnused(senderKey(previous.senderType, previous.senderId));
    }
    this.hasLoadedOnce = true;
    this.state = 'ready';
    if (resolveAndNotify) {
      this.ensureIdentity(senderType, senderId);
      this.notify();
    }
  }

  private ensureIdentity(type: string, id: number): void {
    if (type === 'chat' ? id === 0 : id <= 0) {
      return;
    }
    const key = senderKey(type, id);
    if (this.identityRequested.has(key)) {
      return;
    }
    this.identityRequested.add(key);
    const reqResetGen = this.resetGen;
    const request: TdRequest = { '@type': type === 'chat' ? 'getChat' : 'getUser' };
    request[type === 'chat' ? 'chat_id' : 'user_id'] = id;
    this.client.send(request).then((identity: TdObject): void => {
      if (!this.active || this.adminRevoked || reqResetGen !== this.resetGen) {
        if (!this.active && !this.adminRevoked && reqResetGen === this.resetGen) {
          this.identityRequested.delete(key);
        }
        return;
      }
      if (type === 'chat') {
        this.applyChat(identity);
      } else {
        this.applyUser(identity);
      }
    }).catch((error: TdError): void => {
      if (reqResetGen === this.resetGen) {
        this.identityRequested.delete(key);
      }
      logE(`DirectMessagesTopicStore.${request['@type']}(${id}) failed: ${error.message}`);
    });
  }

  private applyUser(user: TdObject): void {
    const id = (user['id'] as number | undefined) ?? 0;
    if (id <= 0) {
      return;
    }
    const first = (user['first_name'] as string | undefined) ?? '';
    const last = (user['last_name'] as string | undefined) ?? '';
    const title = `${first} ${last}`.trim();
    const photo = user['profile_photo'] as TdObject | undefined;
    this.applyIdentity('user', id, title, smallPhotoFile(photo));
  }

  private applyChat(chat: TdObject): void {
    const id = (chat['id'] as number | undefined) ?? 0;
    if (id === 0) {
      return;
    }
    this.applyIdentity('chat', id, (chat['title'] as string | undefined) ?? '',
      smallPhotoFile(chat['photo'] as TdObject | undefined));
  }

  private applyChatTitle(update: TdObject): void {
    const id = (update['chat_id'] as number | undefined) ?? 0;
    const title = (update['title'] as string | undefined) ?? '';
    if (id !== 0 && title !== '') {
      this.applyIdentity('chat', id, title, undefined, false);
    }
  }

  private applyChatPhoto(update: TdObject): void {
    const id = (update['chat_id'] as number | undefined) ?? 0;
    if (id !== 0) {
      this.applyIdentity('chat', id, '',
        smallPhotoFile(update['photo'] as TdObject | undefined), true);
    }
  }

  private removeAvatarTarget(targetFileId: number, key: string): void {
    const current = this.avatarTargets.get(targetFileId);
    if (current === undefined) {
      return;
    }
    const filtered = current.filter((item: string): boolean => item !== key);
    if (filtered.length === 0) {
      this.avatarTargets.delete(targetFileId);
      this.avatarRequested.delete(targetFileId);
    } else if (filtered.length !== current.length) {
      this.avatarTargets.set(targetFileId, filtered);
    }
  }

  private cleanupSenderIfUnused(key: string): void {
    for (const row of this.rows.values()) {
      if (senderKey(row.senderType, row.senderId) === key) {
        return;
      }
    }
    const ids = Array.from(this.avatarTargets.keys());
    for (let i = 0; i < ids.length; i++) {
      this.removeAvatarTarget(ids[i], key);
    }
  }

  private applyIdentity(type: string, id: number, title: string,
    file: TdObject | undefined, replacePhoto: boolean = true): void {
    const key = senderKey(type, id);
    const resolvedPath = completedFilePath(file);
    const resolvedFileId = fileId(file);
    let matched = false;
    let changed = false;
    for (const row of this.rows.values()) {
      if (senderKey(row.senderType, row.senderId) !== key) {
        continue;
      }
      matched = true;
      const next = cloneRow(row);
      if (title !== '') {
        next.title = title;
        next.initials = computeInitials(title);
      }
      if (replacePhoto) {
        if (row.avatarFileId > 0 && row.avatarFileId !== resolvedFileId) {
          this.removeAvatarTarget(row.avatarFileId, key);
        }
        next.avatarFileId = resolvedFileId;
        if (resolvedFileId > 0 && resolvedFileId === row.avatarFileId &&
          resolvedPath === '' && row.avatarPath !== '') {
          next.avatarPath = row.avatarPath;
        } else {
          next.avatarPath = resolvedPath;
        }
      }
      this.rows.set(next.id, next);
      changed = true;
    }
    if (matched && replacePhoto && resolvedFileId > 0 && resolvedPath === '') {
      this.requestAvatar(resolvedFileId, key);
    }
    if (changed) {
      this.notify();
    }
  }

  private requestAvatar(id: number, targetKey: string): void {
    const current = this.avatarTargets.get(id) ?? [];
    if (current.indexOf(targetKey) < 0) {
      this.avatarTargets.set(id, [...current, targetKey]);
    }
    if (this.avatarRequested.has(id)) {
      return;
    }
    this.avatarRequested.add(id);
    const reqResetGen = this.resetGen;
    const request: TdRequest = { '@type': 'downloadFile' };
    request['file_id'] = id;
    request['priority'] = AVATAR_PRIORITY;
    this.client.send(request).then((file: TdObject): void => {
      if (this.active && !this.adminRevoked && reqResetGen === this.resetGen) {
        this.applyFile(file);
      } else if (!this.active && !this.adminRevoked && reqResetGen === this.resetGen) {
        this.avatarRequested.delete(id);
      }
    }).catch((error: TdError): void => {
      if (reqResetGen === this.resetGen) {
        this.avatarRequested.delete(id);
      }
      logE(`DirectMessagesTopicStore.downloadFile(${id}) failed: ${error.message}`);
    });
  }

  private applyFile(file: TdObject): void {
    const id = fileId(file);
    const path = completedFilePath(file);
    if (id <= 0 || path === '') {
      return;
    }
    const targets = this.avatarTargets.get(id) ?? [];
    if (targets.length === 0) {
      return;
    }
    let changed = false;
    for (const row of this.rows.values()) {
      if (targets.indexOf(senderKey(row.senderType, row.senderId)) < 0 ||
        row.avatarFileId !== id || row.avatarPath === path) {
        continue;
      }
      const next = cloneRow(row);
      next.avatarPath = path;
      next.avatarFileId = id;
      this.rows.set(next.id, next);
      changed = true;
    }
    if (changed) {
      this.notify();
    }
  }

  private snapshot(): DirectMessagesTopicRow[] {
    return Array.from(this.rows.values()).sort(
      (left: DirectMessagesTopicRow, right: DirectMessagesTopicRow): number =>
        compareOrderDesc(left.order, right.order));
  }

  private notify(): void {
    const rows = this.snapshot();
    const meta = this.currentMeta();
    for (const listener of this.listeners) {
      listener(rows, this.state, meta);
    }
  }
}

export class DirectMessagesTopicHub {
  private client: TdClient;
  private stores: Map<number, DirectMessagesTopicStore> = new Map();
  private supergroupToChat: Map<number, number> = new Map();
  private unsubs: Array<() => void> = [];

  constructor(client: TdClient) {
    this.client = client;
    this.unsubs.push(client.onUpdate('updateDirectMessagesChatTopic',
      (update: TdObject): void => {
        const topic = update['topic'] as TdObject | undefined;
        if (topic === undefined) {
          return;
        }
        const chatId = (topic['chat_id'] as number | undefined) ?? 0;
        if (chatId === 0) {
          return;
        }
        this.getStore(chatId).ingestPushTopic(topic);
      }));
    this.unsubs.push(client.onUpdate('updateNewChat', (update: TdObject): void => {
      const chat = update['chat'] as TdObject | undefined;
      if (chat === undefined) {
        return;
      }
      const chatId = (chat['id'] as number | undefined) ?? 0;
      const type = chat['type'] as TdObject | undefined;
      if (chatId !== 0 && type?.['@type'] === 'chatTypeSupergroup') {
        const sgId = (type['supergroup_id'] as number | undefined) ?? 0;
        if (sgId > 0) {
          this.supergroupToChat.set(sgId, chatId);
        }
      }
    }));
    this.unsubs.push(client.onUpdate('updateSupergroup', (update: TdObject): void => {
      const sg = update['supergroup'] as TdObject | undefined;
      if (sg === undefined) {
        return;
      }
      const sgId = (sg['id'] as number | undefined) ?? 0;
      if (sgId <= 0) {
        return;
      }
      const isAdminDm = (sg['is_administered_direct_messages_group'] as boolean | undefined) ?? false;
      if (!isAdminDm) {
        const chatId = this.supergroupToChat.get(sgId);
        if (chatId !== undefined) {
          const existing = this.stores.get(chatId);
          if (existing !== undefined) {
            this.stores.delete(chatId);
            existing.markAdminRevoked();
          }
        }
      }
    }));
  }

  registerSupergroup(chatId: number, supergroupId: number): void {
    if (chatId !== 0 && supergroupId > 0) {
      this.supergroupToChat.set(supergroupId, chatId);
    }
  }

  getStore(chatId: number): DirectMessagesTopicStore {
    let store = this.stores.get(chatId);
    if (store === undefined) {
      store = new DirectMessagesTopicStore(this.client, true);
      store.initPassive(chatId);
      this.stores.set(chatId, store);
    }
    return store;
  }

  clearAll(): void {
    for (const store of this.stores.values()) {
      store.close();
    }
    this.stores.clear();
    this.supergroupToChat.clear();
  }

  dispose(): void {
    this.clearAll();
    for (const unsubscribe of this.unsubs) {
      unsubscribe();
    }
    this.unsubs = [];
  }
}
