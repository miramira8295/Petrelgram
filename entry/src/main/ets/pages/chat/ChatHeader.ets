import { common, Want } from '@kit.AbilityKit';
import { MultiWindowEntryInAPP, MultiWindowEntryInAPPAttribute } from '@kit.UIDesignKit';
import {
  CHAT_WINDOW_ABILITY_NAME, CHAT_WINDOW_MODULE_NAME, buildChatWindowParameters
} from '../../util/chatWindowLaunch';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import { AvatarView } from '../chatlist/AvatarView';
import { TgsStickerView } from './TgsStickerView';
import { WebmStickerView } from './WebmStickerView';
import { COLOR_PRIMARY } from '../../util/theme';
import { chromeIconColorOf, chromeTextColorOf } from '../../util/chatChrome';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { NativeGlassHost } from './NativeGlassHost';
import { SystemGlassSurface } from './SystemGlassSurface';
import { str } from '../../util/strings';
import { HeaderIdentitySession } from './HeaderIdentitySession';
import { TypingIndicatorState } from './TypingIndicatorState';
import { headerTypingTextOf } from '../../util/typingIndicator';
import { emojiStatusVisible } from '../../util/emojiStatus';
import { shouldSuppressTouchFollow } from '../../util/mouseInteraction';

// Each capsule owns its material and press feedback within the page's custom title bar.
export const CHAT_HEADER_ACTION_SIZE: number = 42;
export const CHAT_HEADER_AVATAR_SIZE: number = 38;
// 顶部三颗控件统一圆角矩形：与内嵌 38×38 圆角方形头像保持严格同心（38/3 + 2vp 边框 ≈ 14.67vp）。
export const CHAT_HEADER_RADIUS: number = CHAT_HEADER_AVATAR_SIZE / 3 + 2;
export const CHAT_HEADER_AVATAR_FRAME_RADIUS: number = CHAT_HEADER_RADIUS;
export const CHAT_HEADER_IDENTITY_RADIUS: number = CHAT_HEADER_RADIUS;

// 状态管理 V2（B2 批：六个 V1 宿主迁 @ComponentV2）。迁移本身不为性能——它是
// **前置**：V1 @Component 既不能声明 @Param，也订阅不了 @ObservedV2 类上的
// @Trace，后面「宿主接收控制器实例、在自己的 build() 里读 @Trace」那一整套
// （B5–B13，唯一能真正缩小 ChatPage 重渲染半径的做法）落不了地。配方照既有
// 先例 25d3797（MediaViewerOverlay / ReactionSheet 那次）。
// 本文件的 @Prop 全是 string/number/boolean，V1 的「深拷贝」与 V2 的「引用
// 传递」在基本类型上等价，所以这一批是零行为变更的。
//
// 子组件都过了「V2 普通组件 → V1 **复用**组件不支持」这一关（官方混用支持表；
// 本仓实测是运行时静默失败、连编译告警都没有，整块子树一个节点都不建）：
// AvatarView 是 V1 **普通**组件（V2 → V1 普通组件：支持），TgsStickerView /
// WebmStickerView 早在 P4 批 6b 就是 @ComponentV2 了。
@ComponentV2
export struct ChatHeader {
  @Param animationsAllowed: boolean = true;
  // V2 没有 @StorageProp 的等价物（官方：V2 组件不提供 @StorageProp/@StorageLink）。
  // 三个全局键（外观纪元 / 材质纪元 / 深色模式）改由 ChatPage 透传——页面自己
  // 就持有这三个 @Param（来自 V1 外壳 ChatPageEntry）。纪元变化的路径从「本层
  // 自订阅 AppStorage」变成「ChatPageChrome → ChatPage → 本层」，多两次 ===
  // 比较，无行为差。（B2 迁移）
  @Param appearanceEpoch: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  // B2 迁移：原来是 @StorageProp(MATERIAL_EPOCH) private，见上面那条——改成由
  // ChatPage 透传的 @Param，private 去掉（@Param 要由父组件构造传参）。
  @Param materialEpoch: number = 0;
  // 顶栏浮在聊天壁纸上：深色模式 + 浅色壁纸时它其实坐在亮底上，白色前景会掉到
  // 2.22:1。由 ChatPage 算好传进来（判据见 util/chatChrome），这里只按它选前景。
  @Param onLightBg: boolean = false;
  // 浅色模式 + 暗壁纸那一侧，见 util/chatChrome.chromeOnDarkBgOf。
  @Param onDarkBg: boolean = false;
  // B2 迁移前是 @StorageProp(KEY_APP_DARK)，同样改成 ChatPage 透传。
  @Param appDark: boolean = false;
  // B8：titleText/subtitleText/headerState/avatarPath/avatarAnimPath/initials/
  // savedMessages/emojiPath/emojiFormat/isMuted/muteUpdating/profileOpening 这
  // 12 个标量 @Param 换成一个控制器引用——本组件直接持有 HeaderIdentitySession、
  // 在自己的 build()/@Builder 里读它的 @Trace。
  //
  // 副标题是这一步唯一改变"谁读"的地方：改前页面用 this.headerText().
  // subtitleText 把 subtitle/secretSubtitle 拼好再传进来，页面 build 因此订阅了
  // 这两个字段——对方在线/输入中每次翻转 subtitle，都要重跑一遍页面的
  // chatTitleBar 闭包。改后本组件在 build 里自己调 this.header.subtitleTextOf()，
  // 页面不再算 subtitleText、也就不再读 subtitle/secretSubtitle；页面仍然会算
  // titleText（confirmLeaveChat/openDeleteConfirm 等簇外读者也要用），但那是
  // 通过控制器的 titleTextOf() 现取，不再经这个组件的 @Param 转手。
  // 引用由 ChatPage 的字段初始化器 new 出来、全生命周期不变，@Require 已保证
  // 调用点必须传，不带默认值（同 TopBanners.topCard / ChatSearchBars 的写法）。
  @Require @Param header: HeaderIdentitySession;
  @Param typing: TypingIndicatorState = new TypingIndicatorState();
  @Param chatId: number = 0;
  // 菜单展开态：只用来把汉堡切成叉。真正的开关在页面那边（ChatHeaderMenuController）。
  @Param menuShow: boolean = false;
  // 菜单浮层的锚点。promptAction.openMenu 按组件 id 定位，所以这颗键要挂上它。
  @Param menuAnchorId: string = '';
  // 顶栏最右的「置顶显隐」箭头（2026-11-18 用户要求）。
  //
  // pinnedAvailable 决定这颗键存不存在：会话里一条置顶都没有时，隐藏/展示
  // 置顶条没有任何作用对象，摆一个按了没反应的箭头只会让人以为坏了。
  // pinnedBarShown 是箭头方向的唯一依据——置顶条正在显示就朝上（点=收起），
  // 已经收起就朝下（点=展开）。两者都从 TopCard 控制器的 @Trace 现取，页面
  // 那侧不做第二份状态，避免三处入口（设置开关 / 菜单项 / 这颗箭头）各记一份。
  @Param pinnedAvailable: boolean = false;
  @Param pinnedBarShown: boolean = false;
  @Param pinnedHasUnread: boolean = false;
  @Param titleButtonAvoidRightVp: number = 0;
  @Param chromeGlassReady: boolean = true;
  @Param multiWindowEnabled: boolean = false;
  // 五个回调一律 @Event：调用点传的是内联箭头函数，页面每重建一次都是新闭包，
  // 若用 @Param，那个 `!==` 恒不相等会让本层跟着页面的每一次重建白刷一遍；
  // @Event 不具备观测能力，正好复现迁移前「普通字段只在构造时赋值一次」的行为。
  // 空实现默认值是仓库惯例（让组件能脱离父组件独立预览）。（B2 迁移）
  @Event onBack: () => void = (): void => {};
  @Event onMenuTap: () => void = (): void => {};
  @Event onOpenProfile: () => void = (): void => {};
  @Event onResolveIdentity: () => void = (): void => {};
  // 置顶条显隐。页面那边包了 animateTo，本组件只负责把点击抛上去。
  @Event onTogglePinned: () => void = (): void => {};

  // 返回 / 菜单两颗键的按压态仍由 onTouch 内的 animateTo 显式驱动（2026-09-15）；
  // 菜单图标的展开态则由 menuShow 直接驱动外层包装节点的 .animation(...)，
  // 不走 @Monitor + animateTo：V2 下 @Monitor 内的 animateTo 因异步标脏会丢帧成无动画跳变，
  // 且 .animation(...) 只挂在尺寸/颜色都不读 onLightBg/onDarkBg 的外层包装容器上（绝不挂在
  // SymbolGlyph 上），避免进会话时壁纸色到货触发 SetSymbolAnimation 与整页模糊失效。
  // （trace 20260915T174809 根因：原常驻修饰器挂在 SymbolGlyph 上且与换色同节点。）
  //
  // 低于 API 26 自己画玻璃时底色必须半透明，否则 backdropBlur 被盖死；按下时也留在玻璃上（换成不透明的
  // surface_alt 会让玻璃"闪一下变实心"），按压反馈由 opacity + scale 表达。
  @Local private avatarPressed: boolean = false;
  @Local private menuPressed: boolean = false;
  // 标题胶囊的按压态：变换必须作用在**带玻璃的那一层**（外层 Stack），
  // 否则只有文字在缩，系统材质那块玻璃纹丝不动——观感就是「没有按压」。
  @Local private identityPressed: boolean = false;
  // 「按住拖动时跟着手指走」：三颗胶囊同一时刻只可能按一颗，所以共用一套位移量。
  // 位移 = 手指相对按下点的偏移 × 0.18，夹在 ±3vp；松手归零。槽位 0=头像 1=标题 2=菜单。
  // 放在 @Local 而不是 AppStorage：本组件很小，重渲染只涉及这几十个节点。
  @Local private grabSlot: number = -1;
  @Local private grabDX: number = 0;
  @Local private grabDY: number = 0;
  private grabStartX: number = 0;
  private grabStartY: number = 0;
  @Local private typingDotPhase: number = 0;
  private typingAnimTimer: number = -1;

  aboutToAppear(): void {
    this.syncTypingAnimTimer();
  }

  aboutToDisappear(): void {
    this.stopTypingAnimTimer();
  }

  @Monitor('typing.label', 'animationsAllowed')
  onTypingAnimStateChanged(): void {
    this.syncTypingAnimTimer();
  }

  private stopTypingAnimTimer(): void {
    if (this.typingAnimTimer !== -1) {
      clearInterval(this.typingAnimTimer);
      this.typingAnimTimer = -1;
    }
  }

  private syncTypingAnimTimer(): void {
    const shouldRun = this.typing.label !== '' && this.animationsAllowed;
    if (!shouldRun) {
      this.stopTypingAnimTimer();
      this.typingDotPhase = 0;
      return;
    }
    if (this.typingAnimTimer !== -1) {
      return;
    }
    this.typingAnimTimer = setInterval((): void => {
      if (this.typing.label === '' || !this.animationsAllowed) {
        this.stopTypingAnimTimer();
        return;
      }
      try {
        this.getUIContext().animateTo({
          duration: 240,
          curve: Curve.EaseInOut
        }, (): void => {
          this.typingDotPhase = (this.typingDotPhase + 1) % 3;
        });
      } catch (_e) {
        this.typingDotPhase = (this.typingDotPhase + 1) % 3;
      }
    }, 280);
  }

  private typingDotOpacity(index: number): number {
    if (!this.animationsAllowed) {
      return 1;
    }
    if (this.typingDotPhase === index) {
      return 1;
    }
    if ((this.typingDotPhase + 2) % 3 === index) {
      return 0.65;
    }
    return 0.35;
  }

  private typingDotScale(index: number): number {
    if (!this.animationsAllowed) {
      return 1;
    }
    if (this.typingDotPhase === index) {
      return 1.12;
    }
    if ((this.typingDotPhase + 2) % 3 === index) {
      return 0.92;
    }
    return 0.78;
  }

  // 1 = 按下，0 = 抬起 / 取消，-1 = 其它（Move 不动状态）。
  private pressEdge(event: TouchEvent): number {
    if (event.type === TouchType.Down) {
      return 1;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      return 0;
    }
    return -1;
  }

  // 按住后手指移动的跟随量。按下的那一刻记原点，之后每次 Move 只算偏移，
  // 不复位——这样手指来回拖时胶囊是「黏在手指上」的，不是每帧从零抖一下。
  private trackGrab(event: TouchEvent, slot: number): void {
    if (shouldSuppressTouchFollow(event.source === SourceType.Mouse)) {
      this.grabSlot = -1;
      this.grabDX = 0;
      this.grabDY = 0;
      return;
    }
    if (event.type === TouchType.Down) {
      this.grabSlot = slot;
      this.grabDX = 0;
      this.grabDY = 0;
      if (event.touches.length > 0) {
        this.grabStartX = event.touches[0].x;
        this.grabStartY = event.touches[0].y;
      }
      return;
    }
    if (event.type === TouchType.Move) {
      if (this.grabSlot !== slot || event.touches.length === 0) {
        return;
      }
      const dx: number = (event.touches[0].x - this.grabStartX) * 0.18;
      const dy: number = (event.touches[0].y - this.grabStartY) * 0.18;
      this.grabDX = dx > 3 ? 3 : (dx < -3 ? -3 : dx);
      this.grabDY = dy > 3 ? 3 : (dy < -3 ? -3 : dy);
      return;
    }
    this.grabSlot = -1;
    this.grabDX = 0;
    this.grabDY = 0;
  }

  private animatePress(apply: () => void): void {
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.EaseOut
    }, apply);
  }

  // 身份胶囊的按压数值（0.78 / 0.985×0.96）直接写在外层 Stack 的属性链上，
  // 不再放 @Styles：stateStyles 只能作用于被打的那个节点，而玻璃在它外一层。

  @Builder
  titleAccessory() {
    // 跳转资料页改为同步 Navigation.pushPath，不再借 profileOpening 在退场顶栏挂
    // LoadingProgress——那会在点击首帧触发整栏重绘，并在 600ms 推页期间持续脏绘底层页。
    if (this.header.state === 'loading') {
      LoadingProgress().width(15).height(15).color(this.accent()).margin({ left: 5 });
    } else if (emojiStatusVisible(this.header.emojiPath, this.header.emojiUid)) {
      if (!this.animationsAllowed) {
        // 保持标题占位，隐藏时不挂动态表情播放器。
        Row().width(18).height(18).margin({ left: 4 });
      } else if (this.header.emojiFormat === 'tgs') {
        TgsStickerView({
          tgsPath: this.header.emojiPath, boxWidth: 18, boxHeight: 18, powerCategory: 'emojiStatus'
        }).margin({ left: 4 });
      } else if (this.header.emojiFormat === 'webm') {
        WebmStickerView({
          webmPath: this.header.emojiPath, stickerUid: this.header.emojiUid,
          boxWidth: 18, boxHeight: 18, powerCategory: 'emojiStatus'
        }).margin({ left: 4 });
      } else {
        Image(`file://${this.header.emojiPath}`).draggable(false)
          .width(18).height(18).objectFit(ImageFit.Contain).margin({ left: 4 });
      }
    }
    if (this.header.muteUpdating) {
      LoadingProgress().width(14).height(14).color(this.fgSecondary()).margin({ left: 4 });
    } else if (this.header.isMuted) {
      SymbolGlyph($r('sys.symbol.bell_slash'))
        .fontSize(14).fontColor([chromeIconColorOf(this.onLightBg, this.appDark, this.onDarkBg)]).margin({ left: 4 });
    }
  }

  // B8（顺手去重，记在 B3 抽出 chromeTextColorOf/chromeIconColorOf 时留下的账）：
  // 这两个方法原来在这里各自重写了一遍 util/chatChrome 里同名纯函数逐字相同的
  // if/else——B3 把判据抽出去时漏了这一处调用点。现在直接调
  // chromeTextColorOf(this.onLightBg, this.onDarkBg) / chromeIconColorOf(this.onLightBg,
  // this.appDark) 取代，本文件不再维护第二份判据。

  private fgSecondary(): ResourceColor {
    // **和主标题同色，深浅色模式都是。** 这条规则原本只在 onLightBg 那一支生效，
    // 而 onLightBg 自己带着 `appDark &&` 的闸（见 ChatPage.chromeOnLightBg）——于是
    // 浅色模式下这整套对比度机制是关着的：副标题拿到 #8E8E93，压在「25% 白胶囊 +
    // 深色壁纸」的合成底上只有约 1:1，屏幕上就是一行看不见的字（真机
    // 2026-09-03 截图，用户报「标题下面字体颜色根本看不清」）。
    //
    // 顶栏浮在用户自己挑的壁纸上，底色**事先不可知**，所以这一层就不该出现
    // "次级灰"这种预设了底色的颜色。副标题（成员数/在线数）本来就短，和主标题
    // 同色不会喧宾夺主——层次交给字号和字重（12 常规 vs 16 加粗）。
    return chromeTextColorOf(this.onLightBg, this.onDarkBg);
  }

  private activeSubtitleText(): string {
    if (!this.header.deletedPeer && this.typing.label !== '' && this.header.state !== 'error') {
      return headerTypingTextOf(this.typing.label);
    }
    return this.header.subtitleTextOf();
  }

  private titleInteractive(): boolean {
    return this.header.state === 'error' || this.pinnedAvailable;
  }

  @Builder
  avatarButton() {
    // 独立头像按钮替换左侧返回键：外层 42×42 圆角方形系统沉浸材质边框（与内嵌 38×38 头像
    // 严格同心：outerRadius = 38/3 + 2vp 边距），AvatarView 沿用全站统一的圆角方形与圆形图自动适配。
    Stack() {
      NativeGlassHost({ effectsEnabled: this.chromeGlassReady !== false && systemMaterialState.chatEnabled,
        hostWidth: CHAT_HEADER_ACTION_SIZE,
        hostHeight: CHAT_HEADER_ACTION_SIZE,
        hostRadius: CHAT_HEADER_AVATAR_FRAME_RADIUS,
        dark: this.appDark,
        surface: 'control'
      });
      Row() {
        AvatarView({
          avatarPath: this.header.avatarPath,
          // 顶栏头像外圈承载毛玻璃，内部保持静态避免 30fps 视频纹理反复作废 FilterCache。
          animPath: '',
          animationPaused: !this.animationsAllowed,
          initials: this.header.initials,
          colorSeed: this.chatId,
          avatarSize: CHAT_HEADER_AVATAR_SIZE,
          autoDeleteTime: this.header.autoDeleteTime,
          savedMessages: this.header.isSavedMessages()
        });
      }
      .width(CHAT_HEADER_ACTION_SIZE)
      .height(CHAT_HEADER_ACTION_SIZE)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.None);
      Button({ type: ButtonType.Normal })
        .width(CHAT_HEADER_ACTION_SIZE)
        .height(CHAT_HEADER_ACTION_SIZE)
        .borderRadius(CHAT_HEADER_AVATAR_FRAME_RADIUS)
        .backgroundColor(Color.Transparent)
        .stateEffect(false)
        .hitTestBehavior(HitTestMode.Transparent)
        .onTouch((event: TouchEvent): void => {
          this.trackGrab(event, 0);
          const edge: number = this.pressEdge(event);
          if (edge >= 0 && (edge === 1) !== this.avatarPressed) {
            this.animatePress((): void => {
              this.avatarPressed = edge === 1;
            });
          }
        })
        .accessibilityText(str('cp_header_a11y', this.header.titleTextOf(), this.activeSubtitleText()))
        .onClick((): void => {
          if (this.header.state === 'error') {
            this.onResolveIdentity();
          } else {
            this.onOpenProfile();
          }
        });
    }
    .width(CHAT_HEADER_ACTION_SIZE)
    .height(CHAT_HEADER_ACTION_SIZE)
    .borderRadius(CHAT_HEADER_AVATAR_FRAME_RADIUS)
    .hoverEffect(HoverEffect.Highlight)
    .opacity(this.avatarPressed ? 0.72 : 1)
    .scale({ x: this.avatarPressed ? 0.9 : 1, y: this.avatarPressed ? 0.9 : 1 })
    // 按住拖动时整颗胶囊轻微跟着手指走（幅度夹在 ±3vp）。写在 .animation() 之外，
    // 位移必须即时跟手，不能带缓动，否则会拖一条尾巴。
    .translate({ x: this.grabSlot === 0 ? this.grabDX : 0, y: this.grabSlot === 0 ? this.grabDY : 0 });
  }

  @Builder
  menuButton() {
    // 与返回键同一副：材质垫底，图标行只管点击与按压反馈。
    Stack() {
      NativeGlassHost({ effectsEnabled: this.chromeGlassReady !== false && systemMaterialState.chatEnabled,
        hostWidth: CHAT_HEADER_ACTION_SIZE,
        hostHeight: CHAT_HEADER_ACTION_SIZE,
        hostRadius: CHAT_HEADER_RADIUS,
        dark: this.appDark,
        surface: 'control'
      });
      Row() {
      // 菜单展开时三点变叉。两个图标叠着做交叉淡入淡出 + 反向旋转，比直接
      // 替换更像"同一个东西转过去了"。
      //
      // 与 TopGlassAction.ets（dots_horizontal）及 V8 顶栏一致，直接绘制横向三点，
      // 避免 sys.symbol.more 在鸿蒙里渲染成 2×2 四点图标。
      Stack() {
        Row({ space: 3.5 }) {
          Row().width(3.6).height(3.6).borderRadius(1.8)
            .backgroundColor(chromeTextColorOf(this.onLightBg, this.onDarkBg));
          Row().width(3.6).height(3.6).borderRadius(1.8)
            .backgroundColor(chromeTextColorOf(this.onLightBg, this.onDarkBg));
          Row().width(3.6).height(3.6).borderRadius(1.8)
            .backgroundColor(chromeTextColorOf(this.onLightBg, this.onDarkBg));
        }
        .width(20)
        .height(20)
        .alignItems(VerticalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.None)
        // 外层容器仅随 menuShow 变更做淡入淡出 + 缩放 + 反向旋转，不读壁纸颜色。
        .opacity(this.menuShow ? 0 : 1)
        .scale({ x: this.menuShow ? 0.6 : 1, y: this.menuShow ? 0.6 : 1 })
        .rotate({ angle: this.menuShow ? 90 : 0 })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 240),
          curve: Curve.FastOutSlowIn
        });
        Stack() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(19)
            .fontColor([chromeTextColorOf(this.onLightBg, this.onDarkBg)]);
        }
        .width(20)
        .height(20)
        .alignContent(Alignment.Center)
        .hitTestBehavior(HitTestMode.None)
        .opacity(this.menuShow ? 1 : 0)
        .scale({ x: this.menuShow ? 1 : 0.6, y: this.menuShow ? 1 : 0.6 })
        .rotate({ angle: this.menuShow ? 0 : -90 })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 240),
          curve: Curve.FastOutSlowIn
        });
      }
      .width(CHAT_HEADER_ACTION_SIZE).height(CHAT_HEADER_ACTION_SIZE);
    }
    .width(CHAT_HEADER_ACTION_SIZE)
    .height(CHAT_HEADER_ACTION_SIZE)
    .justifyContent(FlexAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
    .enabled(this.chatId !== 0)
    .onTouch((event: TouchEvent): void => {
      this.trackGrab(event, 2);
      const edge: number = this.pressEdge(event);
      if (edge >= 0 && (edge === 1) !== this.menuPressed) {
        this.animatePress((): void => {
          this.menuPressed = edge === 1;
        });
      }
    })
    .accessibilityText($r('app.string.cp_more_actions'))
    .onClick((): void => { this.onMenuTap(); });
    }
    .width(CHAT_HEADER_ACTION_SIZE)
    .height(CHAT_HEADER_ACTION_SIZE)
    .borderRadius(CHAT_HEADER_RADIUS)
    .hoverEffect(HoverEffect.Highlight)
    // 缩放/透明度放在外层：玻璃层是独立子节点，只缩里面的图标行会让玻璃纹丝不动，
    // 看着像"图标自己在抖"。整颗一起缩才和提交版本一致。
    .opacity(this.menuPressed ? 0.72 : 1)
    .scale({ x: this.menuPressed ? 0.9 : 1, y: this.menuPressed ? 0.9 : 1 })
    // 同返回键：位移即时跟手。
    .translate({ x: this.grabSlot === 2 ? this.grabDX : 0, y: this.grabSlot === 2 ? this.grabDY : 0 })
    // 菜单浮层按这个 id 定位（ChatHeaderMenuController.open 的 targetId）。
    .id(this.menuAnchorId);
  }

  private buildMultiWindowWant(): Want {
    let bundleName: string = '';
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      bundleName = ctx.abilityInfo.bundleName;
    } catch (_e) {
      bundleName = '';
    }
    return {
      bundleName: bundleName,
      moduleName: CHAT_WINDOW_MODULE_NAME,
      abilityName: CHAT_WINDOW_ABILITY_NAME,
      parameters: buildChatWindowParameters(this.chatId, this.header.titleTextOf())
    };
  }

  @Builder
  private multiWindowButton() {
    if (this.multiWindowEnabled && this.chatId !== 0 &&
      canIUse('SystemCapability.UIDesign.HDSComponent.Core')) {
      MultiWindowEntryInAPP({
        want: this.buildMultiWindowWant(),
        isShowSubtitle: false,
        multiWindowEntryInAPPStyle: {
          iconOptions: {
            iconSize: 18,
            iconColor: chromeIconColorOf(this.onLightBg, this.onDarkBg),
            iconWeight: FontWeight.Normal,
            backgroundColor: this.appDark ? '#2BFFFFFF' : '#26000000'
          }
        }
      })
        .size({ width: 38, height: 38 });
    }
  }

  build() {
    Row({ space: 8 }) {
      this.avatarButton();
      // 标题胶囊：独立出头像后与左右圆形按钮保持一致的 42vp 全圆角胶囊，
      // 仅承担标题/副标题展示与置顶条显隐控制（无置顶时静态展示，出错时点击重试）。
      Stack() {
        // 三颗胶囊共用 control 基准：厚度随设置变化，材质外投阴影统一关闭。
        SystemGlassSurface({ effectsEnabled: this.chromeGlassReady !== false && systemMaterialState.chatEnabled, radius: CHAT_HEADER_IDENTITY_RADIUS, fill: true, dark: this.appDark, surface: 'control' }) {
          Row({ space: 6 }) {
            Column() {
              Row() {
                Text(this.header.titleTextOf())
                  .fontSize(16)
                  // Medium 与会话列表行的标题同一档（issue #169 第 4 条：从列表点进来群名「变粗了」）。
                  .fontWeight(FontWeight.Medium)
                  .fontColor(chromeTextColorOf(this.onLightBg, this.onDarkBg))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .flexShrink(1);
                this.titleAccessory();
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center);
              // B8：副标题由本组件直接读控制器 @Trace 现算，翻转只刷新局部节点。
              if (!this.header.deletedPeer && this.typing.label !== '' && this.header.state !== 'error') {
                Row() {
                  Row({ space: 2.5 }) {
                    Circle({ width: 4.5, height: 4.5 })
                      .fill(this.accent())
                      .opacity(this.typingDotOpacity(0))
                      .scale({ x: this.typingDotScale(0), y: this.typingDotScale(0) });
                    Circle({ width: 4.5, height: 4.5 })
                      .fill(this.accent())
                      .opacity(this.typingDotOpacity(1))
                      .scale({ x: this.typingDotScale(1), y: this.typingDotScale(1) });
                    Circle({ width: 4.5, height: 4.5 })
                      .fill(this.accent())
                      .opacity(this.typingDotOpacity(2))
                      .scale({ x: this.typingDotScale(2), y: this.typingDotScale(2) });
                  }
                  .alignItems(VerticalAlign.Center)
                  .margin({ right: 5 })
                  .flexShrink(0);
                  Text(headerTypingTextOf(this.typing.label))
                    .fontSize(12)
                    .fontColor(this.accent())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .flexShrink(1);
                  Row({ space: 1.5 }) {
                    Circle({ width: 2.2, height: 2.2 }).fill(this.accent());
                    Circle({ width: 2.2, height: 2.2 }).fill(this.accent());
                    Circle({ width: 2.2, height: 2.2 }).fill(this.accent());
                  }
                  .alignItems(VerticalAlign.Center)
                  .margin({ left: 2, top: 3 })
                  .flexShrink(0);
                }
                .width('100%')
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .margin({ top: 1 });
              } else {
                Text(this.header.subtitleTextOf())
                  .fontSize(12)
                  .fontColor(this.header.state === 'error' ? '#E64646' : this.fgSecondary())
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Center)
                  .margin({ top: 1 });
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center);
            // 置顶条的显隐指示箭头：整颗标题胶囊统一响应点击展开/收起置顶条。
            if (this.pinnedAvailable) {
              Stack({ alignContent: Alignment.TopEnd }) {
                SymbolGlyph($r('sys.symbol.chevron_down'))
                  .fontSize(17)
                  .fontColor([chromeTextColorOf(this.onLightBg, this.onDarkBg)])
                  .rotate({ angle: this.pinnedBarShown ? 180 : 0 })
                  .animation({
                    duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 280),
                    curve: Curve.FastOutSlowIn
                  });
                if (this.pinnedHasUnread) {
                  Circle({ width: 6, height: 6 })
                    .fill(this.accent())
                    .offset({ x: 3, y: -1 });
                }
              }
              .width(18)
              .height(18)
              .hitTestBehavior(HitTestMode.None);
            }
          }
          .width('100%')
          .height('100%')
          .hitTestBehavior(HitTestMode.Transparent)
          .padding({ left: this.pinnedAvailable ? 24 : 14, right: this.pinnedAvailable ? 12 : 14 })
          // 仅在有置顶条可切换（或出错重试）时响应按压态与点击。
          .onTouch((event: TouchEvent): void => {
            if (!this.titleInteractive()) {
              if (this.identityPressed) {
                this.identityPressed = false;
              }
              return;
            }
            this.trackGrab(event, 1);
            const edge: number = this.pressEdge(event);
            if (edge >= 0 && (edge === 1) !== this.identityPressed) {
              // 过渡由外层 Stack 的 .animation() 负责，这里直接赋值，
              // 免得 animateTo 与隐式动画两层叠加。
              this.identityPressed = edge === 1;
            }
          })
          .accessibilityText(this.pinnedAvailable
            ? str(this.pinnedBarShown ? 'cp_hide_pinned' : 'cp_show_pinned')
            : str('cp_header_a11y', this.header.titleTextOf(), this.activeSubtitleText()))
          .onClick((): void => {
            if (this.header.state === 'error') {
              this.onResolveIdentity();
            } else if (this.pinnedAvailable) {
              this.onTogglePinned();
            }
          });
        }
      }
      .layoutWeight(1)
      .height(CHAT_HEADER_ACTION_SIZE)
      .borderRadius(CHAT_HEADER_IDENTITY_RADIUS)
      .hoverEffect(this.titleInteractive() ? HoverEffect.Highlight : HoverEffect.None)
      // 玻璃层（SystemGlassSurface 的材质承载）跟着一起缩，才是整颗胶囊的按压反馈。
      .opacity(this.identityPressed ? 0.78 : 1)
      .scale({ x: this.identityPressed ? 0.985 : 1, y: this.identityPressed ? 0.96 : 1 })
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
        curve: Curve.EaseOut
      })
      // 位移放在 .animation() 之后：上面的缩放/透明度走 120ms 缓动，
      // 下面的跟手位移必须逐帧直达，不能被隐式动画拖慢。
      .translate({ x: this.grabSlot === 1 ? this.grabDX : 0, y: this.grabSlot === 1 ? this.grabDY : 0 });
      this.multiWindowButton();
      this.menuButton();
    }
    .width('100%')
    .padding({ left: 12, right: 12 + this.titleButtonAvoidRightVp })
    .margin({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center);
  }
}
