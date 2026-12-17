import { navigateToSettingInChat } from '../../util/settingsNav';
import { showToast } from '../../util/toast';
import { showProfileStoryActions } from '../../services/ProfileStoryActions';
import { EDGE_OVERLAY_VP, edgeBlurRadiusWhileMorphing } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { TelegramQrScanner } from '../../services/TelegramQrScanner';
import { pageMarginVp } from '../../util/pageMargin';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_MD, WIDTH_BP_SM,
  isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { KEY_WINDOW_TITLE_AVOID_RIGHT_VP, rightCornerAvoidForPane } from '../../util/windowDecorPolicy';
import { curves, promptAction, router } from '@kit.ArkUI';
import { flushPendingNavs } from '../../util/pendingNavFlush';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT,
  surfaceGlassFill
} from '../../util/surfaceGlass';
import {
  HdsNavigation, HdsNavigationIconOptions, HdsNavigationMenuItemOptions,
  HdsNavigationTitleMode, TitleBarContentOptions
} from '@kit.UIDesignKit';
import { titleBarStyle } from '../../util/hdsTitleBar';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { cameraPicker } from '@kit.CameraKit';
import { camera } from '@kit.CameraKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { StickerPicker, StickerItem } from '../chat/StickerPicker';
import { getTdClient } from '../../tdkit/Globals';
import { ProfileStore, StoryItem } from '../../store/ProfileStore';
import { AvatarView } from '../chatlist/AvatarView';
import { TopGlassAction } from '../chatlist/TopGlassAction';
import { QrDialog } from '../common/QrDialog';
import { TgsStickerView } from '../chat/TgsStickerView';
import { WebmStickerView } from '../chat/WebmStickerView';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, KEY_FORCE_SINGLE_COLUMN
} from '../../store/AppSettings';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import {
  overlayBackdropBlur, overlayGlassFill, MATERIAL_EPOCH
} from '../../util/overlayMaterial';
import { materialModifier } from '../../util/materialModifier';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { logE } from '../../util/log';
import { registerStack, unregisterStack, NavStackLike, snapshotOf, stackOf } from '../../util/navStacks';
import { decidePush, StackAction, StackFrame } from '../../util/splitRouting';
import { contentSideGutter, readableContentWidth } from '../../util/contentWidth';
import { SHEET_LIFECYCLE_MODIFIER } from '../../util/navSheetLifecycle';

import { APPEARANCE_EPOCH } from '../../util/appearance';
import { mainPageFill } from '../../util/theme';
import { KEY_APP_BG_ON } from '../../store/AppSettings';
import { emojiStatusVisible } from '../../util/emojiStatus';
import {
  AVATAR_BASE, AVATAR_RING, AVATAR_TOP_LIFT, AVATAR_EXPAND_AT, AVATAR_COLLAPSE_AT, AVATAR_SNAP_MS,
  AVATAR_TEXT_INSET, AVATAR_TEXT_BOTTOM, AVATAR_TEXT_H, AVATAR_CARD_RADIUS, AVATAR_BUTTON_INSET,
  canExpandAvatar, avatarUsesCardLayout, avatarRatioOf, avatarWidthOf, avatarHeightOf,
  avatarRadiusOf, avatarRingOf, avatarOffsetYOf, avatarDecodeWidthOf, avatarDecodeHeightOf
} from '../../util/avatarMorph';

// 卡片与消息气泡使用同档透明度的颜色填充；关闭整体材质时保持实色。
const CARD_BG: ResourceColor = $r('app.color.surface');
const CARD_RADIUS: number = 14;
const PAGE_BG: ResourceColor = $r('app.color.page_bg');
const TOP_ACTION_SIZE: number = 44;
const PROFILE_LOAD_TIMEOUT_MS: number = 8000;
// ── 个人资料页「下拉放大头像」──────────────────────────────────────────────
// 数值来源 ArkGram v3.3 设置页的 ProfileHeader（反汇编还原）：HEADER_EXPANDED_HEIGHT=390 /
//   AVATAR_SIZE=100 / pull>80 提交展开 / y>10 收起。曲线**分轴**走（宽先顶满、高后到），
//   这是 ArkGram 的真实形态，也是用户认可的展开方式；不要再合并成一个统一进度（会变成方形展开）。
// 下拉放大头像的几何参数与公式在 util/avatarMorph.ets（三个资料页共用一套数值）。
// 文字块高度 AVATAR_TEXT_H 必须是常量：它的高度反过来决定自己的 margin，onAreaChange
// 量出来会形成「量→改 margin→再量」的自激回路，真机上整块被算成 0 高、名字行不建。

// 个人资料页签的 navBar 此刻是否可见。与 CHAT_NAV_BAR_VISIBLE_KEY /
// SETTINGS_NAV_BAR_VISIBLE_KEY / CONTACTS_NAV_BAR_VISIBLE_KEY 同一个用途、**第四个
// 键**：MainScreen 靠它决定悬浮 dock 藏不藏。
//
// 【和另外三个的差别】那三个页签的 HdsNavigation 走默认 Auto，宽屏会分栏，所以
// 它们的 false 等价于「单栏 **且** 栈非空」。本页**强制单栏**
//（.mode(NavigationMode.Stack)，理由见 build()），于是这里的 false 直接等价于
//「栈非空」——平板上同样为 false，这正是要的：单栏模式下 NavDestination 是整页
// 替换、铺满整屏，dock 浮在它上面就是错的，与手机上一模一样。
//
// **没有配套的宽度键**：单栏下 navBar 恒等于整屏宽，dock 用 '100%' 就对，
// 另外三个页签那种「拖过分割线之后左栏宽度不再相等」的问题在这里不存在。
export const PROFILE_NAV_BAR_VISIBLE_KEY: string = 'profileNavBarVisible';

// 路由表（router_map.json）里编辑页的 NavDestination 名。
const EDITOR_DEST_NAME: string = 'AccountEditPage';

// 个人资料栈里 NavDestination 的实例键。这条栈上只可能有 AccountEditPage 一个
// 目的地，且是单例语义（没有 chatId 那样的参数），键恒为空串——去重完全由 name
// 决定：栈顶已经是编辑页时 decidePush 返回 skip。形状与 settingsNav 的
// settingFrameKey 一致，只是这里没有 ProxyPage 那种带参数的例外。
function profileFrameKey(name: string, param: Object | undefined): string {
  return '';
}

// The current user's own profile tab (Telegram-style "my profile"): avatar
// header, 设置照片/编辑信息/设置 quick actions, an info card (phone/username/
// birthday) and the 动态 posts section. Mirrors ProfileStore snapshot into
// @State so every card re-renders on updates.
@Preview
// 组件冻结：这四个页签由 MainScreen 的 Tabs 保活，同一时刻只有一个在屏上，
// 其余三棵树却照样响应各自 store 的状态更新、照样重跑 build。冻结之后非
// 激活的页签不再刷新，切回来时框架补上延后的那次更新。
@Component({ freezeWhenInactive: true })
export struct MyProfilePage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 由 MainScreen 算好写进来的「APP 壁纸生效中」，见 store/AppSettings。
  @StorageProp(KEY_APP_BG_ON) private appWallpaperOn: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  // 整体颜色材质：开关和档位都要能立刻重绘。开关本身是 AppStorage 键，
  // 档位走 epoch（surfaceGlass 是 util，订阅不了 AppStorage，同 MATERIAL_EPOCH 的做法）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;

  // `this.surfaceGlassEpoch >= 0` 恒真，**但不能删**：@StorageProp 只有在 build
  // 链路里被真正读到才建立依赖，光声明不读，改设置时页面不会重绘。
  private glassOn(): boolean {
    return this.surfaceGlassOn && this.surfaceGlassEpoch >= 0;
  }

  private cardFill(): ResourceColor {
    return this.glassOn() ? surfaceGlassFill(CARD_BG) : CARD_BG;
  }

  @Prop active: boolean = false;
  // 左栏壳：多栏时第 4 个 dock 槽不再切页签，而是把同一份资料铺在会话列表栏里，
  // 中栏保持当前聊天（用户 2026-11-24 明确「平板个人资料页改为左栏显示」）。
  // 组件本身、导航结构、子页（编辑信息）全部复用；差别只有三处：
  //   1. 不去注册全局 'profile' 栈——页签壳已经注册了，两个实例互相顶会让
  //      pushEditor / 深链打到看不见的那条栈上；pane 壳直接用自己这条。
  //   2. 不写页签级的 PROFILE_NAV_BAR_VISIBLE_KEY（理由见 onNavBarStateChange）。
  //   3. 不在这里 flushPendingNavs：待办跳转属于页签壳。
  @Prop paneMode: boolean = false;
  // 左栏壳实测的内容列宽度：三宫格、限宽都按它算（页签壳下等于 readableContentWidth）。
  @State private profileContentWidth: number = 0;
  onOpenSettings: () => void = (): void => {};
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp(KEY_WINDOW_TITLE_AVOID_RIGHT_VP) private titleButtonAvoidRightVp: number = 0;
  // 玻璃按钮的深色染色（只影响材质不可用时的降级路径）。
  @StorageProp(KEY_APP_DARK) appDark: boolean = false;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 窗口宽（不是屏幕宽），分屏 / 悬浮窗 / 折叠屏改变窗口时 EntryAbility 的
  // windowSizeChange 会刷新它。平板上用来给内容限宽——见 util/contentWidth。
  @StorageProp('screenWidthVp') screenW: number = 360;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  // 分栏判据读系统横向 + 纵向断点（util/layoutBreakpoint.isSplitByBreakpoint）——只看宽的话
  // 手机一转横屏就被当成平板（#125）。
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) windowPortrait: boolean = true;
  @StorageProp('appIsForeground') appIsForeground: boolean = false;
  @State myId: number = 0;
  @State name: string = '';
  @State initials: string = '?';
  @State avatarPath: string = '';
  @State avatarAnimPath: string = '';
  @State statusEmojiPath: string = '';
  @State statusEmojiFormat: string = '';
  @State statusEmojiUid: string = '';
  @State statusText: string = '';
  @State phone: string = '';
  @State usernames: string[] = [];
  @State birthday: string = '';
  @State postTab: number = 0; // 0 动态 / 1 已归档的动态
  @State stories: StoryItem[] = [];
  @State storiesLoading: boolean = true;
  @State storiesError: string = '';
  @State archivedStories: StoryItem[] = [];
  @State archivedStoriesLoading: boolean = false;
  @State archivedStoriesLoaded: boolean = false;
  @State archivedStoriesError: string = '';
  @State profileLoading: boolean = true;
  @State profileError: string = '';
  @State headerVisible: boolean = false;
  @State avatarPressed: boolean = false;
  @State photoUploading: boolean = false;
  @State openingEditor: boolean = false;
  // 下拉放大头像：avatarPull = 当前下拉距离（vp，>0 表示拉过头了），
  // avatarExpanded = 是否已经提交展开。两者都由 handleProfileScroll 驱动。
  @State private avatarPull: number = 0;
  @State private avatarExpanded: boolean = false;
  // 本页实测可用宽度（vp）：平板分栏时这一页可能只占左栏，用 screenW 会让展开态照片比容器宽、
  // 被裁掉两侧后看上去过度放大，所以按实测宽度铺满。
  @State private avatarAvailW: number = 0;
  // 刚提交展开的时刻：Spring 回弹可能瞬时越过 +10，用它开一个不判收起的窗口。
  private avatarSnapAt: number = 0;

  private profileScroller: Scroller = new Scroller();
  // 滚动区实测高度（vp）：linearGradientBlur 的 fractionStops 按实际高度归一化。
  @State private profileViewH: number = 0;
  @State photoMenuOpen: boolean = false;
  @State switchingToSettings: boolean = false;
  @State pressedQuickAction: string = '';
  @State pressedInfoKey: string = '';
  @State copyingInfoKey: string = '';
  @State copiedInfoKey: string = '';
  @State pressedPostTab: number = -1;
  @State postTabsWidth: number = 0;
  @State pressedPostStateAction: string = '';
  @State storyPickerOpen: boolean = false;
  @State storyPosting: boolean = false;
  @State storyActionBusy: boolean = false;
  private store: ProfileStore | null = null;
  private unsub: (() => void) | null = null;
  // 个人资料页签的路由栈。本页强制单栏，推进来的目的地是**整页替换**——
  // 正是 AccountEditPage 迁移前那条 router.pushUrl 的观感。
  private profileStack: NavPathStack = new NavPathStack();
  @State private profileRootVisible: boolean = false;
  private profileLoadSequence: number = 0;
  private profileLoadTimer: number = -1;
  private headerRevealTimer: number = -1;
  private editorNavigationTimer: number = -1;
  private settingsNavigationTimer: number = -1;
  private copiedInfoTimer: number = -1;
  private photoUploadSequence: number = 0;
  private storyUploadSequence: number = 0;
  private storyChatId: number = 0;

  aboutToAppear(): void {
    // 全局注册表取栈：与聊天/联系人/设置三个页签同构。本页目前只有一个入口
    //（openEditor），注册进去主要是为了让 openEditor 和将来页面之外的触发点
    // 共用同一条栈。见 util/navStacks.ets 的说明。
    if (this.paneMode) {
      // 左栏壳：不接管全局 'profile' 栈（页签壳已经注册，两个实例互相顶会让
      // pushEditor 与深链打到看不见的那条栈上），也不碰页签级的可见键。
      this.loadProfile();
      return;
    }
    registerStack('profile', this.profileStack as NavStackLike);
    // 栈没注册时被挂起的跳转（冷启动点通知、登录前的深链）在这里放出去。
    // **延一拍**：官方明确"不建议在 aboutToAppear 中操作栈，此时页面还未构建
    // 完成"，而这里正是 aboutToAppear。见 util/pendingNav 的事故说明。
    setTimeout((): void => { flushPendingNavs('profile', this.profileStack as NavStackLike); }, 0);

    AppStorage.setOrCreate<boolean>(PROFILE_NAV_BAR_VISIBLE_KEY, false);
    this.loadProfile();
  }

  private loadProfile(): void {
    const sequence = ++this.profileLoadSequence;
    this.closeProfileStore();
    this.clearProfileLoadTimer();
    this.profileLoading = true;
    this.profileError = '';
    this.stories = [];
    this.storiesLoading = true;
    this.storiesError = '';
    this.archivedStories = [];
    this.archivedStoriesLoading = false;
    this.archivedStoriesLoaded = false;
    this.archivedStoriesError = '';
    this.headerVisible = false;
    this.headerRevealTimer = setTimeout((): void => {
      this.headerRevealTimer = -1;
      this.headerVisible = true;
    }, powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 40));
    const req: TdRequest = { '@type': 'getMe' };
    getTdClient().send(req, PROFILE_LOAD_TIMEOUT_MS).then((me: TdObject) => {
      if (sequence !== this.profileLoadSequence) {
        return;
      }
      this.myId = (me['id'] as number | undefined) ?? 0;
      if (this.myId === 0) {
        this.profileLoading = false;
        this.profileError = str('mp_unreadable');
        return;
      }
      const store = new ProfileStore(getTdClient(), this.myId);
      this.store = store;
      this.unsub = store.subscribe(() => { this.refresh(); });
      store.open();
      if (this.postTab === 1) {
        store.loadArchivedStories();
      }
      this.profileLoadTimer = setTimeout((): void => {
        this.profileLoadTimer = -1;
        if (sequence === this.profileLoadSequence && this.profileLoading) {
          this.profileLoading = false;
          this.profileError = str('mp_timeout');
        }
      }, PROFILE_LOAD_TIMEOUT_MS);
    }).catch((e: TdError) => {
      if (sequence !== this.profileLoadSequence) {
        return;
      }
      this.clearProfileLoadTimer();
      this.profileLoading = false;
      this.profileError = str('mp_load_failed');
      logE(`MyProfilePage.getMe failed: ${e.message}`);
    });
  }

  private qrScanner: TelegramQrScanner = new TelegramQrScanner();

  aboutToDisappear(): void {
    unregisterStack('profile', this.profileStack as NavStackLike);
    if (!this.paneMode) {
      AppStorage.setOrCreate<boolean>(PROFILE_NAV_BAR_VISIBLE_KEY, false);
    }
    this.qrScanner.cancel();
    this.closeQr();
    this.profileLoadSequence++;
    this.photoUploadSequence++;
    this.storyUploadSequence++;
    this.clearProfileLoadTimer();
    this.closeProfileStore();
    if (this.headerRevealTimer !== -1) {
      clearTimeout(this.headerRevealTimer);
      this.headerRevealTimer = -1;
    }
    if (this.editorNavigationTimer !== -1) {
      clearTimeout(this.editorNavigationTimer);
      this.editorNavigationTimer = -1;
    }
    if (this.settingsNavigationTimer !== -1) {
      clearTimeout(this.settingsNavigationTimer);
      this.settingsNavigationTimer = -1;
    }
    if (this.copiedInfoTimer !== -1) {
      clearTimeout(this.copiedInfoTimer);
      this.copiedInfoTimer = -1;
    }
    this.headerVisible = false;
    this.avatarPressed = false;
    this.openingEditor = false;
    this.photoMenuOpen = false;
    this.switchingToSettings = false;
    this.pressedQuickAction = '';
    this.pressedInfoKey = '';
    this.copyingInfoKey = '';
    this.copiedInfoKey = '';
    this.pressedPostTab = -1;
    this.pressedPostStateAction = '';
    this.storyPickerOpen = false;
    this.storyPosting = false;
  }

  private closeProfileStore(): void {
    if (this.unsub !== null) { this.unsub(); this.unsub = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
  }

  private clearProfileLoadTimer(): void {
    if (this.profileLoadTimer !== -1) {
      clearTimeout(this.profileLoadTimer);
      this.profileLoadTimer = -1;
    }
  }

  private retryProfile(): void {
    if (this.profileLoading || this.photoUploading || this.openingEditor) {
      return;
    }
    this.loadProfile();
  }

  private qrOpen: boolean = false;
  private qrCtrl: CustomDialogController = new CustomDialogController({
    builder: QrDialog({ ownUser: true, title: this.name,
      onScan: (): void => { this.qrScanner.start(this.getUIContext().getHostContext() as common.UIAbilityContext); },
      onClosed: (): void => { this.qrOpen = false; } }),
    customStyle: true,
    alignment: DialogAlignment.Center,
    autoCancel: true
  });

  private closeQr(): void {
    if (this.qrOpen) { this.qrCtrl.close(); this.qrOpen = false; }
  }

  private openQr(): void {
    if (this.profileLoading || this.profileError !== '' ||
      this.photoUploading || this.photoMenuOpen || this.openingEditor ||
      this.switchingToSettings) {
      return;
    }
    if (this.qrOpen) { return; }
    this.qrOpen = true;
    this.qrCtrl.open();
  }

  // 把编辑页推进**本页签**的栈。返回 false 只可能是"栈没注册"，而 aboutToAppear
  // 里刚注册过、此刻必然在树上，所以那一支不该发生；仍然接住，让调用方把连点锁
  // 解掉并给用户一条提示。
  private pushEditor(): boolean {
    // 左栏壳走右栏那条栈（只有一层，replacePath 不播推栈动画）；页签壳推自己的栈。
    if (this.paneMode) { return navigateToSettingInChat(EDITOR_DEST_NAME); }
    const stack: NavStackLike | undefined = stackOf('profile');
    if (stack === undefined) {
      return false;
    }
    const target: StackFrame = { name: EDITOR_DEST_NAME, key: profileFrameKey(EDITOR_DEST_NAME, undefined) };
    const snap: StackFrame[] = snapshotOf(stack, profileFrameKey);
    const action: StackAction = decidePush(snap, 'navbar', target);
    if (action === 'skip') {
      return true;
    }
    if (action === 'clearAndPush') {
      stack.clear(false);
    }
    stack.pushPath({ name: EDITOR_DEST_NAME });
    return true;
  }

  private openEditor(): void {
    if (this.profileLoading || this.profileError !== '' ||
      this.photoUploading || this.photoMenuOpen || this.openingEditor ||
      this.switchingToSettings) {
      return;
    }
    this.openingEditor = true;
    this.editorNavigationTimer = setTimeout((): void => {
      this.editorNavigationTimer = -1;
      this.openingEditor = false;
    }, 700);
    // AccountEditPage 已经迁成 HdsNavDestination、从 main_pages.json 摘掉了，
    // router.pushUrl 对它必然失败（现象是点了没反应），改走 Navigation 路由栈。
    //
    // 【原注释，描述的行为已经是历史，保留原文】「【这里有一个必须知道的行为
    // 变化】编辑页现在只存在于**设置页签**那条栈上（TabKind 只有 chat /
    // contacts / settings 三条，个人资料页签没有自己的栈），所以 navigateToSetting
    // 会把当前页签切到设置。迁移前它是盖在个人资料页签之上的整页 router 页，
    // 返回时回到个人资料；现在返回回到的是设置页签那张列表。本页原本就有
    //「切到设置页签」这个动作（openSettings），这条路对用户不算陌生，但它确实和
    // 迁移前不一样。」
    //
    // 【现在】个人资料页签有了自己的路由栈（TabKind 多了 'profile'），编辑页推进
    // 本页签这条栈，页签不再被切走。本页强制单栏，推目的地就是整页替换、返回
    // 就回到个人资料页——与迁移前逐字相同。
    //
    // 【为什么不复用 navigateToSetting】那个函数的职责里**焊死了一句「先把当前
    // 页签切到设置」**（深链可能在任何页签上被触发，子页推进去了得跟着显示出来），
    // 给它加一个目标栈参数就得把那句也变成条件的，一个函数两套语义；而它文件头
    // 那张「每迁一页搬一条」的清单说的全是设置子页。这里直接用 stackOf('profile')
    // + decidePush，规则（同一个 decidePush）不变，少一层拧巴。
    //
    // origin 用 'navbar'：语义上是「从这一页选一项进去」，和从设置列表点一条
    // 子页、从会话列表选一个会话完全一致——要的是替换而不是叠加，所以
    // decidePush 给 clearAndPush，这条栈的深度恒为 1。
    if (!this.pushEditor()) {
      logE('MyProfilePage.openEditor failed: profile stack missing');
      showToast($r('app.string.settings_open_profile_failed'), 1800);
      if (this.editorNavigationTimer !== -1) {
        clearTimeout(this.editorNavigationTimer);
        this.editorNavigationTimer = -1;
      }
      this.openingEditor = false;
    }
  }

  private openSettings(): void {
    if (this.photoUploading || this.photoMenuOpen || this.openingEditor ||
      this.switchingToSettings) {
      return;
    }
    this.switchingToSettings = true;
    this.pressedQuickAction = '';
    this.settingsNavigationTimer = setTimeout((): void => {
      this.settingsNavigationTimer = -1;
      this.switchingToSettings = false;
    }, 520);
    this.onOpenSettings();
  }

  private stickerCtrl: CustomDialogController = new CustomDialogController({
    builder: StickerAvatarDialog({ onPick: (st: StickerItem): void => { this.onStickerPicked(st); } }),
    alignment: DialogAlignment.Bottom,
    autoCancel: true,
    customStyle: true
  });

  // 设置照片: camera / gallery / sticker.
  private setPhotoMenu(): void {
    if (this.profileLoading || this.profileError !== '' ||
      this.photoUploading || this.photoMenuOpen || this.openingEditor ||
      this.switchingToSettings) {
      return;
    }
    this.photoMenuOpen = true;
    this.getUIContext().getPromptAction().showActionMenu({
      title: $r('app.string.mp_set_photo_title'),
      buttons: [
        { text: $r('app.string.mp_take_photo'), color: '#3390EC' },
        { text: $r('app.string.mp_from_gallery'), color: '#3390EC' },
        { text: $r('app.string.mp_emoji_sticker'), color: '#3390EC' }
      ]
    }).then((r) => {
      this.photoMenuOpen = false;
      if (r.index === 0) {
        this.photoFromCamera();
      } else if (r.index === 1) {
        this.photoFromGallery();
      } else if (r.index === 2) {
        this.stickerCtrl.open();
      }
    }).catch((e: Object) => {
      this.photoMenuOpen = false;
      logE(`MyProfilePage.setPhotoMenu failed: ${JSON.stringify(e)}`);
    });
  }

  private async photoFromCamera(): Promise<void> {
    try {
      const profile: cameraPicker.PickerProfile = {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_FRONT
      };
      const res = await cameraPicker.pick(this.getUIContext().getHostContext() as common.Context,
        [cameraPicker.PickerMediaType.PHOTO], profile);
      if (res.resultCode === 0 && res.resultUri !== '') {
        const path = this.copyUriToCache(res.resultUri);
        if (path !== '') {
          this.uploadPhoto(path);
        }
      }
    } catch (e) {
      logE(`MyProfilePage.photoFromCamera failed: ${e}`);
    }
  }

  private photoFromGallery(): void {
    const picker = new photoAccessHelper.PhotoViewPicker();
    const opts = new photoAccessHelper.PhotoSelectOptions();
    opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opts.maxSelectNumber = 1;
    picker.select(opts).then((res: photoAccessHelper.PhotoSelectResult) => {
      const uris = res.photoUris;
      if (uris.length > 0) {
        const path = this.copyUriToCache(uris[0]);
        if (path !== '') {
          this.uploadPhoto(path);
        }
      }
    }).catch((e: Object) => {
      logE(`MyProfilePage.photoFromGallery failed: ${JSON.stringify(e)}`);
    });
  }

  // Emoji/sticker avatar: static raster of the picked sticker (webp source
  // directly; animated formats fall back to their raster thumbnail).
  private onStickerPicked(st: StickerItem): void {
    this.stickerCtrl.close();
    if (st.format === 'webp') {
      const req: TdRequest = { '@type': 'downloadFile' };
      req['file_id'] = st.fileId;
      req['priority'] = 1;
      req['synchronous'] = true;
      getTdClient().send(req).then((f: TdObject) => {
        const local = f['local'] as TdObject | undefined;
        const path = local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
        if (path !== '') {
          this.uploadPhotoScaled(path);
        }
      }).catch((e: TdError) => {
        logE(`MyProfilePage sticker download failed: ${e.message}`);
      });
    } else if (st.thumbPath !== '') {
      this.uploadPhotoScaled(st.thumbPath);
    } else if (st.thumbFileId > 0) {
      // Thumbnail wasn't downloaded yet (cell showed the fallback character).
      const req: TdRequest = { '@type': 'downloadFile' };
      req['file_id'] = st.thumbFileId;
      req['priority'] = 1;
      req['synchronous'] = true;
      getTdClient().send(req).then((f: TdObject) => {
        const local = f['local'] as TdObject | undefined;
        const path = local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
        if (path !== '') {
          this.uploadPhotoScaled(path);
        }
      }).catch((e: TdError) => {
        logE(`MyProfilePage thumb download failed: ${e.message}`);
      });
    } else {
      showToast($r('app.string.mp_emoji_unsupported'), 2000);
    }
  }

  // Telegram rejects avatars smaller than 512px (PHOTO_CROP_SIZE_SMALL) —
  // sticker thumbnails are ~128px, so upscale and re-encode before upload.
  private async upscaleForAvatar(path: string): Promise<string> {
    try {
      const src = image.createImageSource(path);
      const info = await src.getImageInfo();
      const w = info.size.width;
      const h = info.size.height;
      if (Math.min(w, h) >= 512) {
        src.release();
        return path;
      }
      const scale = 640 / Math.min(w, h);
      const pm = await src.createPixelMap({
        desiredSize: { width: Math.round(w * scale), height: Math.round(h * scale) }
      });
      const packer = image.createImagePacker();
      const buf = await packer.packToData(pm, { format: 'image/jpeg', quality: 92 });
      packer.release();
      pm.release();
      src.release();
      const dest = `${(this.getUIContext().getHostContext() as common.UIAbilityContext).cacheDir}/avatar_up_${Date.now()}.jpg`;
      const f = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      fs.writeSync(f.fd, buf);
      fs.closeSync(f);
      return dest;
    } catch (e) {
      logE(`MyProfilePage.upscaleForAvatar failed: ${e}`);
      return path;
    }
  }

  private async uploadPhotoScaled(path: string): Promise<void> {
    this.uploadPhoto(await this.upscaleForAvatar(path));
  }

  private uploadPhoto(path: string): void {
    if (path === '' || this.photoUploading) {
      return;
    }
    const sequence = ++this.photoUploadSequence;
    this.photoUploading = true;
    const inputFile: TdObject = { '@type': 'inputFileLocal' };
    inputFile['path'] = path;
    const photo: TdObject = { '@type': 'inputChatPhotoStatic' };
    photo['photo'] = inputFile;
    const req: TdRequest = { '@type': 'setProfilePhoto' };
    req['photo'] = photo;
    req['is_public'] = false;
    getTdClient().send(req).then(() => {
      if (sequence !== this.photoUploadSequence) {
        return;
      }
      this.photoUploading = false;
      showToast($r('app.string.mp_photo_updated'), 1500);
      if (this.store !== null) {
        this.store.reload();
      }
    }).catch((e: TdError) => {
      if (sequence !== this.photoUploadSequence) {
        return;
      }
      this.photoUploading = false;
      logE(`MyProfilePage.setProfilePhoto failed: ${e.message}`);
      showToast($r('app.string.mp_photo_failed'), 2000);
    });
  }

  private copyUriToCache(uri: string): string {
    try {
      const name = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dest = `${(this.getUIContext().getHostContext() as common.UIAbilityContext).cacheDir}/avatar_${Date.now()}_${name}`;
      const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      fs.copyFileSync(src.fd, dest);
      fs.closeSync(src);
      return dest;
    } catch (e) {
      logE(`MyProfilePage.copyUriToCache failed: ${e}`);
      return '';
    }
  }

  private refresh(): void {
    const s = this.store;
    if (s === null) {
      return;
    }
    this.name = s.name;
    this.initials = s.initials;
    this.avatarPath = s.avatarPath;
    this.avatarAnimPath = s.avatarAnimPath;
    this.statusEmojiPath = s.statusEmojiPath;
    this.statusEmojiFormat = s.statusEmojiFormat;
    this.statusEmojiUid = s.statusEmojiUid;
    this.statusText = s.statusText;
    this.phone = s.phone;
    this.usernames = s.usernames;
    this.birthday = s.birthday;
    const postStateChanged = this.storyItemsChanged(this.stories, s.stories) ||
      this.storyItemsChanged(this.archivedStories, s.archivedStories) ||
      this.storiesLoading !== s.storiesLoading ||
      this.storiesError !== s.storiesError ||
      this.archivedStoriesLoading !== s.archivedStoriesLoading ||
      this.archivedStoriesLoaded !== s.archivedStoriesLoaded ||
      this.archivedStoriesError !== s.archivedStoriesError;
    if (postStateChanged && this.active) {
      this.getUIContext().animateTo({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }, (): void => {
        this.applyPostSnapshot(s);
      });
    } else {
      this.applyPostSnapshot(s);
    }
    if (this.name !== '') {
      this.clearProfileLoadTimer();
      this.profileLoading = false;
      this.profileError = '';
    }
  }

  private storyItemsChanged(current: StoryItem[], next: StoryItem[]): boolean {
    return current.length !== next.length ||
      current.some((item: StoryItem, index: number): boolean => {
        const candidate = next[index];
        return candidate === undefined || item.id !== candidate.id ||
          item.thumbPath !== candidate.thumbPath;
      });
  }

  private applyPostSnapshot(store: ProfileStore): void {
    this.stories = store.stories;
    this.storiesLoading = store.storiesLoading;
    this.storiesError = store.storiesError;
    this.archivedStories = store.archivedStories;
    this.archivedStoriesLoading = store.archivedStoriesLoading;
    this.archivedStoriesLoaded = store.archivedStoriesLoaded;
    this.archivedStoriesError = store.archivedStoriesError;
  }

  private displayedStatusText(): string {
    if (this.appIsForeground) {
      return str('status_online');
    }
    return this.statusText !== '' ? this.statusText : str('settings_telegram_account');
  }

  private quickActionBusy(key: string): boolean {
    if (key === 'photo') {
      return this.photoUploading || this.photoMenuOpen;
    }
    if (key === 'edit') {
      return this.openingEditor;
    }
    return key === 'settings' && this.switchingToSettings;
  }

  private quickActionEnabled(key: string): boolean {
    if (this.photoUploading || this.photoMenuOpen || this.openingEditor ||
      this.switchingToSettings) {
      return false;
    }
    if (key === 'settings') {
      return true;
    }
    return !this.profileLoading && this.profileError === '';
  }

  private quickActionLabel(key: string, label: string): string {
    if (key === 'photo') {
      return this.photoUploading ? str('uploading') : (this.photoMenuOpen ? str('selecting') : label);
    }
    if (key === 'edit' && this.openingEditor) {
      return str('opening');
    }
    if (key === 'settings' && this.switchingToSettings) {
      return str('switching');
    }
    return label;
  }

  private infoValue(key: string): string {
    if (key === 'phone') {
      return this.phone !== '' ? `+${this.phone}` : '';
    }
    if (key === 'username') {
      return this.usernames.length > 0 ? `@${this.usernames[0]}` : '';
    }
    return key === 'birthday' ? this.birthday : '';
  }

  private infoTitle(key: string): string {
    if (key === 'phone') {
      return str('ct_phone');
    }
    if (key === 'username') {
      return str('ae_username');
    }
    return str('mp_birthday');
  }

  private infoHint(key: string): string {
    if (key === 'phone') {
      return str('mp_phone_sub');
    }
    if (key === 'username') {
      return str('mp_username_sub');
    }
    return str('mp_birthday_sub');
  }

  private infoIcon(key: string): string {
    if (key === 'phone') {
      return 'sys.symbol.phone_fill';
    }
    if (key === 'username') {
      return 'sys.symbol.at';
    }
    return 'sys.symbol.cake';
  }

  private infoColor(key: string): string {
    if (key === 'phone') {
      return '#34C759';
    }
    if (key === 'username') {
      return '#FF9500';
    }
    return '#3478F6';
  }

  private infoTint(key: string): string {
    if (key === 'phone') {
      return '#1834C759';
    }
    if (key === 'username') {
      return '#18FF9500';
    }
    return '#183478F6';
  }

  private infoItemCount(): number {
    let count = 0;
    if (this.phone !== '') { count++; }
    if (this.usernames.length > 0) { count++; }
    if (this.birthday !== '') { count++; }
    return count;
  }

  private copyInfo(key: string): void {
    const value = this.infoValue(key);
    if (value === '' || this.copyingInfoKey !== '' || this.openingEditor) {
      return;
    }
    this.pressedInfoKey = '';
    this.copyingInfoKey = key;
    this.copiedInfoKey = '';
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.copyingInfoKey = '';
      this.copiedInfoKey = key;
      showToast(str('mp_copied', this.infoTitle(key)), 1200);
      if (this.copiedInfoTimer !== -1) {
        clearTimeout(this.copiedInfoTimer);
      }
      this.copiedInfoTimer = setTimeout((): void => {
        this.copiedInfoTimer = -1;
        if (this.copiedInfoKey === key) {
          this.copiedInfoKey = '';
        }
      }, 1000);
    }).catch((caught: Object): void => {
      this.copyingInfoKey = '';
      logE(`MyProfilePage.copyInfo(${key}) failed: ${JSON.stringify(caught)}`);
      showToast($r('app.string.copy_failed_retry'), 1500);
    });
  }

  private selectPostTab(index: number): void {
    this.pressedPostTab = -1;
    if (index < 0 || index > 1 || this.postTab === index) {
      return;
    }
    if (index === 1 && this.store !== null &&
      !this.archivedStoriesLoaded && !this.archivedStoriesLoading) {
      this.store.loadArchivedStories();
    }
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
      curve: Curve.EaseOut
    }, (): void => {
      this.postTab = index;
    });
  }

  private handlePostPan(offsetX: number): void {
    if (Math.abs(offsetX) < 42) {
      return;
    }
    this.selectPostTab(offsetX < 0 ? 1 : 0);
  }

  private postTabIcon(index: number): string {
    return index === 0 ? 'sys.symbol.camera' : 'sys.symbol.archivebox';
  }

  private postIndicatorWidth(): number {
    return Math.max(0, (this.postTabsWidth - 6) / 2);
  }

  private storyCell(): number {
    // 三宫格铺满的是**内容列**，不是窗口。限宽之后仍拿 screenW 去除，格子会比
    // 内容列宽出一截、右边一列被裁掉。
    return Math.max(0, (Math.min(readableContentWidth(this.screenW),
      this.profileContentWidth > 0 ? this.profileContentWidth : this.screenW) - this.pageMargin() * 2 - 2) / 3);
  }

  private openProfileStory(item: StoryItem, snapshotIds?: number[]): void {
    if (this.myId <= 0) { return; }
    const items = this.postTab === 0 ? this.stories : this.archivedStories;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/story/StoryViewerPage', params: {
      chatId: this.myId, storyIds: snapshotIds ?? items.map((entry: StoryItem): number => entry.id),
      storyId: item.id, chatTitle: this.name, chatAvatar: this.avatarPath,
      chatInitials: this.initials
    } }).catch((error: Error): void => {
      logE(`MyProfilePage.openProfileStory failed: ${error.message}`);
      showToast(str('apply_failed_retry'));
    });
  }

  private async manageProfileStory(item: StoryItem): Promise<void> {
    const store = this.store;
    if (this.storyActionBusy || store === null || this.myId <= 0) { return; }
    const sequence = this.profileLoadSequence;
    const chatId = this.myId;
    const ids = (this.postTab === 0 ? this.stories : this.archivedStories)
      .map((entry: StoryItem): number => entry.id);
    this.storyActionBusy = true;
    try {
      await showProfileStoryActions(this.getUIContext().getHostContext() as common.UIAbilityContext, getTdClient(),
        chatId, item.id, (): boolean => this.store === store && this.profileLoadSequence === sequence,
        (): void => this.openProfileStory(item, ids), (): void => {
          store.reloadStories(true);
          store.loadArchivedStories(true);
        });
    } catch (error) {
      logE(`MyProfilePage.manageProfileStory failed: ${error}`);
      if (this.store === store) {
        showToast(str('apply_failed_retry'));
      }
    } finally {
      this.storyActionBusy = false;
    }
  }

  private formatStoryDuration(totalSeconds: number): string {
    const minutes = Math.floor(totalSeconds / 60);
    const seconds = totalSeconds % 60;
    return `${minutes}:${`${seconds}`.padStart(2, '0')}`;
  }

  private storyPostUnavailableText(result: TdObject): string {
    const type = (result['@type'] as string | undefined) ?? '';
    if (type === 'canPostStoryResultPremiumNeeded') {
      return str('mp_story_needs_premium');
    }
    if (type === 'canPostStoryResultActiveStoryLimitExceeded') {
      return str('mp_story_limit');
    }
    if (type === 'canPostStoryResultWeeklyLimitExceeded' ||
      type === 'canPostStoryResultMonthlyLimitExceeded') {
      return str('mp_story_rate_limit');
    }
    return str('mp_story_unavailable');
  }

  private openStoryComposer(): void {
    if (this.profileLoading || this.profileError !== '' || this.myId === 0 ||
      this.storyPickerOpen || this.storyPosting || this.photoMenuOpen) {
      return;
    }
    this.storyPickerOpen = true;
    const continueWithChat = (chatId: number): void => {
      const canPost: TdRequest = { '@type': 'canPostStory' };
      canPost['chat_id'] = chatId;
      getTdClient().send(canPost).then((result: TdObject): void => {
        if (!this.storyPickerOpen) {
          return;
        }
        if (result['@type'] !== 'canPostStoryResultOk') {
          this.storyPickerOpen = false;
          showToast(this.storyPostUnavailableText(result), 2200);
          return;
        }
        this.getUIContext().getPromptAction().showActionMenu({
          title: $r('app.string.mp_add_story'),
          buttons: [
            { text: $r('app.string.mp_capture_photo'), color: '#3390EC' },
            { text: $r('app.string.mp_from_gallery'), color: '#3390EC' }
          ]
        }).then((choice): void => {
          this.storyPickerOpen = false;
          if (choice.index === 0) {
            this.storyFromCamera();
          } else if (choice.index === 1) {
            this.storyFromGallery();
          }
        }).catch((): void => {
          this.storyPickerOpen = false;
        });
      }).catch((error: TdError): void => {
        this.storyPickerOpen = false;
        logE(`MyProfilePage.canPostStory failed: ${error.message}`);
        showToast($r('app.string.mp_add_story_failed'), 1800);
      });
    };
    if (this.storyChatId > 0) {
      continueWithChat(this.storyChatId);
      return;
    }
    const create: TdRequest = { '@type': 'createPrivateChat' };
    create['user_id'] = this.myId;
    create['force'] = false;
    getTdClient().send(create).then((chat: TdObject): void => {
      if (!this.storyPickerOpen) {
        return;
      }
      this.storyChatId = (chat['id'] as number | undefined) ?? this.myId;
      continueWithChat(this.storyChatId);
    }).catch((error: TdError): void => {
      this.storyPickerOpen = false;
      logE(`MyProfilePage.createStoryChat failed: ${error.message}`);
      showToast($r('app.string.mp_add_story_failed'), 1800);
    });
  }

  private async storyFromCamera(): Promise<void> {
    try {
      const profile: cameraPicker.PickerProfile = {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK
      };
      const result = await cameraPicker.pick(this.getUIContext().getHostContext() as common.Context,
        [cameraPicker.PickerMediaType.PHOTO], profile);
      if (result.resultCode === 0 && result.resultUri !== '') {
        const path = this.copyUriToCache(result.resultUri);
        if (path !== '') {
          this.confirmStoryPrivacy(path);
        }
      }
    } catch (error) {
      logE(`MyProfilePage.storyFromCamera failed: ${error}`);
      showToast($r('app.string.mp_camera_failed'), 1800);
    }
  }

  private storyFromGallery(): void {
    const picker = new photoAccessHelper.PhotoViewPicker();
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = 1;
    picker.select(options).then((result: photoAccessHelper.PhotoSelectResult): void => {
      if (result.photoUris.length === 0) {
        return;
      }
      const path = this.copyUriToCache(result.photoUris[0]);
      if (path !== '') {
        this.confirmStoryPrivacy(path);
      }
    }).catch((error: Object): void => {
      logE(`MyProfilePage.storyFromGallery failed: ${JSON.stringify(error)}`);
      showToast($r('app.string.mp_gallery_failed'), 1800);
    });
  }

  private confirmStoryPrivacy(sourcePath: string): void {
    if (this.storyPosting || this.storyPickerOpen) {
      return;
    }
    this.storyPickerOpen = true;
    this.getUIContext().getPromptAction().showActionMenu({
      title: $r('app.string.mp_story_privacy'),
      buttons: [
        { text: $r('app.string.privacy_everybody'), color: '#3390EC' },
        { text: $r('app.string.privacy_contacts'), color: '#3390EC' },
        { text: $r('app.string.mp_close_friends'), color: '#3390EC' }
      ]
    }).then((choice): void => {
      this.storyPickerOpen = false;
      if (choice.index === 0) {
        this.postPhotoStory(sourcePath, 'storyPrivacySettingsEveryone');
      } else if (choice.index === 1) {
        this.postPhotoStory(sourcePath, 'storyPrivacySettingsContacts');
      } else if (choice.index === 2) {
        this.postPhotoStory(sourcePath, 'storyPrivacySettingsCloseFriends');
      }
    }).catch((): void => {
      this.storyPickerOpen = false;
    });
  }

  private async prepareStoryPhoto(path: string): Promise<string> {
    try {
      const source = image.createImageSource(path);
      const info = await source.getImageInfo();
      const width = info.size.width;
      const height = info.size.height;
      if (width <= 0 || height <= 0) {
        source.release();
        return '';
      }
      const storyRatio = 9 / 16;
      let cropWidth = width;
      let cropHeight = height;
      let cropX = 0;
      let cropY = 0;
      if (width / height > storyRatio) {
        cropWidth = Math.max(1, Math.round(height * storyRatio));
        cropX = Math.max(0, Math.floor((width - cropWidth) / 2));
      } else {
        cropHeight = Math.max(1, Math.round(width / storyRatio));
        cropY = Math.max(0, Math.floor((height - cropHeight) / 2));
      }
      const pixelMap = await source.createPixelMap({
        desiredRegion: {
          x: cropX,
          y: cropY,
          size: { width: cropWidth, height: cropHeight }
        },
        desiredSize: { width: 1080, height: 1920 }
      });
      const packer = image.createImagePacker();
      const buffer = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 92 });
      const destination =
        `${(this.getUIContext().getHostContext() as common.UIAbilityContext).cacheDir}/story_${Date.now()}.jpg`;
      const file = fs.openSync(destination, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      fs.writeSync(file.fd, buffer);
      fs.closeSync(file);
      packer.release();
      pixelMap.release();
      source.release();
      return destination;
    } catch (error) {
      logE(`MyProfilePage.prepareStoryPhoto failed: ${error}`);
      return '';
    }
  }

  private async postPhotoStory(sourcePath: string, privacyType: string): Promise<void> {
    if (this.storyPosting || this.storyChatId <= 0) {
      return;
    }
    const sequence = ++this.storyUploadSequence;
    this.storyPosting = true;
    const path = await this.prepareStoryPhoto(sourcePath);
    if (sequence !== this.storyUploadSequence) {
      return;
    }
    if (path === '') {
      this.storyPosting = false;
      showToast($r('app.string.mp_photo_process_failed'), 1800);
      return;
    }
    const inputFile: TdObject = { '@type': 'inputFileLocal' };
    inputFile['path'] = path;
    const content: TdObject = { '@type': 'inputStoryContentPhoto' };
    content['photo'] = inputFile;
    content['added_sticker_file_ids'] = [];
    const caption: TdObject = { '@type': 'formattedText' };
    caption['text'] = '';
    caption['entities'] = [];
    const request: TdRequest = { '@type': 'postStory' };
    request['chat_id'] = this.storyChatId;
    request['content'] = content;
    request['caption'] = caption;
    const privacy: TdObject = { '@type': privacyType };
    if (privacyType === 'storyPrivacySettingsEveryone' ||
      privacyType === 'storyPrivacySettingsContacts') {
      privacy['except_user_ids'] = [];
    }
    request['privacy_settings'] = privacy;
    request['album_ids'] = [];
    request['active_period'] = 24 * 60 * 60;
    request['is_posted_to_chat_page'] = true;
    request['protect_content'] = false;
    getTdClient().send(request).then((): void => {
      if (sequence !== this.storyUploadSequence) {
        return;
      }
      this.storyPosting = false;
      showToast($r('app.string.mp_story_posted'), 1500);
      this.store?.reloadStories();
    }).catch((error: TdError): void => {
      if (sequence !== this.storyUploadSequence) {
        return;
      }
      this.storyPosting = false;
      logE(`MyProfilePage.postStory failed: ${error.message}`);
      showToast($r('app.string.mp_story_post_failed'), 2000);
    });
  }

  private retryPostState(key: string): void {
    this.pressedPostStateAction = '';
    if (key === 'profile') {
      this.retryProfile();
      return;
    }
    const s = this.store;
    if (s === null) {
      this.retryProfile();
      return;
    }
    if (key === 'archive') {
      s.loadArchivedStories(true);
    } else {
      s.reloadStories();
    }
  }

  @Styles
  topActionNormalStyle() {
    .backgroundColor(this.cardFill())
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  topActionPressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
    .opacity(0.72)
    .scale({ x: 0.92, y: 0.92 })
  }


  @Builder
  actionButton(symbol: string, label: string, key: string, accent: string, onTap: () => void) {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 36, height: 36 })
          .fill(key === 'settings' ? '#147D69D9' : '#143478F6');
        if (this.quickActionBusy(key)) {
          LoadingProgress()
            .width(21)
            .height(21)
            .color(accent)
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.7, y: 0.7 }))
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 140),
                curve: Curve.EaseOut
              }));
        } else {
          SymbolGlyph($r(symbol))
            .fontSize(20)
            .fontColor([accent])
            .scale({
              x: this.pressedQuickAction === key ? 0.84 : 1,
              y: this.pressedQuickAction === key ? 0.84 : 1
            })
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
              curve: Curve.EaseOut
            });
        }
      }
      .width(36)
      .height(36);
      Text(this.quickActionLabel(key, label))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(accent);
    }
    .layoutWeight(1)
    .height(76)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.pressedQuickAction === key
      ? $r('app.color.surface_alt') : this.cardFill())
    .borderRadius(CARD_RADIUS)
    .border({ width: 0.5, color: $r('app.color.divider') })
    .scale({
      x: this.pressedQuickAction === key ? 0.96 : 1,
      y: this.pressedQuickAction === key ? 0.96 : 1
    })
    .opacity(this.quickActionEnabled(key) || this.quickActionBusy(key) ? 1 : 0.46)
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.EaseOut
    })
    .enabled(this.quickActionEnabled(key))
    .accessibilityText(this.quickActionBusy(key)
      ? this.quickActionLabel(key, label) : label)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.quickActionEnabled(key)) {
        this.pressedQuickAction = key;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.pressedQuickAction === key) {
          this.pressedQuickAction = '';
        }
      }
    })
    .onClick((): void => {
      this.pressedQuickAction = '';
      if (this.quickActionEnabled(key)) {
        onTap();
      }
    });
  }

  @Builder
  infoRow(key: string) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 38, height: 38 })
          .fill(this.infoTint(key));
        SymbolGlyph($r(this.infoIcon(key)))
          .fontSize(18)
          .fontColor([this.infoColor(key)])
          .scale({
            x: this.pressedInfoKey === key ? 0.86 : 1,
            y: this.pressedInfoKey === key ? 0.86 : 1
          })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
            curve: Curve.EaseOut
          });
      }
      .width(38)
      .height(38);
      Column({ space: 3 }) {
        Text(this.infoValue(key))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(`${this.infoTitle(key)} · ${this.infoHint(key)}`)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
      Stack({ alignContent: Alignment.Center }) {
        if (this.copyingInfoKey === key) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(this.accent());
        } else if (this.copiedInfoKey === key) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(17)
            .fontColor(['#34C759'])
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.7, y: 0.7 }))
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
                curve: Curve.EaseOut
              }));
        } else {
          SymbolGlyph($r('sys.symbol.plus_square_on_square'))
            .fontSize(17)
            .fontColor([COLOR_ICON_SECONDARY]);
        }
      }
      .width(34)
      .height(34)
      .borderRadius(17)
      .backgroundColor($r('app.color.surface_alt'));
    }
    .width('100%')
    .height(66)
    .padding({ left: 12, right: 10 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.pressedInfoKey === key
      ? $r('app.color.surface_alt') : Color.Transparent)
    .scale({
      x: this.pressedInfoKey === key ? 0.986 : 1,
      y: this.pressedInfoKey === key ? 0.98 : 1
    })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
      curve: Curve.EaseOut
    })
    .enabled(this.copyingInfoKey === '' && !this.openingEditor && !this.switchingToSettings)
    .accessibilityText(str('mp_info_a11y', this.infoTitle(key), this.infoValue(key)))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.copyingInfoKey === '') {
        this.pressedInfoKey = key;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.pressedInfoKey === key) {
          this.pressedInfoKey = '';
        }
      }
    })
    .onClick((): void => {
      this.pressedInfoKey = '';
      this.copyInfo(key);
    })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 5 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 170),
        curve: Curve.EaseOut
      }));
  }

  // ── 下拉放大头像的计算 ─────────────────────────────────────────────────
  private canMorphAvatar(): boolean {
    return !this.profileLoading && this.profileError === '' &&
      canExpandAvatar(this.avatarPath, this.avatarAnimPath);
  }

  private effectiveAvatarPull(): number {
    return this.canMorphAvatar() ? this.avatarPull : 0;
  }

  private isAvatarExpanded(): boolean {
    return this.avatarExpanded && this.canMorphAvatar();
  }

  // 形变进度：圆角、圆环、上移按它走（宽高各走各的直线，见 avatarPhotoW/H）。
  private avatarRatio(): number {
    return avatarRatioOf(this.effectiveAvatarPull(), this.isAvatarExpanded());
  }

  // 内容列限宽：页签壳下 header 位于限宽 readableContentWidth 的内层 Column 中，
  // 不能拿整窗宽度硬塞进窄容器；左栏壳（paneMode）下则等于该栏实测宽度。
  private avatarMaxWidth(): number {
    const avail: number = this.avatarAvailW > 0 ? this.avatarAvailW : this.screenW;
    return this.paneMode ? avail : Math.min(avail, readableContentWidth(this.screenW));
  }

  // 平板/大屏展开态按内容卡片排（左右内缩、16vp 圆角、顶边齐安全区）；手机直板（含横屏 #125）及强制单栏整宽铺满。
  private avatarCardInset(): number {
    if (!avatarUsesCardLayout(this.widthBp, this.heightBp, this.forceSingleColumn)) {
      return 0;
    }
    return this.paneMode ? 12 : this.pageMargin();
  }

  // 平板页签壳下卡片顶边落在安全区下沿；左栏壳自身原点已在安全区下沿（ChatListPage 已垫 topSafe），不再重复扣。
  private avatarTopAlign(): number {
    return !this.paneMode && this.avatarCardInset() > 0 ? this.topSafe : 0;
  }

  private avatarTargetWidth(): number {
    return Math.max(AVATAR_BASE, this.avatarMaxWidth() - this.avatarCardInset() * 2);
  }

  // 宽度：先顶满目标宽（两边先到边，不改成与高度同步长的正方形）。
  private avatarPhotoW(): number {
    return avatarWidthOf(this.effectiveAvatarPull(), this.isAvatarExpanded(),
      this.avatarTargetWidth(), AVATAR_BASE);
  }

  // 高度：后到 390。宽先满、高后到，接上顶端贴住屏幕顶后，观感是「两边到边后继续往下长」。
  private avatarPhotoH(): number {
    return avatarHeightOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_BASE);
  }

  // 圆头像 → 目标圆角（平板 16vp，手机 0）。
  private avatarPhotoRadius(): number {
    const cardRadius: number = this.avatarCardInset() > 0 ? AVATAR_CARD_RADIUS : 0;
    return avatarRadiusOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), cardRadius, AVATAR_BASE);
  }

  // 原来那颗 4vp 的卡底圆环，形变时一起收掉，否则展开后照片边上会留一圈白边。
  private avatarRing(): number {
    return avatarRingOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_RING,
      this.avatarTargetWidth() - this.avatarPhotoW());
  }

  private avatarBoxW(): number {
    return this.avatarPhotoW() + this.avatarRing() * 2;
  }

  private avatarBoxH(): number {
    return this.avatarPhotoH() + this.avatarRing() * 2;
  }

  private avatarBoxRadius(): number {
    return this.avatarPhotoRadius() + this.avatarRing();
  }

  // 收起态照片顶边距页头容器上沿的留白；钳到 >= 0 防止 paneMode 下出现非法负 padding 导致位移差 4vp。
  private avatarTopPad(): number {
    return Math.max(0, (this.paneMode ? 0 : this.topSafe) + 8 - AVATAR_TOP_LIFT);
  }

  private avatarTopInset(): number {
    return EDGE_OVERLAY_VP + this.avatarTopPad();
  }

  private avatarOffsetY(): number {
    const lift: number = this.avatarTopInset() - this.avatarTopAlign();
    return avatarOffsetYOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), lift);
  }

  private avatarTextTop(): number {
    if (this.isAvatarExpanded()) {
      return this.avatarBoxH() - AVATAR_TEXT_H - AVATAR_TEXT_BOTTOM;
    }
    return this.avatarBoxH() + 8;
  }

  private avatarBlockH(): number {
    const pad: number = this.avatarTopPad();
    const text: number = this.isAvatarExpanded() ? 0 : 8 + AVATAR_TEXT_H;
    return Math.max(0, this.avatarBoxH() + pad + this.avatarOffsetY() + text);
  }

  // 解码分辨率只在「静止收起」与「下拉/展开」两个状态切换，不跟下拉逐帧走。
  private avatarDecodeW(): number {
    return avatarDecodeWidthOf(this.effectiveAvatarPull(), this.isAvatarExpanded(),
      this.avatarTargetWidth(), AVATAR_BASE);
  }

  private avatarDecodeH(): number {
    return avatarDecodeHeightOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_BASE);
  }

  // 形变中关掉顶部渐变虚化：整页被一张大图占满，糊带只会多付一次全屏模糊。
  private avatarMorphing(): boolean {
    return this.isAvatarExpanded() || this.effectiveAvatarPull() > 0.5;
  }

  // 下拉/回滚的提交判定。无头像图片时跳过形变，避免首字母占位被拉成整屏色块。
  private handleProfileScroll(): void {
    if (!this.canMorphAvatar()) {
      if (this.avatarPull !== 0) { this.avatarPull = 0; }
      if (this.avatarExpanded) { this.avatarExpanded = false; }
      return;
    }
    const y: number = this.profileScroller.currentOffset().yOffset;
    if (y < 0) {
      const pull: number = Math.abs(y);
      if (this.avatarPull !== pull) {
        this.avatarPull = pull;
      }
      if (!this.avatarExpanded && pull > AVATAR_EXPAND_AT) {
        this.getUIContext().animateTo({
          duration: AVATAR_SNAP_MS,
          curve: curves.springMotion(0.36, 0.90)
        }, (): void => {
          this.avatarExpanded = true;
          this.avatarSnapAt = Date.now();
        });
      }
      return;
    }
    if (this.avatarPull !== 0) {
      this.avatarPull = 0;
    }
    if (this.avatarExpanded && y > AVATAR_COLLAPSE_AT &&
      Date.now() - this.avatarSnapAt > AVATAR_SNAP_MS + 120) {
      this.getUIContext().animateTo({
        duration: AVATAR_SNAP_MS + 60,
        curve: curves.springMotion(0.40, 0.78)
      }, (): void => {
        this.avatarExpanded = false;
      });
    }
  }

  @Builder
  header() {
    // 二维码和 ⋮ 原来是浮在头像块上方的一行，现在搬进了标题栏（见
    // titleBarContent）——它们本来就是"页面级动作"，放在标题栏才是它们该在的
    // 地方，头像块也因此能一直顶到最上面。
    Stack({ alignContent: Alignment.Top }) {
      // ── 下拉放大头像（效果移植自 ArkGram v3.3 设置页 ProfileHeader）──────
      // 三层嵌套，每层只干一件事：
      //   最外 尺寸 + 上移 —— **绝对不能挂 .animation()**：隐式动画会把逐帧变化
      //        的宽高各补间一次，下拉立刻变成拖在手指后面的橡皮筋；
      //   中层 按压手感 scale + 120ms 动画，尺寸恒为 100%，与形变互不干扰；
      //   内层 照片本身（圆角/裁剪）与那颗随形变收掉的卡底圆环。
      Stack({ alignContent: Alignment.BottomEnd }) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.profileLoading) {
              Circle({ width: this.avatarPhotoW(), height: this.avatarPhotoH() })
                .fill($r('app.color.surface_alt'));
              LoadingProgress()
                .width(28)
                .height(28)
                .color(this.accent());
            } else {
              AvatarView({
                avatarPath: this.avatarPath, initials: this.initials,
                colorSeed: this.myId, avatarSize: 100,
                animPath: this.avatarAnimPath,
                // 绘制尺寸逐帧跟手；解码尺寸只在收起/展开两个稳定态切换。
                boxWidth: this.avatarPhotoW(),
                boxHeight: this.avatarPhotoH(),
                boxRadius: this.avatarPhotoRadius(),
                decodeWidth: this.avatarDecodeW(),
                decodeHeight: this.avatarDecodeH()
              });
            }
            if (this.photoUploading) {
              Circle({ width: this.avatarPhotoW(), height: this.avatarPhotoH() })
                .fill('#66000000');
              LoadingProgress()
                .width(30)
                .height(30)
                .color(Color.White);
            }
          }
          .width(this.avatarPhotoW())
          .height(this.avatarPhotoH())
          .borderRadius(this.avatarPhotoRadius())
          .clip(true);

          // 相机角标只在收起态出现：展开后它悬在大图右下角没有意义。
          if (!this.profileLoading && !this.photoUploading && !this.isAvatarExpanded()) {
            Row() {
              SymbolGlyph(this.profileError !== ''
                ? $r('sys.symbol.exclamationmark_circle')
                : $r('sys.symbol.camera'))
                .fontSize(this.profileError !== '' ? 16 : 15)
                .fontColor([Color.White]);
            }
            .width(31)
            .height(31)
            .borderRadius(15.5)
            .backgroundColor(this.profileError !== '' ? '#E64646' : this.accent())
            .border({ width: 2.5, color: PAGE_BG })
            .justifyContent(FlexAlign.Center)
            .hitTestBehavior(HitTestMode.None)
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.7, y: 0.7 }))
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
                curve: Curve.EaseOut
              }));
          }
        }
        .width('100%')
        .height('100%')
        .padding(this.avatarRing())
        .backgroundColor(this.cardFill())
        .borderRadius(this.avatarBoxRadius())
        // 投影随形变淡出：展开后照片贴满宽度又顶到状态栏，再留投影就像张浮卡。
        .shadow({
          radius: this.glassOn() ? 0 : (this.avatarPressed ? 5 : 12) * (1 - this.avatarRatio()),
          color: this.glassOn() ? Color.Transparent : (this.avatarPressed ? '#1C000000' : '#28000000'),
          offsetX: 0,
          offsetY: (this.avatarPressed ? 1 : 4) * (1 - this.avatarRatio())
        })
        .scale({
          x: this.avatarPressed ? 0.95 : 1,
          y: this.avatarPressed ? 0.95 : 1
        })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
          curve: Curve.EaseOut
        });
      }
      .width(this.avatarBoxW())
      .height(this.avatarBoxH())
      .offset({ x: 0, y: this.avatarOffsetY() })
      .enabled(!this.profileLoading && !this.photoUploading && !this.photoMenuOpen &&
        !this.openingEditor && !this.switchingToSettings)
      .accessibilityText(this.profileError !== ''
        ? $r('app.string.mp_load_failed_tap')
        : $r('app.string.mp_photo_a11y'))
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.avatarPressed = true;
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.avatarPressed = false;
        }
      })
      .onClick((): void => {
        this.avatarPressed = false;
        if (this.profileError !== '') {
          this.retryProfile();
        } else {
          this.setPhotoMenu();
        }
      });

      // 名字 + 状态整体成块：ArkGram 是让它们跟着 textMoveRatio 从居中滑到左侧，
      // 我们不做逐帧位移（会抖），只在展开提交的那一刻翻转对齐方式，
      // 由 animateTo 把 20vp 的缩进和整块文字一起补间过去。
      Column({ space: 8 }) {
        Row({ space: 5 }) {
          Text(this.profileLoading
            ? $r('app.string.mp_loading')
            : (this.profileError !== '' ? $r('app.string.tab_profile') : (this.name !== '' ? this.name : $r('app.string.settings_telegram_account'))))
            .fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(this.isAvatarExpanded() ? Color.White : COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1);
          if (!this.profileLoading && this.profileError === '' && emojiStatusVisible(this.statusEmojiPath, this.statusEmojiUid)) {
            this.statusEmoji();
          }
        }
        .alignItems(VerticalAlign.Center)
        .constraintSize({ maxWidth: '86%' });

        Row({ space: 6 }) {
          if (this.profileLoading) {
            LoadingProgress().width(13).height(13).color(this.accent());
          } else {
            Circle({ width: 7, height: 7 })
              .fill(this.profileError !== ''
                ? '#E64646'
                : (this.isAvatarExpanded() ? '#EBFFFFFF'
                : (this.displayedStatusText() === str('status_online') ? '#34C759' : COLOR_TEXT_SECONDARY)));
          }
          Text(this.profileLoading
            ? $r('app.string.mp_syncing')
            : (this.profileError !== ''
              ? $r('app.string.mp_tap_photo_reload')
              : this.displayedStatusText()))
            .fontSize(13)
            .fontColor(this.isAvatarExpanded() ? '#E6FFFFFF'
              : (this.profileError !== '' ? '#E64646' : COLOR_TEXT_SECONDARY));
        }
        .height(22)
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .alignItems(this.isAvatarExpanded() ? HorizontalAlign.Start : HorizontalAlign.Center)
      .padding({
        left: this.isAvatarExpanded() ? AVATAR_TEXT_INSET + this.avatarCardInset() : 0,
        right: this.isAvatarExpanded() ? AVATAR_TEXT_INSET + this.avatarCardInset() : 0
      })
      .height(AVATAR_TEXT_H)
      .zIndex(1)
      .margin({ top: this.avatarTextTop() })
      .offset({ x: 0, y: this.avatarOffsetY() })
      .hitTestBehavior(HitTestMode.Transparent);
    }
    .width('100%')
    .zIndex(1)
    .opacity(this.headerVisible && this.active ? 1 : 0)
    .translate({ y: this.headerVisible && this.active ? 0 : -8 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
      curve: Curve.EaseOut
    })
    // 流内块高与留白必须放在 .animation() 之后：回弹时 avatarPull 逐帧归零，若被上面的
    // 220ms 隐式动画补间，块高会滞后于 Scroll 回弹而让下方按钮卡钻进照片底下。
    .height(this.avatarBlockH())
    .padding({ top: this.avatarTopPad() });
  }

  @Builder
  actionsRow() {
    Row({ space: 8 }) {
      this.actionButton(
        'sys.symbol.camera', str('mp_set_photo_title'), 'photo', '#3478F6',
        (): void => { this.setPhotoMenu(); }
      );
      this.actionButton(
        'sys.symbol.pencil_line', str('mp_edit_info'), 'edit', '#3478F6',
        (): void => { this.openEditor(); }
      );
      this.actionButton(
        'sys.symbol.gearshape', str('settings_title'), 'settings', '#7D69D9',
        (): void => { this.openSettings(); }
      );
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 14 })
    .opacity(this.active ? 1 : 0)
    .translate({ y: this.active ? 0 : 8 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 240),
      curve: Curve.EaseOut
    });
  }

  @Builder
  infoCard() {
    Column({ space: 5 }) {
      Row() {
        Text($r('app.string.mp_account_info'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_SECONDARY)
          .layoutWeight(1);
        Text(this.profileLoading
          ? $r('app.string.syncing_short')
          : (this.profileError !== '' ? $r('app.string.unavailable') : plural('mp_item_count', this.infoItemCount(), this.infoItemCount())))
          .fontSize(12)
          .fontColor(this.profileError !== '' ? '#E64646' : COLOR_TEXT_SECONDARY);
      }
      .width('100%')
      .height(26)
      .padding({ left: 4, right: 4 });

      Column() {
        if (this.profileLoading) {
          Row({ space: 12 }) {
            Circle({ width: 38, height: 38 }).fill($r('app.color.surface_alt'));
            Column({ space: 8 }) {
              Rect({ width: 132, height: 12, radius: 6 })
                .fill($r('app.color.surface_alt'));
              Rect({ width: 196, height: 9, radius: 4.5 })
                .fill($r('app.color.surface_alt'));
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1);
            LoadingProgress().width(20).height(20).color(this.accent());
          }
          .width('100%')
          .height(76)
          .padding({ left: 12, right: 14 })
          .alignItems(VerticalAlign.Center);
        } else if (this.profileError !== '') {
          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Circle({ width: 38, height: 38 }).fill('#18E64646');
              SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
                .fontSize(19)
                .fontColor(['#E64646']);
            }
            Column({ space: 3 }) {
              Text($r('app.string.mp_account_info_unavailable'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.tap_to_reload'))
                .fontSize(12)
                .fontColor(this.accent());
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1);
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(17)
              .fontColor([this.accent()]);
          }
          .width('100%')
          .height(76)
          .padding({ left: 12, right: 14 })
          .alignItems(VerticalAlign.Center)
          .accessibilityText($r('app.string.mp_account_info_failed'))
          .onClick((): void => { this.retryProfile(); });
        } else if (this.infoItemCount() === 0) {
          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Circle({ width: 38, height: 38 }).fill('#143478F6');
              SymbolGlyph($r('sys.symbol.person_fill'))
                .fontSize(18)
                .fontColor([this.accent()]);
            }
            Column({ space: 3 }) {
              Text($r('app.string.mp_account_info_empty'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.mp_account_info_empty_sub'))
                .fontSize(12)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1);
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(16)
              .fontColor([COLOR_ICON_SECONDARY]);
          }
          .width('100%')
          .height(76)
          .padding({ left: 12, right: 14 })
          .alignItems(VerticalAlign.Center)
          .accessibilityText($r('app.string.mp_account_info_empty_a11y'))
          .onClick((): void => { this.openEditor(); });
        } else {
          if (this.phone !== '') {
            this.infoRow('phone');
          }
          if (this.usernames.length > 0) {
            if (this.phone !== '') {
              Divider()
                .color($r('app.color.divider'))
                .strokeWidth(0.7)
                .margin({ left: 62, right: 10 });
            }
            this.infoRow('username');
          }
          if (this.birthday !== '') {
            if (this.phone !== '' || this.usernames.length > 0) {
              Divider()
                .color($r('app.color.divider'))
                .strokeWidth(0.7)
                .margin({ left: 62, right: 10 });
            }
            this.infoRow('birthday');
          }
        }
      }
      .width('100%')
      .backgroundColor(this.cardFill())
      .borderRadius(CARD_RADIUS)
      .border({ width: 0.5, color: $r('app.color.divider') })
      .clip(true);
    }
    .margin({ left: this.pageMargin(), right: this.pageMargin(), top: 12 })
    .opacity(this.active ? 1 : 0)
    .translate({ y: this.active ? 0 : 10 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 280),
      curve: Curve.EaseOut
    });
  }

  @Builder
  postTabPill(label: string, index: number) {
    Row({ space: 6 }) {
      if (index === 0 && (this.storyPickerOpen || this.storyPosting)) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(this.accent());
      } else {
        SymbolGlyph($r(this.postTabIcon(index)))
          .fontSize(16)
          .fontColor([this.postTab === index ? this.accent() : COLOR_ICON_SECONDARY])
          .scale({
            x: this.pressedPostTab === index ? 0.9 : 1,
            y: this.pressedPostTab === index ? 0.9 : 1
          })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
            curve: Curve.EaseOut
          });
      }
      Text(label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.postTab === index ? this.accent() : COLOR_TEXT_SECONDARY)
        .maxLines(1);
    }
    .layoutWeight(1)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .borderRadius(13)
    .backgroundColor(this.pressedPostTab === index
      ? $r('app.color.selected_pill') : Color.Transparent)
    .scale({
      x: this.pressedPostTab === index ? 0.975 : 1,
      y: this.pressedPostTab === index ? 0.96 : 1
    })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.EaseOut
    })
    .accessibilityText(str('a11y_option_state', label, this.postTab === index ? str('a11y_selected') : ''))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.pressedPostTab = index;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.pressedPostTab === index) {
          this.pressedPostTab = -1;
        }
      }
    })
    .onClick((): void => {
      if (index === 0 && this.postTab === 0) {
        this.openStoryComposer();
      } else {
        this.selectPostTab(index);
      }
    });
  }

  @Builder
  postsTabs() {
    Column() {
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width(this.postIndicatorWidth())
          .height(40)
          .borderRadius(13)
          .backgroundColor(this.cardFill())
          .border({ width: 0.5, color: $r('app.color.divider') })
          .position({ x: 3, y: 3 })
          .translate({
            x: this.postTab === 0 ? 0 : this.postIndicatorWidth()
          })
          .opacity(this.postTabsWidth > 0 ? 1 : 0)
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
            curve: Curve.EaseOut
          });

        Row() {
          this.postTabPill(str('mp_stories'), 0);
          this.postTabPill(str('mp_archived_stories'), 1);
        }
        .width('100%')
        .height(46)
        .padding(3)
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .height(46)
      .backgroundColor($r('app.color.surface_alt'))
      .borderRadius(16)
      .border({ width: 0.5, color: $r('app.color.divider') })
      .onAreaChange((_old: Area, area: Area): void => {
        const width = area.width as number;
        if (width > 0 && width !== this.postTabsWidth) {
          this.postTabsWidth = width;
        }
      });
    }
    .width('100%')
    .padding({ left: 12, right: 12 })
    .margin({ top: 16, bottom: 8 })
    .opacity(this.active ? 1 : 0)
    .translate({ y: this.active ? 0 : 8 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 300),
      curve: Curve.EaseOut
    });
  }

  @Builder
  postLoadingState(enterX: number) {
    Column({ space: 12 }) {
      Row({ space: 3 }) {
        Rect({ height: 128, radius: 10 })
          .fill($r('app.color.surface_alt'))
          .layoutWeight(1);
        Rect({ height: 128, radius: 10 })
          .fill($r('app.color.surface_alt'))
          .layoutWeight(1);
        Rect({ height: 128, radius: 10 })
          .fill($r('app.color.surface_alt'))
          .layoutWeight(1);
      }
      .width('100%')
      .padding({ left: 2, right: 2 });
      Row({ space: 7 }) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(this.accent());
        Text(this.postTab === 0 ? $r('app.string.mp_syncing_stories') : $r('app.string.mp_loading_archived'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
      }
      .height(26)
      .alignItems(VerticalAlign.Center);
    }
    .width('100%')
    .padding({ top: 8, bottom: 30 })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: enterX }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  postErrorState(title: string, detail: string, key: string, enterX: number) {
    Column({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 58, height: 58 })
          .fill('#18E64646');
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(27)
          .fontColor(['#E64646']);
      }
      Text(title)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY);
      Text(detail)
        .fontSize(13)
        .fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: '78%' })
        .maxLines(2);
      Row({ space: 7 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(17)
          .fontColor([this.accent()]);
        Text($r('app.string.settings_reload'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.accent());
      }
      .height(40)
      .padding({ left: 18, right: 18 })
      .borderRadius(20)
      .backgroundColor(this.pressedPostStateAction === key
        ? $r('app.color.selected_pill') : $r('app.color.surface_alt'))
      .scale({
        x: this.pressedPostStateAction === key ? 0.96 : 1,
        y: this.pressedPostStateAction === key ? 0.96 : 1
      })
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
        curve: Curve.EaseOut
      })
      .accessibilityText(str('mp_reload_a11y', title))
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.pressedPostStateAction = key;
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          if (this.pressedPostStateAction === key) {
            this.pressedPostStateAction = '';
          }
        }
      })
      .onClick((): void => {
        this.retryPostState(key);
      });
    }
    .width('100%')
    .padding({ top: 30, bottom: 38 })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: enterX }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  emptyPosts(title: string, detail: string, archived: boolean, enterX: number) {
    Column({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 62, height: 62 })
          .fill(archived ? '#167D69D9' : '#163478F6');
        SymbolGlyph(archived
          ? $r('sys.symbol.archivebox')
          : $r('sys.symbol.camera'))
          .fontSize(28)
          .fontColor([archived ? '#7D69D9' : this.accent()]);
      }
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.78, y: 0.78 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
          curve: Curve.EaseOut
        }));
      Text(title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
      Text(detail)
        .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center).constraintSize({ maxWidth: '80%' });
      if (!archived) {
        Row({ space: 7 }) {
          if (this.storyPickerOpen || this.storyPosting) {
            LoadingProgress().width(17).height(17).color(this.accent());
          } else {
            SymbolGlyph($r('sys.symbol.plus'))
              .fontSize(17)
              .fontColor([this.accent()]);
          }
          Text(this.storyPosting ? $r('app.string.mp_posting') : $r('app.string.mp_add_story'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent());
        }
        .height(40)
        .padding({ left: 18, right: 18 })
        .borderRadius(20)
        .backgroundColor($r('app.color.selected_pill'))
        .accessibilityText($r('app.string.mp_add_story'))
        .onClick((): void => {
          this.openStoryComposer();
        });
      }
    }
    .width('100%')
    .padding({ top: 30, bottom: 38 })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: enterX }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  storyGrid() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.postTab === 0 ? this.stories : this.archivedStories, (item: StoryItem, index: number) => {
        Stack({ alignContent: Alignment.BottomStart }) {
          if (item.thumbPath !== '') {
            Image(item.thumbPath.startsWith('/') ? `file://${item.thumbPath}` : item.thumbPath).draggable(false)
              .width(this.storyCell())
              .height(this.storyCell() * 1.33)
              .objectFit(ImageFit.Cover)
              .transition(TransitionEffect.OPACITY.animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
                curve: Curve.EaseOut
              }));
          } else {
            Stack({ alignContent: Alignment.Center }) {
              Column()
                .width(this.storyCell())
                .height(this.storyCell() * 1.33)
                .backgroundColor($r('app.color.surface_alt'));
              SymbolGlyph(item.isVideo
                ? $r('sys.symbol.video')
                : $r('sys.symbol.camera'))
                .fontSize(23)
                .fontColor([COLOR_ICON_SECONDARY])
                .opacity(0.55);
            }
          }
          if (item.isVideo) {
            Text(`▶ ${this.formatStoryDuration(item.duration)}`)
              .fontSize(11)
              .fontColor(Color.White)
              .backgroundColor('#80000000')
              .borderRadius(5)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .margin({ left: 6, bottom: 6 });
          }
        }
        .width(this.storyCell())
        .height(this.storyCell() * 1.33)
        .margin({ right: index % 3 === 2 ? 0 : 1, bottom: 1 })
        .clip(true)
        .onClick((): void => { this.openProfileStory(item); })
        .gesture(LongPressGesture().onAction((): void => { this.manageProfileStory(item); }));
      }, (item: StoryItem): string => `my_story_${this.postTab}_${item.id}_${item.thumbPath}`);
    }
    .width('100%')
    .padding({ left: this.pageMargin(), right: this.pageMargin(), top: 2, bottom: 28 })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ x: this.postTab === 0 ? -12 : 12 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 190),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  postsContent() {
    Stack() {
      if (this.profileLoading) {
        this.postLoadingState(this.postTab === 0 ? -12 : 12);
      } else if (this.profileError !== '') {
        this.postErrorState(
          str('mp_load_failed'),
          this.profileError,
          'profile',
          this.postTab === 0 ? -12 : 12
        );
      } else if (this.postTab === 0) {
        if (this.storiesLoading) {
          this.postLoadingState(-12);
        } else if (this.storiesError !== '') {
          this.postErrorState(str('mp_stories_failed'), this.storiesError, 'stories', -12);
        } else if (this.stories.length === 0) {
          this.emptyPosts(
            str('mp_no_stories'),
            str('mp_no_stories_sub'),
            false,
            -12
          );
        } else {
          this.storyGrid();
        }
      } else {
        if (this.archivedStoriesError !== '') {
          this.postErrorState(str('mp_archived_failed'), this.archivedStoriesError, 'archive', 12);
        } else if (this.archivedStoriesLoading || !this.archivedStoriesLoaded) {
          this.postLoadingState(12);
        } else if (this.archivedStories.length === 0) {
          this.emptyPosts(
            str('mp_no_archived'),
            str('mp_no_archived_sub'),
            true,
            12
          );
        } else {
          this.storyGrid();
        }
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 210 });
  }

  @Builder
  postsSection() {
    Column() {
      this.postsTabs();
      this.postsContent();
    }
    .width('100%')
    .priorityGesture(
      PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
        .onActionEnd((event: GestureEvent): void => {
          this.handlePostPan(event.offsetX);
        })
    );
  }

  // Premium emoji status beside the name (animated custom emoji).
  @Builder
  statusEmoji() {
    if (this.statusEmojiFormat === 'tgs') {
      TgsStickerView({
        tgsPath: this.statusEmojiPath, boxWidth: 24, boxHeight: 24, powerCategory: 'emojiStatus'
      });
    } else if (this.statusEmojiFormat === 'webm') {
      WebmStickerView({
        webmPath: this.statusEmojiPath, stickerUid: this.statusEmojiUid,
        boxWidth: 24, boxHeight: 24, powerCategory: 'emojiStatus'
      });
    } else {
      Image(`file://${this.statusEmojiPath}`).draggable(false).width(24).height(24).objectFit(ImageFit.Contain);
    }
  }

  // 二维码与扫一扫独立入口；编辑与设置使用页面现有操作区。
  private titleBarContent(): TitleBarContentOptions {
    // 两颗钮改成页面自绘的玻璃按钮（见 headerActions）：HDS 的菜单项由平台绘制，
    // 挂不上系统材质，只有自绘的 TopGlassAction 才和顶栏/输入栏是同一块玻璃。
    return {
      title: { mainTitle: $r('app.string.tab_profile') }
    };
  }

  // 页面边距（util/pageMargin，SPEC-07）：手机 12，折叠屏 16，平板 20。
  private pageMargin(): number {
    return pageMarginVp(this.widthBp);
  }

  // 标题栏右侧两颗圆钮：与聊天列表顶栏、输入栏同一套系统材质
  // （TopGlassAction → NativeGlassHost，surface='control'，不投材质阴影）。
  @Builder
  headerActions() {
    Row({ space: 8 }) {
      TopGlassAction({
        actionSize: TOP_ACTION_SIZE,
        icon: 'sys.symbol.qrcode',
        label: $r('app.string.mp_show_profile_qr'),
        dark: this.appDark,
        iconColor: COLOR_TEXT_PRIMARY,
        accentColor: this.accent(),
        interactive: !this.profileLoading && !this.openingEditor && !this.switchingToSettings,
        onTap: (): void => { this.openQr(); }
      });
      TopGlassAction({
        actionSize: TOP_ACTION_SIZE,
        icon: 'sys.symbol.line_viewfinder',
        label: $r('app.string.qr_scan'),
        dark: this.appDark,
        iconColor: COLOR_TEXT_PRIMARY,
        accentColor: this.accent(),
        interactive: !this.profileLoading && !this.openingEditor && !this.switchingToSettings,
        onTap: (): void => {
          this.qrScanner.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
        }
      });
    }
    .height(TOP_ACTION_SIZE)
    // 只有子按钮参与命中。两钮之间和内容列右侧的空白仍可滚动。
    .hitTestBehavior(HitTestMode.None)
    // 左栏壳已被父容器垫过 topSafe；展开卡片时与照片保持同一边距。
    .margin({
      right: (this.paneMode ? 0 : contentSideGutter(this.screenW)) +
        (this.paneMode ? 12 : this.pageMargin()) + AVATAR_BUTTON_INSET * this.avatarRatio() +
        Math.max(0, rightCornerAvoidForPane(
          this.titleButtonAvoidRightVp,
          !this.paneMode && !isSplitByBreakpoint(
            this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait)
        ) - contentSideGutter(this.screenW)),
      top: (this.paneMode ? 0 : this.topSafe) + 6 +
        (this.avatarCardInset() > 0 ? 6 * this.avatarRatio() : 0)
    })
    .zIndex(99)
  }

  @Builder
  profileNavigation() {
    HdsNavigation(this.profileStack) {
      Scroll(this.profileScroller) {
        // 两层 Column 是故意的：外层铺满、负责居中，内层才是被限宽的内容。
        // 限宽如果加在 Scroll 上，滚动条和边缘回弹会跟着一起缩进来。
        Column() {
          Column() {
            this.header();
            this.actionsRow();
            this.infoCard();
            this.postsSection();
          }
          .width('100%')
          .constraintSize({ maxWidth: readableContentWidth(this.screenW) });
        }
        .width('100%')
        // Column 默认左对齐：限了宽不居中就是把「设置照片 / 编辑信息 / 设置」
        // 那三个卡堆在屏幕左边，比不限还难看。
        .alignItems(HorizontalAlign.Center)
        // 容器上顶了 EDGE_OVERLAY_VP，内容起点跟着上移，这里补回来。
        .padding({ top: EDGE_OVERLAY_VP, bottom: this.bottomSafe + 88 });
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .scrollBar(BarState.Off)
      // 下拉放大头像：越界下拉（yOffset<0）由它驱动，见 handleProfileScroll。
      .onDidScroll((): void => {
        this.handleProfileScroll();
      })
      // 边缘渐变虚化：全应用同一套参数（顶/底 118vp、峰 22px），半径只由开关算。
      // 上沿已贴屏幕顶（见 titleBar 的 enableComponentSafeArea: false）。
      // 唯一例外是头像形变期间，判断收在 edgeBlurRadiusWhileMorphing（与聊天资料页共用）。
      .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusWhileMorphing(this.avatarMorphing(), edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.profileViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
      .onAreaChange((_old: Area, area: Area): void => {
        // 同一次回调既喂内容列限宽（三宫格），也喂下拉放大头像的展开宽度。
        const w: number = Number(area.width);
        if (w > 0) {
          if (Math.abs(w - this.profileContentWidth) > 0.5) { this.profileContentWidth = w; }
          if (Math.abs(w - this.avatarAvailW) > 0.5) { this.avatarAvailW = w; }
        }
        const h: number = Number(area.height);
        if (h > 0 && Math.abs(h - this.profileViewH) > 0.5) {
          this.profileViewH = h;
        }
      })
      // 不裁剪，头像块才能穿到标题栏底下——渐变模糊模糊的正是这部分。
      .clip(false);
    }
    .titleBar({
      // 两个都要，各管一头：
      //
      //   avoidLayoutSafeArea     标题栏**自己**避让系统安全区
      //   enableComponentSafeArea 标题栏成为**内容区**的安全区，内容避让它
      //
      // 官方示例里只有后者，因为那是个普通非全屏窗口。**本应用整体是全屏沉浸
      // 布局**（EntryAbility 调了 setWindowLayoutFullScreen(true)），页面的布局区
      // 本来就覆盖状态栏——这也是全应用每个页面都要手动 padding(topSafe) 的原因。
      // 所以这里必须自己避让，少了它标题栏就顶进状态栏（真机两次实测）。
      //
      // 但**不要**再在 HdsNavigation 根上加 expandSafeArea：那会把标题栏往状态栏
      // 里推，和这一行正好对着干，两者抵消之后渐变模糊的合成也跟着废掉。状态栏
      // 那条的底色由 HdsNavigation 自己的 backgroundColor 铺——全屏布局下它本来
      // 就盖到那儿。
      avoidLayoutSafeArea: true,
      // 内容区不再避让标题栏：Scroll 上沿直接贴屏幕顶，linearGradientBlur 的渐变
      // 原点才落在屏幕最上沿。标题自己仍靠 avoidLayoutSafeArea 避让系统安全区。
      enableComponentSafeArea: false,
      // 顶栏去雾：背板全透明 + 关掉 HDS 滚动渐变模糊，理由见 ChatListPage。
      // 展开态照片一直铺到屏幕顶；ArkGram 那会儿没有标题文字（只有右上角 •••），
      // 所以形变期间把标题字也隐掉，免得「个人资料」四个字压在照片上。
      style: titleBarStyle(Color.Transparent,
        this.avatarMorphing() ? Color.Transparent : $r('app.color.text_primary'), false, false),
      content: this.titleBarContent()
    })
    // 一级页签，没有返回键。
    .hideBackButton(true)
    // 强制单栏：HdsNavigation 在宽屏（平板/横屏）会自动进分栏模式，我们只拿
    // 它当标题栏容器、不用 NavDestination——分栏的结果是整页内容挤进左列、
    // 右边一片空白（平板用户报"没法用了"）。
    //
    // 【本页现在有 NavDestination 了，这一行仍然保留】另外三个页签拆掉它是因为
    // 它们有「列表 + 详情」结构，分栏是净收益；本页没有——它是一张自己的资料卡，
    // 唯一的子页（编辑信息）是对同一份资料的编辑，不是「另一条目的详情」。官方
    //《多设备即时通讯界面》范例里的朋友圈页在 lg 断点下同样不分栏，同一个理由。
    // 保留它还顺带保证了手机端零变化：单栏下推目的地就是整页替换、返回回到本页，
    // 与 AccountEditPage 迁移前那条 router.pushUrl 逐字相同。
    // 也正因为永远单栏，本页不设 navBarWidthRange / minContentWidth /
    // enableDragBar / splitPlaceholder——那四样只在分栏下有意义。
    .mode(NavigationMode.Stack)

    .onNavBarStateChange((isVisible: boolean): void => {
      this.profileRootVisible = isVisible && this.profileStack.size() === 0;
      if (!isVisible) { this.closeQr(); }
      // 左栏壳不写页签级的「资料栏可见」键。这个键是 MainScreen 用来判第 4 个
      // 页签的胶囊宽度/显隐的；左栏壳和页签壳此刻是**两个实例**，后触发的那个
      // 会覆盖先触发的，页签那边的胶囊就会按错误的值去算。
      if (!this.paneMode) {
        AppStorage.setOrCreate<boolean>(PROFILE_NAV_BAR_VISIBLE_KEY, isVisible);
      }
    })
    // 关掉全模态联动：默认 true 时，bindSheet / bindContentCover 一拉起就会触发
    // 栈顶 HdsNavDestination 的 onHidden。**此刻它是个空操作**——本页自己没有
    // bindSheet（两个浮层是 CustomDialogController，弹窗不是全模态，不触发这条），
    // 这条栈上唯一的目的地 AccountEditPage 也既没有 bindSheet 也没有传
    // onShown / onHidden。写上它是为了对齐聊天/设置两个页签的取值：四条栈没有
    // 理由在这件事上不同，而将来往这条栈上加一个带面板的页面时，默认值会让
    //「一拉起面板页面就以为自己隐藏了」（ChatPage 踩过：一开转发面板音视频就停）。
    .attributeModifier(SHEET_LIFECYCLE_MODIFIER)
    // MINI 而不是 FREE：四个页签的标题栏现在是同一档窄栏，标题与右上角图标
    // 同一行。FREE 的大标题会先占掉一整行，把标题压到图标下面一截——用户拿
    // 四个页签并排对比过，聊天页（本来就是 MINI）的标题明显更高（issue #111）。
    // 这四处必须一起改：只要有一个还是 FREE，切页签时标题就会跳一下。
    .titleMode(HdsNavigationTitleMode.MINI)
    .bindToScrollable([this.profileScroller])
    .width('100%').height('100%')
    .backgroundColor(mainPageFill(this.appWallpaperOn));
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      this.profileNavigation();
      // 放在 HDS 标题栏上方才能收到点击；子页（如编辑页的保存）拥有自己的标题栏。
      if (this.profileRootVisible) {
        this.headerActions();
      }
    }
    .width('100%')
    .height('100%');
  }
}


// Bottom sheet holding the sticker picker for the emoji-avatar option.
@CustomDialog
struct StickerAvatarDialog {
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  controller?: CustomDialogController;
  onPick: (s: StickerItem) => void = (): void => {};

  build() {
    // 面板玻璃：系统沉浸材质（Toggle 承载层），2026-11-18 全应用统一。
    Stack() {
      SystemGlassSurface({ radius: 16, fill: true }) {
        Column() {
          // Avatar builder mode: custom-emoji library + trending packs (official-style).
          StickerPicker({
            stickerType: 'custom_emoji',
            includeTrending: true,
            onPick: (s: StickerItem): void => { this.onPick(s); }
          });
        }
        .width('100%').height('100%');
      }
    }
    .width('100%').height(400)
    .borderRadius({ topLeft: 16, topRight: 16 })
    .clip(true);
  }
}
