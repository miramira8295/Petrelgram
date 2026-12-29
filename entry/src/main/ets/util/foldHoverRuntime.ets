import { display } from '@kit.ArkUI';
import {
  CreaseRectInput, FOLD_STATUS_UNKNOWN, FoldHoverMetrics, NO_FOLD_HOVER, computeFoldHoverMetrics
} from './foldHover';
import { px2vpUI } from './uiContext';

export function readFoldStatusSafe(): number {
  try {
    if (!display.isFoldable()) {
      return FOLD_STATUS_UNKNOWN;
    }
    return Number(display.getFoldStatus());
  } catch (_e) {
    return FOLD_STATUS_UNKNOWN;
  }
}

// 读取当前窗口下的折叠悬停折痕区（vp）。
// 非折叠屏、非半折或竖直折痕（书本态）一律返回 NO_FOLD_HOVER，永不抛异常。
export function readCurrentFoldHoverMetrics(
  windowHeightPx: number,
  pxToVp: (px: number) => number = px2vpUI
): FoldHoverMetrics {
  try {
    if (!display.isFoldable()) {
      return NO_FOLD_HOVER;
    }
    const status: number = Number(display.getFoldStatus());
    const region: display.FoldCreaseRegion = display.getCurrentFoldCreaseRegion();
    const rawRects: display.Rect[] = region.creaseRects;
    const rects: CreaseRectInput[] = [];
    for (let i: number = 0; i < rawRects.length; i++) {
      const item: display.Rect = rawRects[i];
      rects.push({
        left: item.left,
        top: item.top,
        width: item.width,
        height: item.height
      });
    }
    return computeFoldHoverMetrics(status, rects, windowHeightPx, pxToVp);
  } catch (_e) {
    return NO_FOLD_HOVER;
  }
}
