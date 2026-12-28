import { isWideSheetViewport } from './wideFoldableAdapt';
import { widthBreakpointOfVp } from './layoutBreakpoint';

// 宽屏（md ≥ 600vp：Mate X 展开、Pura X Max 展开、平板、2-in-1）使用居中模态半窗，
// 避免在 ≥840vp（如 Pura X Max 939vp 展开态）上默认落成无蒙层的跟手弹窗，或被写死的
// SheetType.BOTTOM 拉伸/压在左栏底部；直板机、Pura X 外屏等保持底部抽屉。
export function adaptiveSheetPreferType(widthBp: number): SheetType {
  return isWideSheetViewport(widthBp) ? SheetType.CENTER : SheetType.BOTTOM;
}

// 已有 @StorageProp('screenWidthVp') 的页面直接按窗口宽度换算，保持响应式。
export function adaptiveSheetPreferTypeByWidth(screenWidthVp: number): SheetType {
  return adaptiveSheetPreferType(widthBreakpointOfVp(screenWidthVp));
}

// 宽屏居中模态的建议宽度，直板机/外屏保持 100% 铺满。
export function adaptiveSheetWidth(widthBp: number, wideWidth: number = 520): Length {
  return isWideSheetViewport(widthBp) ? wideWidth : '100%';
}

// 紧凑屏幕（如 Pura X 326×326vp 外屏）固定高度半模态的高度钳制。
export function clampedSheetHeight(preferredVp: number, screenHeightVp: number): number {
  if (!Number.isFinite(screenHeightVp) || screenHeightVp <= 0) {
    return preferredVp;
  }
  const maxVp: number = Math.max(200, Math.floor(screenHeightVp * 0.86));
  return Math.min(preferredVp, maxVp);
}
