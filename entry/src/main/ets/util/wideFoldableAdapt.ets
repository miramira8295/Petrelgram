import { HEIGHT_BP_MD, WIDTH_BP_MD, WIDTH_BP_SM, isSmallSquare } from './layoutBreakpoint';

// 阔折叠 / 折叠屏 / 多窗自适应纯计算工具（无 Kit 运行时依赖，便于宿主单测直接校验）。
//
// 典型阔折叠规格（华为官方文档《阔折叠/阔直板应用开发》）：
//   · Pura X 折叠外屏：326 × 326vp（1:1，sm × md）
//   · Pura X 展开内屏：440 × 707vp（16:10，sm × lg）
//   · Pura X Max 折叠外屏：459 × 672vp（14:10，sm × lg）
//   · Pura X Max 展开内屏：939 × 664vp（10:14，lg × sm）
//   · Pura X View 阔直板：440 × 744vp（16:9.5，sm × lg）

// 紧凑高度阔屏（含小方形屏）：高度偏矮的手机/阔折叠态启用上滑隐藏底栏与标题栏，
// 提高有效浏览高度；常规高屏直板机（通常 800~930vp）不受影响。
export const COMPACT_IMMERSIVE_MAX_HEIGHT_VP: number = 720;

export function isCompactHeightImmersive(
  widthBp: number,
  heightBp: number,
  screenHeightVp: number
): boolean {
  if (isSmallSquare(widthBp, heightBp)) {
    return true;
  }
  return widthBp === WIDTH_BP_SM &&
    Number.isFinite(screenHeightVp) &&
    screenHeightVp > 0 &&
    screenHeightVp <= COMPACT_IMMERSIVE_MAX_HEIGHT_VP;
}

// 宽屏半模态判定（md ≥ 600vp 时采用居中模态或自适应形态，手机仍走底部半模态）。
export function isWideSheetViewport(widthBp: number): boolean {
  return widthBp >= WIDTH_BP_MD;
}

// 按实际可用宽度自适应媒体网格列数：
//   < 440vp → 3 列（常规手机、Pura X 326vp 外屏）
//   440~679vp → 4 列（Pura X 440vp 展开、Pura X Max 459vp 外屏、分栏侧栏）
//   680~959vp → 5 列（Mate X 展开、Pura X Max 939vp 展开）
//   ≥ 960vp → 6 列（大平板 / 2-in-1 横屏）
export function adaptiveMediaGridColumns(widthVp: number): number {
  if (!Number.isFinite(widthVp) || widthVp < 440) {
    return 3;
  }
  if (widthVp < 680) {
    return 4;
  }
  if (widthVp < 960) {
    return 5;
  }
  return 6;
}

export function mediaGridColumnsTemplate(columns: number): string {
  const count: number = Math.max(1, Math.floor(columns));
  return Array<string>(count).fill('1fr').join(' ');
}

// 二维码弹窗在小方形屏（326×326vp）上按短边等比缩放，避免裁切复制栏与重试按钮。
export function compactQrSize(screenW: number, screenH: number): number {
  const w: number = Number.isFinite(screenW) && screenW > 0 ? screenW : 390;
  const h: number = Number.isFinite(screenH) && screenH > 0 ? screenH : 844;
  const shortSide: number = Math.min(w, h);
  if (shortSide >= 390) {
    return 220;
  }
  return Math.max(128, Math.min(220, Math.floor(shortSide - 160)));
}

export function compactQrDialogPadding(screenW: number, screenH: number): number {
  const w: number = Number.isFinite(screenW) && screenW > 0 ? screenW : 390;
  const h: number = Number.isFinite(screenH) && screenH > 0 ? screenH : 844;
  return Math.min(w, h) < 380 ? 14 : 24;
}

// 贴纸头像弹窗高度上限（原固定 400vp 在 326vp 外屏上必定溢出）。
export function compactStickerAvatarSheetHeight(screenH: number): number {
  if (!Number.isFinite(screenH) || screenH <= 0) {
    return 400;
  }
  return Math.min(400, Math.max(200, Math.floor(screenH * 0.78)));
}

// 贴纸长按预览弹窗边长（原固定 240vp，小方形屏上按短边收缩避免超出屏幕）。
export function compactStickerPreviewBox(screenW: number, screenH: number): number {
  const w: number = Number.isFinite(screenW) && screenW > 0 ? screenW : 390;
  const h: number = Number.isFinite(screenH) && screenH > 0 ? screenH : 844;
  const shortSide: number = Math.min(w, h);
  if (shortSide >= 380) {
    return 240;
  }
  return Math.max(132, Math.min(240, Math.floor(shortSide - 110)));
}

export interface VideoNoteRecorderMetrics {
  compact: boolean;
  previewSide: number;
  ringSide: number;
  topBarHeight: number;
  topButtonSize: number;
  topIconSize: number;
  recordOuterSize: number;
  recordCircleSize: number;
  recordIconSize: number;
  bottomMargin: number;
  timerTopMargin: number;
  hintTopMargin: number;
  cancelDistanceVp: number;
}

// 圆形视频录制浮层几何计算：保证在 326×326vp 外屏、横屏小窗及常规竖屏上
// 顶栏 + 圆形取景 + 计时/提示 + 底部按住录制按钮全部完整落入可视区域。
export function computeVideoNoteRecorderMetrics(
  screenW: number,
  screenH: number,
  topSafe: number,
  bottomSafe: number
): VideoNoteRecorderMetrics {
  const w: number = Number.isFinite(screenW) && screenW > 0 ? screenW : 390;
  const h: number = Number.isFinite(screenH) && screenH > 0 ? screenH : 844;
  const safeTop: number = Number.isFinite(topSafe) && topSafe > 0 ? topSafe : 0;
  const safeBottom: number = Number.isFinite(bottomSafe) && bottomSafe > 0 ? bottomSafe : 0;
  const availH: number = Math.max(180, h - safeTop - safeBottom);
  const compact: boolean = availH < 480 || w < 350;

  if (compact) {
    const tight: boolean = availH < 340;
    const topBarHeight: number = 42;
    const topButtonSize: number = 36;
    const topIconSize: number = 18;
    const recordOuterSize: number = tight ? 64 : 74;
    const recordCircleSize: number = tight ? 56 : 64;
    const recordIconSize: number = tight ? 22 : 26;
    const timerTopMargin: number = 6;
    const hintTopMargin: number = 4;
    const bottomMargin: number = Math.max(10, safeBottom + 6);
    const chromeH: number = safeTop + topBarHeight + timerTopMargin + 18 +
      hintTopMargin + 18 + recordOuterSize + bottomMargin + 8;
    const maxRing: number = Math.floor(Math.min(w - 40, h - chromeH));
    const ringSide: number = Math.max(96, Math.min(220, maxRing));
    const previewSide: number = Math.max(84, ringSide - 12);
    return {
      compact: true,
      previewSide: previewSide,
      ringSide: ringSide,
      topBarHeight: topBarHeight,
      topButtonSize: topButtonSize,
      topIconSize: topIconSize,
      recordOuterSize: recordOuterSize,
      recordCircleSize: recordCircleSize,
      recordIconSize: recordIconSize,
      bottomMargin: bottomMargin,
      timerTopMargin: timerTopMargin,
      hintTopMargin: hintTopMargin,
      cancelDistanceVp: 44
    };
  }

  const topBarHeight: number = 56;
  const recordOuterSize: number = 96;
  const recordCircleSize: number = 84;
  const recordIconSize: number = 30;
  const timerTopMargin: number = 18;
  const hintTopMargin: number = 8;
  const bottomMargin: number = Math.max(48, safeBottom + 20);
  const chromeH: number = safeTop + topBarHeight + timerTopMargin + 22 +
    hintTopMargin + 22 + recordOuterSize + bottomMargin + 16;
  const maxRing: number = Math.floor(Math.min(w - 48, h - chromeH));
  const ringSide: number = Math.max(140, Math.min(276, maxRing));
  const previewSide: number = Math.max(124, ringSide - 16);
  return {
    compact: false,
    previewSide: previewSide,
    ringSide: ringSide,
    topBarHeight: topBarHeight,
    topButtonSize: 44,
    topIconSize: 22,
    recordOuterSize: recordOuterSize,
    recordCircleSize: recordCircleSize,
    recordIconSize: recordIconSize,
    bottomMargin: bottomMargin,
    timerTopMargin: timerTopMargin,
    hintTopMargin: hintTopMargin,
    cancelDistanceVp: 70
  };
}

// 保留给单测确认小方形态常量仍与 layoutBreakpoint 一致。
export function isSmallSquareSize(widthBp: number, heightBp: number): boolean {
  return widthBp === WIDTH_BP_SM && heightBp === HEIGHT_BP_MD;
}
