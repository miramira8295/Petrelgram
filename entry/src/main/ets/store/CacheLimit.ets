import { TdObject } from '../tdkit/TdTypes';

// 缓存上限。取代旧的 21 个自动下载开关：用户只需回答"最多占多少"，
// 超出后由 TDLib 按最久未使用顺序淘汰。
//
// optimizeStorage 的语义要小心：size 传 0 是"删干净"而不是"不限"
// （StorageApi.clearCacheSelection 正是靠这一点做一键清理）。所以这里
// 用 0 表示"不限"并在调用前拦截，绝不把 0 传给 TDLib。
export const CACHE_LIMIT_UNLIMITED: number = 0;
const GB: number = 1024 * 1024 * 1024;
export const CACHE_LIMIT_DEFAULT: number = 4 * GB;
export const CACHE_LIMIT_OPTIONS: number[] = [GB, 2 * GB, 4 * GB, 8 * GB, CACHE_LIMIT_UNLIMITED];

export function shouldTrimCache(limitBytes: number): boolean {
  return Number.isFinite(limitBytes) && limitBytes > 0;
}

// 切前台就收缩一次会让频繁切换的用户反复跑重操作，加最小间隔。
export const CACHE_TRIM_MIN_INTERVAL_MS: number = 30 * 60 * 1000;

export function shouldTrimNow(limitBytes: number, lastTrimAt: number, now: number): boolean {
  if (!shouldTrimCache(limitBytes)) {
    return false;
  }
  return lastTrimAt <= 0 || now - lastTrimAt >= CACHE_TRIM_MIN_INTERVAL_MS;
}

// TDLib optimizeStorage 中 ttl / count 传 -1 会启用默认值（7 天过期 / 40000 数量上限），
// 导致未满容量上限的旧视频也在 7 天后被静默淘汰。显式给 int32 上限，真正做到只按容量上限 LRU 收缩，
// 同时把例外群 ID 写入 exclude_chat_ids，确保受保护群缓存永久豁免。
export const CACHE_TRIM_NO_TTL: number = 2147483647;
export const CACHE_TRIM_NO_COUNT: number = 2147483647;

export function buildCacheTrimRequest(limitBytes: number, excludeChatIds: number[] = []): TdObject {
  const safeExclude: number[] = [];
  const seen = new Set<number>();
  for (let i: number = 0; i < excludeChatIds.length; i++) {
    const id: number = excludeChatIds[i];
    if (Number.isFinite(id) && id !== 0 && !seen.has(id)) {
      seen.add(id);
      safeExclude.push(Math.trunc(id));
    }
  }
  const request: TdObject = { '@type': 'optimizeStorage' };
  request['size'] = limitBytes;
  request['ttl'] = CACHE_TRIM_NO_TTL;
  request['count'] = CACHE_TRIM_NO_COUNT;
  request['immunity_delay'] = -1;
  request['file_types'] = [];
  request['chat_ids'] = [];
  request['exclude_chat_ids'] = safeExclude;
  request['return_deleted_file_statistics'] = false;
  request['chat_limit'] = 0;
  return request;
}
