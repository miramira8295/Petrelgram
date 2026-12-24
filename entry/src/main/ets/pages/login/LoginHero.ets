import { curves } from '@kit.ArkUI';
import { appIconArtNoBackground, initialIconName, resolveIconName } from '../../util/appIconArt';
import { KEY_POWER_ACTIVE, KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { loginMotionEnabled } from './LoginUiParts';

// 登录页主视觉：沿用当前桌面图标的无底色图案层。
// 保留 3.2s / -6vp 缓慢上下浮动（仅动 translate，启用 renderGroup 离屏缓存），
// 并在省电/减少动效模式下完全静止；软键盘展开时平滑缩放以让出表单空间。
const DEFAULT_HERO_BOX: number = 164;
const BOB_HEIGHT: number = -6;
const BOB_DURATION_MS: number = 3200;
const BOB_DELAY_MS: number = 80;

@Component
export struct LoginHero {
  @Prop active: boolean = false;
  @Prop boxSize: number = DEFAULT_HERO_BOX;
  @Prop compact: boolean = false;
  @StorageProp(KEY_POWER_SMOOTH_TRANSITIONS) @Watch('onMotionPrefChange') private smoothTransitions: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) @Watch('onMotionPrefChange') private powerActive: boolean = false;
  @State private artReady: boolean = false;
  @State private art: Resource = $r('app.media.fg_nightflight');
  @State private bob: number = 0;
  private disposed: boolean = false;
  private bobTimer: number = -1;

  aboutToAppear(): void {
    this.disposed = false;
    const name: string | undefined = initialIconName();
    if (name === undefined) {
      resolveIconName().then((resolved: string): void => {
        if (!this.disposed) {
          this.applyArt(appIconArtNoBackground(resolved));
        }
      });
    } else {
      this.applyArt(appIconArtNoBackground(name));
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.clearBobTimer();
  }

  private clearBobTimer(): void {
    if (this.bobTimer !== -1) {
      clearTimeout(this.bobTimer);
      this.bobTimer = -1;
    }
  }

  private onMotionPrefChange(): void {
    void this.smoothTransitions;
    void this.powerActive;
    if (!loginMotionEnabled()) {
      this.clearBobTimer();
      this.bob = 0;
    } else if (this.artReady && this.bob === 0) {
      this.startBob();
    }
  }

  private applyArt(art: Resource): void {
    this.art = art;
    this.artReady = true;
    if (loginMotionEnabled()) {
      this.startBob();
    } else {
      this.bob = 0;
    }
  }

  private startBob(): void {
    if (this.bobTimer !== -1 || !loginMotionEnabled()) {
      return;
    }
    this.bobTimer = setTimeout((): void => {
      this.bobTimer = -1;
      if (!this.disposed && loginMotionEnabled()) {
        this.bob = BOB_HEIGHT;
      }
    }, BOB_DELAY_MS);
  }

  private motionOn(): boolean {
    void this.smoothTransitions;
    void this.powerActive;
    return loginMotionEnabled();
  }

  private targetScale(): number {
    if (this.active) {
      return 1.04;
    }
    return 1;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.artReady) {
        Image(this.art)
          .width(this.boxSize)
          .height(this.boxSize)
          .objectFit(ImageFit.Contain)
          .draggable(false)
          .renderGroup(true)
          .translate({ y: this.motionOn() && !this.compact ? this.bob : 0 })
          .animation(this.motionOn() && !this.compact
            ? {
                duration: BOB_DURATION_MS,
                curve: Curve.EaseInOut,
                iterations: -1,
                playMode: PlayMode.Alternate
              }
            : { duration: 160, curve: Curve.EaseOut })
          .scale({ x: this.targetScale(), y: this.targetScale() })
          .animation(this.motionOn()
            ? { curve: curves.springMotion(0.28, 0.85) }
            : { duration: 0 });
      }
    }
    .width(this.boxSize)
    .height(this.boxSize)
    .animation(this.motionOn()
      ? { curve: curves.springMotion(0.32, 0.88) }
      : { duration: 0 })
    .accessibilityLevel('no');
  }
}
