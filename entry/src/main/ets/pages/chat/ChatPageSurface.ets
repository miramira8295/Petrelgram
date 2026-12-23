import { SearchResultsSheet } from './SearchResultsSheet';
import { MentionSuggestionState, CommandSuggestionState, InlineQueryState, StickerSuggestionState } from './ComposerSuggestionState';
import { SuggestionPanel } from './SuggestionPanel';
import { InlineResultsBar, StickerSuggestionBar } from './ComposerStrips';
import { MentionItem, CommandItem } from '../../store/InputSuggestions';
import { InlineResultRow } from '../../store/BotApi';
import { ScrollFab } from './ScrollFab';
import { ChatFabPlacement } from './ChatFabPlacement';
import { UIContext } from '@kit.ArkUI';
import { UnreadMentionSession } from './UnreadMentionSession';
import { SearchSession } from './SearchSession';
import { COLOR_PRIMARY } from '../../util/theme';
import { ChatBackdrop } from './ChatBackdrop';
import { ChatTimelineSession } from './ChatTimelineSession';
import { ChatViewerSession } from './ChatViewerSession';
import { ChatOverlayState } from './ChatOverlayState';
import { EmojiDrawerState } from './EmojiDrawerState';
import { ChatBackgroundState, emptyChatBackground } from '../../store/ChatBackgroundStore';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { INITIAL_TIMELINE_ROW_FADE_MS, STICKER_FLY_MS, STICKER_GHOST_SIDE } from '../../util/chatPageTuning';

// Chat layer composition only. Slots keep their original session owners and live bindings.
// The root Stack is the existing underlay node: no added layout container or list wrapper.
// HDS navigation, fullscreen viewer, drop receiving and root sheet stay on ChatPage.
@ComponentV2
export struct ChatPageSurface {
  @Require @Param timeline: ChatTimelineSession;
  @Require @Param viewer: ChatViewerSession;
  @Require @Param overlayState: ChatOverlayState;
  @Require @Param emojiDrawer: EmojiDrawerState;
  @Param chatBg: ChatBackgroundState = emptyChatBackground();
  @Param screenW: number = 360;
  // 页面是否在屏上（NavDestination.onShown/onHidden）→ 背景层的 pin 生命周期。
  @Param surfaceActive: boolean = true;
  // 现有 chatMotionAllowed 已涵盖导航、应用前后台和全屏查看器。
  @Param chatInteractive: boolean = false;
  @Param screenH: number = 0;
  @Param chatBgPattern: number = 0;
  @Param chatBgDim: number = 0;
  @Event onResizeAreaChange: (oldH: number, newH: number) => void = (_oldH: number, _newH: number): void => {};
  @BuilderParam timelineContent: () => void;
  @BuilderParam bottomContent: () => void;
  @BuilderParam drawerContent: () => void;
  @BuilderParam overlayContent: () => void;
  @Require @Param mention: MentionSuggestionState;
  @Require @Param command: CommandSuggestionState;
  @Require @Param inline: InlineQueryState;
  @Require @Param sticker: StickerSuggestionState;
  @Require @Param unreadMentions: UnreadMentionSession;
  @Require @Param search: SearchSession;
  @Param membershipState: string = '';
  @Param showEmojiPanel: boolean = false;
  @Param replyKeyboardVisible: boolean = false;
  @Param hasReturnTarget: boolean = false;
  @Param pendingJumpId: number = 0;
  @Param unreadBadge: number = 0;
  @Param scrollToBottomBusy: boolean = false;
  @Param bottomChromeH: number = 0;
  @Param chromeIconColor: ResourceColor = Color.Transparent;
  @Param appDark: boolean = false;
  @Param chromeGlassReady: boolean = true;
  @Event onPickCommand: (item: CommandItem) => void = (_item: CommandItem): void => {};
  @Event onFillCommand: (item: CommandItem) => void = (_item: CommandItem): void => {};
  @Event onPickMention: (item: MentionItem) => void = (_item: MentionItem): void => {};
  @Event onPickInline: (row: InlineResultRow) => void = (_row: InlineResultRow): void => {};
  @Event onPickSticker: (fileId: number) => void = (_fileId: number): void => {};
  @Event onReturnTap: () => void = (): void => {};

  private readonly fab: ChatFabPlacement = new ChatFabPlacement((): UIContext => this.getUIContext());

  @Computed
  private get showArrow(): boolean {
    return this.hasReturnTarget && this.floatingActionsAllowed();
  }

  @Computed
  private get showMention(): boolean {
    return this.unreadMentions.count > 0 && this.floatingActionsAllowed();
  }

  aboutToAppear(): void {
    this.syncFab();
  }

  @Monitor('chatInteractive', 'showArrow', 'showMention')
  private syncFab(): void {
    this.fab.sync(this.chatInteractive, this.showArrow, this.showMention);
  }

  aboutToDisappear(): void {
    this.fab.dispose();
  }

  @Builder
  private bottomSuggestions() {
    // Optional panels wait for the existing transition gate. The dock stays mounted from frame one.
    if (this.timeline.initialMessageTransitionSettled &&
      this.membershipState === 'writable' && !this.showEmojiPanel) {
      if (!this.replyKeyboardVisible && !this.command.commandMenuOpen && this.emojiDrawer.activeSlot !== 'commands' &&
        (this.mention.mentionItems.length > 0 || this.command.commandPanelActive())) {
        SuggestionPanel({
          commandMode: this.command.commandPanelActive(),
          commands: this.command.commandItems,
          mentions: this.mention.mentionItems,
          loadState: this.command.commandLoadState,
          loadError: this.command.commandLoadError,
          catalogSize: this.command.catalogSize(),
          appDark: this.appDark,
          onPickCommand: (it: CommandItem): void => { this.onPickCommand(it); },
          onFillCommand: (it: CommandItem): void => { this.onFillCommand(it); },
          onPickMention: (it: MentionItem): void => { this.onPickMention(it); },
          onRetryCommands: (): void => { this.command.ensureCommandsLoaded(true); }
        });
      }
      if (this.mention.mentionItems.length === 0 && !this.command.commandPanelActive()) {
        if (this.inline.inlineResults.length > 0) {
          InlineResultsBar({
            results: this.inline.inlineResults,
            onPick: (row: InlineResultRow): void => { this.onPickInline(row); }
          });
        } else if (this.sticker.stickerSuggestions.length > 0) {
          StickerSuggestionBar({
            suggestions: this.sticker.stickerSuggestions,
            onPick: (fileId: number): void => { this.onPickSticker(fileId); }
          });
        }
      }
    }
  }

  private floatingActionsAllowed(): boolean {
    return !this.search.mode && !this.showEmojiPanel && this.emojiDrawer.shellHeight <= 0 &&
      !this.composerPopupVisible();
  }

  private composerPopupVisible(): boolean {
    const writableSuggestions: boolean = this.timeline.initialMessageTransitionSettled &&
      this.membershipState === 'writable' && !this.showEmojiPanel && !this.replyKeyboardVisible &&
      ((this.mention !== undefined && this.mention.mentionItems.length > 0) ||
        (this.inline !== undefined && this.inline.inlineResults.length > 0) ||
        (this.sticker !== undefined && this.sticker.stickerSuggestions.length > 0));
    const searchSenders: boolean = this.search !== undefined && this.search.mode &&
      this.search.senders !== undefined && this.search.senders.open;
    return this.commandSuggestionsVisible() || writableSuggestions ||
      (this.membershipState === 'writable' && !this.showEmojiPanel && this.replyKeyboardVisible) ||
      searchSenders;
  }

  private commandSuggestionsVisible(): boolean {
    return this.timeline.initialMessageTransitionSettled && this.membershipState === 'writable' &&
      !this.showEmojiPanel && !this.replyKeyboardVisible && this.command.commandPanelActive();
  }

  @Builder
  private floatingActions() {
    // Retain one return button per surface; toggling the return target no
    // longer builds a V1 subtree during a fling. Absolute bottom alignment
    // keeps a mention-only button at the original bottom position.
    Stack() {
      ScrollFab({
        active: this.showArrow,
        switchingSide: this.fab.moving,
        chromeGlassReady: this.chromeGlassReady,
        unreadCount: this.unreadBadge,
        busy: this.scrollToBottomBusy,
        iconColor: this.chromeIconColor,
        onTap: (): void => { this.onReturnTap(); },
        onContact: (event: TouchEvent): void => { this.fab.contact(false, event); }
      })
        .margin(this.fab.margin(this.bottomChromeH + 8))
        .translate({ x: this.fab.shiftX() });
      if (this.showMention) {
        ScrollFab({ unreadCount: 0, mention: true,
          switchingSide: this.fab.moving,
          chromeGlassReady: this.chromeGlassReady,
          busy: this.unreadMentions.busy || this.pendingJumpId !== 0,
          iconColor: COLOR_PRIMARY, onTap: (): void => { this.unreadMentions.next(); },
          onContact: (event: TouchEvent): void => { this.fab.contact(true, event); } })
          .margin(this.fab.margin(this.bottomChromeH + 8 + (this.showArrow ? 60 : 0)))
          .translate({ x: this.fab.shiftX() });
      }
    }
    .width('100%').height('100%')
    // 握持手按物理左右区分，分栏时滑出只到会话边缘。
    .direction(Direction.Ltr)
    .alignContent(this.fab.left ? Alignment.BottomStart : Alignment.BottomEnd)
    .clip(true)
    .hitTestBehavior(HitTestMode.Transparent);
  }

  build() {
    // Keep the covered chat mounted: Visibility.Hidden preserves layout,
    // scroll anchors and the thumbnail nodes used by geometryTransition.
    Stack() {
      // 背景参数由页面传入，背景内部管理渲染。
      // 聊天槽位的纹理和遮罩由页面按当前深浅色挑好传进去——见 ChatBackdrop 里
      // 那段说明：那一层不再自己读全局键。
      ChatBackdrop({
        chatBg: this.chatBg, screenW: this.screenW, screenH: this.screenH,
        bgPattern: this.chatBgPattern, chatDim: this.chatBgDim,
        // 分栏 + 统一背景时这层会让位给整窗那张 APP 壁纸（判据在 ChatBackdrop 里）。
        isChatSlot: true,
        active: this.surfaceActive
      });
      Column() {
        Stack() {
          this.timelineContent();
          Column() {
            this.bottomSuggestions();
            this.bottomContent();
          }
          .width('100%').height('100%')
          .justifyContent(FlexAlign.End)
          .hitTestBehavior(HitTestMode.None);

        }
        .width('100%')
        .height(this.emojiDrawer.topViewportHeight())
        .alignContent(Alignment.TopStart);
        this.drawerContent();
      }
      .width('100%').height('100%')
      .justifyContent(FlexAlign.Start)
      .clip(false)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .backgroundColor(Color.Transparent)
      .onAreaChange((oldArea: Area, newArea: Area) => {
        const oldH: number = typeof oldArea.height === 'number' ? oldArea.height : 0;
        const newH: number = typeof newArea.height === 'number' ? newArea.height : 0;
        this.onResizeAreaChange(oldH, newH);
      });

      // 贴纸飞出的残影。叠在最外层、不参与命中测试，纯视觉。
      if (this.overlayState.stickerGhostPath !== '') {
        Image(this.overlayState.stickerGhostPath)
          .width(STICKER_GHOST_SIDE).height(STICKER_GHOST_SIDE)
          .objectFit(ImageFit.Contain)
          .draggable(false)
          .position({
            x: this.overlayState.stickerGhostX - STICKER_GHOST_SIDE / 2,
            y: this.overlayState.stickerGhostY - STICKER_GHOST_SIDE / 2
          })
          .scale({
            x: this.overlayState.stickerGhostFly ? 0.34 : 1,
            y: this.overlayState.stickerGhostFly ? 0.34 : 1
          })
          .translate({ y: this.overlayState.stickerGhostFly ? -170 : 0 })
          .opacity(this.overlayState.stickerGhostFly ? 0 : 0.95)
          .animation({ duration: STICKER_FLY_MS, curve: Curve.FastOutSlowIn })
          .hitTestBehavior(HitTestMode.None);
      }

      // **顺序就是 z 序**：Stack 里后画的在上。
      // 浮动按钮必须在覆盖层**之下**——否则右下角那颗回底箭头会压在投票/转发/
      // 联系人等底部抽屉上面（2026-11-03 用户报的「箭头盖在抽屉上」）。
      // 抽屉打开时它本来就该被遮住，而不是浮在抽屉之上。
      this.floatingActions();
      this.overlayContent();
      if (this.search.resultsOpen) {
        SearchResultsSheet({ search: this.search });
      }

    }
    .width('100%').height('100%')
    // Visibility changes must not inherit the viewer's fade animation.
    .transition(TransitionEffect.IDENTITY)
    .visibility(this.viewer.underlayHidden ? Visibility.Hidden : Visibility.Visible);
  }
}
