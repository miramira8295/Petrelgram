import { showToast } from '../../util/toast';
import { ComposerLayoutFrame } from '../chat/ComposerLayoutFrame';
import { FolderDeletePrompt } from '../common/FolderDeletePrompt';
import { TdError } from '../../tdkit/TdTypes';
import { getActiveTdAccountSlot, getFolderStore, getTdClient } from '../../tdkit/Globals';
import { TdClient } from '../../tdkit/TdClient';
import { FolderInfo } from '../../store/FolderStore';
import {
  FolderData, FolderLimits, RecommendedFolder,
  folderChatCount, getFolder, getFolderLimits, getRecommendedFolders,
  reorderFolders, saveFolder, setFolderTagsEnabled
} from '../../store/FolderApi';
import { FolderEditParams } from './FolderEditPage';
import { MAIN_LIST_ROW, combinedRows, minRowFor, moveRow, splitRows, FolderOrder } from '../../util/folderOrder';
import { getBoolOption } from '../../store/PrivacyApi';
import { OPT_IS_PREMIUM } from '../../store/PrivacyStore';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration
} from '../../store/AppSettings';
import { folderColor, folderSymbol } from '../../util/FolderVisuals';
import {
  COLOR_DIVIDER, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY
} from '../../util/theme';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { logE, logW } from '../../util/log';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { BLUR_MAX_VP, EDGE_OVERLAY_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';

const CARD_RADIUS: number = 14;
const ROW_HEIGHT: number = 66;
// 拖拽时一格的位移：行高 + 行间分隔线，否则累计几行后会错位。
const ROW_STEP: number = ROW_HEIGHT + 0.5;

// 路由表（router_map.json）的 buildFunction 指向这里。系统在跳转时动态加载
// 本模块并调用它，页面因此不再进 main_pages.json——一个页面不能同时是 router
// 页和 NavDestination。形状与 PowerUsagePageBuilder 一致。
@Builder
export function ChatFoldersPageBuilder(): void {
  ChatFoldersPage();
}

@Component
export struct ChatFoldersPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  private hdsScroller: Scroller = new Scroller();
  // 滚动区实测高度（vp）：linearGradientBlur 的 fractionStops 按实际高度归一化。
  @State private blurViewH: number = 0;
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State folders: FolderInfo[] = [];
  @State counts: Map<number, number> = new Map();
  @State loading: boolean = true;
  @State loadError: boolean = false;
  @State tagsEnabled: boolean = false;
  @State operationKey: string = '';
  // 拖拽排序：-1 表示没有在拖。offset 是手指相对起点的位移。
  // 「所有」在文件夹里排第几（main_chat_list_position）。和 folders 一起组成可拖动的
  // 混合列表（util/folderOrder）。只有 Premium 账号能把它挪离第 0 位。
  @State mainPos: number = 0;
  @State premium: boolean = false;
  @State draggingIndex: number = -1;
  @State dragOffsetY: number = 0;
  @State recommendations: RecommendedFolder[] = [];
  @State recommendationState: string = 'loading';
  @State limits: FolderLimits = { folderCount: 10, chosenChatCount: 100 };
  @State private deleteTarget: FolderInfo | null = null;
  @State private focusRow: number = 0;
  private deleteSlot: string = '';
  private ownerSlot: string = '';
  private owner: TdClient | null = null;
  private focusPending: boolean = false;
  private focusScheduled: boolean = false;
  private routeStack: NavPathStack | undefined = undefined;
  private unsubscribe: (() => void) | null = null;
  private active: boolean = false;
  private initialTimer: number = -1;
  private countEpoch: number = 0;

  @Styles
  pressNormal() {
    .opacity(1).scale({ x: 1, y: 1 }).backgroundColor(Color.Transparent)
  }

  @Styles
  pressDown() {
    .opacity(0.7).scale({ x: 0.97, y: 0.97 }).backgroundColor($r('app.color.surface_alt'))
  }

  aboutToAppear(): void {
    this.active = true;
    this.owner = getTdClient();
    this.ownerSlot = getActiveTdAccountSlot();
    if (this.unsubscribe !== null) { this.unsubscribe(); }
    const store = getFolderStore();
    this.folders = store.getFolders();
    this.mainPos = store.getMainChatListPosition();
    this.tagsEnabled = store.areTagsEnabled();
    this.loading = !store.isReady();
    getBoolOption(OPT_IS_PREMIUM, getTdClient()).then((value: boolean): void => {
      if (this.active && this.sameAccount()) { this.premium = value; }
    }).catch((): void => {});
    this.loadError = false;
    this.unsubscribe = store.subscribe((folders: FolderInfo[]): void => {
      if (!this.active || !this.sameAccount()) { return; }
      if (this.draggingIndex >= 0) {
        this.draggingIndex = -1;
        this.dragOffsetY = 0;
      }
      this.folders = folders;
      this.mainPos = store.getMainChatListPosition();
      this.tagsEnabled = store.areTagsEnabled();
      if (store.isReady()) {
        this.loading = false;
        this.loadError = false;
        this.clearInitialTimer();
      }
      this.revealFocus();
      this.refreshCounts(folders);
    });
    if (!store.isReady()) { this.armInitialTimer(); }
    this.loadRecommendations();
    getFolderLimits().then((limits: FolderLimits): void => {
      if (this.active) { this.limits = limits; }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.clearInitialTimer();
    this.countEpoch++;
    if (this.unsubscribe !== null) { this.unsubscribe(); this.unsubscribe = null; }
  }

  private clearInitialTimer(): void {
    if (this.initialTimer !== -1) { clearTimeout(this.initialTimer); this.initialTimer = -1; }
  }

  private armInitialTimer(): void {
    this.clearInitialTimer();
    this.initialTimer = setTimeout((): void => {
      this.initialTimer = -1;
      if (this.active && !getFolderStore().isReady()) {
        this.loading = false;
        this.loadError = true;
      }
    }, 4000);
  }

  private retryInitial(): void {
    if (getFolderStore().isReady()) {
      this.loading = false; this.loadError = false; this.folders = getFolderStore().getFolders();
      return;
    }
    this.loading = true;
    this.loadError = false;
    this.armInitialTimer();
  }

  private refreshCounts(folders: FolderInfo[]): void {
    const epoch = ++this.countEpoch;
    const ids = folders.map((folder: FolderInfo): number => folder.id);
    const clean = new Map<number, number>();
    this.counts.forEach((value: number, id: number): void => {
      if (ids.indexOf(id) >= 0) { clean.set(id, value); }
    });
    this.counts = clean;
    for (const folder of folders) {
      getFolder(folder.id).then((data: FolderData): Promise<number> => folderChatCount(data))
        .then((count: number): void => {
          if (!this.active || epoch !== this.countEpoch) { return; }
          const next = new Map(this.counts);
          next.set(folder.id, count);
          this.counts = next;
        }).catch((error: TdError): void => {
          logW(`ChatFoldersPage.count(${folder.id}) failed: ${error.message}`);
        });
    }
  }

  private loadRecommendations(): void {
    this.recommendationState = 'loading';
    getRecommendedFolders().then((rows: RecommendedFolder[]): void => {
      if (!this.active) { return; }
      this.recommendations = rows;
      this.recommendationState = rows.length > 0 ? 'ready' : 'empty';
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.recommendationState = 'error';
      logW(`ChatFoldersPage.recommendations failed: ${error.message}`);
    });
  }

  private folderById(id: number): FolderInfo {
    return this.folders.find((folder: FolderInfo): boolean => folder.id === id) as FolderInfo;
  }

  private countLabel(id: number): string {
    const value = this.counts.get(id);
    return value === undefined ? str('counting') : plural('cf_about_chats', value, value);
  }

  private sameAccount(): boolean {
    return this.owner === getTdClient() && this.ownerSlot === getActiveTdAccountSlot();
  }

  private acceptFocus(param: Object | undefined): void {
    const fields = param as Record<string, Object> | undefined;
    if (!fields) { return; }
    const id = fields['focusFolderId'];
    if (typeof id !== 'number' || id < 0) { return; }
    if (fields['folderSlot'] !== getActiveTdAccountSlot() || !this.sameAccount()) {
      this.routeStack?.pop();
      return;
    }
    this.focusRow = id === 0 ? MAIN_LIST_ROW : id;
    this.focusPending = true;
    this.revealFocus();
  }

  private revealFocus(): void {
    if (this.focusScheduled || !this.active || !this.focusPending || this.blurViewH <= 0 || this.loading) { return; }
    this.focusScheduled = true;
    this.getUIContext().postFrameCallback(new ComposerLayoutFrame((): void => {
      this.focusScheduled = false;
      if (!this.active || this.loading || !this.focusPending || !this.sameAccount()) { return; }
      const index = this.rows().indexOf(this.focusRow);
      if (index < 0) { return; }
      this.hdsScroller.scrollTo({ xOffset: 0, yOffset: index * ROW_STEP });
      this.focusPending = false;
    }));
  }

  private openEditor(id: number): void {
    if (this.operationKey !== '' || !this.sameAccount()) { return; }
    const params: FolderEditParams = { folderId: id, folderSlot: getActiveTdAccountSlot() };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/FolderEditPage', params });
  }

  // 混合列表：各文件夹 id，「所有」以 MAIN_LIST_ROW 插在 mainPos。拖动、菜单的
  // 上移/下移、让位动画的下标都是这张表的行号（用户要求「所有」也能排序）。
  private rows(): number[] {
    return combinedRows(this.folders.map((folder: FolderInfo): number => folder.id), this.mainPos);
  }

  // 拖动中该落到第几位。四舍五入到最近的一格，并夹在合法范围内（非会员时
  // 第 0 行归「所有」，别的行上不去）。
  private dragTargetIndex(): number {
    if (this.draggingIndex < 0) { return -1; }
    const shift = Math.round(this.dragOffsetY / ROW_STEP);
    const target = this.draggingIndex + shift;
    return Math.max(minRowFor(this.premium), Math.min(this.rows().length - 1, target));
  }

  // 每一行在拖拽过程中的视觉位移：被拖的那行跟手，其余行给它让位。
  private rowOffsetY(index: number): number {
    if (this.draggingIndex < 0) { return 0; }
    if (index === this.draggingIndex) { return this.dragOffsetY; }
    const target = this.dragTargetIndex();
    if (this.draggingIndex < target && index > this.draggingIndex && index <= target) {
      return -ROW_STEP;
    }
    if (this.draggingIndex > target && index >= target && index < this.draggingIndex) {
      return ROW_STEP;
    }
    return 0;
  }

  private endDrag(): void {
    const from = this.draggingIndex;
    const to = this.dragTargetIndex();
    this.draggingIndex = -1;
    this.dragOffsetY = 0;
    if (from >= 0 && to >= 0 && from !== to) {
      this.moveFolder(from, to);
    }
  }

  private nudgeFolder(rowId: number, step: number): void {
    const from = this.rows().indexOf(rowId);
    if (from >= 0) { this.moveFolder(from, from + step); }
  }

  // from / to 是混合列表（rows()）的行号，「所有」那行也能挪。
  private moveFolder(from: number, to: number): void {
    if (this.operationKey !== '' || !this.sameAccount()) { return; }
    const current: number[] = this.rows();
    const nextRows: number[] = moveRow(current, from, to);
    if (nextRows === current) { return; }
    const order: FolderOrder = splitRows(nextRows);
    // Telegram 只许 Premium 把「所有」挪离第 0 位，普通账号发过去会被拒。
    if (!this.premium && order.mainPosition !== 0) { return; }
    const store = getFolderStore();
    const byId: Map<number, FolderInfo> = new Map<number, FolderInfo>();
    this.folders.forEach((folder: FolderInfo): void => { byId.set(folder.id, folder); });
    this.folders = order.folderIds.map((id: number): FolderInfo => byId.get(id) as FolderInfo);
    this.mainPos = order.mainPosition;
    this.operationKey = 'reorder';
    reorderFolders(order.folderIds, order.mainPosition).then((): void => {
      if (this.active && this.sameAccount()) { this.operationKey = ''; }
    }).catch((error: TdError): void => {
      if (!this.active || !this.sameAccount()) { return; }
      this.operationKey = '';
      this.folders = store.getFolders();
      this.mainPos = store.getMainChatListPosition();
      showToast($r('app.string.cf_reorder_failed'), 1800);
      logE(`ChatFoldersPage.reorder failed: ${error.message}`);
    });
  }

  private toggleTags(next: boolean): void {
    if (this.operationKey !== '') { return; }
    const previous = this.tagsEnabled;
    this.tagsEnabled = next;
    this.operationKey = 'tags';
    setFolderTagsEnabled(next).then((): void => {
      if (this.active) { this.operationKey = ''; }
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.tagsEnabled = previous;
      this.operationKey = '';
      showToast($r('app.string.cf_tags_failed'), 1800);
      logE(`ChatFoldersPage.tags failed: ${error.message}`);
    });
  }

  private prepareDelete(folder: FolderInfo): void {
    if (this.operationKey !== '' || !this.sameAccount()) { return; }
    this.operationKey = 'delete';
    this.deleteSlot = getActiveTdAccountSlot();
    this.deleteTarget = folder;
  }

  private addRecommendation(index: number): void {
    if (this.operationKey !== '' || index < 0 || index >= this.recommendations.length ||
      this.folders.length >= this.limits.folderCount) { return; }
    const template = this.recommendations[index].folder;
    this.operationKey = `recommend_${index}`;
    const next: FolderData = {
      id: 0, name: template.name, nameEntities: template.nameEntities.slice(),
      animateCustomEmoji: template.animateCustomEmoji, iconName: template.iconName,
      colorId: template.colorId, isShareable: false,
      pinnedChatIds: template.pinnedChatIds.slice(), includedChatIds: template.includedChatIds.slice(),
      excludedChatIds: template.excludedChatIds.slice(), excludeMuted: template.excludeMuted,
      excludeRead: template.excludeRead, excludeArchived: template.excludeArchived,
      includeContacts: template.includeContacts, includeNonContacts: template.includeNonContacts,
      includeBots: template.includeBots, includeGroups: template.includeGroups,
      includeChannels: template.includeChannels
    };
    saveFolder(next).then((): void => {
      if (!this.active) { return; }
      this.operationKey = '';
      showToast(str('cf_created', next.name), 1600);
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.operationKey = '';
      showToast($r('app.string.create_failed_retry'), 1800);
      logE(`ChatFoldersPage.addRecommendation failed: ${error.message}`);
    });
  }

  @Builder
  skeleton() {
    Column({ space: 12 }) {
      ForEach([0, 1, 2], (skeletonIndex: number) => {
        Row({ space: 12 }) {
          Row().width(42).height(42).borderRadius(14).backgroundColor($r('app.color.surface_alt'));
          Column({ space: 8 }) {
            Row().width('46%').height(13).borderRadius(7).backgroundColor($r('app.color.surface_alt'));
            Row().width('30%').height(10).borderRadius(5).backgroundColor($r('app.color.surface_alt'));
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
        }.height(66).padding({ left: 14, right: 14 }).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
      }, (skeletonIndex: number): string => `folder_skeleton_${skeletonIndex}`);
    }.padding({ left: 12, right: 12, top: 12 });
  }

  @Builder
  errorState() {
    Column({ space: 12 }) {
      Text('📁').fontSize(44);
      Text($r('app.string.cf_sync_failed')).fontSize(18).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.cf_sync_failed_sub')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      Text($r('app.string.settings_reload')).fontSize(15).fontColor(COLOR_ON_PRIMARY).fontWeight(FontWeight.Medium)
        .padding({ left: 22, right: 22, top: 10, bottom: 10 })
        .backgroundColor(COLOR_PRIMARY).borderRadius(18)
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .onClick((): void => this.retryInitial());
    }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
  }

  @Builder
  // 不加彩色底块：前景和底色同色只差透明度，对比度低、看着发糊，42×42 的方块
  // 在 66 高的行里也过重。这里只留单色图标，把视觉重量让给标题、"共享"标签
  // 和右侧的拖拽手柄。颜色仍来自文件夹自身的 colorId，辨识度不丢。
  folderIcon(folder: FolderInfo) {
    Row() {
      SymbolGlyph(folderSymbol(folder.iconName)).fontSize(24)
        .fontColor([folderColor(folder.colorId)]);
    }.width(30).height(30).justifyContent(FlexAlign.Center);
  }

  @Builder
  folderMenu(folder: FolderInfo, index: number) {
    Menu() {
      MenuItem({ content: $r('app.string.cf_edit') }).onClick((): void => this.openEditor(folder.id));
      MenuItem({ content: $r('app.string.move_up') }).enabled(index > minRowFor(this.premium))
        .onClick((): void => this.nudgeFolder(folder.id, -1));
      MenuItem({ content: $r('app.string.move_down') }).enabled(index < this.rows().length - 1)
        .onClick((): void => this.nudgeFolder(folder.id, 1));
      MenuItem({ content: $r('app.string.cf_delete') }).onClick((): void => this.prepareDelete(folder));
    }
  }

  // 「所有」那行的菜单：只有上移/下移（会员才有，见 allChatsRow）。
  @Builder
  allChatsMenu(index: number) {
    Menu() {
      MenuItem({ content: $r('app.string.move_up') }).enabled(index > 0)
        .onClick((): void => this.nudgeFolder(MAIN_LIST_ROW, -1));
      MenuItem({ content: $r('app.string.move_down') }).enabled(index < this.rows().length - 1)
        .onClick((): void => this.nudgeFolder(MAIN_LIST_ROW, 1));
    }
  }

  // 「所有」（主会话列表）。会员可以和文件夹一样拖动/上下移；非会员钉在第一行，
  // 尾部照旧标「默认」。
  @Builder
  allChatsRow(index: number) {
    Row({ space: 12 }) {
      Row() { Text('💬').fontSize(20); }.width(42).height(42).borderRadius(14)
        .justifyContent(FlexAlign.Center).backgroundColor($r('app.color.surface_alt'));
      Column({ space: 2 }) {
        Text($r('app.string.cf_all_chats')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.cf_default_list')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      if (this.premium) {
        Row() { SymbolGlyph($r('sys.symbol.line_3_horizontal')).fontSize(19).fontColor([COLOR_ICON_SECONDARY]); }
          .width(40).height(40).borderRadius(20).justifyContent(FlexAlign.Center)
          .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
          .bindMenu(this.allChatsMenu(index), { systemMaterial: overlayMaterial('menu') });
      } else {
        Text($r('app.string.cf_default')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }
    }.width('100%').height(ROW_HEIGHT).padding({ left: 14, right: this.premium ? 8 : 14 })
      .alignItems(VerticalAlign.Center);
  }

  @Builder
  folderRow(folder: FolderInfo, index: number) {
    Row({ space: 12 }) {
      this.folderIcon(folder);
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(folder.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          if (folder.isShareable) {
            Text($r('app.string.share')).fontSize(10).fontColor(COLOR_PRIMARY)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#185B8FF9').borderRadius(7);
          }
        }
        Text(this.countLabel(folder.id)).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick((): void => this.openEditor(folder.id));
      Row() { SymbolGlyph($r('sys.symbol.line_3_horizontal')).fontSize(19).fontColor([COLOR_ICON_SECONDARY]); }
        .width(40).height(40).borderRadius(20).justifyContent(FlexAlign.Center)
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .bindMenu(this.folderMenu(folder, index), { systemMaterial: overlayMaterial('menu') });
    }.width('100%').height(ROW_HEIGHT).padding({ left: 16, right: 8 })
      .alignItems(VerticalAlign.Center)
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -5 }))
        .animation({ duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180), curve: Curve.EaseOut }));
  }

  @Builder
  folderCard() {
    Column() {
      ForEach(this.rows(), (rowId: number, index: number) => {
        if (index > 0) {
          Divider().strokeWidth(0.5).color(COLOR_DIVIDER).margin({ left: 68 });
        }
        Column() {
          if (rowId === MAIN_LIST_ROW) {
            this.allChatsRow(index);
          } else {
            this.folderRow(this.folderById(rowId), index);
          }
        }
        .width('100%')
        .translate({ y: this.rowOffsetY(index) })
        // 被拖的一行浮在其它行之上，并给一点抬起感。
        .zIndex(this.draggingIndex === index ? 2 : 1)
        .scale(this.draggingIndex === index
          ? { x: 1.02, y: 1.02 } : { x: 1, y: 1 })
        .shadow(this.draggingIndex === index
          ? { radius: 12, color: '#22000000', offsetX: 0, offsetY: 4 }
          : { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 })
        .backgroundColor(this.draggingIndex === index
          ? $r('app.color.surface') : (this.focusRow === rowId ? $r('app.color.surface_alt') : Color.Transparent))
        // 让位动画只作用于没被拖的行，被拖那行必须跟手、不能有插值延迟。
        .animation(this.draggingIndex === index
          ? undefined
          : { duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160), curve: Curve.EaseOut })
        .gesture(
          // Sequence：先长按确认意图，再进入拖动，避免和点击/滚动抢手势。
          GestureGroup(GestureMode.Sequence,
            LongPressGesture({ repeat: false, duration: 300 })
              .onAction((): void => {
                if (this.operationKey !== '') { return; }
                // 非会员的「所有」钉死在第一行，不让拖。
                if (rowId === MAIN_LIST_ROW && !this.premium) { return; }
                this.draggingIndex = index;
                this.dragOffsetY = 0;
              }),
            PanGesture({ direction: PanDirection.Vertical })
              .onActionUpdate((event: GestureEvent): void => {
                if (this.draggingIndex === index) { this.dragOffsetY = event.offsetY; }
              })
              .onActionEnd((): void => {
                if (this.draggingIndex === index) { this.endDrag(); }
              })
              .onActionCancel((): void => {
                this.draggingIndex = -1;
                this.dragOffsetY = 0;
              })
          )
        );
      }, (rowId: number): string => `folder_row_${rowId}`);
      Divider().strokeWidth(0.5).color(COLOR_DIVIDER).margin({ left: 14 });
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.plus_circle')).fontSize(20).fontColor([COLOR_PRIMARY]);
        Text(this.folders.length >= this.limits.folderCount ? $r('app.string.cf_limit_reached') : $r('app.string.cf_create'))
          .fontSize(16).fontColor(this.folders.length >= this.limits.folderCount ? COLOR_TEXT_SECONDARY : COLOR_PRIMARY)
          .layoutWeight(1);
      }.width('100%').height(54).padding({ left: 16, right: 16 })
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .enabled(this.folders.length < this.limits.folderCount && this.operationKey === '')
        .onClick((): void => this.openEditor(0));
    }.width('100%').backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS).clip(true);
  }

  @Builder
  tagsCard() {
    Row({ space: 12 }) {
      Row() { Text('🏷️').fontSize(20); }.width(42).height(42).borderRadius(14)
        .justifyContent(FlexAlign.Center).backgroundColor('#169270CA');
      Column({ space: 3 }) {
        Text($r('app.string.cf_tags')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.cf_tags_sub')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      Toggle({ type: ToggleType.Switch, isOn: this.tagsEnabled }).selectedColor(COLOR_PRIMARY)
        .enabled(this.operationKey === '')
        .onChange((value: boolean): void => this.toggleTags(value));
    }.width('100%').padding(14).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
  }

  @Builder
  recommendedCard(row: RecommendedFolder, index: number) {
    Row({ space: 12 }) {
      Row() {
        SymbolGlyph(folderSymbol(row.folder.iconName)).fontSize(21).fontColor(['#5B8FF9']);
      }.width(42).height(42).borderRadius(14)
        .justifyContent(FlexAlign.Center).backgroundColor('#165B8FF9');
      Column({ space: 3 }) {
        Text(row.folder.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text(row.description).fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      if (this.operationKey === `recommend_${index}`) {
        LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
      } else {
        Text($r('app.string.add')).fontSize(14).fontColor(COLOR_PRIMARY).fontWeight(FontWeight.Medium)
          .padding({ left: 12, right: 12, top: 7, bottom: 7 }).borderRadius(14)
          .backgroundColor('#145B8FF9').stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
          .onClick((): void => this.addRecommendation(index));
      }
    }.width('100%').padding(14).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
  }

  @Builder
  content() {
    Scroll(this.hdsScroller) {
      Column({ space: 14 }) {
        Text($r('app.string.cf_note'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).width('100%')
          .textAlign(TextAlign.Center).padding({ left: 18, right: 18, top: 2 });
        this.folderCard();
        this.tagsCard();
        if (this.folders.length === 0) {
          Column({ space: 5 }) {
            Text($r('app.string.cf_empty')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
            Text($r('app.string.cf_empty_sub'))
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
          }.width('100%').padding({ top: 8, bottom: 2 });
        }
        if (this.recommendationState === 'ready') {
          Text($r('app.string.cf_suggested')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
            .width('100%').padding({ left: 4, top: 2 });
          ForEach(this.recommendations, (row: RecommendedFolder, index: number) => {
            if (!this.folders.some((folder: FolderInfo): boolean => folder.title === row.folder.name)) {
              this.recommendedCard(row, index);
            }
          }, (row: RecommendedFolder, index: number): string => `recommended_${index}_${row.folder.name}`);
        } else if (this.recommendationState === 'error') {
          Row({ space: 8 }) {
            Text($r('app.string.cf_suggested_failed')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
            Text($r('app.string.settings_retry')).fontSize(13).fontColor(COLOR_PRIMARY).onClick((): void => this.loadRecommendations());
          }.width('100%').padding(14).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
        }
      }.width('100%').padding({ left: 12, right: 12, top: EDGE_OVERLAY_VP, bottom: this.bottomSafe + 24 });
    }.layoutWeight(1).width('100%').scrollBar(BarState.Off).align(Alignment.Top)
      // 不裁剪，内容才能穿到标题栏底下。
      .clip(false)
      // 边缘渐变虚化：与设置页/首页同一套参数（顶/底 118vp、峰 22px）。
      .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) || edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.blurViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
      .onAreaChange((_old: Area, area: Area): void => {
        const h: number = Number(area.height);
        if (h > 0 && Math.abs(h - this.blurViewH) > 0.5) {
          this.blurViewH = h;
        }
        this.revealFocus();
      });
  }

  build() {
    Column() {
      HdsSubDestination({
        title: $r('app.string.settings_folders'),
        pageBackground: COLOR_PAGE_BG,
        scroller: this.hdsScroller,
        onNavStack: (stack: NavPathStack): void => { this.routeStack = stack; },
        onRouteParams: (param: Object | undefined): void => this.acceptFocus(param)
      }) {
        Column() {
          if (this.loading) { this.skeleton(); }
          else if (this.loadError) { this.errorState(); }
          else { this.content(); }
        }.width('100%').height('100%');
      }
      if (this.deleteTarget !== null) {
        FolderDeletePrompt({
          folderId: this.deleteTarget.id, title: this.deleteTarget.title, folderSlot: this.deleteSlot,
          onDone: (): void => { this.deleteTarget = null; this.operationKey = ''; }
        });
      }
    }.width('100%').height('100%');
  }
}
