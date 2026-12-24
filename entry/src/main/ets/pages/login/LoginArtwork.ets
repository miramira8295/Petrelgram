import { curves } from '@kit.ArkUI';
import { LoginArtworkKind } from '../../util/loginCodePresentation';
import { KEY_POWER_ACTIVE, KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { loginMotionEnabled } from './LoginUiParts';

function artworkResourceOf(kind: LoginArtworkKind): Resource {
  if (kind === 'mail') { return $r('app.media.login_art_mail'); }
  if (kind === 'call') { return $r('app.media.login_art_call'); }
  if (kind === 'lock') { return $r('app.media.login_art_lock'); }
  if (kind === 'user') { return $r('app.media.login_art_user'); }
  return $r('app.media.login_art_device');
}

// 登录辅助插画（验证设备 / 邮箱 / 来电 / 两步验证锁 / 注册用户）。
// 素材已离线高分栅格化为 @3x PNG，规避 ArkUI SVG 对 feDropShadow 和嵌套 svg 的兼容差异；
// 启用 renderGroup 离屏缓存，缩放或阶段转场时零重复绘制。
@Component
export struct LoginArtwork {
  @Prop kind: LoginArtworkKind = 'device';
  @Prop artWidth: number = 142;
  @Prop artHeight: number = 109;
  @StorageProp(KEY_POWER_SMOOTH_TRANSITIONS) private smoothTransitions: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;
  @State private entered: boolean = false;

  aboutToAppear(): void {
    void this.smoothTransitions;
    void this.powerActive;
    if (!loginMotionEnabled()) {
      this.entered = true;
      return;
    }
    this.entered = false;
    setTimeout((): void => {
      this.entered = true;
    }, 30);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Image(artworkResourceOf(this.kind))
        .width(this.artWidth)
        .height(this.artHeight)
        .objectFit(ImageFit.Contain)
        .draggable(false)
        .renderGroup(true)
        .scale({
          x: this.entered ? 1 : 0.92,
          y: this.entered ? 1 : 0.92
        })
        .opacity(this.entered ? 1 : 0)
        .animation(loginMotionEnabled()
          ? { curve: curves.springMotion(0.32, 0.84) }
          : { duration: 0 });
    }
    .width(this.artWidth)
    .height(this.artHeight)
    .accessibilityLevel('no');
  }
}
