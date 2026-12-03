import { CacheRecord } from './cacheRegistryModel';

// 后台缓存的纯逻辑（2026-09-15）：重启后该续上哪几条、来源消息里还是不是那个文件、空转重发多少次该放弃、
// 此刻该不该下（网络门控）、通知栏的汇总进度。

// 重发整份下载却一个字节都没多：多半是文件已经不可下（消息删了、没有权限）。连续这么多次就放弃，
// 免得每 2 秒空转下去。
export const MAX_IDLE_REARMS: number = 15;

// 重启应用后自动续上的：点过「后台缓存」、没被用户暂停、知道来源消息（续上之前要拿它核对文件）。
export function resumableCacheRecords(records: CacheRecord[]): CacheRecord[] {
  return records.filter((r: CacheRecord): boolean =>
    r.background && r.paused !== true && r.chatId !== 0 && r.messageId !== 0);
}

const MAX_WALK_DEPTH: number = 8;

// 消息内容里有没有这个 fileId 的文件对象。fileId 只在当前 TDLib 实例里有效：切过账号，同一个数字可能指向
// 另一个账号里的别的文件，续上之前先拿来源消息核对。
export function messageHasFile(node: Object | undefined, fileId: number, depth: number = 0): boolean {
  if (node === undefined || (node as Object | null) === null || typeof node !== 'object' || depth > MAX_WALK_DEPTH) {
    return false;
  }
  if (Array.isArray(node)) {
    for (const child of (node as Object[])) {
      if (messageHasFile(child, fileId, depth + 1)) {
        return true;
      }
    }
    return false;
  }
  const obj = node as Record<string, Object>;
  if ((obj['@type'] as string | undefined) === 'file' && (obj['id'] as number | undefined) === fileId) {
    return true;
  }
  for (const key of Object.keys(obj)) {
    if (messageHasFile(obj[key], fileId, depth + 1)) {
      return true;
    }
  }
  return false;
}

function fileIdOf(node: Object | undefined): number {
  if (node === undefined || (node as Object | null) === null || typeof node !== 'object') {
    return 0;
  }
  const obj = node as Record<string, Object>;
  const id = obj['id'] as number | undefined;
  return typeof id === 'number' && Number.isSafeInteger(id) && id > 0 ? id : 0;
}

// 从 TDLib 消息内容中提取主媒体文件的 file_id（用于刷新过期的 file_reference / file_id）。
export function primaryMessageFileId(content: Object | undefined): number {
  if (content === undefined || (content as Object | null) === null || typeof content !== 'object') {
    return 0;
  }
  const obj = content as Record<string, Object>;
  const type = obj['@type'] as string | undefined;
  if (type === 'messageVideo') {
    return fileIdOf((obj['video'] as Record<string, Object> | undefined)?.['video']);
  }
  if (type === 'messageDocument') {
    return fileIdOf((obj['document'] as Record<string, Object> | undefined)?.['document']);
  }
  if (type === 'messageAnimation') {
    return fileIdOf((obj['animation'] as Record<string, Object> | undefined)?.['animation']);
  }
  if (type === 'messageVideoNote') {
    return fileIdOf((obj['video_note'] as Record<string, Object> | undefined)?.['video']);
  }
  if (type === 'messageAudio') {
    return fileIdOf((obj['audio'] as Record<string, Object> | undefined)?.['audio']);
  }
  if (type === 'messageVoiceNote') {
    return fileIdOf((obj['voice_note'] as Record<string, Object> | undefined)?.['voice']);
  }
  if (type === 'messagePhoto') {
    const photo = obj['photo'] as Record<string, Object> | undefined;
    const sizes = photo?.['sizes'] as Array<Record<string, Object>> | undefined;
    if (Array.isArray(sizes) && sizes.length > 0) {
      return fileIdOf(sizes[sizes.length - 1]?.['photo']);
    }
  }
  return 0;
}

// TDLib 返回的文件引用过期、文件 ID 失效或已不在下载列表中的错误，可通过重取来源消息刷新。
export function isRefreshableFileError(error: Object | undefined): boolean {
  if (error === undefined || (error as Object | null) === null || typeof error !== 'object') {
    return false;
  }
  const obj = error as Record<string, Object>;
  if (obj['code'] === 400) {
    return true;
  }
  const msg = typeof obj['message'] === 'string' ? obj['message'] as string : '';
  return /FILE_REFERENCE|FILE_ID_INVALID|Invalid file identifier|File can't be downloaded|FILE_DOWNLOAD_ID_INVALID|File is not being downloaded/i.test(msg);
}

// 此刻为什么不下：'' = 该下；'wifi' = 等 Wi‑Fi；'network' = 等网络。
export const BG_WAIT_NONE: string = '';
export const BG_WAIT_WIFI: string = 'wifi';
export const BG_WAIT_NETWORK: string = 'network';

// 断网 → 等网络；蜂窝（含漫游）且「只在 Wi‑Fi 下后台缓存」、这一条没点过「用流量继续」→ 等 Wi‑Fi。
// VPN（底下承载不明）和其它网络放行，同视频预取的判法（见 services/NetworkStateService 里 'vpn' 的说明）。
export function cacheWaitReason(network: string, wifiOnly: boolean, allowCellular: boolean): string {
  if (network === 'none') {
    return BG_WAIT_NETWORK;
  }
  if ((network === 'mobile' || network === 'roaming') && wifiOnly && !allowCellular) {
    return BG_WAIT_WIFI;
  }
  return BG_WAIT_NONE;
}

export interface CacheProgressSample {
  downloaded: number;
  size: number;
}

// 通知栏汇总进度：已缓存字节之和 / 总字节之和；总大小未知的不计入。没全部下完就封顶 99。
export function aggregateCachePercent(samples: CacheProgressSample[]): number {
  let got: number = 0;
  let total: number = 0;
  for (const s of samples) {
    if (s.size > 0) {
      total += s.size;
      got += Math.min(s.size, Math.max(0, s.downloaded));
    }
  }
  return total > 0 ? Math.min(99, Math.floor(got * 100 / total)) : 0;
}
