import { curves, UIContext } from '@kit.ArkUI';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerFeatureEnabled } from '../../store/AppSettings';
import { CountryOption } from './CountryData';

export function loginMotionEnabled(): boolean {
  return powerFeatureEnabled(KEY_POWER_SMOOTH_TRANSITIONS);
}

// 登录主按钮自适应前景色：
// - 默认主题走资源色 login_on_primary（浅色 #FFFFFF 配 #1477D8 为 4.51:1；深色 #0A141D 配 #57A8F2 为 7.35:1）；
// - 自定义强调色按 WCAG 相对亮度选白字或深墨字，保证主按钮对比度 >= 4.5:1。
function srgbChannelLuminance(v: number): number {
  const c: number = v / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

export function loginOnAccentColor(primary: ResourceColor): ResourceColor {
  if (typeof primary !== 'string' || primary.length !== 7 || !primary.startsWith('#')) {
    return $r('app.color.login_on_primary');
  }
  const r: number = parseInt(primary.substring(1, 3), 16);
  const g: number = parseInt(primary.substring(3, 5), 16);
  const b: number = parseInt(primary.substring(5, 7), 16);
  if (isNaN(r) || isNaN(g) || isNaN(b)) {
    return $r('app.color.login_on_primary');
  }
  const lum: number = 0.2126 * srgbChannelLuminance(r) +
    0.7152 * srgbChannelLuminance(g) +
    0.0722 * srgbChannelLuminance(b);
  const whiteContrast: number = 1.05 / (lum + 0.05);
  return whiteContrast >= 4.5 ? Color.White : '#0A141D';
}

// 阶段切换的声明式转场（@performance/hp-arkui-use-transition-to-replace-animateto）：
// 仅动 translate 与 opacity，不触发逐帧布局计算；省电/减少动效时退化为无动效。
export function loginStageTransition(forward: boolean = true): TransitionEffect {
  if (!loginMotionEnabled()) {
    return TransitionEffect.IDENTITY;
  }
  const enterOffset: number = forward ? 20 : -20;
  const exitOffset: number = forward ? -14 : 14;
  return TransitionEffect.asymmetric(
    TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: enterOffset }))
      .animation({ curve: curves.springMotion(0.34, 0.88) }),
    TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: exitOffset }))
      .animation({ duration: 150, curve: Curve.EaseIn })
  );
}

export function loginBannerTransition(): TransitionEffect {
  if (!loginMotionEnabled()) {
    return TransitionEffect.IDENTITY;
  }
  return TransitionEffect.OPACITY
    .combine(TransitionEffect.translate({ y: -4 }))
    .animation({ duration: 180, curve: Curve.EaseOut });
}

// 验证码/密码错误时的关键帧轻抖（HarmonyOS keyframeAnimateTo，API 11+ 全兼容）。
// 仅改变 translate({ x })，零布局重排。
export function runLoginShakeKeyframe(
  uiContext: UIContext,
  setOffset: (x: number) => void
): void {
  if (!loginMotionEnabled()) {
    setOffset(0);
    return;
  }
  try {
    uiContext.keyframeAnimateTo({ iterations: 1 }, [
      { duration: 48, curve: Curve.EaseOut, event: (): void => { setOffset(-7); } },
      { duration: 54, curve: Curve.EaseInOut, event: (): void => { setOffset(6); } },
      { duration: 52, curve: Curve.EaseInOut, event: (): void => { setOffset(-4); } },
      { duration: 50, curve: Curve.EaseInOut, event: (): void => { setOffset(2); } },
      { duration: 46, curve: Curve.EaseOut, event: (): void => { setOffset(0); } }
    ]);
  } catch (_err) {
    setOffset(0);
  }
}

export type LoginBannerTone = 'error' | 'success' | 'info';

// 统一的行内状态反馈（图标 + 文字双通道，不单靠颜色区分）。
@Component
export struct LoginStatusBanner {
  @Prop message: string = '';
  @Prop tone: LoginBannerTone = 'error';

  private iconResource(): Resource {
    if (this.tone === 'success') {
      return $r('sys.symbol.checkmark_circle');
    }
    return $r('sys.symbol.exclamationmark_circle');
  }

  private toneColor(): Resource {
    if (this.tone === 'success') {
      return $r('app.color.login_ok');
    }
    return $r('app.color.login_err');
  }

  build() {
    Row({ space: 6 }) {
      SymbolGlyph(this.iconResource())
        .fontSize(15)
        .fontColor([this.toneColor()]);
      Text(this.message)
        .fontSize(13)
        .fontColor(this.toneColor())
        .lineHeight(18)
        .textAlign(TextAlign.Start)
        .constraintSize({ maxWidth: '92%' });
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
    .transition(loginBannerTransition());
  }
}

// 国家/地区抽屉 LazyForEach 数据源：避免 ~230 条全量渲染导致搜索键入掉帧。
export class CountryListDataSource implements IDataSource {
  private items: CountryOption[] = [];
  private listeners: DataChangeListener[] = [];

  constructor(initial: CountryOption[] = []) {
    this.items = initial;
  }

  replaceAll(next: CountryOption[]): void {
    this.items = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): CountryOption {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx: number = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }
}
