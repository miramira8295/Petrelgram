// 折叠状态机、相机开合重选与悬停折痕区纯计算工具（无 Kit 依赖，可直接宿主单测）。
//
// 常量值与 @kit.ArkUI display.FoldStatus 逐一对应（由 FoldHover.test.ets 钉住）：
//   0 = UNKNOWN, 1 = EXPANDED, 2 = FOLDED, 3 = HALF_FOLDED
//   11 = EXPANDED_WITH_SECOND_EXPANDED（三折叠 G 态）
//   12 = FOLDED_WITH_SECOND_EXPANDED
//   13 = HALF_FOLDED_WITH_SECOND_EXPANDED
//   21 = EXPANDED_WITH_SECOND_HALF_FOLDED（三折叠 M↔G 过渡）
//   22 = FOLDED_WITH_SECOND_HALF_FOLDED
//   23 = HALF_FOLDED_WITH_SECOND_HALF_FOLDED

export const FOLD_STATUS_UNKNOWN: number = 0;
export const FOLD_STATUS_EXPANDED: number = 1;
export const FOLD_STATUS_FOLDED: number = 2;
export const FOLD_STATUS_HALF_FOLDED: number = 3;
export const FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED: number = 11;
export const FOLD_STATUS_FOLDED_WITH_SECOND_EXPANDED: number = 12;
export const FOLD_STATUS_HALF_FOLDED_WITH_SECOND_EXPANDED: number = 13;
export const FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED: number = 21;
export const FOLD_STATUS_FOLDED_WITH_SECOND_HALF_FOLDED: number = 22;
export const FOLD_STATUS_HALF_FOLDED_WITH_SECOND_HALF_FOLDED: number = 23;

// 折痕矩形（单位：px，对应 display.Rect 结构）。
export interface CreaseRectInput {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface FoldHoverMetrics {
  // 当前是否处于有效悬停态（半折 + 横向折痕把窗口分为上下两半）。
  isHover: boolean;
  // 折痕区上沿距窗口顶部的距离（vp）。非悬停态为 0。
  creaseTopVp: number;
  // 折痕区高度（vp）。非悬停态为 0。
  creaseHeightVp: number;
  // 上半屏可用高度（vp，等于 creaseTopVp）。非悬停态为 0。
  upperHeightVp: number;
  // 下半屏起点距顶部的距离（vp，等于 creaseTopVp + creaseHeightVp）。非悬停态为 0。
  lowerTopVp: number;
  // 下半屏可用高度（vp）。非悬停态为 0。
  lowerHeightVp: number;
}

export const NO_FOLD_HOVER: FoldHoverMetrics = {
  isHover: false,
  creaseTopVp: 0,
  creaseHeightVp: 0,
  upperHeightVp: 0,
  lowerTopVp: 0,
  lowerHeightVp: 0
};

// 该折叠状态是否处于半折悬停候选（双折叠半折、三折叠主轴或副轴半折）。
export function isHalfFoldHoverStatus(foldStatus: number): boolean {
  return foldStatus === FOLD_STATUS_HALF_FOLDED ||
    foldStatus === FOLD_STATUS_HALF_FOLDED_WITH_SECOND_EXPANDED ||
    foldStatus === FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED ||
    foldStatus === FOLD_STATUS_HALF_FOLDED_WITH_SECOND_HALF_FOLDED;
}

// 依据华为官方文档《相机硬件差异》与《三折叠应用开发》：
//   1. 内外屏切换（进/出 FOLD_STATUS_FOLDED）会改变可用相机列表与镜头位置；
//   2. 三折叠双屏 M 态（EXPANDED）↔ 三屏 G 态（EXPANDED_WITH_SECOND_EXPANDED /
//      EXPANDED_WITH_SECOND_HALF_FOLDED）切换时 FoldDisplayMode 始终是 FULL，
//      必须依靠 foldStatusChange 触发相机重选与预览流重置；
//   3. 相同状态重复上报或未知状态不触发重开，防止画面闪烁。
export function shouldReopenCameraOnFoldStatus(prevStatus: number, nextStatus: number): boolean {
  if (nextStatus === FOLD_STATUS_UNKNOWN || prevStatus === nextStatus) {
    return false;
  }
  if (nextStatus === FOLD_STATUS_FOLDED || prevStatus === FOLD_STATUS_FOLDED) {
    return true;
  }
  // 三折叠 M 态（1）与 G 态（11/21/13/23）之间跨越第二折轴展开/收起。
  const prevTriple: boolean = prevStatus >= 11;
  const nextTriple: boolean = nextStatus >= 11;
  if (prevTriple !== nextTriple) {
    return true;
  }
  // 三折叠内部从半折第二屏（21）切到完全展开三屏（11）或反之。
  if ((prevStatus === FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED &&
    nextStatus === FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED) ||
    (prevStatus === FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED &&
      nextStatus === FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED)) {
    return true;
  }
  return false;
}

// 计算水平折痕区（悬停上下分屏）几何。
// 只有当设备处于半折状态、存在有效折痕矩形且折痕呈水平方向（width > height，
// 将屏幕切成上下两半）时才判定为悬停态，竖直折痕（左右对折书本态）不触发上下悬停。
export function computeFoldHoverMetrics(
  foldStatus: number,
  creaseRects: CreaseRectInput[],
  windowHeightPx: number,
  pxToVp: (px: number) => number
): FoldHoverMetrics {
  if (!isHalfFoldHoverStatus(foldStatus) || creaseRects.length === 0 ||
    !(windowHeightPx > 0) || !Number.isFinite(windowHeightPx)) {
    return NO_FOLD_HOVER;
  }
  for (let i: number = 0; i < creaseRects.length; i++) {
    const r: CreaseRectInput = creaseRects[i];
    if (!(r.width > 0) || !(r.height > 0) || r.width <= r.height) {
      continue;
    }
    if (r.top <= 0 || r.top + r.height >= windowHeightPx) {
      continue;
    }
    const winHeightVp: number = Math.max(0, pxToVp(windowHeightPx));
    const creaseTopVp: number = Math.max(0, pxToVp(r.top));
    const creaseHeightVp: number = Math.max(0, pxToVp(r.height));
    const lowerTopVp: number = Math.min(winHeightVp, creaseTopVp + creaseHeightVp);
    const lowerHeightVp: number = Math.max(0, winHeightVp - lowerTopVp);
    if (creaseTopVp < 120 || lowerHeightVp < 120) {
      continue;
    }
    return {
      isHover: true,
      creaseTopVp,
      creaseHeightVp,
      upperHeightVp: creaseTopVp,
      lowerTopVp,
      lowerHeightVp
    };
  }
  return NO_FOLD_HOVER;
}
