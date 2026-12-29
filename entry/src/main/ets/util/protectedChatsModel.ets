// 会话缓存「永不清除」例外名单的纯函数模型（零 ArkUI / Preferences 依赖，可完整单元测试）。

export interface ProtectedGroupRecord {
  chatId: number;
  title: string;
  avatarPath: string;
  memberCount: number;
  isArchived: boolean;
  isChannel?: boolean;
  isPrivate?: boolean;
  isSavedMessages?: boolean;
  addedAt: number;
}

export type ProtectedLoadState = 'loading' | 'ready' | 'error';

// 支持私聊（含「我的收藏」与 Bot）、普通群、超级群与频道；仅排除加密私聊（secret）。
export function isEligibleProtectedGroupKind(kind: string): boolean {
  return kind === 'basicGroup' || kind === 'supergroup' || kind === 'channel' || kind === 'private';
}

export function buildDefaultSavedMessagesRecord(
  selfId: number, title: string, nowMs: number
): ProtectedGroupRecord | null {
  if (!Number.isFinite(selfId) || selfId <= 0) {
    return null;
  }
  return {
    chatId: Math.trunc(selfId),
    title,
    avatarPath: '',
    memberCount: 0,
    isArchived: false,
    isChannel: false,
    isPrivate: true,
    isSavedMessages: true,
    addedAt: Number.isFinite(nowMs) && nowMs > 0 ? Math.floor(nowMs) : 0
  };
}

function validChatId(id: number): boolean {
  return Number.isFinite(id) && id !== 0;
}

export function copyProtectedGroupRecord(r: ProtectedGroupRecord): ProtectedGroupRecord {
  return {
    chatId: r.chatId,
    title: r.title,
    avatarPath: r.avatarPath,
    memberCount: r.memberCount,
    isArchived: r.isArchived,
    isChannel: r.isChannel === true,
    isPrivate: r.isPrivate === true,
    isSavedMessages: r.isSavedMessages === true,
    addedAt: r.addedAt
  };
}

// 严格解析：JSON 损坏或结构非法时返回 null，由 Store 进入 fail-safe 错误态，
// 绝不静默当成空名单导致后续自动/手动清理误删受保护群缓存。
export function parseProtectedGroups(json: string): ProtectedGroupRecord[] | null {
  if (json === '') {
    return [];
  }
  try {
    const parsed: Object = JSON.parse(json) as Object;
    if (!Array.isArray(parsed)) {
      return null;
    }
    const arr = parsed as Array<Record<string, Object>>;
    const out: ProtectedGroupRecord[] = [];
    const seen = new Set<number>();
    for (let i: number = 0; i < arr.length; i++) {
      const raw = arr[i];
      if (raw === null || typeof raw !== 'object') {
        return null;
      }
      const chatIdRaw = raw['chatId'] as number | undefined;
      if (chatIdRaw === undefined || !validChatId(chatIdRaw)) {
        continue;
      }
      const chatId: number = Math.trunc(chatIdRaw);
      if (seen.has(chatId)) {
        continue;
      }
      seen.add(chatId);
      const titleRaw = raw['title'] as string | undefined;
      const avatarRaw = raw['avatarPath'] as string | undefined;
      const membersRaw = raw['memberCount'] as number | undefined;
      const addedRaw = raw['addedAt'] as number | undefined;
      out.push({
        chatId,
        title: typeof titleRaw === 'string' ? titleRaw : '',
        avatarPath: typeof avatarRaw === 'string' ? avatarRaw : '',
        memberCount: membersRaw !== undefined && Number.isFinite(membersRaw) && membersRaw > 0
          ? Math.floor(membersRaw) : 0,
        isArchived: (raw['isArchived'] as boolean | undefined) === true,
        isChannel: (raw['isChannel'] as boolean | undefined) === true,
        isPrivate: (raw['isPrivate'] as boolean | undefined) === true,
        isSavedMessages: (raw['isSavedMessages'] as boolean | undefined) === true,
        addedAt: addedRaw !== undefined && Number.isFinite(addedRaw) && addedRaw > 0
          ? Math.floor(addedRaw) : 0
      });
    }
    return out;
  } catch (_e) {
    return null;
  }
}

export function serializeProtectedGroups(list: ProtectedGroupRecord[]): string {
  return JSON.stringify(list);
}

export function addProtectedGroups(
  list: ProtectedGroupRecord[], incoming: ProtectedGroupRecord[]
): ProtectedGroupRecord[] {
  const byId = new Map<number, ProtectedGroupRecord>();
  const order: number[] = [];
  for (let i: number = 0; i < list.length; i++) {
    const cur = list[i];
    if (!validChatId(cur.chatId)) { continue; }
    byId.set(cur.chatId, copyProtectedGroupRecord(cur));
    order.push(cur.chatId);
  }
  const newlyAdded: number[] = [];
  for (let i: number = 0; i < incoming.length; i++) {
    const item = incoming[i];
    if (!validChatId(item.chatId)) { continue; }
    const existing = byId.get(item.chatId);
    if (existing !== undefined) {
      byId.set(item.chatId, {
        chatId: existing.chatId,
        title: item.title !== '' ? item.title : existing.title,
        avatarPath: item.avatarPath !== '' ? item.avatarPath : existing.avatarPath,
        memberCount: item.memberCount > 0 ? item.memberCount : existing.memberCount,
        isArchived: item.isArchived,
        isChannel: item.isChannel !== undefined ? item.isChannel : (existing.isChannel === true),
        isPrivate: item.isPrivate !== undefined ? item.isPrivate : (existing.isPrivate === true),
        isSavedMessages: item.isSavedMessages !== undefined ? item.isSavedMessages : (existing.isSavedMessages === true),
        addedAt: existing.addedAt > 0 ? existing.addedAt : item.addedAt
      });
    } else {
      byId.set(item.chatId, copyProtectedGroupRecord(item));
      newlyAdded.push(item.chatId);
    }
  }
  const result: ProtectedGroupRecord[] = [];
  for (let i: number = 0; i < newlyAdded.length; i++) {
    const rec = byId.get(newlyAdded[i]);
    if (rec !== undefined) { result.push(rec); }
  }
  for (let i: number = 0; i < order.length; i++) {
    const rec = byId.get(order[i]);
    if (rec !== undefined) { result.push(rec); }
  }
  return result;
}

export function removeProtectedGroup(list: ProtectedGroupRecord[], chatId: number): ProtectedGroupRecord[] {
  return list.filter((r: ProtectedGroupRecord): boolean => r.chatId !== chatId);
}

export function updateProtectedGroupMeta(
  list: ProtectedGroupRecord[],
  chatId: number,
  title: string,
  avatarPath: string,
  memberCount: number,
  isArchived: boolean,
  isChannel?: boolean,
  isPrivate?: boolean,
  isSavedMessages?: boolean
): ProtectedGroupRecord[] {
  let changed: boolean = false;
  const next: ProtectedGroupRecord[] = list.map((r: ProtectedGroupRecord): ProtectedGroupRecord => {
    if (r.chatId !== chatId) { return r; }
    const nextTitle: string = title !== '' ? title : r.title;
    const nextAvatar: string = avatarPath !== '' ? avatarPath : r.avatarPath;
    const nextMembers: number = memberCount > 0 ? memberCount : r.memberCount;
    const nextChannel: boolean = isChannel !== undefined ? isChannel : (r.isChannel === true);
    const nextPrivate: boolean = isPrivate !== undefined ? isPrivate : (r.isPrivate === true);
    const nextSaved: boolean = isSavedMessages !== undefined ? isSavedMessages : (r.isSavedMessages === true);
    if (nextTitle === r.title && nextAvatar === r.avatarPath &&
      nextMembers === r.memberCount && isArchived === r.isArchived &&
      nextChannel === (r.isChannel === true) &&
      nextPrivate === (r.isPrivate === true) &&
      nextSaved === (r.isSavedMessages === true)) {
      return r;
    }
    changed = true;
    return {
      chatId: r.chatId,
      title: nextTitle,
      avatarPath: nextAvatar,
      memberCount: nextMembers,
      isArchived,
      isChannel: nextChannel,
      isPrivate: nextPrivate,
      isSavedMessages: nextSaved,
      addedAt: r.addedAt
    };
  });
  return changed ? next : list;
}

export function isChatIdProtected(ids: Set<number>, chatId: number): boolean {
  return chatId !== 0 && ids.has(chatId);
}

export function collectSourceChatIds(primaryChatId: number, sourceChatIds?: number[]): number[] {
  const out: number[] = [];
  const seen = new Set<number>();
  if (validChatId(primaryChatId)) {
    seen.add(primaryChatId);
    out.push(primaryChatId);
  }
  if (sourceChatIds !== undefined) {
    for (let i: number = 0; i < sourceChatIds.length; i++) {
      const id: number = sourceChatIds[i];
      if (validChatId(id) && !seen.has(id)) {
        seen.add(id);
        out.push(id);
      }
    }
  }
  return out;
}

export function isAnySourceChatProtected(
  ids: Set<number>, primaryChatId: number, sourceChatIds?: number[]
): boolean {
  if (ids.size === 0) { return false; }
  const all: number[] = collectSourceChatIds(primaryChatId, sourceChatIds);
  for (let i: number = 0; i < all.length; i++) {
    if (ids.has(all[i])) { return true; }
  }
  return false;
}

// 当某文件的当前展示来源群不是例外群，但同一 fileId 还关联到另一个例外群时，
// 返回那个受保护来源群的 chatId，供 UI 弹出「这份文件还有其他来源」拦截抽屉。
export function otherProtectedSourceChatId(
  ids: Set<number>, primaryChatId: number, sourceChatIds?: number[]
): number {
  if (ids.size === 0 || isChatIdProtected(ids, primaryChatId)) {
    return 0;
  }
  if (sourceChatIds === undefined) { return 0; }
  for (let i: number = 0; i < sourceChatIds.length; i++) {
    const id: number = sourceChatIds[i];
    if (id !== primaryChatId && isChatIdProtected(ids, id)) {
      return id;
    }
  }
  return 0;
}
