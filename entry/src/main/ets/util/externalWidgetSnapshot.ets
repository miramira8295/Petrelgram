// 小折叠外屏圆形卡片（Pocket / Nova Flip）与桌面 2×2 卡片的轻量共享快照模型（纯逻辑，无 Kit 依赖）。
// 主进程增量落盘 JSON，FormExtensionAbility 独立进程快速直读，不依赖 TDLib 进程常驻。

export const EXTERNAL_WIDGET_SNAPSHOT_FILE: string = 'external_widget_snapshot.json';
export const EXTERNAL_WIDGET_FORMS_FILE: string = 'external_widget_forms.json';
export const EXTERNAL_WIDGET_MAX_ITEMS: number = 2;

export interface ExternalWidgetChatItem {
  chatId: number;
  title: string;
  unread: number;
  preview: string;
}

export interface ExternalWidgetSnapshot {
  unreadTotal: number;
  chats: ExternalWidgetChatItem[];
  updatedAtMs: number;
}

interface ExternalWidgetRawItem {
  chatId?: Object;
  title?: Object;
  unread?: Object;
  preview?: Object;
}

interface ExternalWidgetRawSnapshot {
  unreadTotal?: Object;
  chats?: Object;
  updatedAtMs?: Object;
}

export function emptyExternalWidgetSnapshot(): ExternalWidgetSnapshot {
  return {
    unreadTotal: 0,
    chats: [],
    updatedAtMs: 0
  };
}

export function formatExternalUnreadBadge(count: number): string {
  if (!Number.isFinite(count) || count <= 0) {
    return '0';
  }
  const n: number = Math.floor(count);
  return n > 99 ? '99+' : `${n}`;
}

export function serializeExternalWidgetSnapshot(snapshot: ExternalWidgetSnapshot): string {
  const safeUnread: number = Number.isFinite(snapshot.unreadTotal) && snapshot.unreadTotal > 0
    ? Math.floor(snapshot.unreadTotal) : 0;
  const trimmed: ExternalWidgetChatItem[] = [];
  const cap: number = Math.min(EXTERNAL_WIDGET_MAX_ITEMS, snapshot.chats.length);
  for (let i: number = 0; i < cap; i++) {
    const item: ExternalWidgetChatItem = snapshot.chats[i];
    trimmed.push({
      chatId: Number.isFinite(item.chatId) ? item.chatId : 0,
      title: item.title.slice(0, 32),
      unread: Number.isFinite(item.unread) && item.unread > 0 ? Math.floor(item.unread) : 0,
      preview: item.preview.slice(0, 48)
    });
  }
  const normalized: ExternalWidgetSnapshot = {
    unreadTotal: safeUnread,
    chats: trimmed,
    updatedAtMs: Number.isFinite(snapshot.updatedAtMs) ? snapshot.updatedAtMs : 0
  };
  return JSON.stringify(normalized);
}

export function parseExternalWidgetSnapshot(raw: string): ExternalWidgetSnapshot {
  if (raw.trim() === '') {
    return emptyExternalWidgetSnapshot();
  }
  try {
    const parsed: ExternalWidgetRawSnapshot = JSON.parse(raw) as ExternalWidgetRawSnapshot;
    const unreadTotal: number = typeof parsed.unreadTotal === 'number' &&
      Number.isFinite(parsed.unreadTotal) && parsed.unreadTotal > 0
      ? Math.floor(parsed.unreadTotal) : 0;
    const updatedAtMs: number = typeof parsed.updatedAtMs === 'number' &&
      Number.isFinite(parsed.updatedAtMs) ? parsed.updatedAtMs : 0;
    const chats: ExternalWidgetChatItem[] = [];
    if (Array.isArray(parsed.chats)) {
      const list: Object[] = parsed.chats as Object[];
      for (let i: number = 0; i < list.length && chats.length < EXTERNAL_WIDGET_MAX_ITEMS; i++) {
        const entry: ExternalWidgetRawItem = list[i] as ExternalWidgetRawItem;
        if (typeof entry !== 'object' || entry === null) {
          continue;
        }
        const chatId: number = typeof entry.chatId === 'number' && Number.isFinite(entry.chatId) ? entry.chatId : 0;
        const title: string = typeof entry.title === 'string' ? entry.title.slice(0, 32) : '';
        const unread: number = typeof entry.unread === 'number' && Number.isFinite(entry.unread) && entry.unread > 0
          ? Math.floor(entry.unread) : 0;
        const preview: string = typeof entry.preview === 'string' ? entry.preview.slice(0, 48) : '';
        if (title !== '') {
          chats.push({ chatId, title, unread, preview });
        }
      }
    }
    return { unreadTotal, chats, updatedAtMs };
  } catch (_e) {
    return emptyExternalWidgetSnapshot();
  }
}

export function buildExternalCardFormData(snapshot: ExternalWidgetSnapshot): Record<string, Object> {
  const first: ExternalWidgetChatItem | undefined = snapshot.chats.length > 0 ? snapshot.chats[0] : undefined;
  const second: ExternalWidgetChatItem | undefined = snapshot.chats.length > 1 ? snapshot.chats[1] : undefined;
  const data: Record<string, Object> = {};
  data['unreadTotal'] = snapshot.unreadTotal;
  data['unreadBadge'] = formatExternalUnreadBadge(snapshot.unreadTotal);
  data['topChatId'] = first !== undefined ? first.chatId : 0;
  data['topChatTitle'] = first !== undefined ? first.title : '';
  data['topChatPreview'] = first !== undefined ? first.preview : '';
  data['secondChatTitle'] = second !== undefined ? second.title : '';
  return data;
}
