// 缓存记录的纯逻辑（2026-09-15，下载中心「已缓存（未下完）」的数据来源）。
//
// TDLib 没有"列出缓存文件"的接口（td_api.tl 里只有 getFile / searchFileDownloads / getStorageStatistics 统计），
// 而边看边缓存的视频、「后台缓存」下的文件又不进下载管理器——不自己记一笔，下载中心就不知道它们存在。
// 这里只记"是哪个文件、来自哪条消息"，缓存了多少由下载中心打开时向 TDLib getFile 现查。

export const CACHE_REGISTRY_CAP: number = 300;

export interface CacheRecord {
  fileId: number;
  chatId: number;
  messageId: number;
  kind: string;       // util/downloadCenterModel 的 DC_KIND_*
  name: string;
  size: number;       // 总字节，0 = 未知
  mimeType: string;
  preview: string;
  // 用户要求补完的后台传输。浏览保留这个意图，TDLib 确认整份下完后释放。
  background: boolean;
  addedAt: number;    // 毫秒
  // 用户在下载中心暂停了这条后台缓存：重启应用后不自动续上。只由 withCachePaused 改，upsert 沿用旧值。
  paused?: boolean;
  // 用户对这一条点过「用流量继续」：「只在 Wi‑Fi 下后台缓存」对它不生效。只由 withCacheAllowCellular 改。
  allowCellular?: boolean;
  thumbFileId?: number;
  // 同一 fileId 出现在多个会话时保留全部已知来源群 ID，用于多源例外群保护判定。
  sourceChatIds?: number[];
}

function mergeSourceChatIds(
  prevChatId: number, prevSources: number[] | undefined,
  nextChatId: number, nextSources: number[] | undefined
): number[] | undefined {
  const out: number[] = [];
  const seen = new Set<number>();
  const add = (id: number): void => {
    if (Number.isFinite(id) && id !== 0 && !seen.has(id)) {
      seen.add(id);
      out.push(id);
    }
  };
  add(nextChatId);
  if (nextSources !== undefined) {
    for (let i: number = 0; i < nextSources.length; i++) { add(nextSources[i]); }
  }
  add(prevChatId);
  if (prevSources !== undefined) {
    for (let i: number = 0; i < prevSources.length; i++) { add(prevSources[i]); }
  }
  return out.length > 0 ? out : undefined;
}

function recordTouchesProtected(rec: CacheRecord, protectedIds: Set<number> | undefined): boolean {
  if (protectedIds === undefined || protectedIds.size === 0) {
    return false;
  }
  if (rec.chatId !== 0 && protectedIds.has(rec.chatId)) {
    return true;
  }
  if (rec.sourceChatIds !== undefined) {
    for (let i: number = 0; i < rec.sourceChatIds.length; i++) {
      if (protectedIds.has(rec.sourceChatIds[i])) {
        return true;
      }
    }
  }
  return false;
}

function pickText(next: string, prev: string): string {
  return next !== '' ? next : prev;
}

function pickNumber(next: number, prev: number): number {
  return next > 0 ? next : prev;
}

// 同一 fileId 只留一条，最新登记的排最前；新记录缺的字段沿用旧的，同时合并所有已知来源群。
// 普通记录按 cap 滚动淘汰；属于例外群的记录单独保留，不被普通浏览记录挤出下载中心。
export function upsertCacheRecord(
  list: CacheRecord[], rec: CacheRecord, cap: number, protectedIds?: Set<number>
): CacheRecord[] {
  if (rec.fileId === 0) {
    return list;
  }
  const prev: CacheRecord | undefined = list.find((r: CacheRecord): boolean => r.fileId === rec.fileId);
  const hasSource: boolean = rec.chatId !== 0 && rec.messageId > 0;
  const thumbFileId: number = pickNumber(rec.thumbFileId ?? 0, prev !== undefined ? (prev.thumbFileId ?? 0) : 0);
  const sources: number[] | undefined = mergeSourceChatIds(
    prev !== undefined ? prev.chatId : 0,
    prev?.sourceChatIds,
    rec.chatId,
    rec.sourceChatIds
  );
  const merged: CacheRecord = prev === undefined ? {
    fileId: rec.fileId,
    chatId: rec.chatId,
    messageId: rec.messageId,
    kind: rec.kind,
    name: rec.name,
    size: rec.size,
    mimeType: rec.mimeType,
    preview: rec.preview,
    background: rec.background,
    addedAt: rec.addedAt,
    paused: rec.paused,
    allowCellular: rec.allowCellular,
    thumbFileId: thumbFileId > 0 ? thumbFileId : undefined,
    sourceChatIds: sources
  } : {
    fileId: rec.fileId,
    chatId: hasSource ? rec.chatId : prev.chatId,
    messageId: hasSource ? rec.messageId : prev.messageId,
    kind: pickText(rec.kind, prev.kind),
    name: pickText(rec.name, prev.name),
    size: pickNumber(rec.size, prev.size),
    mimeType: pickText(rec.mimeType, prev.mimeType),
    preview: pickText(rec.preview, prev.preview),
    background: rec.background || prev.background,
    addedAt: rec.addedAt,
    paused: prev.paused,
    allowCellular: prev.allowCellular,
    thumbFileId: thumbFileId > 0 ? thumbFileId : undefined,
    sourceChatIds: sources
  };
  const rest: CacheRecord[] = list.filter((r: CacheRecord): boolean => r.fileId !== rec.fileId);
  const combined: CacheRecord[] = [merged, ...rest];
  const limit: number = Math.max(1, cap);
  if (protectedIds === undefined || protectedIds.size === 0) {
    return combined.slice(0, limit);
  }
  // 普通记录按上限截断，受保护群记录单独豁免滚动上限（总上限防失控封顶 1500）。
  const out: CacheRecord[] = [];
  let normalCount: number = 0;
  for (let i: number = 0; i < combined.length; i++) {
    const item: CacheRecord = combined[i];
    if (recordTouchesProtected(item, protectedIds)) {
      if (out.length < 1500) {
        out.push(item);
      }
    } else if (normalCount < limit) {
      normalCount++;
      out.push(item);
    }
  }
  return out;
}

export function removeCacheRecord(list: CacheRecord[], fileId: number): CacheRecord[] {
  return list.filter((r: CacheRecord): boolean => r.fileId !== fileId);
}

function numberField(raw: Record<string, Object>, key: string): number {
  const v = raw[key] as number | undefined;
  return v !== undefined && Number.isFinite(v) ? v : 0;
}

function stringField(raw: Record<string, Object>, key: string): string {
  const v = raw[key] as string | undefined;
  return typeof v === 'string' ? v : '';
}

// 读坏了就当没有：缓存记录只是索引，丢了不影响文件本身。
export function parseCacheRecords(json: string): CacheRecord[] {
  if (json === '') {
    return [];
  }
  try {
    const arr = JSON.parse(json) as Array<Record<string, Object>>;
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: CacheRecord[] = [];
    for (const raw of arr) {
      const fileId: number = numberField(raw, 'fileId');
      if (fileId <= 0) {
        continue;
      }
      const thumbFileId: number = numberField(raw, 'thumbFileId');
      const rawSources = raw['sourceChatIds'] as Array<number> | undefined;
      const chatId: number = numberField(raw, 'chatId');
      const sourceChatIds: number[] | undefined = mergeSourceChatIds(
        chatId,
        Array.isArray(rawSources) ? rawSources : undefined,
        0,
        undefined
      );
      out.push({
        fileId: fileId,
        chatId: chatId,
        messageId: numberField(raw, 'messageId'),
        kind: stringField(raw, 'kind'),
        name: stringField(raw, 'name'),
        size: numberField(raw, 'size'),
        mimeType: stringField(raw, 'mimeType'),
        preview: stringField(raw, 'preview'),
        background: (raw['background'] as boolean | undefined) === true,
        addedAt: numberField(raw, 'addedAt'),
        paused: (raw['paused'] as boolean | undefined) === true,
        allowCellular: (raw['allowCellular'] as boolean | undefined) === true,
        thumbFileId: thumbFileId > 0 ? thumbFileId : undefined,
        sourceChatIds: sourceChatIds
      });
    }
    return out;
  } catch (e) {
    return [];
  }
}

export function serializeCacheRecords(list: CacheRecord[]): string {
  return JSON.stringify(list);
}

export function copyCacheRecord(r: CacheRecord): CacheRecord {
  return {
    fileId: r.fileId, chatId: r.chatId, messageId: r.messageId, kind: r.kind, name: r.name, size: r.size,
    mimeType: r.mimeType, preview: r.preview, background: r.background, addedAt: r.addedAt, paused: r.paused,
    allowCellular: r.allowCellular, thumbFileId: r.thumbFileId,
    sourceChatIds: r.sourceChatIds !== undefined ? r.sourceChatIds.slice() : undefined
  };
}

// 改暂停标记，其余字段不动；找不到这条就原样返回。
export function withCachePaused(list: CacheRecord[], fileId: number, paused: boolean): CacheRecord[] {
  return list.map((r: CacheRecord): CacheRecord => {
    if (r.fileId !== fileId) {
      return r;
    }
    const next: CacheRecord = copyCacheRecord(r);
    next.paused = paused;
    return next;
  });
}

// 改「用流量继续」标记，其余字段不动。
export function withCacheAllowCellular(list: CacheRecord[], fileId: number, allow: boolean): CacheRecord[] {
  return list.map((r: CacheRecord): CacheRecord => {
    if (r.fileId !== fileId) {
      return r;
    }
    const next: CacheRecord = copyCacheRecord(r);
    next.allowCellular = allow;
    return next;
  });
}

export function recordsForChat(list: CacheRecord[], chatId: number): CacheRecord[] {
  if (chatId === 0) {
    return [];
  }
  return list.filter((r: CacheRecord): boolean =>
    r.chatId === chatId || (r.sourceChatIds !== undefined && r.sourceChatIds.indexOf(chatId) >= 0)
  );
}

export function pruneUnprotectedRecords(
  list: CacheRecord[], protectedIds: Set<number>, activeFileIds?: Set<number>
): CacheRecord[] {
  return list.filter((r: CacheRecord): boolean => {
    if (activeFileIds !== undefined && activeFileIds.has(r.fileId)) {
      return true;
    }
    return recordTouchesProtected(r, protectedIds);
  });
}
