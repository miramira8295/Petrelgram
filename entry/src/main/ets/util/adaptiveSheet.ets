import { isWideSheetViewport } from './wideFoldableAdapt';
import { widthBreakpointOfVp } from './layoutBreakpoint';

// 宽屏（md ≥ 600vp：Mate X 展开、Pura X Max 展开、三折叠 M/G 态、平板、2-in-1）重内容
// 表单/列表半模态使用居中模态半窗；直板机、Pura X 外屏等保持底部抽屉。
export function adaptiveSheetPreferType(widthBp: number): SheetType {
  return isWideSheetViewport(widthBp) ? SheetType.CENTER : SheetType.BOTTOM;
}

// 轻量快捷操作/配置微调半模态：窗口宽 < 600vp 退回底部抽屉，≥ 600vp 采用官方推荐的
// 跟手半模态（SheetType.POPUP），缩短折叠屏大屏上的手指操作路径。
export function adaptivePopupSheetPreferType(widthBp: number): SheetType {
  return isWideSheetViewport(widthBp) ? SheetType.POPUP : SheetType.BOTTOM;
}

// 已有 @StorageProp('screenWidthVp') 的页面直接按窗口宽度换算，保持响应式。
export function adaptiveSheetPreferTypeByWidth(screenWidthVp: number): SheetType {
  return adaptiveSheetPreferType(widthBreakpointOfVp(screenWidthVp));
}

export function adaptivePopupSheetPreferTypeByWidth(screenWidthVp: number): SheetType {
  return adaptivePopupSheetPreferType(widthBreakpointOfVp(screenWidthVp));
}

// 大屏（md ≥ 600vp）工具栏轻量确认/选择弹框优先使用跟手弹框（PopoverDialog），
// 窄屏（sm/xs）使用常规居中弹框。
export function shouldUsePopoverDialog(widthBp: number): boolean {
  return isWideSheetViewport(widthBp);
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
