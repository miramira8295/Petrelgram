import { TdClient } from '../tdkit/TdClient';
import { getChatStore } from '../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { formatPreview, previewThumbOf } from '../util/formatPreview';
import {
  ForumTopicRow, applyLocalTopicRead, applyTopicCustomEmoji, applyTopicInfoUpdate, applyTopicUpdate,
  parseForumTopic, reconcileTopicRowWithReadWatermark, replaceForumTopicRow, sortTopicRows, topicIdOfMessage
} from '../util/forumTopicModel';
import {
  knownForumTopicRead, noteForumTopicRead, subscribeForumTopicRead
} from '../util/forumReadWatermark';
import { str } from '../util/strings';
import { logE } from '../util/log';

const PARTIAL_READ_REFRESH_MS: number = 600;
const NEW_MESSAGE_REFRESH_MS: number = 350;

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
  // 作废在途请求：换会话或关闭之后回来的那一发不能再写进 rows。
  private loadSeq: number = 0;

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
      this.applyUpdate(applyTopicInfoUpdate(this.rows, this.chatId, u));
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
    }));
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
      const stalePartialTopics: number[] = [];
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
            return parsed;
          }
          if (knownRead > serverRead) {
            const reconciled: ForumTopicRow = reconcileTopicRowWithReadWatermark(parsed, knownRead);
            if ((reconciled.lastMessageId ?? 0) > 0 && knownRead < (reconciled.lastMessageId ?? 0)) {
              stalePartialTopics.push(parsed.threadId);
            }
            return reconciled;
          }
          return parsed;
        })
        .filter((row: ForumTopicRow): boolean => row.threadId > 0));
      this.state = 'ready';
      this.notify();
      this.resolveTopicCustomEmojis(seq, chatId);
      for (const topicId of stalePartialTopics) {
        this.scheduleTopicRefresh(topicId, PARTIAL_READ_REFRESH_MS);
      }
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
      const reconciled: ForumTopicRow = reconcileTopicRowWithReadWatermark(parsed, Math.max(serverRead, knownRead));
      const exists: boolean = this.rows.some((row: ForumTopicRow): boolean => row.threadId === reconciled.threadId);
      if (!exists && this.query !== '') {
        return;
      }
      this.rows = replaceForumTopicRow(this.rows, reconciled);
      this.notify();
      if ((reconciled.iconCustomEmojiId ?? '') !== '' && (reconciled.iconCustomEmojiPath ?? '') === '') {
        this.resolveTopicCustomEmojis(seq, chatId);
      }
    }).catch((_e: TdError): void => {
      this.topicRefreshInFlight.delete(topicId);
    });
  }

  private resolveTopicCustomEmojis(seq: number, chatId: number): void {
    const idSet: Set<string> = new Set();
    for (const row of this.rows) {
      const ceId: string = row.iconCustomEmojiId ?? '';
      if (ceId !== '' && ceId !== '0') {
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
      stickers.forEach((sticker: TdObject, index: number): void => {
        const id: string = customEmojiIdFromSticker(sticker, index < ids.length ? ids[index] : '');
        if (id === '') {
          return;
        }
        const emoji: string = (sticker['emoji'] as string | undefined) ?? '';
        const fileObj: TdObject | undefined = staticEmojiFileOf(sticker);
        const cachedPath: string = completedLocalPath(fileObj);
        if (cachedPath !== '' || emoji !== '') {
          this.applyUpdate(applyTopicCustomEmoji(this.rows, id, cachedPath, emoji));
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
            this.applyUpdate(applyTopicCustomEmoji(this.rows, id, downloadedPath, emoji));
          }
        }).catch((): void => {});
      });
    }).catch((): void => {});
  }

  close(): void {
    this.loadSeq++;
    this.unsubscribe();
    this.listeners = [];
    this.rows = [];
    this.chatId = 0;
    this.query = '';
  }

  private parse(topic: TdObject): ForumTopicRow {
    const last = topic['last_message'] as TdObject | undefined;
    let senderName: string = '';
    try {
      senderName = getChatStore().senderNameOf(last);
    } catch (_e) {
      senderName = '';
    }
    return parseForumTopic(
      topic,
      str('ft_topics'),
      formatPreview(last ?? null),
      senderName,
      previewThumbOf(last ?? null)
    );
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
