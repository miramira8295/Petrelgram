import { TdObject } from '../tdkit/TdTypes';
import { checkedComposeFormattedText, composeFormattedText } from './composeMarkdown';

// 本地草稿缓存（用户报：输入一堆文字后返回再进来被清空）。
//
// 【为什么服务端那条不够】保存走 setChatDraftMessage、恢复走 getChat().draft_message，
// 而保存是 fire-and-forget（不等结果）。真机日志 1.4.7.2 抓到过：
//   [Draft] save    chat=-1004320533021 len=3
//   [Draft] restore chat=-1004320533021 serverLen=0 localLen=0
// 同一个会话、中间没有任何 saveDraft failed——新页面的 getChat 抢在草稿落地之前
// 拿到了 chat 对象。往返越快越容易撞上，正好对应"返回再进来"这个操作。
//
// 【做法】离开时同步写本地，进来先读本地；setChatDraftMessage 照发（跨端同步要它），
// 服务端回来的草稿只在本地没有时才采用。顺带给会话列表提供「草稿:」预览。
export interface DraftRecord {
  text: string;
  entities: TdObject[];
  parseMarkdown: boolean;
  date: number;
}

export const PRIMARY_DRAFT_SCOPE: string = 'primary/chat';
export const UNOWNED_DRAFT_SCOPE: string = 'legacy-unassigned';

function draftEntitiesOf(text: string, entities: TdObject[] | undefined): TdObject[] {
  if (!Array.isArray(entities) || entities.length === 0) { return []; }
  try {
    checkedComposeFormattedText(composeFormattedText(text, entities));
    return entities;
  } catch (_) {
    return [];
  }
}

export class DraftCache {
  private drafts: Map<string, DraftRecord> = new Map<string, DraftRecord>();

  record(chatId: number, scope: string = PRIMARY_DRAFT_SCOPE): DraftRecord {
    return this.drafts.get(`${scope}/${chatId}`) ?? { text: '', entities: [], parseMarkdown: true, date: 0 };
  }

  get(chatId: number, scope: string = PRIMARY_DRAFT_SCOPE): string {
    return this.record(chatId, scope).text;
  }

  put(chatId: number, text: string, entities: TdObject[] = [], parseMarkdown: boolean = true,
    date: number = 0, scope: string = PRIMARY_DRAFT_SCOPE): void {
    const key = `${scope}/${chatId}`;
    if (text === '') {
      this.drafts.delete(key);
    } else {
      this.drafts.set(key, { text, entities, parseMarkdown, date });
    }
  }

  chatIds(scope: string = PRIMARY_DRAFT_SCOPE): number[] {
    const ids: number[] = [];
    this.drafts.forEach((_record: DraftRecord, key: string): void => {
      const at = key.lastIndexOf('/');
      if (key.substring(0, at) === scope) { ids.push(Number(key.substring(at + 1))); }
    });
    return ids;
  }

  serialize(): string {
    const out: Record<string, DraftRecord> = {};
    this.drafts.forEach((record: DraftRecord, key: string): void => { out[key] = record; });
    return JSON.stringify(out);
  }

  load(raw: string, legacyScope: string = PRIMARY_DRAFT_SCOPE): void {
    this.drafts.clear();
    if (raw === '') { return; }
    try {
      const parsed = JSON.parse(raw) as Record<string, Object>;
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) { return; }
      for (const key of Object.keys(parsed)) {
        const value = parsed[key];
        if (/^-?\d+$/.test(key) && typeof value === 'string') {
          this.put(Number(key), value, [], true, 0, legacyScope);
          continue;
        }
        const at = key.lastIndexOf('/');
        if (at <= 0 || !/^-?\d+$/.test(key.substring(at + 1)) || !value || typeof value !== 'object') { continue; }
        const record = value as DraftRecord;
        if (typeof record.text !== 'string' || record.text === '') { continue; }
        this.put(Number(key.substring(at + 1)), record.text, draftEntitiesOf(record.text, record.entities),
          record.parseMarkdown !== false, Number.isFinite(record.date) ? record.date : 0, key.substring(0, at));
      }
    } catch (_) {
      // Older or damaged preferences must never prevent opening a chat.
    }
  }
}

// 会话列表里的草稿预览：折行压成空格、超长截断。
export function draftPreviewOf(text: string, maxChars: number): string {
  const flat: string = text.replace(/\s+/g, ' ').trim();
  if (flat === '') {
    return '';
  }
  return flat.length > maxChars ? `${flat.substring(0, maxChars)}…` : flat;
}

export interface ParsedTdDraft {
  text: string;
  entities: TdObject[];
  date: number;
  replyToId: number;
}

// 解析 TDLib 1.8.71 的 draftMessage 对象（兼容旧版 input_message_content / input_message_text 字段）。
export function parseTdDraftMessage(draft: TdObject | undefined): ParsedTdDraft {
  if (!draft || typeof draft !== 'object') {
    return { text: '', entities: [], date: 0, replyToId: 0 };
  }
  const date: number = (draft['date'] as number | undefined) ?? 0;
  const content = (draft['content'] ?? draft['input_message_content'] ?? draft['input_message_text']) as TdObject | undefined;
  const contentType: string = content ? ((content['@type'] as string | undefined) ?? '') : '';
  const ft = (contentType === 'draftMessageContentText' || contentType === 'inputMessageText')
    ? (content?.['text'] as TdObject | undefined) : undefined;
  const text = ft && typeof ft['text'] === 'string' ? ft['text'] as string : '';
  let replyToId: number = 0;
  const replyTo = draft['reply_to'] as TdObject | undefined;
  if (replyTo && (replyTo['@type'] as string | undefined) === 'inputMessageReplyToMessage') {
    replyToId = (replyTo['message_id'] as number | undefined) ?? 0;
  }
  return {
    text,
    entities: draftEntitiesOf(text, ft?.['entities'] as TdObject[] | undefined),
    date: Number.isFinite(date) && date > 0 ? Math.floor(date) : 0,
    replyToId: Number.isFinite(replyToId) && replyToId > 0 ? replyToId : 0
  };
}

// 决定打开会话时是否用云端草稿覆盖本地草稿：
//   · 云端时间戳严格更新（含其他端清空草稿 date=0 但本地已有旧草稿的情况不盲目清，除非云端明确给新时间戳）；
//   · 或本地为空而云端非空。
export function shouldAdoptServerDraft(
  localText: string, localDate: number, serverText: string, serverDate: number
): boolean {
  if (serverDate > localDate && (serverText !== localText || serverText !== '')) {
    return true;
  }
  if (localText === '' && serverText !== '') {
    return true;
  }
  return false;
}
