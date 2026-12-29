import {
  KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM
} from '../../util/layoutBreakpoint';
import { showToast } from '../../util/toast';
import { unreadBadgeText } from '../../util/unreadBadge';
import { homeCardMarginVp } from '../../util/pageMargin';
import { CHATLIST_PREVIEW_THUMB_ENABLED, stripPreviewIcon } from '../../util/formatPreview';
import { DRAFT_EPOCH, localDraftPreview } from '../../store/DraftStore';
import { curves, router, promptAction, SymbolGlyphModifier } from '@kit.ArkUI';
import { GLASS_OUTLINE_COLOR } from '../../util/bubbleTail';
import { HOME_CARD_INSET_VP } from '../../util/listCardGeometry';
import { CHAT_SWIPE_VERTICAL_GUTTER_VP } from '../../util/chatListSwipe';
import { ChatRowSpec, chatRowSpec } from '../../util/chatRowMetrics';
import { ChatEntry, ChatKind, effectiveMuted } from '../../store/ChatEntry';
import { scopeMutedForKind } from '../../store/ScopeMuteStore';
import { FOLDER_TAGS_ENABLED, FolderInfo } from '../../store/FolderStore';
import {
  muteOptions, MuteOption, togglePin, setMute, markAsRead, markUnread,
  setArchived, setInFolder, clearHistory, leaveOrDeleteChat, leaveLabel, leaveConfirmMessage,
  blockAndDeleteChat
} from '../../store/ChatActions';
import { ClearHistoryOption, clearHistoryOptions, canClearHistory } from '../../store/ClearHistoryOptions';
import { navigateToGroupAdmin } from '../../util/groupAdminNav';
import { getActiveTdUserId, getChatStore, getFolderStore, getTdClient } from '../../tdkit/Globals';
import { ConfirmedChatRemoval } from '../../util/confirmedChatRemoval';
import { DissolveDeleteEffect } from '../common/DissolveDeleteEffect';
import {
  KEY_POWER_ACTIVE, KEY_POWER_PARTICLES, KEY_POWER_SMOOTH_TRANSITIONS,
  KEY_THREE_LINES, powerAnimationDuration
} from '../../store/AppSettings';
import { CHAT_LIST_NOW, CHAT_MENU_OPEN } from './ChatListFreeze';
import { CHAT_LIST_RENDER_ACTIVE_KEY } from '../../util/chatListRenderGate';
import { openConversationTarget } from '../../util/chatEntryNav';
import { navigateToForumTopics } from '../../util/profileNav';
import {
  closeForumDrawer, FORUM_DRAWER_CLOSE_MS, FORUM_DRAWER_OPEN_MS,
  KEY_ACTIVE_FORUM_CHAT_ID, KEY_ACTIVE_FORUM_OPEN, openForumDrawer
} from '../../util/forumDrawerState';
import { chatListRowOrigin } from '../../util/splitRouting';
import { AvatarView } from './AvatarView';
import { FORUM_LEFT_RAIL_WIDTH } from './ForumSplitView';
import { formatTime } from '../../util/formatTime';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY,
  COLOR_MUTED_BADGE, accentSoftOf, mainCardFill, onPrimaryOf, ROW_PAD_H, ROW_PAD_V
} from '../../util/theme';
import { A11Y_EPOCH, screenReaderOn } from '../../util/a11yState';
import { KEY_APP_BG_ON } from '../../store/AppSettings';
import { folderColor } from '../../util/FolderVisuals';
import { plural, str } from '../../util/strings';
import {
  overlayBackdropBlur, containerBlur, overlayGlassFill, overlayMaterial, MATERIAL_EPOCH
} from '../../util/overlayMaterial';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT,
  surfaceGlassFill, surfaceGlassOn
} from '../../util/surfaceGlass';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { logI } from '../../util/log';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { firstFinger } from '../../util/firstFinger';
import { isRightClickContextTrigger } from '../../util/mouseInteraction';
import { isFocusActivateKey, shouldConsumeFocusActivateKeyDown } from '../../util/focusKeyNav';
import { ChatListRowState } from './ChatListRowState';
import { headerTypingTextOf } from '../../util/typingIndicator';
import {
  ChatRowLayoutSizing, ChatRowUnreadBadgeState, resolveChatRowUnreadBadge,
  resolveContinuousPanelSizing, shouldShowChatPreviewThumb, shouldSuppressAvatarCornerBadge
} from '../../util/chatRowPresentation';
import { ChatTypingDots } from './ChatTypingDots';
import { DrawnEmojiInlineText } from '../common/DrawnEmojiInlineText';
import { emojiPackStore } from '../../services/EmojiPackStore';

// 等上下文菜单收起再弹确认框。菜单是独立子窗口，收起过程中弹出的
// 对话框会挂死（Promise 既不 resolve 也不 reject）。
const MENU_DISMISS_MS: number = 150;
// 卡片上下外沿。**相邻两张卡片之间的间距是它的两倍**（外边距不折叠），
// 所以这个数就是「item 间距 ÷ 2」；左右滑动作的背景用同一个数（CHAT_SWIPE_VERTICAL_GUTTER_VP），
// 改了这里那边也要跟着改，否则滑出来的底色和卡片对不齐。
export const CHAT_ROW_VERTICAL_GUTTER: number = CHAT_SWIPE_VERTICAL_GUTTER_VP;
// 行高/头像/间距/预览字号是一组的，两套档位与那条不变式见 util/chatRowMetrics。
// 走哪一档由列表算好后用 compact 传进来——**判据不在行里算**：三个
// @StorageProp 挂在每一行上就是每行三份订阅，而同屏有十来行。

// Reused across list rows. Every chat row is the same shape, so there is no
// reuseId to split: one pool serves the whole list.
@Reusable
@Component
export struct ChatRow {
  // Homepage shares one surface; standalone archive retains individual cards.
  @Prop continuousPanel: boolean = false;
  @Prop openInDetail: boolean = false;
  // 卡片外沿按系统横向断点取值（util/pageMargin）；滑动操作背景复用同一个值。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  // 读屏开关的纪元。必须在 build 链路里**被真正读到**才建立依赖——见下面
  // rowGlassEnabled() 里 surfaceGlassEpoch 那段（同一个坑，有用户实测背书：
  // "开关打开了，不重建页面不生效"）。所以 accessibilitySummary() 里那句
  // `this.a11yEpoch >= 0` 恒真但**不能删**。
  @StorageProp(A11Y_EPOCH) private a11yEpoch: number = 0;
  // 草稿纪元：本地草稿一变，列表行重算预览（同 a11yEpoch 的手法，必须在 build
  // 链路里被真正读到才建立依赖——draftPreview() 里读了它）。
  @StorageProp(DRAFT_EPOCH) private draftEpoch: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  @State private rowFocused: boolean = false;

  private activateChatRow(): void {
    if (getChatStore().isForumSupergroup(this.row.snapshot.chat.id)) {
      if (this.listKey === 'archive') {
        navigateToForumTopics({
          'chatId': this.row.snapshot.chat.id,
          'title': this.row.snapshot.chat.title
        }, chatListRowOrigin(this.listKey, this.continuousPanel));
      } else if (this.forumDrawerOpen && this.activeForumChatId === this.row.snapshot.chat.id) {
        closeForumDrawer();
      } else {
        openForumDrawer(this.row.snapshot.chat.id, this.listKey);
      }
      return;
    }
    const params: Record<string, Object> = { 'chatId': this.row.snapshot.chat.id };
    navigateToChat(params, chatListRowOrigin(this.listKey, this.continuousPanel)).catch(logChatNavFailure);
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private useEmojiText(value: string): boolean {
    return this.appearanceEpoch >= 0 && emojiPackStore.isActive() && emojiPackStore.containsEmoji(value);
  }

  private useEmojiPreviewNoThumb(): boolean {
    if (this.appearanceEpoch < 0 || !emojiPackStore.isActive()) { return false; }
    if (emojiPackStore.containsEmoji(this.previewBodyText(false))) { return true; }
    return this.draftPreview() === '' && this.senderLabel() !== '' && emojiPackStore.containsEmoji(this.senderLabel());
  }

  private previewPrefixText(): string {
    if (this.draftPreview() !== '') {
      return str('cl_draft_prefix');
    }
    if (this.senderLabel() !== '') {
      return `${this.senderLabel()}: `;
    }
    return '';
  }

  private previewPrefixColor(): ResourceColor {
    if (this.draftPreview() !== '') {
      return $r('app.color.home_draft_text');
    }
    return this.continuousPanel ? $r('app.color.home_preview_text') : this.accent();
  }

  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  // 整体颜色材质：开关和档位都要能立刻重绘（见 util/surfaceGlass）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlass: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;
  // 由 MainScreen 算好写进 AppStorage 的「APP 壁纸生效中」，见 store/AppSettings。
  @StorageProp(KEY_APP_BG_ON) private appWallpaperOn: boolean = false;
  @ObjectLink @Watch('onRowChanged') row: ChatListRowState;
  // The list this row is being shown in — pinning is per-list, and the menu
  // offers 取消归档 instead of 归档 inside the archive.
  @Prop listKey: string;
  // 隐藏页签可暂停实时滤镜；当前页滚动时始终保持完整玻璃效果。
  @Prop liveEffects: boolean = true;
  @Prop loadImages: boolean = true;
  @StorageProp(CHAT_LIST_NOW) nowSec: number = Math.floor(Date.now() / 1000);
  // 聊天设置 → 聊天列表视图: the preview line wraps to two lines in 三行 mode.
  @StorageProp(KEY_THREE_LINES) threeLines: boolean = false;
  // 紧凑档（手机，含平板强制单栏）。由 MainTabBody / ChatListView 按
  // layoutBreakpoint.isSplitByBreakpoint 算好传进来，默认紧凑。
  @Prop compact: boolean = true;
  // 320vp 窄栏标志，由父列表按 screenWidthVp 计算后下发，不在行内新增 @StorageProp。
  @Prop narrow: boolean = false;
  @StorageProp(KEY_POWER_ACTIVE) powerSaving: boolean = false;
  @StorageProp(KEY_POWER_PARTICLES) particlesEnabled: boolean = true;
  @StorageProp(FOLDER_TAGS_ENABLED) folderTagsEnabled: boolean = false;
  @StorageProp(KEY_ACTIVE_FORUM_OPEN) private forumDrawerOpen: boolean = false;
  @StorageProp(KEY_ACTIVE_FORUM_CHAT_ID) private activeForumChatId: number = 0;
  @State contextMenuShown: boolean = false;
  // 长按落点相对行中心的水平偏移，交给 bindContextMenu 的 offset。
  @State menuOffsetX: number = 0;
  @State private unreadPopScale: number = 1;
  private lastUnreadChatId: number = 0;
  private lastUnreadCount: number = 0;
  private unreadPopTimer: number = -1;
  private rowActive: boolean = false;
  private deletion: ConfirmedChatRemoval = new ConfirmedChatRemoval();
  @State private deleteLeaving: number = 0;
  private unsubDelete: (() => void) | null = null;
  private deleteChatId: number = 0;
  // A long press is only valid for the exact row snapshot that was under the
  // finger on TouchType.Down. A new message can update the row revision or
  // reorder it while the recognition timer is running.
  private pressActive: boolean = false;
  private pressRevision: number = -1;
  private pressIndex: number = -1;
  // A successful long press and the row click share the same pointer
  // sequence. Keep the click from navigating when release follows the menu.
  private pressConsumedByMenu: boolean = false;

  aboutToAppear(): void {
    this.rowActive = true;
    this.lastUnreadChatId = this.row.snapshot.chat.id;
    this.lastUnreadCount = this.row.snapshot.chat.unreadCount;
    this.unreadPopScale = 1;
    this.attachDeletion(this.row.snapshot.chat.id);
  }

  aboutToRecycle(): void {
    this.teardown();
  }

  aboutToReuse(params: Record<string, Object>): void {
    // ObjectLink is rebound by the framework. Do not assign the parent row.
    this.rowActive = true;
    this.contextMenuShown = false;
    this.pressActive = false;
    this.rowFocused = false;
    this.pressRevision = -1;
    this.pressIndex = -1;
    this.pressConsumedByMenu = false;
    this.clearUnreadPopTimer();
    this.unreadPopScale = 1;
    const next = params.row as ChatListRowState | undefined;
    const chat = next !== undefined ? next.snapshot.chat : this.row.snapshot.chat;
    this.lastUnreadChatId = chat.id;
    this.lastUnreadCount = chat.unreadCount;
    this.attachDeletion(chat.id);
  }

  aboutToDisappear(): void {
    this.teardown();
  }

  private onRowChanged(): void {
    if (!this.rowActive) {
      return;
    }
    const chat = this.row.snapshot.chat;
    this.attachDeletion(chat.id);
    // 仅在同一会话实时收到新未读消息时轻弹底标；列表滑动复用不触发。
    if (chat.id === this.lastUnreadChatId && chat.unreadCount > this.lastUnreadCount &&
      !this.powerSaving && this.liveEffects &&
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 1) > 0) {
      this.triggerUnreadPop();
    }
    this.lastUnreadChatId = chat.id;
    this.lastUnreadCount = chat.unreadCount;
  }

  private clearUnreadPopTimer(): void {
    if (this.unreadPopTimer !== -1) {
      clearTimeout(this.unreadPopTimer);
      this.unreadPopTimer = -1;
    }
  }

  private triggerUnreadPop(): void {
    this.clearUnreadPopTimer();
    this.unreadPopScale = 0.86;
    this.unreadPopTimer = setTimeout((): void => {
      this.unreadPopTimer = -1;
      if (this.rowActive) {
        this.unreadPopScale = 1;
      }
    }, 16);
  }

  private attachDeletion(chatId: number): void {
    if (this.unsubDelete !== null && this.deleteChatId === chatId) { return; }
    this.detachDeletion();
    this.deleteChatId = chatId;
    this.unsubDelete = this.deletion.channel.subscribe(chatId,
      (strength: number): void => { this.deleteLeaving = strength; });
  }

  private detachDeletion(): void {
    this.unsubDelete?.();
    this.unsubDelete = null;
    this.deletion.channel.restore(this.deleteChatId);
    this.deleteChatId = 0;
    this.deleteLeaving = 0;
  }

  private typingText(): string {
    return this.row.snapshot.chat.typingText ?? '';
  }

  private teardown(): void {
    this.rowActive = false;
    this.clearUnreadPopTimer();
    this.unreadPopScale = 1;
    this.detachDeletion();
    if (this.contextMenuShown) {
      this.contextMenuShown = false;
      AppStorage.setOrCreate(CHAT_MENU_OPEN, false);
    }
  }

  private folders(): FolderInfo[] {
    return getFolderStore().getFolders();
  }

  // 分组归属随快照下发（第二层 B3）：build 里不再问 ChatStore。
  // 这里只用 FolderStore 换标题/颜色——那是全局的、按文件夹定义变化的元数据。
  private matchingFolders(): FolderInfo[] {
    if (!this.folderTagsEnabled) { return []; }
    const ids: number[] = this.row.snapshot.flags.folderIds;
    if (ids.length === 0) { return []; }
    return this.folders().filter((folder: FolderInfo): boolean => ids.indexOf(folder.id) >= 0);
  }

  private isPinned(): boolean {
    return this.row.snapshot.flags.pinned;
  }

  // 这一行的草稿预览（空串 = 没有草稿）。读一下 draftEpoch 才会建立依赖。
  private draftPreview(): string {
    return this.draftEpoch >= 0 ? localDraftPreview(this.row.snapshot.chat.id) : '';
  }

  private isArchived(): boolean {
    return this.row.snapshot.flags.archived;
  }

  // Unread by count OR by the manual flag — either state offers 标记为已读.
  private isUnread(): boolean {
    return this.row.snapshot.chat.unreadCount > 0 || this.row.snapshot.chat.isMarkedUnread;
  }

  private unreadLabel(): string {
    return unreadBadgeText(this.row.snapshot.chat.unreadCount);
  }

  private lastSendState(): string {
    return this.row.snapshot.chat.lastMessageSendState ?? 'none';
  }

  // 自己发的消息展示「你」（跟随语言切换即时刷新）；我的收藏与广播频道不挂前缀；
  // 普通私聊/密聊来信若发送者与会话标题相同，省去重复前缀（UED §03）。
  private senderLabel(): string {
    if (this.row.snapshot.chat.isSavedMessages || this.row.snapshot.chat.kind === 'channel') {
      return '';
    }
    if (this.lastSendState() !== 'none') {
      return str('sm_you');
    }
    const name: string = this.row.snapshot.chat.lastSenderName;
    if ((this.row.snapshot.chat.kind === 'private' || this.row.snapshot.chat.kind === 'secret') &&
      name !== '' && name === this.row.snapshot.chat.title) {
      return '';
    }
    return name;
  }

  // 这一行到底静不静音。**不能直接读 chat.isMuted**：那是 TDLib 的
  // mute_for > 0，而 use_default_mute_for 为 true 时 mute_for 是无意义的，
  // 真实状态在分类默认里（issue #110：官版显示静音、我们显示没静音）。
  private muted(): boolean {
    return effectiveMuted(this.row.snapshot.chat, scopeMutedForKind(this.row.snapshot.chat.kind));
  }

  // 读屏关着时不拼这段话——它每行每次渲染都要求值，里面还有一次 plural()
  // 的 NAPI，2026-09-09 的 Frame 录制量到它占 ChatRow 复用体的 **63%**
  // （38.07 / 60.33ms）。关着的时候这段话没有任何人读。
  //
  // a11yEpoch 让"运行期间打开读屏"也能生效：翻转时纪元 +1，本行按
  // @StorageProp 订阅它，整表重刷一次（见 util/a11yState）。
  private accessibilitySummary(): string {
    // `this.a11yEpoch >= 0` 恒真但不能删，理由见该字段的声明处。
    if (this.a11yEpoch >= 0 && !screenReaderOn()) {
      return '';
    }
    const parts: string[] = [this.row.snapshot.chat.isSavedMessages
      ? str('cl_saved_messages') : this.row.snapshot.chat.title];
    if (this.row.snapshot.chat.kind === 'secret') {
      parts.push(str('storage_secret'));
    }
    if (this.isPinned()) {
      parts.push(str('cl_pinned'));
    }
    if (this.muted()) {
      parts.push(str('cl_muted'));
    }
    if (this.isUnread()) {
      parts.push(this.row.snapshot.chat.unreadCount > 0 ? plural('cl_unread_n', this.row.snapshot.chat.unreadCount, this.row.snapshot.chat.unreadCount) : str('cl_mark_unread'));
    }
    if (this.row.snapshot.chat.unreadMentionCount > 0) { parts.push(str('cp_unread_mentions')); }
    const draft: string = this.draftPreview();
    if (draft !== '') {
      parts.push(`${str('cl_draft_prefix')}${draft}`);
    } else if (this.typingText() !== '') {
      parts.push(headerTypingTextOf(this.typingText()));
    } else if (this.row.snapshot.chat.lastMessageText !== '') {
      const sender = this.senderLabel();
      parts.push(sender === '' ? this.row.snapshot.chat.lastMessageText : `${sender}: ${this.row.snapshot.chat.lastMessageText}`);
    }
    return parts.join('，');
  }

  private currentIndex(): number {
    return this.row.position;
  }

  private beginPress(): void {
    const current = getChatStore().entryOf(this.row.snapshot.chat.id);
    this.pressConsumedByMenu = false;
    this.pressActive = current !== undefined;
    this.pressRevision = current?.revision ?? -1;
    this.pressIndex = this.currentIndex();
  }

  private endPress(): void {
    this.pressActive = false;
  }

  // 记下长按落点相对行中心的水平偏移。在手势回调里记而不是在 onTouch 的 Down 里：
  // 实测行右半边的按下到不了 onTouch（被行内子元素吃掉），放在那儿会让菜单沿用
  private spec(): ChatRowSpec {
    return chatRowSpec(!this.compact);
  }

  private continuousSizing(): ChatRowLayoutSizing {
    return resolveContinuousPanelSizing(this.compact, this.narrow, this.rowAvatarSize());
  }

  private rowAvatarSize(): number {
    return this.continuousPanel && this.compact ? 48 : this.spec().avatar;
  }

  private rowMinHeight(): number {
    return this.continuousPanel && this.compact ? 68 : this.spec().minHeight;
  }

  private rowTitleGap(): number {
    return this.continuousPanel && this.compact ? 5 : this.spec().titleGap;
  }

  private rowPreviewFont(): number {
    return this.continuousPanel ? this.continuousSizing().previewFontFp : this.spec().previewFont;
  }

  private rowTitleFont(): number {
    return this.continuousPanel ? this.continuousSizing().titleFontFp : 16.5;
  }

  private rowAvatarGap(): number {
    return this.continuousPanel ? this.continuousSizing().avatarGapVp : 12;
  }

  private rowSidePadding(): number {
    return this.continuousPanel ? this.continuousSizing().sidePadVp : ROW_PAD_H;
  }

  private hasCustomAccent(): boolean {
    void this.appearanceEpoch;
    return typeof COLOR_PRIMARY === 'string';
  }

  // 实心未读角标配色：静音采用中性实心灰胶囊，未静音采用实心主题色（自定义强调色时自动适配反色字）；
  // 默认浅深色色值由 color.json 统一定义，对标官方高对比度视觉层次。
  private unreadPillBgColor(isMuted: boolean): ResourceColor {
    if (isMuted) {
      return $r('app.color.home_unread_muted_pill_bg');
    }
    return this.hasCustomAccent() ? this.accent() : $r('app.color.home_unread_pill_bg');
  }

  private unreadPillTextColor(isMuted: boolean): ResourceColor {
    if (isMuted) {
      return $r('app.color.home_unread_muted_pill_text');
    }
    return this.hasCustomAccent() ? onPrimaryOf(this.accent()) : $r('app.color.home_unread_pill_text');
  }

  private unreadPillSelectedBorderColor(): ResourceColor {
    return this.hasCustomAccent() ? this.accent() : $r('app.color.home_unread_selected_border');
  }

  private unreadBadgeState(): ChatRowUnreadBadgeState {
    return resolveChatRowUnreadBadge(
      this.row.snapshot.chat.unreadCount,
      this.row.snapshot.chat.unreadMentionCount,
      this.row.snapshot.chat.isMarkedUnread,
      this.muted(),
      this.narrow
    );
  }

  private showPinnedBoundaryDivider(): boolean {
    return this.continuousPanel &&
      this.row.snapshot.flags.pinnedBoundary === true &&
      !this.splitRowSelected() &&
      !this.forumRailActive();
  }

  private livePulseEnabled(): boolean {
    return this.liveEffects && !this.powerSaving && this.particlesEnabled;
  }

  private typingMotionEnabled(): boolean {
    return this.liveEffects && !this.powerSaving &&
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 1) > 0;
  }

  private previewBodyText(showThumb: boolean): string {
    const draft: string = this.draftPreview();
    if (draft !== '') {
      return draft;
    }
    return showThumb
      ? stripPreviewIcon(this.row.snapshot.chat.lastMessageText)
      : this.row.snapshot.chat.lastMessageText;
  }

  // 上一次按压的旧偏移。
  private recordMenuOffset(event: GestureEvent): void {
    const finger: FingerInfo | undefined = firstFinger(event.fingerList);
    const rowWidth: number = event.target.area.width as number;
    if (finger === undefined || rowWidth <= 0) {
      this.menuOffsetX = 0;
      return;
    }
    this.menuOffsetX = finger.localX - rowWidth / 2;
  }

  private openContextMenuIfCurrent(event: GestureEvent): void {
    this.recordMenuOffset(event);
    const current = getChatStore().entryOf(this.row.snapshot.chat.id);
    const unchanged = this.pressActive && current !== undefined
      && current.revision === this.pressRevision
      && this.currentIndex() === this.pressIndex;
    this.pressActive = false;
    if (!unchanged) {
      // The row was refreshed or moved before recognition completed. Ignore
      // this long press instead of opening a menu for stale screen content.
      return;
    }
    this.pressConsumedByMenu = true;
    this.contextMenuShown = true;
  }

  private openContextMenuByMouse(localX: number, rowWidth: number): void {
    this.menuOffsetX = rowWidth > 0 ? localX - rowWidth / 2 : 0;
    const current = getChatStore().entryOf(this.row.snapshot.chat.id);
    if (current === undefined) {
      return;
    }
    this.pressActive = false;
    this.pressConsumedByMenu = true;
    this.contextMenuShown = true;
  }

  // 能不能清、能怎么清完全由 chat 的两个能力位决定（见 ClearHistoryOptions）。
  // 老逻辑对任何会话都硬给 revoke=false，超级群/频道因此必然报
  // "Can't delete history of X only for self"（issue: 老张观影群）。
  private clearOptions(): ClearHistoryOption[] {
    return clearHistoryOptions(
      this.row.snapshot.chat.canDeleteOnlyForSelf, this.row.snapshot.chat.canDeleteForAllUsers, this.row.snapshot.chat.kind);
  }

  private canClear(): boolean {
    return canClearHistory(this.row.snapshot.chat.canDeleteOnlyForSelf, this.row.snapshot.chat.canDeleteForAllUsers);
  }

  private confirmClearHistory(): void {
    const options: ClearHistoryOption[] = this.clearOptions();
    if (options.length === 0) {
      // 菜单项本来就不该出现；这里兜一道，避免弹一个只有取消的空对话框。
      return;
    }
    const buttons: promptAction.Button[] = [{ text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string }];
    for (const opt of options) {
      // 用 str() 而不是 $r()：$r 的 key 必须是编译期字面量，这里是按能力位选出来的。
      buttons.push({ text: str(opt.labelKey), color: '#E64646' });
    }
    const chatId: number = this.row.snapshot.chat.id;
    this.showConfirm({
      title: $r('app.string.cp_clear_history'),
      message: str('cl_clear_confirm', this.row.snapshot.chat.title),
      buttons: buttons
    }, 'confirmClearHistory', (index: number): void => {
      // index 0 是取消，其余按钮与 options 一一对应。
      const picked: ClearHistoryOption | undefined =
        index >= 1 && index <= options.length ? options[index - 1] : undefined;
      if (picked !== undefined) {
        clearHistory(chatId, picked.revoke);
      }
    });
  }

  // 上下文菜单的 onClick 里直接调全局 promptAction.showDialog 会静默挂死：
  // 菜单是独立子窗口，收起过程中弹出的对话框没有可依附的 UI 上下文，Promise
  // 既不 resolve 也不 reject，界面上什么都不发生（排查时极难定位）。
  // 两处修正：用 UIContext 作用域的 promptAction，并延后到菜单收起动画之后。
  private showConfirm(
    options: promptAction.ShowDialogOptions, what: string,
    onConfirm: (index: number) => void
  ): void {
    const prompt = this.getUIContext().getPromptAction();
    setTimeout((): void => {
      prompt.showDialog(options).then((res: promptAction.ShowDialogSuccessResponse): void => {
        onConfirm(res.index);
      }).catch((e: Object): void => {
        // 点击遮罩关闭也会走到这里，所以只记录不打扰用户。
        logI(`ChatRow.${what} dialog dismissed: ${JSON.stringify(e)}`);
      });
    }, MENU_DISMISS_MS);
  }

  private confirmLeave(): void {
    const client = getTdClient();
    const selfId = getActiveTdUserId();
    const active = (): boolean => getTdClient() === client && getActiveTdUserId() === selfId;
    const label = leaveLabel(this.row.snapshot.chat.kind);
    const chatId: number = this.row.snapshot.chat.id;
    const kind: ChatKind = this.row.snapshot.chat.kind;
    const title: string = this.row.snapshot.chat.title;
    // 只有私聊能屏蔽：私聊的 chat_id 就是对方 user_id；密聊的 chat_id 是会话
    // id，群和频道也没有单一发送者可屏蔽。
    const canBlock: boolean = kind === 'private';
    const canOnlyForSelf: boolean = this.row.snapshot.chat.canDeleteOnlyForSelf;
    const canForAllUsers: boolean = this.row.snapshot.chat.canDeleteForAllUsers;
    const buttons: promptAction.Button[] = canBlock
      ? [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.ca_delete_chat'), color: '#E64646' },
        { text: $r('app.string.cl_delete_and_block'), color: '#E64646' }
      ]
      : [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: label, color: '#E64646' }
      ];
    this.showConfirm({
      title: label,
      message: canBlock
        ? str('cl_delete_block_confirm', title)
        : leaveConfirmMessage(kind, title),
      buttons: buttons
    }, 'confirmLeave', (index: number): void => {
      if (!active()) { return; }
      if (index === 1) {
        if (kind === 'basicGroup' || kind === 'supergroup' || kind === 'channel') {
          leaveOrDeleteChat(chatId, kind, canOnlyForSelf, canForAllUsers);
        } else {
          this.deletion.perform(chatId, !this.powerSaving && this.particlesEnabled &&
            powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 550) > 0, active,
            (): Promise<boolean> => leaveOrDeleteChat(chatId, kind, canOnlyForSelf, canForAllUsers))
            .catch((e: Object): void => { logI(`ChatRow.delete failed: ${e}`); });
        }
        return;
      }
      if (index === 2 && canBlock) {
        this.deletion.perform(chatId, !this.powerSaving && this.particlesEnabled &&
            powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 550) > 0, active,
          (): Promise<boolean> => blockAndDeleteChat(chatId)).then((success: boolean): void => {
          if (success && active()) {
            showToast(str('cl_deleted_blocked', title), 1800);
          }
        }).catch((e: Object): void => { logI(`ChatRow.blockAndDelete failed: ${e}`); });
      }
    });
  }

  // Native pressed feedback starts as soon as the finger goes down. Besides
  // making ordinary taps feel responsive, it also makes the long-press wait
  // visible before the context menu appears.
  // 整体材质开关决定颜色填充；档位纪元保证复用行即时更新透明度。
  private rowGlassEnabled(): boolean {
    // `this.surfaceGlassEpoch >= 0` 恒真，**但不能删**：@StorageProp 只有在
    // build 链路里被真正读到才建立依赖，光声明不读，改设置时这一行不会重绘
    // （用户实测"开关打开了，不重建页面不生效"）。原来 materialEpoch 那一处
    // 也是同一个套路，我把它删了才踩出这个坑。
    return this.surfaceGlass && this.surfaceGlassEpoch >= 0;
  }

  private rowFill(pressed: boolean): ResourceColor {
    if (!pressed && !this.compact && this.openInDetail) { return accentSoftOf(this.accent()); }
    if (this.continuousPanel) { return pressed ? $r('app.color.press_overlay') : Color.Transparent; }
    if (!this.rowGlassEnabled()) {
      // 关闭整体材质时始终使用不透明底色。
      return pressed ? $r('app.color.surface_alt') : $r('app.color.surface');
    }
    // 开启时由 surfaceGlass 按气泡同款透明度与颜色生成填充。
    return surfaceGlassFill(mainCardFill(this.appWallpaperOn, pressed));
  }

  private splitRowSelected(): boolean {
    return this.continuousPanel && !this.compact && this.openInDetail;
  }

  @Styles
  rowNormalStyle() {
    .backgroundColor(this.rowFill(false))
  }

  @Styles
  rowPressedStyle() {
    .backgroundColor(this.rowFill(true))
  }

  @Builder
  muteSubMenu() {
    Menu() {
      ForEach(muteOptions(), (opt: MuteOption) => {
        MenuItem({ content: opt.label })
          .onClick(() => { setMute(this.row.snapshot.chat.id, opt.seconds); });
      }, (opt: MuteOption) => `${opt.seconds}`);
    }
  }

  @Builder
  folderSubMenu() {
    Menu() {
      if (this.folders().length === 0) {
        MenuItem({ content: $r('app.string.cl_no_folders') }).enabled(false);
      } else {
        ForEach(this.folders(), (f: FolderInfo) => {
          // Tapping a folder the chat already belongs to removes it again.
          MenuItem({
            content: getChatStore().isInFolder(f.id, this.row.snapshot.chat.id) ? `${f.title}  ✓` : f.title
          })
            .onClick(() => {
              setInFolder(f.id, this.row.snapshot.chat.id, !getChatStore().isInFolder(f.id, this.row.snapshot.chat.id));
            });
        }, (f: FolderInfo) => `${f.id}`);
      }
    }
  }

  @Builder
  contextMenu() {
    Menu() {
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.pin')),
        content: this.isPinned() ? $r('app.string.ft_unpin') : $r('app.string.ft_pin')
      })
        .onClick(() => { togglePin(this.listKey, this.row.snapshot.chat.id, !this.isPinned()); });

      if (this.muted()) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.bell')),
          content: $r('app.string.cp_unmute')
        })
          .onClick(() => { setMute(this.row.snapshot.chat.id, 0); });
      } else {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.bell_slash')),
          content: $r('app.string.cp_mute'),
          builder: (): void => { this.muteSubMenu(); }
        });
      }

      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.checkmark_circle')),
        content: this.isUnread() ? $r('app.string.cl_mark_read') : $r('app.string.cl_mark_unread')
      })
        .onClick(() => {
          if (this.isUnread()) {
            markAsRead(this.row.snapshot.chat.id, this.row.snapshot.chat.lastMessageId);
          } else {
            markUnread(this.row.snapshot.chat.id, true);
          }
        });

      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.archivebox')),
        content: this.isArchived() ? $r('app.string.cl_unarchive') : $r('app.string.cl_archive')
      })
        .onClick(() => { setArchived(this.row.snapshot.chat.id, !this.isArchived()); });

      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.folder_badge_plus')),
        content: $r('app.string.cl_add_to_folder'),
        builder: (): void => { this.folderSubMenu(); }
      });

      if ((this.row.snapshot.chat.kind === 'basicGroup' || this.row.snapshot.chat.kind === 'supergroup' ||
        this.row.snapshot.chat.kind === 'channel') &&
        getChatStore().canManageGroup(this.row.snapshot.chat.id)) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.shield_checkered')),
          content: getChatStore().canApproveJoinRequests(this.row.snapshot.chat.id) &&
            getChatStore().pendingJoinRequestsCount(this.row.snapshot.chat.id) > 0
            ? `${this.row.snapshot.chat.kind === 'channel' ? str('ga_channel_title') : str('ga_title')} (${getChatStore().pendingJoinRequestsCount(this.row.snapshot.chat.id)})`
            : (this.row.snapshot.chat.kind === 'channel' ? str('ga_channel_title') : str('ga_title'))
        })
          .onClick(() => { navigateToGroupAdmin(this.row.snapshot.chat.id); });
      }

      if (this.canClear()) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')),
          content: $r('app.string.cp_clear_history')
        })
          .onClick(() => { this.confirmClearHistory(); });
      }

      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.xmark_circle')).fontColor([Color.Red]),
        content: leaveLabel(this.row.snapshot.chat.kind)
      })
        .onClick(() => { this.confirmLeave(); });
    }
  }

  // 首页会话卡片外沿（util/pageMargin）：手机 6，折叠屏 10，平板 14。
  private cardGutter(): number {
    return this.continuousPanel ? 0 : homeCardMarginVp(this.widthBp);
  }

  private forumRailActive(): boolean {
    return this.forumDrawerOpen && this.listKey !== 'archive';
  }

  private splitPillInset(): boolean {
    return this.splitRowSelected() && !this.forumRailActive();
  }

  private forumAvatarOffsetX(): number {
    if (!this.forumRailActive()) {
      return 0;
    }
    const targetX: number = (FORUM_LEFT_RAIL_WIDTH - this.rowAvatarSize()) / 2;
    if (this.continuousPanel) {
      return targetX - this.rowSidePadding();
    }
    const baseX: number = this.cardGutter() + HOME_CARD_INSET_VP;
    return Math.max(-HOME_CARD_INSET_VP, targetX - baseX);
  }

  build() {
    DissolveDeleteEffect({
      instanceKey: 'chat-list-' + this.listKey,
      rowId: this.row.snapshot.chat.id, leaving: this.deleteLeaving, channel: this.deletion.channel
    }) {
      Column() {
        Row({ space: this.rowAvatarGap() }) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.activeForumChatId === this.row.snapshot.chat.id && this.listKey !== 'archive') {
              Row()
                .width(this.rowAvatarSize() + 10)
                .height(this.rowAvatarSize() + 10)
                .borderRadius(Math.round((this.rowAvatarSize() + 10) / 3))
                .backgroundColor('#1F007AFF')
                .margin({ left: -5, right: -5, top: -5, bottom: -5 })
                .opacity(this.forumDrawerOpen ? 1 : 0)
                .scale({
                  x: this.forumDrawerOpen ? 1 : 0.85,
                  y: this.forumDrawerOpen ? 1 : 0.85
                })
                .animation({
                  duration: powerAnimationDuration(
                    KEY_POWER_SMOOTH_TRANSITIONS,
                    this.forumDrawerOpen ? FORUM_DRAWER_OPEN_MS : FORUM_DRAWER_CLOSE_MS
                  ),
                  curve: Curve.FastOutSlowIn
                });
            }
            Stack({ alignContent: Alignment.BottomEnd }) {
              AvatarView({
                avatarSize: this.rowAvatarSize(),
                avatarPath: this.row.snapshot.chat.avatarPath,
                initials: this.row.snapshot.chat.initials,
                colorSeed: this.row.snapshot.chat.id,
                autoDeleteTime: this.row.snapshot.chat.autoDeleteTime,
                isLive: this.row.snapshot.chat.isLive,
                livePulseActive: this.livePulseEnabled(),
                suppressCornerBadge: shouldSuppressAvatarCornerBadge(
                  this.forumDrawerOpen, this.listKey, this.row.snapshot.chat.unreadCount
                ),
                isOnline: this.row.snapshot.chat.isOnline === true,
                onlineColor: $r('app.color.home_online_dot'),
                savedMessages: this.row.snapshot.chat.isSavedMessages,
                loadImage: this.loadImages
              });
              if (this.listKey !== 'archive' && this.row.snapshot.chat.unreadCount > 0) {
                Text(this.unreadLabel())
                  .fontSize(10.5)
                  .fontFeature('"tnum" 1')
                  .fontWeight(this.muted() ? FontWeight.Medium : FontWeight.Bold)
                  .fontColor(this.unreadPillTextColor(this.muted()))
                  .constraintSize({ minWidth: 18, maxWidth: 46 })
                  .height(18)
                  .padding({ left: 5, right: 5 })
                  .textAlign(TextAlign.Center)
                  .backgroundColor(this.unreadPillBgColor(this.muted()))
                  .borderRadius(9)
                  .border({ width: 0.5, color: $r('app.color.login_pill_border') })
                  .shadow({ radius: 4, color: '#1C000000', offsetY: 1 })
                  .margin({ right: -3, bottom: -2 })
                  .opacity(this.forumDrawerOpen ? 1 : 0)
                  .scale({
                    x: this.forumDrawerOpen ? 1 : 0.7,
                    y: this.forumDrawerOpen ? 1 : 0.7
                  })
                  .animation({
                    duration: powerAnimationDuration(
                      KEY_POWER_SMOOTH_TRANSITIONS,
                      this.forumDrawerOpen ? FORUM_DRAWER_OPEN_MS : FORUM_DRAWER_CLOSE_MS
                    ),
                    curve: Curve.FastOutSlowIn
                  });
              }
            }
            .width(this.rowAvatarSize())
            .height(this.rowAvatarSize());
          }
          .width(this.rowAvatarSize())
          .height(this.rowAvatarSize())
          .translate({ x: this.forumAvatarOffsetX() })
          .animation({
            duration: powerAnimationDuration(
              KEY_POWER_SMOOTH_TRANSITIONS,
              this.forumDrawerOpen ? FORUM_DRAWER_OPEN_MS : FORUM_DRAWER_CLOSE_MS
            ),
            curve: Curve.FastOutSlowIn
          });

          // 头像右侧内容区：拍平为 1 个 Column 下挂 2 个独立 Row（消除原右侧独立列，
          // 已读无提及时摘要直抵右边缘；未读底标向左扩展不影响标题行；减少一层嵌套）。
          Row() {
            Column({ space: this.rowTitleGap() }) {
              // 第一行：左侧[密聊锁 + 标题 + 静音 + 文件夹标签]，右侧[置顶图钉 + 发出状态 + 时间]
              Row({ space: 8 }) {
                Row() {
                  if (this.row.snapshot.chat.kind === 'secret') {
                    SymbolGlyph($r('sys.symbol.lock_fill'))
                      .fontSize(13).fontColor(['#31C48D'])
                      .margin({ right: 3 }).flexShrink(0);
                  }
                  if (!this.row.snapshot.chat.isSavedMessages && this.useEmojiText(this.row.snapshot.chat.title)) {
                    DrawnEmojiInlineText({
                      content: this.row.snapshot.chat.title,
                      fontSize: this.rowTitleFont(),
                      fontColor: COLOR_TEXT_PRIMARY,
                      fontMedium: true,
                      maxLines: 1,
                      shrinkToFit: true,
                      appearanceEpoch: this.appearanceEpoch
                    })
                      .flexShrink(1);
                  } else {
                    Text(this.row.snapshot.chat.isSavedMessages
                      ? $r('app.string.cl_saved_messages') : this.row.snapshot.chat.title)
                      .fontSize(this.rowTitleFont())
                      .fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1);
                  }
                  if (this.muted()) {
                    SymbolGlyph($r('sys.symbol.bell_slash'))
                      .fontSize(12.5).fontColor([$r('app.color.home_meta_text')]).opacity(0.75)
                      .margin({ left: 4 }).flexShrink(0);
                  }
                  if (this.matchingFolders().length > 0) {
                    Text(this.matchingFolders()[0].title)
                      .fontSize(9.5).fontWeight(FontWeight.Medium)
                      .fontColor(folderColor(this.matchingFolders()[0].colorId))
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .constraintSize({ maxWidth: this.continuousPanel
                        ? this.continuousSizing().folderTagMaxWidthVp : 58 })
                      .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                      .margin({ left: 5 })
                      .backgroundColor(`${folderColor(this.matchingFolders()[0].colorId)}18`)
                      .borderRadius(7).flexShrink(0);
                    if (this.matchingFolders().length > 1) {
                      Text(`+${this.matchingFolders().length - 1}`).fontSize(9.5)
                        .fontColor(COLOR_TEXT_SECONDARY).margin({ left: 3 }).flexShrink(0);
                    }
                  }
                }
                .layoutWeight(1)
                .alignItems(VerticalAlign.Center);

                Row({ space: 3 }) {
                  if (this.isPinned()) {
                    SymbolGlyph($r('sys.symbol.pin')).fontSize(11.5).fontColor([$r('app.color.home_meta_text')]);
                  }
                  if (this.lastSendState() !== 'none') {
                    Row() {
                      SymbolGlyph($r(this.lastSendState() === 'sending'
                        ? 'sys.symbol.clock'
                        : (this.lastSendState() === 'failed'
                          ? 'sys.symbol.exclamationmark_circle' : 'sys.symbol.checkmark')))
                        .fontSize(12)
                        .fontColor([this.lastSendState() === 'failed' ? Color.Red
                          : (this.lastSendState() === 'read' ? this.accent() : COLOR_ICON_SECONDARY)]);
                      if (this.lastSendState() === 'read') {
                        SymbolGlyph($r('sys.symbol.checkmark'))
                          .fontSize(12)
                          .fontColor([this.accent()])
                          .margin({ left: -8 });
                      }
                    }
                    .alignItems(VerticalAlign.Center)
                    .animation({
                      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
                      curve: Curve.EaseOut
                    });
                  }
                  Text(formatTime(this.row.snapshot.chat.lastMessageDate, this.nowSec))
                    .fontSize(12)
                    .fontFeature('"tnum" 1')
                    .fontColor($r('app.color.home_meta_text'));
                }
                .alignItems(VerticalAlign.Center)
                .flexShrink(0);
              }
              .width('100%')
              .alignItems(VerticalAlign.Center);

              // 第二行：左侧[草稿 / 输入动态 / (发送者 + 18vp缩略图 + 摘要)]，右侧[独立@ + B方案浅色底标 / 7vp点]
              Row({ space: 8 }) {
                Row() {
                  if (this.draftPreview() === '' && this.typingText() !== '') {
                    ChatTypingDots({
                      dotColor: this.accent(),
                      animate: this.typingMotionEnabled()
                    })
                      .margin({ right: 5 })
                      .flexShrink(0);
                    Text(headerTypingTextOf(this.typingText()))
                      .fontSize(this.rowPreviewFont())
                      .fontColor(this.accent())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1);
                  } else if (shouldShowChatPreviewThumb(
                    CHATLIST_PREVIEW_THUMB_ENABLED, this.draftPreview(), this.typingText(),
                    this.row.snapshot.chat.lastMessageThumb
                  )) {
                    if (this.senderLabel() !== '') {
                      if (this.useEmojiText(this.senderLabel())) {
                        DrawnEmojiInlineText({
                          content: `${this.senderLabel()}: `,
                          fontSize: this.rowPreviewFont(),
                          fontColor: this.continuousPanel ? $r('app.color.home_preview_text') : this.accent(),
                          maxLines: 1,
                          shrinkToFit: true,
                          appearanceEpoch: this.appearanceEpoch
                        })
                          .constraintSize({ maxWidth: 112 })
                          .flexShrink(0);
                      } else {
                        Text(`${this.senderLabel()}: `)
                          .fontSize(this.rowPreviewFont())
                          .fontColor(this.continuousPanel ? $r('app.color.home_preview_text') : this.accent())
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          .constraintSize({ maxWidth: 112 })
                          .flexShrink(0);
                      }
                    }
                    Image(this.row.snapshot.chat.lastMessageThumb).draggable(false)
                      .width(18).height(18).borderRadius(4).objectFit(ImageFit.Cover)
                      .sourceSize({ width: 54, height: 54 }).autoResize(true)
                      .margin({ right: 5, top: 1 }).flexShrink(0);
                    if (this.useEmojiText(this.previewBodyText(true))) {
                      DrawnEmojiInlineText({
                        content: this.previewBodyText(true),
                        fontSize: this.rowPreviewFont(),
                        fontColor: $r('app.color.home_preview_text'),
                        maxLines: this.threeLines ? 2 : 1,
                        appearanceEpoch: this.appearanceEpoch
                      })
                        .layoutWeight(1);
                    } else {
                      Text(this.previewBodyText(true))
                        .fontSize(this.rowPreviewFont())
                        .fontColor($r('app.color.home_preview_text'))
                        .maxLines(this.threeLines ? 2 : 1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1);
                    }
                  } else if (this.useEmojiPreviewNoThumb()) {
                    DrawnEmojiInlineText({
                      prefix: this.previewPrefixText(),
                      prefixColor: this.previewPrefixColor(),
                      prefixMedium: this.draftPreview() !== '',
                      content: this.previewBodyText(false),
                      fontSize: this.rowPreviewFont(),
                      fontColor: $r('app.color.home_preview_text'),
                      maxLines: this.threeLines ? 2 : 1,
                      appearanceEpoch: this.appearanceEpoch
                    })
                      .layoutWeight(1);
                  } else {
                    Text() {
                      if (this.draftPreview() !== '') {
                        Span($r('app.string.cl_draft_prefix'))
                          .fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.home_draft_text'));
                      } else if (this.senderLabel() !== '') {
                        Span(`${this.senderLabel()}: `)
                          .fontColor(this.continuousPanel ? $r('app.color.home_preview_text') : this.accent());
                      }
                      Span(this.previewBodyText(false))
                        .fontColor($r('app.color.home_preview_text'));
                    }
                    .fontSize(this.rowPreviewFont())
                    .maxLines(this.threeLines ? 2 : 1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1);
                  }
                }
                .layoutWeight(1)
                .alignItems(this.draftPreview() === '' && this.typingText() !== ''
                  ? VerticalAlign.Center : VerticalAlign.Top);

                if (this.unreadBadgeState().showMention || this.unreadBadgeState().kind !== 'none') {
                  Row({ space: this.unreadBadgeState().mentionGapVp }) {
                    if (this.unreadBadgeState().showMention) {
                      Text('@')
                        .fontSize(13.5).fontWeight(FontWeight.Bold)
                        .fontColor($r('app.color.home_unread_dot'))
                        .constraintSize({ minHeight: 20 })
                        .align(Alignment.Center)
                        .accessibilityText($r('app.string.cp_unread_mentions'));
                    }
                    if (this.unreadBadgeState().kind === 'pill') {
                      Text(this.unreadBadgeState().label)
                        .fontSize(12)
                        .fontFeature('"tnum" 1')
                        .fontWeight(this.unreadBadgeState().muted ? FontWeight.Medium : FontWeight.Bold)
                        .fontColor(this.unreadPillTextColor(this.unreadBadgeState().muted))
                        .constraintSize({
                          minWidth: this.unreadBadgeState().pillMinWidthVp,
                          minHeight: this.unreadBadgeState().pillMinHeightVp,
                          maxWidth: 64
                        })
                        .padding({
                          left: this.unreadBadgeState().pillPadHVp,
                          right: this.unreadBadgeState().pillPadHVp,
                          top: 2,
                          bottom: 2
                        })
                        .maxLines(1)
                        .textAlign(TextAlign.Center)
                        .backgroundColor(this.unreadPillBgColor(this.unreadBadgeState().muted))
                        .borderRadius(this.unreadBadgeState().pillRadiusVp)
                        .border(!this.unreadBadgeState().muted && this.splitRowSelected()
                          ? { width: 0.5, color: this.unreadPillSelectedBorderColor() }
                          : { width: 0 })
                        .scale({ x: this.unreadPopScale, y: this.unreadPopScale })
                        .animation(this.typingMotionEnabled()
                          ? { curve: curves.springMotion(0.28, 0.84) }
                          : { duration: 0 });
                    } else if (this.unreadBadgeState().kind === 'dot') {
                      Row()
                        .width(7)
                        .height(7)
                        .borderRadius(3.5)
                        .backgroundColor(this.unreadBadgeState().muted
                          ? $r('app.color.home_meta_text')
                          : $r('app.color.home_unread_dot'));
                    }
                  }
                  .alignItems(VerticalAlign.Center)
                  .flexShrink(0);
                }
              }
              .width('100%')
              .alignItems(this.threeLines ? VerticalAlign.Top : VerticalAlign.Center);
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .translate({ x: (this.forumDrawerOpen && this.listKey !== 'archive') ? -320 : 0 })
            .animation({
              duration: powerAnimationDuration(
                KEY_POWER_SMOOTH_TRANSITIONS,
                this.forumDrawerOpen ? FORUM_DRAWER_OPEN_MS : FORUM_DRAWER_CLOSE_MS
              ),
              curve: Curve.FastOutSlowIn
            });
          }
          .layoutWeight(1)
          .clip(true);
        }
        .width('100%')
        .constraintSize({ minHeight: this.rowMinHeight() })
        .padding(this.continuousPanel
          ? {
              left: this.splitPillInset() ? 9 : this.rowSidePadding(),
              right: this.splitPillInset() ? 9 : this.rowSidePadding(),
              top: 10,
              bottom: 10
            }
          : { left: HOME_CARD_INSET_VP, right: ROW_PAD_H, top: ROW_PAD_V, bottom: ROW_PAD_V })
        .alignItems(VerticalAlign.Center);

        if (this.showPinnedBoundaryDivider()) {
          Divider()
            .strokeWidth(0.5)
            .color($r('app.color.home_row_divider'))
            .margin({ left: this.continuousSizing().dividerStartVp, right: 0 });
        }
      }
      .width(this.continuousPanel
        ? (this.splitPillInset() ? 'calc(100% - 16vp)' : '100%')
        : `calc(100% - ${this.cardGutter() * 2}vp)`)
      .margin(this.continuousPanel
        ? { left: this.splitPillInset() ? 8 : 0, right: this.splitPillInset() ? 8 : 0, top: 0, bottom: 0 }
        : {
            left: this.cardGutter(), right: this.cardGutter(),
            top: CHAT_ROW_VERTICAL_GUTTER,
            bottom: CHAT_ROW_VERTICAL_GUTTER
          })
      .borderRadius(this.continuousPanel ? (this.splitPillInset() ? 14 : 0) : 16)
      .border({
        width: !this.continuousPanel && this.rowGlassEnabled() ? 0.5 : 0,
        color: GLASS_OUTLINE_COLOR
      })
      .clip(true)
      .stateStyles({
        normal: this.rowNormalStyle,
        pressed: this.rowPressedStyle
      })
      .accessibilityText(this.accessibilitySummary())
      .accessibilitySelected(!this.compact && this.openInDetail)
      .onClick(() => {
        if (this.pressConsumedByMenu || this.contextMenuShown) {
          this.pressConsumedByMenu = false;
          return;
        }
        if (getChatStore().isAdministeredDirectMessagesGroup(this.row.snapshot.chat.id)) {
          const directParams: Record<string, Object> = {
            'chatId': this.row.snapshot.chat.id, 'title': this.row.snapshot.chat.title
          };
          openConversationTarget(
            directParams, chatListRowOrigin(this.listKey, this.continuousPanel)).catch(logChatNavFailure);
          return;
        }
        // 论坛超级群：首页列表点击展开「左侧会话头像窄栏 + 右侧话题列表」双栏视图（图 1 形态）；
        // 归档页内点击进入话题列表页。
        if (getChatStore().isForumSupergroup(this.row.snapshot.chat.id)) {
          if (this.listKey === 'archive') {
            navigateToForumTopics({
              'chatId': this.row.snapshot.chat.id,
              'title': this.row.snapshot.chat.title
            }, chatListRowOrigin(this.listKey, this.continuousPanel));
          } else if (this.forumDrawerOpen && this.activeForumChatId === this.row.snapshot.chat.id) {
            closeForumDrawer();
          } else {
            openForumDrawer(this.row.snapshot.chat.id, this.listKey);
          }
          return;
        }
        const params: Record<string, Object> = { 'chatId': this.row.snapshot.chat.id };
        navigateToChat(params, chatListRowOrigin(this.listKey, this.continuousPanel)).catch(logChatNavFailure);
      })
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.beginPress();
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.endPress();
        }
      })
      .hoverEffect(HoverEffect.Highlight)
      .border({
        width: this.rowFocused ? 1.5 : 0,
        color: this.accent()
      })
      .focusable(true)
      .onFocus((): void => { this.rowFocused = true; })
      .onBlur((): void => { this.rowFocused = false; })
      .onKeyEvent((event: KeyEvent): boolean => {
        if (shouldConsumeFocusActivateKeyDown(event.keyCode, Number(event.type))) {
          return true;
        }
        if (isFocusActivateKey(event.keyCode, Number(event.type))) {
          this.activateChatRow();
          return true;
        }
        return false;
      })
      .onMouse((event: MouseEvent): void => {
        if (isRightClickContextTrigger(event.button === MouseButton.Right, event.action === MouseAction.Release)) {
          event.stopPropagation();
          this.openContextMenuByMouse(event.x, Number(event.target.area.width));
        }
      })
      // Keep List's pan recognizer active. Movement cancels this recognizer,
      // while a stationary hold reaches the data-consistency check above.
      .parallelGesture(
        LongPressGesture({ fingers: 1, repeat: false, duration: 420 })
          .onAction((event: GestureEvent): void => { this.openContextMenuIfCurrent(event); })
          .onActionCancel((): void => { this.endPress(); })
      )
      // While the menu is open the list must not rebuild: an incoming message
      // increments the row revision and would otherwise take the menu down.
      // The flag freezes the list (see CHAT_MENU_OPEN).
      .bindContextMenu(this.contextMenuShown, this.contextMenu, {
        // 钉死 placement：不指定时 ArkUI 按可用空间自己挑锚定角，锚点一换偏移的
        // 参照就变了。钉死之后 offset 才是一个稳定的水平平移。
        placement: Placement.BottomLeft,
        // **符号取反，这里必须解释清楚。**
        //
        // 实测（平板，同一行两次长按，日志记的 offset 与截图量的菜单左缘）：
        //   不取反   offset −110 -> 菜单左缘 418 ； offset +110 -> 176   （反向）
        //   取反后   offset −110 -> 菜单左缘 176 ； offset +110 -> 418   （正向）
        // 取反之后单调且方向正确：按行左侧菜单在左，按右侧在右。
        //
        // **我解释不了为什么这里要取反而 MessageBubble 不用**——那边同样是
        // bindContextMenu + preview: IMAGE，用未取反的 offset 方向就是对的
        // （左缘长按菜单左缘 521、右缘 827）。两处唯一的结构差别是预览的宽度：
        // 这里的预览是整行满宽，那边是一个小气泡。先按实测结果写，别按推测写；
        // 哪天 ArkUI 这块行为变了，上面那四组数字就是重新验证的基准。
        offset: { x: -this.menuOffsetX, y: 0 },
        // IMAGE captures this exact chat strip. The framework then lifts that
        // snapshot above the mask, so list inertia can no longer move the
        // focused item away from the menu.
        preview: MenuPreviewMode.IMAGE,
        previewBorderRadius: 14,
        previewAnimationOptions: {
          scale: [0.98, 1.035],
          transition: TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.98, y: 0.98 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
              curve: Curve.FastOutSlowIn
            })
        },
        borderRadius: 16,
        backgroundColor: Color.Transparent,
        backgroundBlurStyle: containerBlur('menu'),
        systemMaterial: overlayMaterial('menu'),
        transition: TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
            curve: Curve.FastOutSlowIn
          }),
        // A modal blurred mask keeps the page visually behind the lifted row
        // and absorbs taps until the operation panel is dismissed.
        mask: {
          color: '#52000000',
          backgroundBlurStyle: BlurStyle.BACKGROUND_THIN
        },
        modalMode: ModalMode.TARGET_WINDOW,
        hapticFeedbackMode: HapticFeedbackMode.AUTO,
        aboutToAppear: (): void => {
          AppStorage.setOrCreate(CHAT_MENU_OPEN, true);
        },
        onDisappear: (): void => {
          this.contextMenuShown = false;
          AppStorage.setOrCreate(CHAT_MENU_OPEN, false);
        }
      });
    }
  }
}
