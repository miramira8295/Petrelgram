// Pure strategy for PC/2in1 and freeform window immersive title-bar decor,
// top-right three-button avoidance, and minimum window bounds.
// No @kit.* imports so Hypium unit tests run without UIAbility/Window mocks.

export const KEY_WINDOW_DECOR_IMMERSIVE: string = 'windowDecorImmersive';
export const KEY_WINDOW_TITLE_AVOID_RIGHT_VP: string = 'windowTitleButtonAvoidRightVp';
export const KEY_WINDOW_DECOR_HEIGHT_VP: string = 'windowDecorHeightVp';

export const DESKTOP_DECOR_HEIGHT_VP: number = 56;
export const DESKTOP_MIN_WINDOW_WIDTH_VP: number = 380;
export const DESKTOP_MIN_WINDOW_HEIGHT_VP: number = 520;

// Mirrors window.WindowStatusType numeric values in @ohos.window.d.ts.
export const WIN_STATUS_UNDEFINED: number = 0;
export const WIN_STATUS_FULL_SCREEN: number = 1;
export const WIN_STATUS_MAXIMIZE: number = 2;
export const WIN_STATUS_MINIMIZE: number = 3;
export const WIN_STATUS_FLOATING: number = 4;
export const WIN_STATUS_SPLIT_SCREEN: number = 5;

export interface WindowSizeLimitsPx {
  minWidth: number;
  minHeight: number;
}

export function shouldUseImmersiveWindowDecor(
  deviceType: string,
  isFreeWindow: boolean,
  windowStatus: number
): boolean {
  if (windowStatus === WIN_STATUS_MINIMIZE) {
    return false;
  }
  if (isFreeWindow) {
    return true;
  }
  if (deviceType === '2in1') {
    return windowStatus === WIN_STATUS_FLOATING ||
      windowStatus === WIN_STATUS_MAXIMIZE ||
      windowStatus === WIN_STATUS_FULL_SCREEN ||
      windowStatus === WIN_STATUS_SPLIT_SCREEN;
  }
  return false;
}

// TitleButtonRect fields in HarmonyOS SDK are already expressed in vp.
export function titleButtonAvoidRightVp(
  rectWidthVp: number,
  rectRightVp: number,
  immersive: boolean
): number {
  if (!immersive || !Number.isFinite(rectWidthVp) || rectWidthVp <= 0) {
    return 0;
  }
  const rightGap: number = Number.isFinite(rectRightVp) && rectRightVp > 0 ? rectRightVp : 0;
  return Math.max(0, Math.ceil(rectWidthVp + rightGap));
}

export function rightCornerAvoidForPane(
  avoidRightVp: number,
  isRightmostPane: boolean
): number {
  if (!isRightmostPane || !Number.isFinite(avoidRightVp) || avoidRightVp <= 0) {
    return 0;
  }
  return avoidRightVp;
}

export function desktopWindowLimitsPx(density: number): WindowSizeLimitsPx {
  const safeDensity: number = Number.isFinite(density) && density > 0 ? density : 1;
  return {
    minWidth: Math.round(DESKTOP_MIN_WINDOW_WIDTH_VP * safeDensity),
    minHeight: Math.round(DESKTOP_MIN_WINDOW_HEIGHT_VP * safeDensity)
  };
}

export function shouldMatchBottomTopMargin(
  _topAvoidVp: number,
  immersiveDecor: boolean,
  baseShouldMatch: boolean
): boolean {
  if (immersiveDecor) {
    return false;
  }
  return baseShouldMatch;
}
