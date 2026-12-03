// 昵称旁动态表情状态的纯策略与轨道键工具（无 Kit 依赖，宿主与 Hypium 均可直接单测）。

export const MAX_ANIMATED_STATUS_TRACKS: number = 8;
export const TGS_STATUS_RENDER_PX: number = 64;
export const TGS_STATUS_FRAME_CACHE_MAX: number = 120;
export const STATUS_TRACK_IDLE_RELEASE_MS: number = 2500;
export const STATUS_WEBM_BUSY_RETRY_MS: number = 2000;

export function senderStatusAnimationKey(
  customEmojiId: string,
  format: string,
  path: string,
  uid: string
): string {
  if (customEmojiId === '' || customEmojiId === '0') {
    return '';
  }
  if (format !== 'tgs' && format !== 'webm') {
    return '';
  }
  if (format === 'tgs' && path === '') {
    return '';
  }
  if (format === 'webm' && path === '' && uid === '') {
    return '';
  }
  return `${customEmojiId}|${format}|${path}|${uid}`;
}

export function canAnimateSenderStatus(
  powerSuspended: boolean,
  gateSuspended: boolean,
  parked: boolean,
  appForeground: boolean
): boolean {
  return !powerSuspended && !gateSuspended && !parked && appForeground;
}

// 轨道预算准入：优先保持已占用名额的活跃轨道，空出名额时按订阅顺序从等待集合补位。
export function selectActiveStatusTrackKeys(
  orderedKeys: string[],
  currentActive: Set<string>,
  maxSlots: number = MAX_ANIMATED_STATUS_TRACKS
): Set<string> {
  const next: Set<string> = new Set();
  if (maxSlots <= 0) {
    return next;
  }
  for (let i: number = 0; i < orderedKeys.length && next.size < maxSlots; i++) {
    const key: string = orderedKeys[i];
    if (currentActive.has(key)) {
      next.add(key);
    }
  }
  for (let i: number = 0; i < orderedKeys.length && next.size < maxSlots; i++) {
    const key: string = orderedKeys[i];
    if (!next.has(key)) {
      next.add(key);
    }
  }
  return next;
}
