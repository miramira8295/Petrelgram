import { TdClient } from '../tdkit/TdClient';
import { getChatStore } from '../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { ChatEntry } from './ChatEntry';
import { ChatStore } from './ChatStore';
import { lastMessageSendStateFrom } from './ChatEntry';
import { formatPreview, previewThumbOf } from '../util/formatPreview';
import {
  FilteredHistoryAnalysis, FilteredHistoryItem, analyzeFilteredChatHistory, computeFilteredUnreadCount
} from '../util/chatFilterState';
import {
  ForumParentUnreadDecision, ForumTopicRow, applyLocalTopicRead, applyTopicCustomEmoji, applyTopicInfoUpdate,
  applyTopicUpdate, decideForumParentUnread, forumTopicsHasMore, parseForumTopic, reconcileTopicRowWithReadWatermark,
  replaceForumTopicRow, sortTopicRows, topicIdOfMessage
} from '../util/forumTopicModel';
import {
  claimForumChatHistorySync, knownForumTopicRead, noteForumTopicRead, rollbackForumChatHistorySync,
  subscribeForumTopicRead
} from '../util/forumReadWatermark';
import { SOURCE_CHAT_HISTORY, SOURCE_FORUM_TOPIC } from '../util/viewMessageSource';
import { str } from '../util/strings';
import { logE } from '../util/log';

const PARTIAL_READ_REFRESH_MS: number = 600;
const NEW_MESSAGE_REFRESH_MS: number = 350;
const TOPIC_FILTER_PROBE_LIMIT: number = 20;

interface TopicNormalPreview {
  messageId: number;
  text: string;
  senderName: string;
  thumb: string;
  date: number;
  sendState: string;
}

interface TopicUnreadDeduction {
  blockedCount: number;
  normalCount: number;
}

function staticEmojiFileOf(sticker: TdObject): TdObject | undefined {
  const thumb = sticker['thumbnail'] as TdObject | undefined;
  if (thumb !== undefined) {
    const thumbFmt = thumb['format'] as TdObject | undefined;
    const fmtType: string = thumbFmt !== undefined ? ((thumbFmt['@type'] as string | undefined) ?? '') : '';
    if (fmtType === 'thumbnailFormatWebp' || fmtType === 'thumbnailFormatPng' ||
        fmtType === 'thumbnailFormatJpeg' || fmtType === 'thumbnailFormatGif') {
      return thumb['file'] as TdObject | undefined;
    }
  }
  const format = sticker['format'] as TdObject | undefined;
  const formatName: string = format !== undefined ? ((format['@type'] as string | undefined) ?? '') : '';
  if (formatName === 'stickerFormatWebp') {
    return sticker['sticker'] as TdObject | undefined;
  }
  return undefined;
}

function completedLocalPath(file: TdObject | undefined): string {
  const local = file !== undefined ? (file['local'] as TdObject | undefined) : undefined;
  if (local === undefined || !((local['is_downloading_completed'] as boolean | undefined) ?? false)) {
    return '';
  }
  return (local['path'] as string | undefined) ?? '';
}

function customEmojiIdFromSticker(sticker: TdObject, fallback: string): string {
  const fullType = sticker['full_type'] as TdObject | undefined;
  const raw = (fullType !== undefined ? fullType['custom_emoji_id'] : undefined) ?? sticker['custom_emoji_id'];
  const id: string = raw !== undefined && raw !== null ? `${raw}`.trim() : '';
  return id !== '' && id !== '0' ? id : fallback;
}

interface CachedTopicCustomEmoji {
  path: string;
  emoji: string;
}

const MAX_TOPIC_EMOJI_CACHE: number = 512;
const topicCustomEmojiCache: Map<string, CachedTopicCustomEmoji> = new Map<string, CachedTopicCustomEmoji>();
let topicEmojiCacheEpoch: number = 0;
type TopicEmojiCacheClearListener = () => void;
const topicEmojiCacheClearListeners: Set<TopicEmojiCacheClearListener> = new Set<TopicEmojiCacheClearListener>();

function stripTopicRowEmojiPaths(rows: ForumTopicRow[]): ForumTopicRow[] {
  let changed: boolean = false;
  const next: ForumTopicRow[] = rows.map((row: ForumTopicRow): ForumTopicRow => {
    if ((row.iconCustomEmojiPath ?? '') === '') {
      return row;
    }
    changed = true;
    return {
      threadId: row.threadId,
      name: row.name,
      iconColor: row.iconColor,
      iconCustomEmojiId: row.iconCustomEmojiId ?? '',
      iconCustomEmojiPath: '',
      iconEmoji: row.iconEmoji ?? '',
      isGeneral: row.isGeneral,
      isClosed: row.isClosed,
      isPinned: row.isPinned,
      isHidden: row.isHidden ?? false,
      unreadCount: row.unreadCount,
      lastMessageText: row.lastMessageText,
      lastMessageDate: row.lastMessageDate ?? 0,
      lastMessageId: row.lastMessageId ?? 0,
      lastReadInboxId: row.lastReadInboxId ?? 0,
      lastReadOutboxId: row.lastReadOutboxId ?? 0,
      lastMessageSendState: row.lastMessageSendState ?? 'none',
      lastSenderName: row.lastSenderName ?? '',
      lastMessageThumb: row.lastMessageThumb ?? '',
      isMuted: row.isMuted ?? false
    };
  });
  return changed ? next : rows;
}

function rememberTopicCustomEmoji(customEmojiId: string, path: string, emoji: string): void {
  if (customEmojiId === '' || customEmojiId === '0') {
    return;
  }
  const prev: CachedTopicCustomEmoji | undefined = topicCustomEmojiCache.get(customEmojiId);
  const nextPath: string = path !== '' ? path : (prev !== undefined ? prev.path : '');
  const nextEmoji: string = emoji !== '' ? emoji : (prev !== undefined ? prev.emoji : '');
  if (nextPath === '' && nextEmoji === '') {
    return;
  }
  if (prev === undefined && topicCustomEmojiCache.size >= MAX_TOPIC_EMOJI_CACHE) {
    for (const oldestKey of topicCustomEmojiCache.keys()) {
      topicCustomEmojiCache.delete(oldestKey);
      break;
    }
  }
  topicCustomEmojiCache.set(customEmojiId, { path: nextPath, emoji: nextEmoji });
}

function hydrateTopicCustomEmoji(
  row: ForumTopicRow, prevByThread?: Map<number, ForumTopicRow>
): ForumTopicRow {
  const ceId: string = row.iconCustomEmojiId ?? '';
  if (ceId === '' || ceId === '0') {
    return row;
  }
  let path: string = row.iconCustomEmojiPath ?? '';
  let emoji: string = row.iconEmoji ?? '';
  if (path === '' || emoji === '') {
    const prevRow: ForumTopicRow | undefined = prevByThread !== undefined
      ? prevByThread.get(row.threadId) : undefined;
    if (prevRow !== undefined && (prevRow.iconCustomEmojiId ?? '') === ceId) {
      if (path === '') {
        path = prevRow.iconCustomEmojiPath ?? '';
      }
      if (emoji === '') {
        emoji = prevRow.iconEmoji ?? '';
      }
    }
  }
  if (path === '' || emoji === '') {
    const cached: CachedTopicCustomEmoji | undefined = topicCustomEmojiCache.get(ceId);
    if (cached !== undefined) {
      if (path === '') {
        path = cached.path;
      }
      if (emoji === '') {
        emoji = cached.emoji;
      }
    }
  }
  if (path !== '') {
    row.iconCustomEmojiPath = path;
  }
  if (emoji !== '') {
    row.iconEmoji = emoji;
  }
  return row;
}

export function clearTopicCustomEmojiCache(): void {
  topicCustomEmojiCache.clear();
  topicEmojiCacheEpoch++;
  topicEmojiCacheClearListeners.forEach((listener: TopicEmojiCacheClearListener): void => {
    listener();
  });
}

// 一个论坛群的话题列表（2026-09-16）。
//
// 【为什么要有它】话题原来只有一个消费者——话题列表页，数据和订阅都长在页面里。
// 现在聊天详情页顶栏也要一条话题横条，两个页面互不相干（列表页是独立
// NavDestination，横条在 ChatPage 里），不能再把数据留在某一个页面里。
//
// 【为什么不做成进程级共用实例】本仓没有"按 id 取 store"的先例：Globals 里全是无参
// 单例，而 ChatProfileStore 这类按会话的 store 一律**谁用谁 new、谁 close**，没有引用
// 计数。共用实例会凭空引入"谁负责关"的新问题，所以这里照惯例走。两处真正需要共用的
// 是**排序与解析**，那已经在 util/forumTopicModel 里（纯函数、有单测），共用实例并非必需。
// 代价只是同时开着两个页面时各发一次 getForumTopics，与 ChatProfileStore 现状一致。
//
// 【chatId 为什么不进构造器】顶栏的 titleBar builder 有一条硬约束：**绝不能在里面现场
// new 对象**，否则引用每帧都变、子组件白刷（ChatPage.chatTitleBarBottom 的注释记着这笔
// 帧 trace 的账）。所以 ChatPage 必须在字段初始化器里 new 一次、引用恒定；而它的 chatId
// 要到 applyRouteParams 才确定。于是构造器只收 client，会话由 open(chatId) 交代，
// 换会话时内部先退订再重订。

export type ForumTopicsListener = () => void;

export class ForumTopicsStore {
  private client: TdClient;
  private chatId: number = 0;
  private query: string = '';
  private rows: ForumTopicRow[] = [];
  // loading | ready | error —— 与话题列表页原来的 loadState 取值一致。
  private state: string = 'loading';
  private listeners: ForumTopicsListener[] = [];
  private unsubs: Array<() => void> = [];
  private topicRefreshTimers: Map<number, number> = new Map<number, number>();
  private topicRefreshInFlight: Set<number> = new Set<number>();
  private topicNormalPreviews: Map<number, TopicNormalPreview> = new Map<number, TopicNormalPreview>();
  private topicFilterProbeSig: Map<number, string> = new Map<number, string>();
  private topicFilterProbing: Set<number> = new Set<number>();
  private topicSilentReadSentUpTo: Map<number, number> = new Map<number, number>();
  private topicUnreadDeduct: Map<number, TopicUnreadDeduction> = new Map<number, TopicUnreadDeduction>();
  // 作废在途请求：换会话或关闭之后回来的那一发不能再写进 rows。
  private loadSeq: number = 0;
  private hasMoreTopics: boolean = false;
  private reconcilingReload: boolean = false;
  private emojiCacheEpoch: number = topicEmojiCacheEpoch;

  constructor(client: TdClient) {
    this.client = client;
  }

  getRows(): ForumTopicRow[] {
    return this.rows;
  }

  getState(): string {
    return this.state;
  }

  getChatId(): number {
    return this.chatId;
  }

  getQuery(): string {
    return this.query;
  }

  setQuery(query: string): void {
    const trimmed: string = query.trim();
    if (trimmed === this.query) {
      return;
    }
    this.query = trimmed;
    this.reload();
  }

  subscribe(listener: ForumTopicsListener): () => void {
    this.listeners.push(listener);
    return (): void => {
      this.listeners = this.listeners.filter(
        (l: ForumTopicsListener): boolean => l !== listener);
    };
  }

  // 接上一个会话。**幂等**：同一个 chatId 重复调只会重新拉一次列表，不会把订阅叠两份
  // （话题列表页原来就是靠一个 paramsApplied 守卫防这件事的）。
  open(chatId: number): void {
    if (chatId === this.chatId && this.unsubs.length > 0) {
      this.reload();
      return;
    }
    this.unsubscribe();
    this.chatId = chatId;
    this.query = '';
    this.rows = [];
    this.state = 'loading';
    this.hasMoreTopics = false;
    this.emojiCacheEpoch = topicEmojiCacheEpoch;
    this.topicNormalPreviews.clear();
    this.topicFilterProbeSig.clear();
    this.topicFilterProbing.clear();
    this.topicSilentReadSentUpTo.clear();
    this.topicUnreadDeduct.clear();
    if (chatId === 0) {
      this.state = 'error';
      this.notify();
      return;
    }
    // 实时刷新：名称/关闭状态（updateForumTopicInfo）与置顶（updateForumTopic）。
    // 判据与就地改行都在 util/forumTopicModel，两个消费者共用同一套。
    this.unsubs.push(this.client.onUpdate('updateForumTopicInfo', (u: TdObject): void => {
      const info = u['info'] as TdObject | undefined;
      const chatId: number = info !== undefined ? ((info['chat_id'] as number | undefined) ?? 0) : 0;
      if (chatId !== this.chatId) {
        return;
      }
      const topicId: number = info !== undefined ? ((info['forum_topic_id'] as number | undefined) ?? 0) : 0;
      const exists: boolean = this.rows.some((row: ForumTopicRow): boolean => row.threadId === topicId);
      if (!exists && topicId > 0) {
        // 新建的 Bot 话题（或 Bot/其他端刚创建的话题）尚未在当前列表中：补拉一次列表。
        this.reload();
        return;
      }
      const prevEmojiId: string = this.rows.find(
        (row: ForumTopicRow): boolean => row.threadId === topicId)?.iconCustomEmojiId ?? '';
      let nextRows: ForumTopicRow[] = applyTopicInfoUpdate(this.rows, this.chatId, u);
      const nextEmojiId: string = nextRows.find(
        (row: ForumTopicRow): boolean => row.threadId === topicId)?.iconCustomEmojiId ?? '';
      let hasCachedPath: boolean = false;
      if (nextEmojiId !== '' && nextEmojiId !== prevEmojiId) {
        const cached: CachedTopicCustomEmoji | undefined = topicCustomEmojiCache.get(nextEmojiId);
        if (cached !== undefined) {
          hasCachedPath = cached.path !== '';
          nextRows = applyTopicCustomEmoji(nextRows, nextEmojiId, cached.path, cached.emoji);
        }
      }
      this.applyUpdate(nextRows);
      if (nextEmojiId !== '' && nextEmojiId !== prevEmojiId && !hasCachedPath) {
        this.resolveTopicCustomEmojis(this.loadSeq, this.chatId);
      }
    }));
    this.unsubs.push(this.client.onUpdate('updateForumTopic', (u: TdObject): void => {
      if (((u['chat_id'] as number | undefined) ?? 0) !== this.chatId) {
        return;
      }
      const topicId: number = (u['forum_topic_id'] as number | undefined) ?? 0;
      const readInbox: number = (u['last_read_inbox_message_id'] as number | undefined) ?? 0;
      const prevRow: ForumTopicRow | undefined = this.rows.find(
        (row: ForumTopicRow): boolean => row.threadId === topicId);
      const prevReadInbox: number = Math.max(
        prevRow !== undefined ? (prevRow.lastReadInboxId ?? 0) : 0,
        knownForumTopicRead(this.chatId, topicId));
      if (readInbox > 0) {
        noteForumTopicRead(this.chatId, topicId, readInbox);
      }
      this.applyUpdate(applyTopicUpdate(this.rows, this.chatId, u));
      // TDLib 的 updateForumTopic 不含 unread_count，且每次 getForumTopic/getForumTopics
      // 都会无条件回声推送 updateForumTopic。只在已读水位真正前进且仍未覆盖到最新消息
      // （部分已读）时补查一次单话题精确未读数，彻底避免自激循环。
      if (topicId > 0 && readInbox > prevReadInbox && prevRow !== undefined &&
        (prevRow.lastMessageId ?? 0) > 0 && readInbox < (prevRow.lastMessageId ?? 0) &&
        !this.topicRefreshInFlight.has(topicId)) {
        this.scheduleTopicRefresh(topicId, PARTIAL_READ_REFRESH_MS);
      }
      this.reconcileParentChatUnread();
    }));
    this.unsubs.push(this.client.onUpdate('updateNewMessage', (u: TdObject): void => {
      const msg = u['message'] as TdObject | undefined;
      if (msg === undefined || ((msg['chat_id'] as number | undefined) ?? 0) !== this.chatId) {
        return;
      }
      const topicId: number = topicIdOfMessage(msg);
      if (topicId > 0) {
        this.scheduleTopicRefresh(topicId, NEW_MESSAGE_REFRESH_MS);
      }
    }));
    this.unsubs.push(subscribeForumTopicRead((cid: number, topicId: number, readInboxId: number): void => {
      if (cid !== this.chatId) {
        return;
      }
      const prevRow: ForumTopicRow | undefined = this.rows.find(
        (row: ForumTopicRow): boolean => row.threadId === topicId);
      const prevReadInbox: number = prevRow !== undefined ? (prevRow.lastReadInboxId ?? 0) : 0;
      this.applyUpdate(applyLocalTopicRead(this.rows, topicId, readInboxId));
      if (prevRow !== undefined && readInboxId > prevReadInbox &&
        (prevRow.lastMessageId ?? 0) > 0 && readInboxId < (prevRow.lastMessageId ?? 0) &&
        !this.topicRefreshInFlight.has(topicId)) {
        this.scheduleTopicRefresh(topicId, PARTIAL_READ_REFRESH_MS);
      }
      this.reconcileParentChatUnread();
    }));
    const onEmojiCacheCleared: TopicEmojiCacheClearListener = (): void => {
      this.handleEmojiCacheCleared();
    };
    topicEmojiCacheClearListeners.add(onEmojiCacheCleared);
    this.unsubs.push((): void => {
      topicEmojiCacheClearListeners.delete(onEmojiCacheCleared);
    });
    try {
      const chatStore = getChatStore();
      if (typeof chatStore.subscribeFilterChanges === 'function') {
        this.unsubs.push(chatStore.subscribeFilterChanges((): void => {
          this.topicNormalPreviews.clear();
          this.topicFilterProbeSig.clear();
          this.topicFilterProbing.clear();
          this.topicSilentReadSentUpTo.clear();
          this.topicUnreadDeduct.clear();
          this.reload();
        }));
      }
    } catch (_e) {}
    this.notify();
    this.reload();
  }

  // 从话题内返回时刷新未读数/最后一条（话题列表页 handleShown 的语义）。
  reload(): void {
    if (this.chatId === 0) {
      return;
    }
    const seq: number = ++this.loadSeq;
    const chatId: number = this.chatId;
    const req: TdRequest = { '@type': 'getForumTopics' };
    req['chat_id'] = chatId;
    req['query'] = this.query;
    req['offset_date'] = 0;
    req['offset_message_id'] = 0;
    req['offset_forum_topic_id'] = 0;
    req['limit'] = 100;
    this.client.send(req).then((res: TdObject): void => {
      if (seq !== this.loadSeq || chatId !== this.chatId) {
        return;
      }
      const topics: TdObject[] = (res['topics'] as TdObject[] | undefined) ?? [];
      this.hasMoreTopics = forumTopicsHasMore(res, topics.length);
      const stalePartialTopics: number[] = [];
      const cacheStale: boolean = this.emojiCacheEpoch !== topicEmojiCacheEpoch;
      if (cacheStale) {
        this.emojiCacheEpoch = topicEmojiCacheEpoch;
      }
      const prevByThread: Map<number, ForumTopicRow> = new Map<number, ForumTopicRow>();
      if (!cacheStale) {
        for (const prev of this.rows) {
          prevByThread.set(prev.threadId, prev);
          rememberTopicCustomEmoji(
            prev.iconCustomEmojiId ?? '',
            prev.iconCustomEmojiPath ?? '',
            prev.iconEmoji ?? ''
          );
        }
      }
      this.reconcilingReload = true;
      try {
        this.rows = sortTopicRows(topics
          .map((topic: TdObject): ForumTopicRow => {
            const parsed: ForumTopicRow = this.parse(topic);
            if (parsed.threadId <= 0) {
              return parsed;
            }
            const serverRead: number = parsed.lastReadInboxId ?? 0;
            const knownRead: number = knownForumTopicRead(chatId, parsed.threadId);
            if (serverRead > knownRead) {
              noteForumTopicRead(chatId, parsed.threadId, serverRead);
              return hydrateTopicCustomEmoji(parsed, prevByThread);
            }
            if (knownRead > serverRead) {
              const reconciled: ForumTopicRow = reconcileTopicRowWithReadWatermark(parsed, knownRead);
              if ((reconciled.lastMessageId ?? 0) > 0 && knownRead < (reconciled.lastMessageId ?? 0)) {
                stalePartialTopics.push(parsed.threadId);
              }
              return hydrateTopicCustomEmoji(reconciled, prevByThread);
            }
            return hydrateTopicCustomEmoji(parsed, prevByThread);
          })
          .filter((row: ForumTopicRow): boolean => row.threadId > 0));
      } finally {
        this.reconcilingReload = false;
      }
      this.state = 'ready';
      this.notify();
      this.resolveTopicCustomEmojis(seq, chatId);
      for (const topicId of stalePartialTopics) {
        this.scheduleTopicRefresh(topicId, PARTIAL_READ_REFRESH_MS);
      }
      this.reconcileParentChatUnread();
    }).catch((e: TdError): void => {
      if (seq !== this.loadSeq || chatId !== this.chatId) {
        return;
      }
      logE(`ForumTopicsStore.getForumTopics failed: ${e.message}`);
      this.state = 'error';
      this.notify();
    });
  }

  private scheduleTopicRefresh(topicId: number, delayMs: number): void {
    if (this.chatId === 0 || topicId <= 0 || this.topicRefreshTimers.has(topicId)) {
      return;
    }
    const timer: number = setTimeout((): void => {
      this.topicRefreshTimers.delete(topicId);
      this.refreshSingleTopic(topicId);
    }, delayMs);
    this.topicRefreshTimers.set(topicId, timer);
  }

  private refreshSingleTopic(topicId: number): void {
    if (this.chatId === 0 || topicId <= 0 || this.topicRefreshInFlight.has(topicId)) {
      return;
    }
    const seq: number = this.loadSeq;
    const chatId: number = this.chatId;
    this.topicRefreshInFlight.add(topicId);
    const req: TdRequest = { '@type': 'getForumTopic' };
    req['chat_id'] = chatId;
    req['forum_topic_id'] = topicId;
    this.client.send(req).then((topic: TdObject): void => {
      this.topicRefreshInFlight.delete(topicId);
      if (seq !== this.loadSeq || chatId !== this.chatId) {
        return;
      }
      const parsed: ForumTopicRow = this.parse(topic);
      if (parsed.threadId <= 0) {
        return;
      }
      const serverRead: number = parsed.lastReadInboxId ?? 0;
      const knownRead: number = knownForumTopicRead(chatId, parsed.threadId);
      if (serverRead > knownRead) {
        noteForumTopicRead(chatId, parsed.threadId, serverRead);
      }
      const cacheStale: boolean = this.emojiCacheEpoch !== topicEmojiCacheEpoch;
      if (cacheStale) {
        this.emojiCacheEpoch = topicEmojiCacheEpoch;
        this.rows = stripTopicRowEmojiPaths(this.rows);
      }
      const reconciled: ForumTopicRow = hydrateTopicCustomEmoji(
        reconcileTopicRowWithReadWatermark(parsed, Math.max(serverRead, knownRead))
      );
      const exists: boolean = this.rows.some((row: ForumTopicRow): boolean => row.threadId === reconciled.threadId);
      if (!exists && this.query !== '') {
        return;
      }
      this.rows = replaceForumTopicRow(this.rows, reconciled);
      this.notify();
      if ((reconciled.iconCustomEmojiId ?? '') !== '' && (reconciled.iconCustomEmojiPath ?? '') === '') {
        this.resolveTopicCustomEmojis(seq, chatId);
      }
      this.reconcileParentChatUnread();
    }).catch((_e: TdError): void => {
      this.topicRefreshInFlight.delete(topicId);
    });
  }

  private handleEmojiCacheCleared(): void {
    this.emojiCacheEpoch = topicEmojiCacheEpoch;
    if (this.chatId === 0 || this.rows.length === 0) {
      return;
    }
    const stripped: ForumTopicRow[] = stripTopicRowEmojiPaths(this.rows);
    if (stripped === this.rows) {
      return;
    }
    this.rows = stripped;
    this.notify();
    this.resolveTopicCustomEmojis(this.loadSeq, this.chatId);
  }

  private resolveTopicCustomEmojis(seq: number, chatId: number): void {
    const idSet: Set<string> = new Set();
    for (const row of this.rows) {
      const ceId: string = row.iconCustomEmojiId ?? '';
      const hasPath: boolean = (row.iconCustomEmojiPath ?? '') !== '';
      if (ceId !== '' && ceId !== '0' && !hasPath) {
        idSet.add(ceId);
      }
    }
    const ids: string[] = Array.from(idSet);
    if (ids.length === 0) {
      return;
    }
    const req: TdRequest = { '@type': 'getCustomEmojiStickers' };
    req['custom_emoji_ids'] = ids;
    this.client.send(req, 15000).then((res: TdObject): void => {
      if (seq !== this.loadSeq || chatId !== this.chatId) {
        return;
      }
      const stickers: TdObject[] = (res['stickers'] as TdObject[] | undefined) ?? [];
      let nextRows: ForumTopicRow[] = this.rows;
      stickers.forEach((sticker: TdObject, index: number): void => {
        const id: string = customEmojiIdFromSticker(sticker, index < ids.length ? ids[index] : '');
        if (id === '') {
          return;
        }
        const emoji: string = (sticker['emoji'] as string | undefined) ?? '';
        const fileObj: TdObject | undefined = staticEmojiFileOf(sticker);
        const cachedPath: string = completedLocalPath(fileObj);
        rememberTopicCustomEmoji(id, cachedPath, emoji);
        if (cachedPath !== '' || emoji !== '') {
          nextRows = applyTopicCustomEmoji(nextRows, id, cachedPath, emoji);
        }
        if (cachedPath !== '') {
          return;
        }
        const fileId: number = fileObj !== undefined ? ((fileObj['id'] as number | undefined) ?? 0) : 0;
        if (fileId <= 0) {
          return;
        }
        const dlReq: TdRequest = { '@type': 'downloadFile' };
        dlReq['file_id'] = fileId;
        dlReq['priority'] = 1;
        dlReq['synchronous'] = true;
        this.client.send(dlReq, 20000).then((file: TdObject): void => {
          if (seq !== this.loadSeq || chatId !== this.chatId) {
            return;
          }
          const downloadedPath: string = completedLocalPath(file);
          if (downloadedPath !== '') {
            rememberTopicCustomEmoji(id, downloadedPath, emoji);
            this.applyUpdate(applyTopicCustomEmoji(this.rows, id, downloadedPath, emoji));
          }
        }).catch((): void => {});
      });
      this.applyUpdate(nextRows);
    }).catch((): void => {});
  }

  close(): void {
    this.loadSeq++;
    this.unsubscribe();
    this.listeners = [];
    this.rows = [];
    this.hasMoreTopics = false;
    this.chatId = 0;
    this.query = '';
    this.topicNormalPreviews.clear();
    this.topicFilterProbeSig.clear();
    this.topicFilterProbing.clear();
    this.topicSilentReadSentUpTo.clear();
    this.topicUnreadDeduct.clear();
  }

  private reconcileParentChatUnread(): void {
    if (this.chatId === 0 || this.state !== 'ready' || this.reconcilingReload ||
      this.topicRefreshTimers.size > 0 || this.topicRefreshInFlight.size > 0) {
      return;
    }
    let chatStore: ChatStore | undefined = undefined;
    let entry: ChatEntry | undefined = undefined;
    try {
      chatStore = getChatStore();
      entry = chatStore.entryOf(this.chatId);
    } catch (_e) {
      return;
    }
    if (chatStore === undefined || entry === undefined) {
      return;
    }
    const decision: ForumParentUnreadDecision = decideForumParentUnread({
      query: this.query,
      rows: this.rows,
      hasMoreTopics: this.hasMoreTopics,
      hasPendingTopicRefresh: false,
      chatRawUnreadCount: entry.rawUnreadCount,
      chatUnreadCount: entry.unreadCount,
      chatLastMessageId: entry.lastMessageId,
      chatLastReadInboxId: entry.lastReadInboxId
    });
    if (!decision.covered) {
      return;
    }
    chatStore.calibrateForumUnread(this.chatId, decision.calibratedUnreadCount);
    if (decision.chatHistoryReadThroughId > 0) {
      const targetChatId: number = this.chatId;
      const readThroughId: number = decision.chatHistoryReadThroughId;
      if (!claimForumChatHistorySync(targetChatId, readThroughId)) {
        return;
      }
      const req: TdRequest = { '@type': 'viewMessages' };
      req['chat_id'] = targetChatId;
      req['message_ids'] = [readThroughId];
      req['source'] = { '@type': SOURCE_CHAT_HISTORY } as TdObject;
      req['force_read'] = true;
      this.client.send(req).catch((e: TdError): void => {
        rollbackForumChatHistorySync(targetChatId, readThroughId);
        logE(`ForumTopicsStore.syncChatRead failed: ${e.message}`);
      });
    }
  }

  private parse(topic: TdObject): ForumTopicRow {
    const info = topic['info'] as TdObject | undefined;
    const threadId: number = info !== undefined
      ? ((info['forum_topic_id'] as number | undefined) ?? 0) : 0;
    const last = topic['last_message'] as TdObject | undefined;
    const lastId: number = last !== undefined && last !== null
      ? ((last['id'] as number | undefined) ?? 0) : 0;
    let chatStore: ChatStore | undefined = undefined;
    let senderName: string = '';
    try {
      chatStore = getChatStore();
      senderName = chatStore.senderNameOf(last);
    } catch (_e) {
      senderName = '';
    }
    const filtered: boolean = chatStore !== undefined &&
      typeof chatStore.isMessageFiltered === 'function' &&
      chatStore.isMessageFiltered(this.chatId, last);
    if (!filtered) {
      if (threadId > 0 && last !== undefined && last !== null) {
        this.topicNormalPreviews.set(threadId, {
          messageId: lastId,
          text: formatPreview(last),
          senderName,
          thumb: previewThumbOf(last),
          date: (last['date'] as number | undefined) ?? 0,
          sendState: lastMessageSendStateFrom(
            last, (topic['last_read_outbox_message_id'] as number | undefined) ?? 0, false, 'supergroup')
        });
      }
      return parseForumTopic(
        topic,
        str('ft_topics'),
        formatPreview(last ?? null),
        senderName,
        previewThumbOf(last ?? null)
      );
    }

    const row: ForumTopicRow = parseForumTopic(topic, str('ft_topics'), '', '', '');
    const cached: TopicNormalPreview | undefined = threadId > 0
      ? this.topicNormalPreviews.get(threadId) : undefined;
    if (cached !== undefined && cached.messageId !== lastId) {
      row.lastMessageText = cached.text;
      row.lastSenderName = cached.senderName;
      row.lastMessageThumb = cached.thumb;
      row.lastMessageDate = cached.date;
      row.lastMessageSendState = cached.sendState;
    }
    if (row.unreadCount > 0 && threadId > 0) {
      const silentReadUpTo: number = this.topicSilentReadSentUpTo.get(threadId) ?? 0;
      const deduct: TopicUnreadDeduction | undefined = this.topicUnreadDeduct.get(threadId);
      if (lastId > 0 && silentReadUpTo >= lastId) {
        row.unreadCount = 0;
      } else if (deduct !== undefined && deduct.blockedCount > 0) {
        row.unreadCount = computeFilteredUnreadCount(row.unreadCount, deduct.blockedCount, deduct.normalCount);
      }
    }
    if (threadId > 0) {
      const readInbox: number = row.lastReadInboxId ?? 0;
      const rawUnread: number = (topic['unread_count'] as number | undefined) ?? row.unreadCount;
      const sig: string = `${lastId}:${readInbox}:${rawUnread}`;
      if (this.topicFilterProbeSig.get(threadId) !== sig && !this.topicFilterProbing.has(threadId)) {
        this.probeTopicHistory(threadId, readInbox, rawUnread, sig);
      }
    }
    return row;
  }

  private probeTopicHistory(topicId: number, lastReadInboxId: number, rawUnread: number, sig: string): void {
    const seq: number = this.loadSeq;
    const chatId: number = this.chatId;
    if (chatId === 0 || topicId <= 0 || this.topicFilterProbing.has(topicId)) {
      return;
    }
    this.topicFilterProbing.add(topicId);
    const req: TdRequest = { '@type': 'getForumTopicHistory' };
    req['chat_id'] = chatId;
    req['forum_topic_id'] = topicId;
    req['from_message_id'] = 0;
    req['offset'] = 0;
    req['limit'] = TOPIC_FILTER_PROBE_LIMIT;
    this.client.send(req).then((res: TdObject): void => {
      this.topicFilterProbing.delete(topicId);
      if (seq !== this.loadSeq || chatId !== this.chatId) {
        return;
      }
      let chatStore: ChatStore | undefined = undefined;
      try {
        chatStore = getChatStore();
      } catch (_e) {
        return;
      }
      if (typeof chatStore.isMessageFiltered !== 'function') {
        return;
      }
      const messages: TdObject[] = (res['messages'] as TdObject[] | undefined) ?? [];
      const items: FilteredHistoryItem[] = [];
      for (const msg of messages) {
        items.push({
          id: (msg['id'] as number | undefined) ?? 0,
          isOutgoing: msg['is_outgoing'] === true,
          blocked: chatStore.isMessageFiltered(chatId, msg),
          containsUnreadMention: msg['contains_unread_mention'] === true
        });
      }
      const analysis: FilteredHistoryAnalysis = analyzeFilteredChatHistory(
        items, lastReadInboxId, rawUnread, TOPIC_FILTER_PROBE_LIMIT);
      this.topicFilterProbeSig.set(topicId, sig);
      if (analysis.firstNormalIndex >= 0 && analysis.firstNormalIndex < messages.length) {
        const normalMsg: TdObject = messages[analysis.firstNormalIndex];
        const normalId: number = (normalMsg['id'] as number | undefined) ?? 0;
        const rowNow: ForumTopicRow | undefined = this.rows.find(
          (r: ForumTopicRow): boolean => r.threadId === topicId);
        this.topicNormalPreviews.set(topicId, {
          messageId: normalId,
          text: formatPreview(normalMsg),
          senderName: chatStore.senderNameOf(normalMsg),
          thumb: previewThumbOf(normalMsg),
          date: (normalMsg['date'] as number | undefined) ?? 0,
          sendState: lastMessageSendStateFrom(
            normalMsg, rowNow !== undefined ? (rowNow.lastReadOutboxId ?? 0) : 0, false, 'supergroup')
        });
      }
      if (analysis.canSilentRead && analysis.maxBlockedUnreadId > 0) {
        this.topicUnreadDeduct.set(topicId, {
          blockedCount: analysis.blockedUnreadIds.length,
          normalCount: 0
        });
        const prevSent: number = this.topicSilentReadSentUpTo.get(topicId) ?? 0;
        if (analysis.maxBlockedUnreadId > prevSent) {
          this.topicSilentReadSentUpTo.set(topicId, analysis.maxBlockedUnreadId);
          noteForumTopicRead(chatId, topicId, analysis.maxBlockedUnreadId);
          const messageIds: number[] = [analysis.maxBlockedUnreadId];
          for (const mid of analysis.blockedUnreadMentionIds) {
            if (mid > 0 && messageIds.indexOf(mid) < 0) {
              messageIds.push(mid);
            }
          }
          const viewReq: TdRequest = { '@type': 'viewMessages' };
          viewReq['chat_id'] = chatId;
          viewReq['message_ids'] = messageIds;
          viewReq['source'] = { '@type': SOURCE_FORUM_TOPIC } as TdObject;
          viewReq['force_read'] = true;
          this.client.send(viewReq).catch((err: TdError): void => {
            logE(`ForumTopicsStore.silentTopicRead failed: ${err.message}`);
          });
        }
      } else if (analysis.blockedUnreadIds.length > 0) {
        this.topicUnreadDeduct.set(topicId, {
          blockedCount: analysis.blockedUnreadIds.length,
          normalCount: analysis.normalUnreadCount
        });
      }

      let changed: boolean = false;
      const preview: TopicNormalPreview | undefined = this.topicNormalPreviews.get(topicId);
      const deduct: TopicUnreadDeduction | undefined = this.topicUnreadDeduct.get(topicId);
      const updatedRows: ForumTopicRow[] = this.rows.map((row: ForumTopicRow): ForumTopicRow => {
        if (row.threadId !== topicId) {
          return row;
        }
        changed = true;
        const nextUnread: number = analysis.canSilentRead
          ? 0
          : (deduct !== undefined && row.unreadCount > 0
            ? computeFilteredUnreadCount(row.unreadCount, deduct.blockedCount, deduct.normalCount)
            : row.unreadCount);
        const nextReadInbox: number = analysis.canSilentRead
          ? Math.max(row.lastReadInboxId ?? 0, analysis.maxBlockedUnreadId)
          : (row.lastReadInboxId ?? 0);
        return {
          threadId: row.threadId,
          name: row.name,
          iconColor: row.iconColor,
          iconCustomEmojiId: row.iconCustomEmojiId ?? '',
          iconCustomEmojiPath: row.iconCustomEmojiPath ?? '',
          iconEmoji: row.iconEmoji ?? '',
          isGeneral: row.isGeneral,
          isClosed: row.isClosed,
          isPinned: row.isPinned,
          unreadCount: nextUnread,
          lastMessageText: preview !== undefined ? preview.text : row.lastMessageText,
          lastMessageDate: preview !== undefined ? preview.date : (row.lastMessageDate ?? 0),
          lastMessageId: row.lastMessageId ?? 0,
          lastReadInboxId: nextReadInbox,
          lastReadOutboxId: row.lastReadOutboxId ?? 0,
          lastMessageSendState: preview !== undefined ? preview.sendState : (row.lastMessageSendState ?? 'none'),
          lastSenderName: preview !== undefined ? preview.senderName : (row.lastSenderName ?? ''),
          lastMessageThumb: preview !== undefined ? preview.thumb : (row.lastMessageThumb ?? ''),
          isMuted: row.isMuted ?? false
        };
      });
      if (changed) {
        this.rows = updatedRows;
        this.notify();
        this.reconcileParentChatUnread();
      }
    }).catch((_e: TdError): void => {
      this.topicFilterProbing.delete(topicId);
    });
  }

  // 不是本会话的更新，应用器会原样把同一个数组还回来——据此跳过一次无谓的发布。
  private applyUpdate(next: ForumTopicRow[]): void {
    if (next === this.rows) {
      return;
    }
    this.rows = next;
    this.notify();
  }

  private unsubscribe(): void {
    for (const un of this.unsubs) {
      un();
    }
    this.unsubs = [];
    this.topicRefreshTimers.forEach((timer: number): void => {
      clearTimeout(timer);
    });
    this.topicRefreshTimers.clear();
    this.topicRefreshInFlight.clear();
  }

  private notify(): void {
    for (const l of this.listeners) {
      l();
    }
  }
}
