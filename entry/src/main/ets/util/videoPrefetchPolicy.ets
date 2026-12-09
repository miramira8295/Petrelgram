import { HIGH_WATER_BYTES, PREPARE_HEAD_BYTES, PREPARE_TAIL_BYTES } from '../services/VideoStreamSession';

// 视频气泡出现时**两阶段起播预取**的判据与取块规则（纯函数，全部有单测）。
//
// 【两阶段顺序设计】
// 旧版先串行下完 20MB 头块再拉 1MB 尾块：非 faststart MP4 在用户 1 秒内点开时，
// 尾块还没拿到导致首帧空等。新版改为：
//   1. 起播头块（0..PREPARE_HEAD_BYTES = 2MB）——最快几十毫秒落地，同时用于探测 MP4 moov 位置；
//   2. 尾块（fileSize-1MB..fileSize）——仅在非 faststart 或容器未知时拉取（faststart MP4 由预取器自动跳过）；
//   3. 深度头块扩充（2MB..20MB）——补满用户拍定的 20MB 预读，够播几十秒不卡顿。
//
// 【流量】Wi-Fi 与蜂窝一律预取，VPN 同样放行；漫游、无网、未知网络、省电模式不预取。
// 【归属】被认领的文件（正在播放/查看、用户点过下载、进了下载管理器）既不发预取，也不取消。

export const MAX_CONCURRENT_VIDEO_PREFETCH: number = 3;

// 首阶段起播头块大小（2MB，与 VideoStreamSession.PREPARE_HEAD_BYTES 对齐）。
export const VIDEO_PREFETCH_BOOTSTRAP_BYTES: number = PREPARE_HEAD_BYTES;

// 总头块预取目标大小（20MB，必须不低于 HIGH_WATER_BYTES）。
export const VIDEO_PREFETCH_HEAD_BYTES: number = 20 * 1024 * 1024;

// 气泡在视口里停够这么久才开下载，过滤快速滑动。
export const VIDEO_PREFETCH_DWELL_MS: number = 400;

export type VideoPrefetchStage = 'bootstrap' | 'tail' | 'extend' | 'full';

export interface PrefetchDecisionInput {
  network: string;        // KEY_CURRENT_NETWORK_TYPE：wifi | mobile | roaming | none | other
  powerSaving: boolean;
  alreadyLocal: boolean;  // videoPath 非空
  fileClaimed: boolean;   // MessageStore.isVideoFileClaimed
  fileId: number;
}

export interface VideoPrefetchRange {
  offset: number;
  limit: number;
  stage?: VideoPrefetchStage;
}

export function prefetchRefusalReason(input: PrefetchDecisionInput): string {
  if (input.fileId === 0) {
    return 'not-video';
  }
  if (input.alreadyLocal) {
    return 'local';
  }
  if (input.fileClaimed) {
    return 'claimed';
  }
  if (input.powerSaving) {
    return 'power-saving';
  }
  if (input.network === 'wifi' || input.network === 'mobile' || input.network === 'vpn') {
    return '';
  }
  return `network=${input.network}`;
}

export function prefetchAllowed(input: PrefetchDecisionInput): boolean {
  return prefetchRefusalReason(input) === '';
}

// 尺寸未知（0）时只要头块（limit=0 在 TDLib 里是"下到 EOF"，不能用于预取）。
// 超过 2MB 的视频拆为：2MB 起播头 → 1MB 尾（faststart 运行时自动跳过）→ 扩充至 20MB（或 EOF）。
export function prefetchRanges(fileSize: number): VideoPrefetchRange[] {
  if (fileSize <= 0) {
    return [{ offset: 0, limit: VIDEO_PREFETCH_HEAD_BYTES, stage: 'full' }];
  }
  if (fileSize <= VIDEO_PREFETCH_BOOTSTRAP_BYTES) {
    return [{ offset: 0, limit: fileSize, stage: 'full' }];
  }
  const headCap: number = Math.min(fileSize, VIDEO_PREFETCH_HEAD_BYTES);
  const bootstrap: number = Math.min(VIDEO_PREFETCH_BOOTSTRAP_BYTES, headCap);
  const tailSize: number = Math.min(PREPARE_TAIL_BYTES, fileSize);
  const tailOffset: number = Math.max(0, fileSize - tailSize);
  const ranges: VideoPrefetchRange[] = [
    { offset: 0, limit: bootstrap, stage: 'bootstrap' }
  ];
  if (tailOffset >= bootstrap) {
    ranges.push({ offset: tailOffset, limit: tailSize, stage: 'tail' });
  }
  const extendEnd: number = tailOffset >= bootstrap ? Math.min(headCap, tailOffset) : headCap;
  if (extendEnd > bootstrap) {
    ranges.push({ offset: bootstrap, limit: extendEnd - bootstrap, stage: 'extend' });
  }
  return ranges;
}

export function minPrefetchHeadBytes(): number {
  return HIGH_WATER_BYTES;
}
