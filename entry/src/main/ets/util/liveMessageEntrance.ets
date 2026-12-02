// 实时新消息入场动效与列表平滑顶起（B1）的纯决策函数。
//
// 设计目标：
//   1. 滚动热路径绝对零开销：非实时新增行不挂任何动画属性，历史翻页、复用重绑、
//      普通状态更新均不建动画上下文；
//   2. 新消息到达/发出且用户位于底部容差内时，新气泡（克制轻滑：淡入 + 18vp 上浮，
//      非对称出场 IDENTITY）与列表平滑上推同步发生；
//   3. 隔离程序化平滑贴底与用户手动滑屏，避免误触 fastScroll / scrollActiveNow /
//      占位降级 / 冻结 MessageStore 后续 update；用户手指随时可接管打断。

export const LIVE_MESSAGE_ENTER_DURATION_MS: number = 240;
export const LIVE_MESSAGE_ENTER_TRANSLATE_Y: number = 18;
// 长列表下 List.scrollToIndex(last, true, END) 在 1 帧后（16ms）启动；给新行转场
// 对齐相同的 16ms 起播延时，避免新行先在视口下方空播两帧再与列表错位。
export const LIVE_MESSAGE_ENTER_DELAY_MS: number = 16;
// 单次快照突发超过该行数（或离尾部过远）时降级为无动画直达底部，避免长距离
// scrollToIndex(..., true) 沿途加载大量 item（官方 ts-container-scroll 性能提醒）。
export const LIVE_MESSAGE_BURST_ANIM_LIMIT: number = 5;
export const LIVE_MESSAGE_SMOOTH_MAX_DISTANCE_ROWS: number = 7;
export const LIVE_MESSAGE_ENTRANCE_TTL_MS: number = 1200;
export const LIVE_TAIL_FOLLOW_DELAY_MS: number = 16;
export const LIVE_TAIL_SMOOTH_SETTLE_MS: number = 320;
export const PROGRAMMATIC_TAIL_SCROLL_GUARD_MS: number = 500;

export type LiveTailPushMode = 'none' | 'short_animate_to' | 'smooth_scroll_to_index';

export interface LiveTailPushInput {
  durationMs: number;
  appendedCount: number;
  stackFromEnd: boolean;
  userScrolling: boolean;
  distanceFromTailRows: number;
}

export interface LiveTailPushPlan {
  mode: LiveTailPushMode;
  enterDurationMs: number;
  enterDelayMs: number;
}

// 识别「纯尾部新增」行的稳定 rowId。
// - 只有长度严格增长、且新增行数在突发阈值内才返回；
// - 前置检查旧末行仍落在原下标，排除前插翻页、整窗重加载与相册原地合并；
// - 空会话首条（prevRowIds 为空）也视为有效尾部新增；
// - 使用稳定 rowId 而非消息 id，发送中→服务端回执换 id 时长度不变，绝不二次播动画。
export function liveTailAppendRowIds(
  prevRowIds: number[],
  nextRowIds: number[],
  maxCount: number = LIVE_MESSAGE_BURST_ANIM_LIMIT
): number[] {
  const prevLen: number = prevRowIds.length;
  const nextLen: number = nextRowIds.length;
  const added: number = nextLen - prevLen;
  if (added <= 0 || added > maxCount) {
    return [];
  }
  if (prevLen > 0 && nextRowIds[prevLen - 1] !== prevRowIds[prevLen - 1]) {
    return [];
  }
  const appended: number[] = [];
  for (let i = prevLen; i < nextLen; i++) {
    const rowId: number = nextRowIds[i];
    if (rowId > 0) {
      appended.push(rowId);
    }
  }
  return appended;
}

// 决定本次实时尾部新增采取哪条协同策略：
// - 'short_animate_to'：未满一屏（stackFromEnd=true）时无滚动余量，用一次性
//   animateTo 包裹本次追加让上方有限几行平滑上移，新行转场 delay=0 同帧起播；
// - 'smooth_scroll_to_index'：已满一屏时用 B1（scrollToIndex(last, true, END)），
//   零 animateTo 布局重排，新行转场 delay=16ms 与下一帧滚动对齐起播；
// - 'none'：动效关闭 / 省电 / 用户正在手动滚动 / 突发刷屏 / 距尾部过远时直接静默贴底。
export function planLiveTailPush(input: LiveTailPushInput): LiveTailPushPlan {
  if (input.durationMs <= 0 || input.appendedCount <= 0 ||
    input.appendedCount > LIVE_MESSAGE_BURST_ANIM_LIMIT || input.userScrolling) {
    return { mode: 'none', enterDurationMs: 0, enterDelayMs: 0 };
  }
  if (input.stackFromEnd) {
    return { mode: 'short_animate_to', enterDurationMs: input.durationMs, enterDelayMs: 0 };
  }
  if (input.distanceFromTailRows > LIVE_MESSAGE_SMOOTH_MAX_DISTANCE_ROWS) {
    return { mode: 'none', enterDurationMs: 0, enterDelayMs: 0 };
  }
  return {
    mode: 'smooth_scroll_to_index',
    enterDurationMs: input.durationMs,
    enterDelayMs: LIVE_MESSAGE_ENTER_DELAY_MS
  };
}

// 仅当由本会话发起的平滑贴底仍处在有效看门狗窗口内、且用户手指未按在列表上时，
// 才抑制滚动降级副作用（fastScroll / scrollActiveNow / 占位 / 暂停贴纸）。
export function shouldSuppressScrollSideEffects(
  programmaticActive: boolean,
  touchActive: boolean,
  nowMs: number,
  untilMs: number
): boolean {
  return programmaticActive && !touchActive && nowMs < untilMs;
}
