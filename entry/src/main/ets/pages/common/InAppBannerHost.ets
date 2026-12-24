import { ComponentContent, OverlayManager, UIContext, curves } from '@kit.ArkUI';
import { accessibility } from '@kit.AccessibilityKit';
import { InAppBannerCard } from '../../util/inAppBannerModel';
import { inAppBannerController } from '../../services/InAppBannerController';
import { setBannerMeasuredHeightVp } from '../../services/InAppBannerContext';
import { AvatarView } from '../chatlist/AvatarView';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { MATERIAL_EPOCH, materialOff } from '../../util/overlayMaterial';
import { currentUIContext } from '../../util/uiContext';
import { KEY_RAW_SYSTEM_TOP_SAFE_VP } from '../../util/systemBarsWindow';
import {
  accentSoft, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { logE } from '../../util/log';

// 应用内横幅全局 OverlayManager 宿主与视图组件（对齐 UED Spec/Day/Night/Types/Privacy/Burst/Layout/Split）。
//
// 架构与走查加固要点：
//   - 通过 UIContext.getOverlayManager() 挂载单一 ComponentContent，天然位于所有 Page 之上、
//     Dialog / BindSheet / Menu / Toast 之下，无横幅时不驻留任何渲染节点；
//   - 所有展示字段（标题、话题、正文、头像、计数、读屏文案、目标消息 ID）均作为 @Component 顶层
//     @State 响应式标量直接渲染，不使用带参 @Builder 传快照对象，彻底杜绝同分支复用陈旧画面；
//   - 按下瞬间锁定 pressedCardId 与 pressedMessageId，并在 TouchType.Move 通用路径监测 8vp 位移容差；
//   - 顶部采用真实系统安全区 rawSystemTopSafeVp + 8vp，不受平板/自由窗首页边距影响；
//   - 读屏下卡片主区与关闭按钮拆分为两个独立可聚焦节点，聚焦/悬停期间暂停倒计时；
//   - 退场硬清时同步清空全部状态并立即卸载节点，不留残影或旧明文；正常退场期间短瞬拦住穿透点击。

const ENTER_DURATION_MS: number = 190;
const EXIT_DURATION_MS: number = 150;
const SWIPE_DISMISS_VP: number = 24;
const TAP_SLOP_VP: number = 8;
const MAX_BANNER_WIDTH_VP: number = 460;
const KEY_BANNER_EPOCH: string = 'inAppBannerRenderEpoch';

interface BannerRenderState {
  card: InAppBannerCard | null;
  exiting: boolean;
  isMergeUpdate: boolean;
  hard: boolean;
  seq: number;
}

let renderState: BannerRenderState = {
  card: null,
  exiting: false,
  isMergeUpdate: false,
  hard: false,
  seq: 0
};

function publishRenderState(next: BannerRenderState): void {
  renderState = next;
  AppStorage.setOrCreate<number>(KEY_BANNER_EPOCH, next.seq);
}

function announcePolitely(text: string): void {
  if (text === '') { return; }
  try {
    const info: accessibility.EventInfo = new accessibility.EventInfo(
      'announceForAccessibilityNotInterrupt',
      'com.miramira8295.petrelgram',
      'common'
    );
    info.textAnnouncedForAccessibility = text;
    accessibility.sendAccessibilityEvent(info).catch((): void => {});
  } catch (_e) {
    // 无障碍服务未开启或低版本不支持时静默跳过
  }
}

class BannerHostArgs {
  controller: InAppBannerOverlayController;

  constructor(controller: InAppBannerOverlayController) {
    this.controller = controller;
  }
}

export class InAppBannerOverlayController {
  private manager: OverlayManager | null = null;
  private content: ComponentContent<BannerHostArgs> | null = null;
  private removeTimer: number = -1;
  private installed: boolean = false;
  private seq: number = 0;

  install(): void {
    if (this.installed) { return; }
    this.installed = true;
    inAppBannerController.attachHost({
      render: (card: InAppBannerCard | null, isMergeUpdate: boolean, hard: boolean): void => {
        this.onRender(card, isMergeUpdate, hard);
      }
    });
  }

  private onRender(card: InAppBannerCard | null, isMergeUpdate: boolean, hard: boolean): void {
    this.clearRemoveTimer();
    if (card !== null) {
      if (!this.ensureMounted()) {
        return;
      }
      const prevPrivate: boolean = renderState.card?.isPrivateFallback ?? false;
      publishRenderState({
        card,
        exiting: false,
        isMergeUpdate,
        hard: false,
        seq: ++this.seq
      });
      if (!isMergeUpdate || (card.isPrivateFallback && !prevPrivate)) {
        announcePolitely(card.accessibilityText);
      }
      return;
    }

    // 隐藏 / 撤卡（含硬清除正在退场的旧画面）
    if (this.content === null) {
      publishRenderState({ card: null, exiting: false, isMergeUpdate: false, hard: true, seq: ++this.seq });
      return;
    }
    const exitMs: number = hard ? 0 : powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, EXIT_DURATION_MS);
    if (exitMs <= 0) {
      publishRenderState({ card: null, exiting: false, isMergeUpdate: false, hard: true, seq: ++this.seq });
      this.unmountNow();
      return;
    }
    publishRenderState({
      card: renderState.card,
      exiting: true,
      isMergeUpdate: false,
      hard: false,
      seq: ++this.seq
    });
    this.removeTimer = setTimeout((): void => {
      this.removeTimer = -1;
      if (renderState.exiting) {
        publishRenderState({ card: null, exiting: false, isMergeUpdate: false, hard: false, seq: ++this.seq });
        this.unmountNow();
      }
    }, exitMs + 30);
  }

  private ensureMounted(): boolean {
    if (this.content !== null) {
      return true;
    }
    const ui: UIContext | null = currentUIContext();
    if (ui === null) {
      return false;
    }
    try {
      const manager: OverlayManager = ui.getOverlayManager();
      const content = new ComponentContent<BannerHostArgs>(
        ui,
        wrapBuilder(buildInAppBannerOverlay),
        new BannerHostArgs(this)
      );
      this.manager = manager;
      this.content = content;
      manager.addComponentContent(content);
      return true;
    } catch (error) {
      logE(`[InAppBannerHost] mount failed: ${error}`);
      this.content = null;
      this.manager = null;
      return false;
    }
  }

  private unmountNow(): void {
    this.clearRemoveTimer();
    const content = this.content;
    const manager = this.manager;
    this.content = null;
    this.manager = null;
    if (content !== null && manager !== null) {
      try {
        manager.removeComponentContent(content);
      } catch (error) {
        logE(`[InAppBannerHost] remove failed: ${error}`);
      }
      try {
        content.dispose();
      } catch (_e) {}
    }
  }

  private clearRemoveTimer(): void {
    if (this.removeTimer !== -1) {
      clearTimeout(this.removeTimer);
      this.removeTimer = -1;
    }
  }
}

// OverlayManager 中的触摸事件优先被 WrappedBuilder 根节点与自定义组件外壳接收：
// 必须在外层 Stack 和自定义组件实例上都声明 HitTestMode.Transparent，横幅之外的区域
// 才能把点击/滑动正常透传到底层页面（卡片自身保持 Default / Block）。
@Builder
function buildInAppBannerOverlay(_args: BannerHostArgs): void {
  Stack({ alignContent: Alignment.Top }) {
    InAppBannerOverlayView()
      .hitTestBehavior(HitTestMode.Transparent);
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent);
}

@Component
struct InAppBannerOverlayView {
  @StorageProp(KEY_BANNER_EPOCH) @Watch('onStateEpoch') private stateEpoch: number = 0;
  @StorageProp(KEY_RAW_SYSTEM_TOP_SAFE_VP) private rawTopSafe: number = -1;
  @StorageProp('topSafeHeight') private fallbackTopSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;

  // 所有展示字段均为顶层 @State 响应式标量，保证同卡合并、编辑、隐私脱敏 100% 同步刷新。
  @State private hasCard: boolean = false;
  @State private isExiting: boolean = false;
  @State private cardId: number = 0;
  @State private cardMessageId: number = 0;
  @State private cardKind: string = 'private';
  @State private cardTitle: string = '';
  @State private cardTopicLabel: string = '';
  @State private cardBody: string = '';
  @State private cardAvatarPath: string = '';
  @State private cardInitials: string = '';
  @State private cardColorSeed: number = 0;
  @State private cardIsMention: boolean = false;
  @State private cardCount: number = 1;
  @State private cardCountLabel: string = '';
  @State private cardPrivateFallback: boolean = false;
  @State private cardA11yText: string = '';
  @State private measuredCardH: number = 70;

  @State private offsetY: number = -14;
  @State private cardOpacity: number = 0;
  @State private animating: boolean = false;
  @State private dragging: boolean = false;

  private movedBeyondTap: boolean = false;
  private touchDownX: number = 0;
  private touchDownY: number = 0;
  private pressedCardId: number = 0;
  private pressedMessageId: number = 0;
  private lastCardId: number = 0;
  private readonly countFlip: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });

  aboutToAppear(): void {
    this.syncFromState(true);
  }

  private onStateEpoch(): void {
    this.syncFromState(false);
  }

  private motionMs(ms: number): number {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, ms);
  }

  private clearCardFields(): void {
    this.hasCard = false;
    this.isExiting = false;
    this.cardId = 0;
    this.cardMessageId = 0;
    this.cardKind = 'private';
    this.cardTitle = '';
    this.cardTopicLabel = '';
    this.cardBody = '';
    this.cardAvatarPath = '';
    this.cardInitials = '';
    this.cardColorSeed = 0;
    this.cardIsMention = false;
    this.cardCount = 1;
    this.cardCountLabel = '';
    this.cardPrivateFallback = false;
    this.cardA11yText = '';
    this.pressedCardId = 0;
    this.pressedMessageId = 0;
  }

  private applyCardFields(c: InAppBannerCard): void {
    this.hasCard = true;
    this.cardId = c.id;
    this.cardMessageId = c.route.messageId;
    this.cardKind = c.kind;
    this.cardTitle = c.title;
    this.cardTopicLabel = c.topicLabel;
    this.cardBody = c.body;
    this.cardAvatarPath = c.avatarPath;
    this.cardInitials = c.initials;
    this.cardColorSeed = c.colorSeed;
    this.cardIsMention = c.isMention;
    this.cardCount = c.count;
    this.cardCountLabel = c.countLabel;
    this.cardPrivateFallback = c.isPrivateFallback;
    this.cardA11yText = c.accessibilityText;
  }

  private syncFromState(initial: boolean): void {
    const snap: BannerRenderState = renderState;
    if (snap.exiting) {
      if (snap.card !== null) {
        this.applyCardFields(snap.card);
      }
      this.isExiting = true;
      const dur: number = this.motionMs(EXIT_DURATION_MS);
      if (dur <= 0) {
        this.offsetY = -16;
        this.cardOpacity = 0;
        this.animating = false;
        return;
      }
      this.animating = true;
      this.getUIContext().animateTo({
        duration: dur,
        curve: Curve.EaseIn,
        onFinish: (): void => { this.animating = false; }
      }, (): void => {
        this.offsetY = -16;
        this.cardOpacity = 0;
      });
      return;
    }

    if (snap.card === null) {
      this.lastCardId = 0;
      this.clearCardFields();
      this.offsetY = -14;
      this.cardOpacity = 0;
      this.animating = false;
      return;
    }

    this.isExiting = false;
    this.applyCardFields(snap.card);
    const isNewCard: boolean = initial || snap.card.id !== this.lastCardId || !snap.isMergeUpdate;
    this.lastCardId = snap.card.id;
    if (!isNewCard) {
      return;
    }

    const enterMs: number = this.motionMs(ENTER_DURATION_MS);
    if (enterMs <= 0) {
      this.offsetY = 0;
      this.cardOpacity = 1;
      this.animating = false;
      return;
    }
    this.offsetY = -14;
    this.cardOpacity = 0;
    this.animating = true;
    this.getUIContext().animateTo({
      duration: enterMs,
      curve: curves.interpolatingSpring(0, 1, 340, 32),
      onFinish: (): void => { this.animating = false; }
    }, (): void => {
      this.offsetY = 0;
      this.cardOpacity = 1;
    });
  }

  private bannerTopSafeVp(): number {
    return this.rawTopSafe >= 0 ? this.rawTopSafe : Math.max(0, this.fallbackTopSafe);
  }

  private sideInset(): number {
    return this.screenW < 340 ? 9 : 12;
  }

  private isSolidMode(): boolean {
    const _m: number = this.materialEpoch;
    return materialOff();
  }

  private cardFillColor(): string {
    if (this.isSolidMode()) {
      return this.appDark ? '#FF293333' : '#FFFFFFFF';
    }
    return this.appDark ? '#F0293333' : '#E8FFFFFF';
  }

  private cardBorderColor(): ResourceColor {
    if (this.isSolidMode()) {
      return $r('app.color.dc_line');
    }
    return this.appDark ? '#24FFFFFF' : '#66FFFFFF';
  }

  private closeFillColor(): string {
    return this.appDark ? '#1EFFFFFF' : '#12000000';
  }

  private kindSymbol(kind: string): Resource | null {
    if (kind === 'group') { return $r('sys.symbol.person_2'); }
    if (kind === 'channel') { return $r('sys.symbol.speaker_wave_2'); }
    if (kind === 'directMessages') { return $r('sys.symbol.envelope'); }
    if (kind === 'thread') { return $r('sys.symbol.message'); }
    return null;
  }

  private showCompactDecorative(): boolean {
    return this.screenW >= 340;
  }

  // 窄屏、大字号或长话题时把话题副行折到标题下方，避免挤掉群名。
  private stackTopicOnSecondLine(): boolean {
    if (this.cardPrivateFallback || this.cardTopicLabel === '') {
      return false;
    }
    return this.screenW < 360 || this.measuredCardH >= 88 ||
      (this.cardTitle.length + this.cardTopicLabel.length > 18 && this.cardIsMention);
  }

  private inlineTopicMaxWidth(): number {
    return Math.max(64, Math.min(136, Math.floor(this.screenW * 0.30)));
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.hasCard) {
        Row({ space: 0 }) {
          // 左侧与中间打开区（与右侧关闭按钮拆分为两个独立无障碍可聚焦节点）
          Row({ space: 0 }) {
            // 左侧 42×42vp 头像（隐私态用统一锁图标，正常沿用 AvatarView 静态头像及圆形适配）
            if (this.cardPrivateFallback) {
              Row() {
                SymbolGlyph($r('sys.symbol.lock_fill'))
                  .fontSize(19)
                  .fontColor([COLOR_PRIMARY]);
              }
              .width(42).height(42)
              .borderRadius(14)
              .backgroundColor(accentSoft())
              .justifyContent(FlexAlign.Center)
              .flexShrink(0);
            } else {
              Row() {
                AvatarView({
                  avatarPath: this.cardAvatarPath,
                  initials: this.cardInitials,
                  colorSeed: this.cardColorSeed,
                  avatarSize: 42
                });
              }
              .width(42).height(42)
              .borderRadius(14)
              .clip(true)
              .flexShrink(0);
            }

            // 中间标题 + 话题/提及/计数 + 摘要
            Column({ space: 2 }) {
              Row({ space: 5 }) {
                if (!this.cardPrivateFallback && this.showCompactDecorative()) {
                  if (this.cardKind === 'forum') {
                    Text('#')
                      .fontSize(14).fontWeight(FontWeight.Bold).fontColor(COLOR_PRIMARY)
                      .flexShrink(0);
                  } else if (this.kindSymbol(this.cardKind) !== null) {
                    SymbolGlyph(this.kindSymbol(this.cardKind)!)
                      .fontSize(14).fontColor([COLOR_PRIMARY])
                      .flexShrink(0);
                  }
                }

                Text(this.cardTitle)
                  .fontSize(16)
                  .fontWeight(600)
                  .lineHeight(22)
                  .fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(this.measuredCardH >= 92 ? 2 : 1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .constraintSize({ minWidth: 48 });

                if (!this.cardPrivateFallback && this.cardTopicLabel !== '' && !this.stackTopicOnSecondLine()) {
                  Text(`· ${this.cardTopicLabel}`)
                    .fontSize(14.5)
                    .fontWeight(500)
                    .lineHeight(21)
                    .fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .flexShrink(1)
                    .constraintSize({ maxWidth: this.inlineTopicMaxWidth() });
                }

                if (!this.cardPrivateFallback && this.cardIsMention) {
                  Text($r('app.string.banner_mention_badge'))
                    .fontSize(11.5)
                    .fontWeight(600)
                    .fontColor($r('app.color.dc_ok'))
                    .backgroundColor($r('app.color.dc_ok_soft'))
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(6)
                    .flexShrink(0);
                } else if (!this.cardPrivateFallback && this.cardCount >= 2 && this.showCompactDecorative()) {
                  Row() {
                    Text(this.cardCountLabel)
                      .fontSize(11.5)
                      .fontWeight(600)
                      .fontColor($r('app.color.dc_ok'))
                      .contentTransition(this.motionMs(160) > 0 ? this.countFlip : undefined);
                  }
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor($r('app.color.dc_ok_soft'))
                  .borderRadius(6)
                  .flexShrink(0);
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center);

              if (!this.cardPrivateFallback && this.cardTopicLabel !== '' && this.stackTopicOnSecondLine()) {
                Text(this.cardTopicLabel)
                  .fontSize(13)
                  .fontWeight(500)
                  .lineHeight(18)
                  .fontColor(COLOR_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%');
              }

              Text(this.cardBody)
                .fontSize(14)
                .lineHeight(20)
                .fontColor(COLOR_TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%');
            }
            .layoutWeight(1)
            .margin({ left: 11 })
            .alignItems(HorizontalAlign.Start);
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)
          .focusable(true)
          .accessibilityGroup(true)
          .accessibilityText(this.cardA11yText)
          .accessibilityLevel('yes')
          .onFocus((): void => { inAppBannerController.setAccessibilityFocused(true); })
          .onBlur((): void => { inAppBannerController.setAccessibilityFocused(false); })
          .onAccessibilityHover((isHover: boolean): void => {
            inAppBannerController.setAccessibilityFocused(isHover);
          })
          .onTouch((event: TouchEvent): void => {
            if (this.isExiting) { return; }
            const touch = event.touches.length > 0 ? event.touches[0] : undefined;
            if (event.type === TouchType.Down) {
              this.movedBeyondTap = false;
              this.touchDownX = touch !== undefined ? touch.windowX : 0;
              this.touchDownY = touch !== undefined ? touch.windowY : 0;
              // 按下瞬间锁定视觉所见卡片与消息，确保松手合并或按住期撤回绝不点错消息。
              this.pressedCardId = this.cardId;
              this.pressedMessageId = this.cardMessageId;
              inAppBannerController.setHeld(true);
            } else if (event.type === TouchType.Move && touch !== undefined) {
              const dx: number = Math.abs(touch.windowX - this.touchDownX);
              const dy: number = Math.abs(touch.windowY - this.touchDownY);
              if (dx > TAP_SLOP_VP || dy > TAP_SLOP_VP) {
                this.movedBeyondTap = true;
              }
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              inAppBannerController.setHeld(false);
            }
          })
          .onClick((): void => {
            if (this.isExiting) { return; }
            if (this.movedBeyondTap) {
              this.movedBeyondTap = false;
              this.pressedCardId = 0;
              this.pressedMessageId = 0;
              return;
            }
            const targetCardId: number = this.pressedCardId > 0 ? this.pressedCardId : this.cardId;
            const targetMessageId: number = this.pressedMessageId > 0 ? this.pressedMessageId : this.cardMessageId;
            this.pressedCardId = 0;
            this.pressedMessageId = 0;
            inAppBannerController.tapCard(targetCardId, targetMessageId);
          });

          // 右侧独立互斥关闭热区（46×48vp，窄屏 44×44vp；视觉 22vp 圆底 + 12.5fp 叉号）
          Row() {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor([COLOR_TEXT_SECONDARY]);
            }
            .width(22).height(22).borderRadius(11)
            .backgroundColor(this.closeFillColor())
            .justifyContent(FlexAlign.Center);
          }
          .width(this.screenW < 340 ? 44 : 46)
          .height(this.screenW < 340 ? 44 : 48)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .flexShrink(0)
          .focusable(true)
          .accessibilityText($r('app.string.banner_dismiss_a11y'))
          .accessibilityLevel('yes')
          .onFocus((): void => { inAppBannerController.setAccessibilityFocused(true); })
          .onBlur((): void => { inAppBannerController.setAccessibilityFocused(false); })
          .onAccessibilityHover((isHover: boolean): void => {
            inAppBannerController.setAccessibilityFocused(isHover);
          })
          .onClick((): void => {
            if (this.isExiting) { return; }
            this.pressedCardId = 0;
            this.pressedMessageId = 0;
            inAppBannerController.dismissByUser(this.cardId);
          });
        }
        .width('100%')
        .constraintSize({ maxWidth: MAX_BANNER_WIDTH_VP, minHeight: 70 })
        .padding({ left: 13, right: 4, top: 10, bottom: 10 })
        .backgroundColor(this.cardFillColor())
        .backdropBlur(this.isSolidMode() ? 0 : 18)
        .borderRadius(22)
        .borderWidth(0.75)
        .borderColor(this.cardBorderColor())
        .shadow({
          radius: 18,
          color: this.appDark ? '#44000000' : '#1E000000',
          offsetX: 0,
          offsetY: 6
        })
        .alignItems(VerticalAlign.Center)
        .translate({ y: this.offsetY })
        .opacity(this.cardOpacity)
        .renderGroup(this.animating || this.dragging)
        .hitTestBehavior(this.isExiting ? HitTestMode.Block : HitTestMode.Default)
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          const h: number = Number(newArea.height);
          if (Number.isFinite(h) && h > 0) {
            if (Math.abs(h - this.measuredCardH) >= 2) {
              this.measuredCardH = h;
            }
            setBannerMeasuredHeightVp(h);
          }
        })
        .gesture(
          PanGesture({ direction: PanDirection.Vertical, distance: 4 })
            .onActionStart((): void => {
              if (this.isExiting) { return; }
              this.dragging = true;
              inAppBannerController.setHeld(true);
            })
            .onActionUpdate((event: GestureEvent): void => {
              if (this.isExiting) { return; }
              if (Math.abs(event.offsetY) > TAP_SLOP_VP || Math.abs(event.offsetX) > TAP_SLOP_VP) {
                this.movedBeyondTap = true;
              }
              if (event.offsetY < 0) {
                this.offsetY = event.offsetY;
              } else {
                this.offsetY = Math.min(8, event.offsetY * 0.14);
              }
            })
            .onActionEnd((event: GestureEvent): void => {
              this.dragging = false;
              inAppBannerController.setHeld(false);
              if (this.isExiting) { return; }
              const upward: number = -event.offsetY;
              const verticalDominant: boolean = Math.abs(event.offsetY) >= Math.abs(event.offsetX);
              if (upward >= SWIPE_DISMISS_VP && verticalDominant) {
                this.pressedCardId = 0;
                this.pressedMessageId = 0;
                inAppBannerController.dismissByUser(this.cardId);
                return;
              }
              const dur: number = this.motionMs(220);
              if (dur > 0) {
                this.animating = true;
                this.getUIContext().animateTo({
                  curve: curves.interpolatingSpring(0, 1, 260, 28),
                  onFinish: (): void => { this.animating = false; }
                }, (): void => {
                  this.offsetY = 0;
                });
              } else {
                this.offsetY = 0;
              }
            })
            .onActionCancel((): void => {
              this.dragging = false;
              inAppBannerController.setHeld(false);
              this.offsetY = 0;
            })
        );
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      top: this.bannerTopSafeVp() + 8,
      left: this.sideInset(),
      right: this.sideInset()
    })
    .focusable(false)
    .hitTestBehavior(HitTestMode.Transparent);
  }
}

export const inAppBannerOverlayController: InAppBannerOverlayController = new InAppBannerOverlayController();

export function installInAppBannerHost(): void {
  inAppBannerOverlayController.install();
}
