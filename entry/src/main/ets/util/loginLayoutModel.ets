// 登录页窗口适配纯函数：统一计算 320vp 窄屏、常规手机、平板横屏、分屏与
// 软键盘挤压状态下的版心宽度、侧边距、插画收缩与主按钮尺寸。

export interface LoginViewportInput {
  screenWidthVp: number;
  screenHeightVp: number;
  keyboardHeightVp: number;
  topSafeVp: number;
  bottomSafeVp: number;
  hasTopChrome: boolean;
}

export interface LoginLayoutMetrics {
  isNarrow: boolean;
  isWide: boolean;
  keyboardOpen: boolean;
  sidePaddingVp: number;
  maxFormWidthVp: number;
  primaryButtonHeightVp: number;
  inputRowHeightVp: number;
  titleFontFp: number;
  subtitleFontFp: number;
  heroVisible: boolean;
  heroBoxVp: number;
  artworkWidthVp: number;
  artworkHeightVp: number;
  qrSizeVp: number;
  topContentPaddingVp: number;
  bottomContentPaddingVp: number;
}

const MAX_FORM_WIDTH_VP: number = 430;

export function computeLoginLayout(input: LoginViewportInput): LoginLayoutMetrics {
  const width: number = input.screenWidthVp > 0 ? input.screenWidthVp : 402;
  const height: number = input.screenHeightVp > 0 ? input.screenHeightVp : 844;
  const kb: number = Math.max(0, input.keyboardHeightVp);
  const topSafe: number = Math.max(0, input.topSafeVp);
  const bottomSafe: number = Math.max(0, input.bottomSafeVp);

  const isNarrow: boolean = width <= 340;
  const isWide: boolean = width >= 600;
  const keyboardOpen: boolean = kb >= 100;
  const usableHeight: number = Math.max(220, height - kb - topSafe - bottomSafe);

  // 可用高度不足时优先压缩插画，极窄或横屏软键盘挤压时直接收起插画把空间让给表单。
  const heroVisible: boolean = usableHeight >= 370 && !(isNarrow && keyboardOpen);
  const compactHero: boolean = keyboardOpen || usableHeight < 540;

  const sidePaddingVp: number = isNarrow ? 17 : 26;
  const primaryButtonHeightVp: number = isNarrow ? 48 : 54;
  const inputRowHeightVp: number = isNarrow ? 54 : 60;
  const titleFontFp: number = isNarrow ? 26 : 29;
  const subtitleFontFp: number = isNarrow ? 14 : 15;
  const heroBoxVp: number = compactHero ? 108 : 164;
  const artworkWidthVp: number = compactHero ? 102 : 142;
  const artworkHeightVp: number = compactHero ? 78 : 109;
  const qrSizeVp: number = isNarrow ? 212 : 252;

  // 顶栏（返回原账号 / 代理设置）高度 42vp + 8vp 上偏移；有顶栏时正文留出清晰呼吸间距。
  const topChromeAllowance: number = input.hasTopChrome ? 54 : 12;
  const extraTop: number = keyboardOpen ? 8 : (usableHeight >= 660 ? 36 : 16);
  const topContentPaddingVp: number = topChromeAllowance + extraTop;
  const bottomContentPaddingVp: number = (keyboardOpen ? 16 : 28) + (keyboardOpen ? 0 : bottomSafe);

  return {
    isNarrow,
    isWide,
    keyboardOpen,
    sidePaddingVp,
    maxFormWidthVp: MAX_FORM_WIDTH_VP,
    primaryButtonHeightVp,
    inputRowHeightVp,
    titleFontFp,
    subtitleFontFp,
    heroVisible,
    heroBoxVp,
    artworkWidthVp,
    artworkHeightVp,
    qrSizeVp,
    topContentPaddingVp,
    bottomContentPaddingVp
  };
}
