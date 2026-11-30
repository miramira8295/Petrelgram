// 点置顶条：这一下该做什么。
//
// 置顶条是个循环器——反复点会在多条置顶之间轮转，转到最后一条再点就回到
// 「当前」（最新消息）。只有成功跳过一次这条消息，才算轮完。

export const PINNED_IGNORE: string = 'ignore';   // 跳转守卫里，什么都不做
export const PINNED_RETRY: string = 'retry';     // 置顶列表没取到，重取
export const PINNED_EMPTY: string = 'empty';     // 一条置顶都没有，把条清掉
export const PINNED_LATEST: string = 'latest';   // 循环回到最新消息
export const PINNED_JUMP: string = 'jump';       // 目标已在列表里，直接滚过去
export const PINNED_LOAD: string = 'load';       // 目标不在窗口内，先去取

export interface PinnedTapInput {
  // 上一次跳转的守卫还没过期。
  busy: boolean;
  // 'loading' | 'ready' | 'error'
  loadState: string;
  // 当前显示的置顶记录和上次真正定位的置顶。0 表示没有。
  targetId: number;
  lastVisitedId: number;
}

export interface PinnedTap {
  kind: string;
  // PINNED_JUMP / PINNED_LOAD 的目标消息。
  targetId: number;
  // PINNED_JUMP 时目标在当前列表里的行号。
  index: number;
}

function tap(kind: string, targetId: number, index: number): PinnedTap {
  return { kind: kind, targetId: targetId, index: index };
}

// loadedIndexOf：目标消息在当前已加载列表里的行号，不在则返回负数。
export function pinnedTapAction(
  input: PinnedTapInput, loadedIndexOf: (messageId: number) => number
): PinnedTap {
  if (input.busy) {
    return tap(PINNED_IGNORE, 0, -1);
  }
  if (input.loadState === 'error') {
    return tap(PINNED_RETRY, 0, -1);
  }
  const targetId = input.targetId;
  if (targetId <= 0) {
    return tap(PINNED_EMPTY, 0, -1);
  }
  if (input.lastVisitedId === targetId) {
    return tap(PINNED_LATEST, targetId, -1);
  }
  const loaded: number = loadedIndexOf(targetId);
  return loaded >= 0
    ? tap(PINNED_JUMP, targetId, loaded) : tap(PINNED_LOAD, targetId, -1);
}
