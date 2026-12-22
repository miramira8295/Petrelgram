// 文件夹/页签角标的统计规则（issue #155）。
// Telegram 的口径：数**全部**有未读消息的会话（静音的也算），颜色由"有没有未静音的"
// 决定——有就蓝，全是静音就灰。原来只数未静音的，一个文件夹全是静音频道时角标是 0。
export interface UnreadBadgeSource {
  unreadCount: number;
  muted: boolean;
}

export interface UnreadBadgeCounts {
  total: number;
  unmuted: number;
}

export function foldUnreadBadge(sources: UnreadBadgeSource[]): UnreadBadgeCounts {
  let total: number = 0;
  let unmuted: number = 0;
  for (const s of sources) {
    if (s.unreadCount <= 0) {
      continue;
    }
    total++;
    if (!s.muted) {
      unmuted++;
    }
  }
  return { total, unmuted };
}

export function resolveDockChatUnreadCount(
  viewingChatList: boolean,
  activeFolderKey: string,
  mainUnmutedCount: number,
  activeFolderUnmutedCount: number
): number {
  if (!viewingChatList || activeFolderKey === '' || activeFolderKey === 'main') {
    return Math.max(0, mainUnmutedCount);
  }
  return Math.max(0, activeFolderUnmutedCount);
}

export function hasOtherUnmutedUnread(
  mainUnmutedCount: number,
  mainUnmutedIds: number[],
  activeFolderUnmutedIds: number[]
): boolean {
  if (mainUnmutedCount <= 0 && mainUnmutedIds.length === 0) {
    return false;
  }
  const activeSet: Set<number> = new Set<number>(activeFolderUnmutedIds);
  for (let i = 0; i < mainUnmutedIds.length; i++) {
    if (!activeSet.has(mainUnmutedIds[i])) {
      return true;
    }
  }
  return mainUnmutedCount > activeSet.size;
}

export function shouldShowFolderReminderDot(
  badgeKey: string,
  selected: boolean,
  count: number,
  hasUnmuted: boolean
): boolean {
  if (selected) {
    return false;
  }
  if (badgeKey === 'main') {
    return hasUnmuted;
  }
  return count > 0 && hasUnmuted;
}

export function resolveUnreadFlipUp(
  previousCount: number,
  nextCount: number,
  fallbackUp: boolean
): boolean {
  if (previousCount > 0 && nextCount > 0 && previousCount !== nextCount) {
    return nextCount > previousCount;
  }
  return fallbackUp;
}

export function canAnimateUnreadNumericFlip(
  count: number,
  maxPlainCount: number,
  smoothTransitions: boolean
): boolean {
  return smoothTransitions && count > 0 && count <= maxPlainCount;
}
