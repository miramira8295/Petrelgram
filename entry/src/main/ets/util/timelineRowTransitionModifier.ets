import { LIVE_MESSAGE_ENTER_TRANSLATE_Y } from './liveMessageEntrance';

// ListItem 入场转场的按需 AttributeModifier（HarmonyOS API 20+ 支持在
// AttributeModifier 中调用 transition(effect, onFinish)）。
//
// 为什么用 AttributeModifier 而不是给每行直接链式写 `.transition(...)`：
//   1. 滚动热路径里 99.9% 的行既不在首屏揭示窗、也不是实时新到达消息，直接返回
//      NOOP 单例——applyNormalAttribute 为空，完全不向 ArkUI 下发 transition 属性，
//      零 TransitionEffect 分配、零修饰器实例分配；
//   2. 真正需要动画的行挂在 ListItem 外壳层（而非 @ReusableV2 气泡内部），复用池
//      命中时也能 100% 稳定触发入场转场，且统一覆盖文本/媒体/相册/贴纸所有消息类型；
//   3. 出场一律 TransitionEffect.IDENTITY，虚拟滚动拆行零销毁延迟。
export class TimelineRowTransitionModifier implements AttributeModifier<CommonAttribute> {
  private readonly effect: TransitionEffect | null;
  private readonly onFinish?: (transitionIn: boolean) => void;

  constructor(effect: TransitionEffect | null, onFinish?: (transitionIn: boolean) => void) {
    this.effect = effect;
    this.onFinish = onFinish;
  }

  get active(): boolean {
    return this.effect !== null;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    if (this.effect === null) {
      return;
    }
    if (this.onFinish !== undefined) {
      instance.transition(this.effect, this.onFinish);
    } else {
      instance.transition(this.effect);
    }
  }
}

export const NOOP_TIMELINE_ROW_TRANSITION_MODIFIER: TimelineRowTransitionModifier =
  new TimelineRowTransitionModifier(null);

export function createInitialRowFadeModifier(durationMs: number, delayMs: number): TimelineRowTransitionModifier {
  if (durationMs <= 0) {
    return NOOP_TIMELINE_ROW_TRANSITION_MODIFIER;
  }
  const effect: TransitionEffect = TransitionEffect.asymmetric(
    TransitionEffect.OPACITY
      .animation({ duration: durationMs, delay: Math.max(0, delayMs), curve: Curve.EaseOut })
      .combine(TransitionEffect.translate({ y: 2 }))
      .combine(TransitionEffect.scale({ x: 0.99, y: 0.99 })),
    TransitionEffect.IDENTITY
  );
  return new TimelineRowTransitionModifier(effect);
}

// 实时新消息入场：克制轻滑（opacity 0→1 + translateY 18→0，FastOutSlowIn，出场 IDENTITY）。
export function createLiveMessageEntranceModifier(
  durationMs: number,
  delayMs: number,
  onFinish?: () => void
): TimelineRowTransitionModifier {
  if (durationMs <= 0) {
    return NOOP_TIMELINE_ROW_TRANSITION_MODIFIER;
  }
  const effect: TransitionEffect = TransitionEffect.asymmetric(
    TransitionEffect.OPACITY
      .animation({ duration: durationMs, delay: Math.max(0, delayMs), curve: Curve.FastOutSlowIn })
      .combine(TransitionEffect.translate({ y: LIVE_MESSAGE_ENTER_TRANSLATE_Y })),
    TransitionEffect.IDENTITY
  );
  const finishCb: ((transitionIn: boolean) => void) | undefined = onFinish !== undefined
    ? (transitionIn: boolean): void => {
      if (transitionIn) {
        onFinish();
      }
    }
    : undefined;
  return new TimelineRowTransitionModifier(effect, finishCb);
}
