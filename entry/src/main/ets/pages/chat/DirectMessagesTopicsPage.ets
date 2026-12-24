import { curves } from '@kit.ArkUI';
import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  DirectMessagesLoadMeta, DirectMessagesTopicRow, DirectMessagesTopicStore
} from '../../store/DirectMessagesTopicStore';
import { DirectMessagesTopicRowView } from './DirectMessagesTopicRowView';
import { NativeGlassHost } from './NativeGlassHost';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { getActiveTdAccountSlot, getChatStore, getDirectMessagesTopicStore } from '../../tdkit/Globals';
import { hideNoticeListScope, showNoticeListScope } from '../../util/notificationPresence';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import {
  InboxFilterMode, InboxLoadMeta, InboxTailState, InboxViewState,
  filterDirectMessagesTopics, inboxAvatarSize, inboxHorizontalPadding,
  inboxRowAccessibilitySummary, resolveInboxTailState, resolveInboxViewState,
  resolveReturnAnchorTopicId
} from '../../util/directMessagesInbox';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM,
  edgeBlurOtherBottomOn
} from '../../util/edgeBlurSetting';
import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import { formatTime } from '../../util/formatTime';
import { guardKey } from '../../util/keyGuard';
import { logE } from '../../util/log';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import { str } from '../../util/strings';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import {
  COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, KEY_APP_DARK
} from '../../util/theme';

const SEARCH_INPUT_ID: string = 'dm_inbox_search_input';
const SKELETON_WIDTHS: number[] = [77, 61, 84, 70, 54, 66, 57];
const SKELETON_PULSE_MS: number = 1400;
const CLOCK_INTERVAL_MS: number = 30000;
const INDICATOR_WIDTH_VP: number = 34;

@Builder
export function DirectMessagesTopicsPageBuilder(): void {
  DirectMessagesTopicsPage();
}

@Component
export struct DirectMessagesTopicsPage {
  @StorageProp(LANGUAGE_EPOCH) @Watch('onVisualContextChanged') langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) @Watch('onVisualContextChanged') appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) @Watch('onVisualContextChanged') appDark: boolean = false;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') @Watch('onVisualContextChanged') screenWidthVp: number = 402;
  @StorageProp(KEY_EDGE_BLUR_ON) edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;

  @State title: string = '';
  @State totalCount: number = 0;
  @State visibleCount: number = 0;
  @State loadState: string = 'loading';
  @State loadingMore: boolean = false;
  @State allLoaded: boolean = false;
  @State loadMoreError: boolean = false;
  @State searchOpen: boolean = false;
  @State query: string = '';
  @State filter: InboxFilterMode = 'all';
  @State nowSec: number = Math.floor(Date.now() / 1000);
  @State pageVisible: boolean = false;
  @State scrollViewH: number = 0;
  @State containerWidthVp: number = 0;
  @State cancelSlotWidth: number = 44;
  @State backPressed: boolean = false;
  @State searchPressed: boolean = false;
  @State skeletonDim: boolean = false;
  @State tabAllX: number = 0;
  @State tabAllW: number = 38;
  @State tabUnreadX: number = 62;
  @State tabUnreadW: number = 38;

  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  private navParams: Record<string, Object> | undefined = undefined;
  private paramsApplied: boolean = false;
  private chatId: number = 0;
  private openedTopicId: number = 0;
  private store: DirectMessagesTopicStore | null = null;
  private unsubscribeStore: (() => void) | null = null;
  private allRows: DirectMessagesTopicRow[] = [];
  private visibleRows: DirectMessagesTopicRow[] = [];
  private rowsData: KeyedListDataSource<DirectMessagesTopicRow> =
    new KeyedListDataSource<DirectMessagesTopicRow>('dm-inbox');
  private listScroller: Scroller = new Scroller();
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private nowTimer: number = -1;
  private skeletonTimer: number = -1;
  private focusTimer: number = -1;
  private anchorTimer: number = -1;
  private scrollResetTimer: number = -1;
  private visibleStartIndex: number = 0;
  private visibleEndIndex: number = 0;
  private savedBrowseIndex: number = 0;
  private preOpenVisibleIds: number[] = [];
  private pendingReturnAnchor: boolean = false;
  private pendingAnchorTargetId: number = 0;
  private returnRefreshSeq: number = 0;
  private programmaticScrollInFlight: boolean = false;
  private destroyed: boolean = false;

  aboutToAppear(): void {
    this.destroyed = false;
    this.armClock();
    this.bindStore();
    this.store?.open(this.chatId);
    this.syncSkeletonPulse();
  }

  aboutToDisappear(): void {
    this.destroyed = true;
    this.pageVisible = false;
    markChatDestHidden(this.chatDestToken, true);
    hideNoticeListScope(this.chatDestToken);
    this.stopClock();
    this.stopSkeletonPulse();
    this.clearTimers();
    this.store?.detachUi();
    this.unsubscribeStore?.();
    this.unsubscribeStore = null;
    this.rowsData.dispose();
  }

  private clearTimers(): void {
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
      this.focusTimer = -1;
    }
    if (this.anchorTimer !== -1) {
      clearTimeout(this.anchorTimer);
      this.anchorTimer = -1;
    }
    if (this.scrollResetTimer !== -1) {
      clearTimeout(this.scrollResetTimer);
      this.scrollResetTimer = -1;
    }
  }

  private applyRouteParams(): void {
    if (this.paramsApplied) {
      return;
    }
    this.paramsApplied = true;
    const params = this.navParams;
    this.chatId = params !== undefined ? ((params['chatId'] as number | undefined) ?? 0) : 0;
    this.title = params !== undefined ? ((params['title'] as string | undefined) ?? '') : '';
    if (this.pageVisible && this.chatId !== 0) {
      showNoticeListScope(this.chatDestToken, getActiveTdAccountSlot(), this.chatId, 'directInbox');
    }
    const store = getDirectMessagesTopicStore(this.chatId, getChatStore().supergroupIdOf(this.chatId));
    this.store = store;
    this.bindStore();
    store.open(this.chatId);
    this.syncSkeletonPulse();
  }

  private bindStore(): void {
    const store = this.store;
    if (store === null || this.unsubscribeStore !== null) {
      return;
    }
    this.unsubscribeStore = store.subscribe(
      (rows: DirectMessagesTopicRow[], state: string, meta?: DirectMessagesLoadMeta): void => {
        this.allRows = rows;
        this.totalCount = rows.length;
        this.loadState = state;
        this.loadingMore = meta !== undefined ? meta.loadingMore : false;
        this.allLoaded = meta !== undefined ? meta.allLoaded : false;
        this.loadMoreError = meta !== undefined ? meta.loadMoreError : false;
        if (meta?.revoked === true) {
          this.clearPendingReturnAnchor();
          if (!this.destroyed && this.navStack !== undefined) {
            this.navStack.pop();
          }
          return;
        }
        this.syncVisibleRows();
        this.syncSkeletonPulse();
      });
  }

  private armClock(): void {
    if (this.nowTimer !== -1) {
      return;
    }
    this.nowSec = Math.floor(Date.now() / 1000);
    this.nowTimer = setInterval((): void => {
      if (this.destroyed || !this.pageVisible) {
        this.stopClock();
        return;
      }
      this.nowSec = Math.floor(Date.now() / 1000);
      if (this.visibleRows.length > 0) {
        this.syncVisibleRows();
      }
    }, CLOCK_INTERVAL_MS);
  }

  private stopClock(): void {
    if (this.nowTimer !== -1) {
      clearInterval(this.nowTimer);
      this.nowTimer = -1;
    }
  }

  private animMs(ms: number): number {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, ms);
  }

  private syncSkeletonPulse(): void {
    const shouldPulse: boolean =
      !this.destroyed &&
      this.pageVisible &&
      this.viewState() === 'initial_loading' &&
      this.animMs(SKELETON_PULSE_MS) > 0;
    if (!shouldPulse) {
      this.stopSkeletonPulse();
      return;
    }
    if (this.skeletonTimer !== -1) {
      return;
    }
    this.skeletonDim = false;
    this.skeletonTimer = setInterval((): void => {
      if (this.destroyed || !this.pageVisible || this.viewState() !== 'initial_loading') {
        this.stopSkeletonPulse();
        return;
      }
      this.skeletonDim = !this.skeletonDim;
    }, SKELETON_PULSE_MS);
  }

  private stopSkeletonPulse(): void {
    if (this.skeletonTimer !== -1) {
      clearInterval(this.skeletonTimer);
      this.skeletonTimer = -1;
    }
    if (this.skeletonDim) {
      this.skeletonDim = false;
    }
  }

  private onVisualContextChanged(): void {
    if (this.allRows.length > 0) {
      this.syncVisibleRows();
    }
  }

  private paneWidth(): number {
    return this.containerWidthVp > 0 ? this.containerWidthVp : this.screenWidthVp;
  }

  private sidePad(): number {
    return inboxHorizontalPadding(this.paneWidth());
  }

  private avatarSize(): number {
    return inboxAvatarSize(this.paneWidth());
  }

  private headerSideInset(): number {
    const rightWidth = this.searchOpen ? Math.max(44, this.cancelSlotWidth) : 44;
    return rightWidth + 8;
  }

  private pageBg(): string {
    return this.appDark ? '#111615' : '#FFFFFF';
  }

  private pillFill(): string {
    return this.appDark ? '#202926' : '#F0F4F2';
  }

  private glassBg(): string {
    return this.appDark ? '#AC28342F' : '#B5FFFFFF';
  }

  private glassBorder(): string {
    return this.appDark ? '#2EE7FFF4' : '#FFFFFFFF';
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private currentMeta(): InboxLoadMeta {
    return {
      state: this.loadState,
      loadingMore: this.loadingMore,
      allLoaded: this.allLoaded,
      loadMoreError: this.loadMoreError
    };
  }

  private viewState(): InboxViewState {
    return resolveInboxViewState(
      this.totalCount, this.visibleCount, this.currentMeta(), this.filter, this.query
    );
  }

  private tailState(): InboxTailState {
    return resolveInboxTailState(
      this.currentMeta(), this.searchOpen, this.filter, this.totalCount, this.visibleCount
    );
  }

  private edgeBlurBottomActive(): boolean {
    return this.pageVisible &&
      this.viewState() === 'list' &&
      edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom);
  }

  private rowSignature(row: DirectMessagesTopicRow): string {
    const timeText = row.lastMessageDate > 0 ? formatTime(row.lastMessageDate, this.nowSec) : '';
    return `${row.id}_${row.revision}_${row.avatarPath}_${row.unreadCount}_${row.isMarkedUnread ? 1 : 0}_` +
      `${row.lastMessageMediaKind}_${timeText}_${this.query}_${this.appDark ? 1 : 0}_` +
      `${this.appearanceEpoch}_${this.langEpoch}_${Math.round(this.paneWidth())}`;
  }

  private clearPendingReturnAnchor(): void {
    this.pendingReturnAnchor = false;
    this.pendingAnchorTargetId = 0;
  }

  private findVisibleIndexById(topicId: number): number {
    if (topicId === 0) {
      return -1;
    }
    for (let i = 0; i < this.visibleRows.length; i++) {
      if (this.visibleRows[i].id === topicId) {
        return i;
      }
    }
    return -1;
  }

  private tryConsumePendingAnchor(): void {
    if (!this.pageVisible || this.pendingAnchorTargetId === 0 || this.visibleRows.length === 0) {
      return;
    }
    const targetIdx: number = this.findVisibleIndexById(this.pendingAnchorTargetId);
    this.clearPendingReturnAnchor();
    if (targetIdx >= 0) {
      this.scheduleScrollTo(targetIdx, true);
    }
  }

  private syncVisibleRows(): void {
    const next: DirectMessagesTopicRow[] =
      filterDirectMessagesTopics(this.allRows, this.filter, this.query);
    this.visibleRows = next;
    this.visibleCount = next.length;
    const ids: string[] = [];
    const keys: string[] = [];
    for (let i = 0; i < next.length; i++) {
      const row = next[i];
      ids.push(`${row.id}`);
      keys.push(this.rowSignature(row));
    }
    this.rowsData.update(next, ids, keys);

    if (this.pendingReturnAnchor && this.openedTopicId !== 0) {
      const targetId: number = resolveReturnAnchorTopicId(
        this.preOpenVisibleIds, this.openedTopicId, next
      );
      if (targetId !== 0) {
        this.pendingAnchorTargetId = targetId;
        this.tryConsumePendingAnchor();
      }
    }
  }

  private scheduleScrollTo(index: number, isAnchorRestore: boolean = false): void {
    if (this.anchorTimer !== -1) {
      clearTimeout(this.anchorTimer);
    }
    if (isAnchorRestore) {
      this.programmaticScrollInFlight = true;
    }
    this.anchorTimer = setTimeout((): void => {
      this.anchorTimer = -1;
      if (this.destroyed || !this.pageVisible || this.visibleRows.length === 0) {
        this.programmaticScrollInFlight = false;
        return;
      }
      const clamped: number = Math.max(0, Math.min(this.visibleRows.length - 1, index));
      try {
        this.listScroller.scrollToIndex(clamped, false, ScrollAlign.AUTO);
      } catch (_e) {}
      if (isAnchorRestore) {
        if (this.scrollResetTimer !== -1) {
          clearTimeout(this.scrollResetTimer);
        }
        this.scrollResetTimer = setTimeout((): void => {
          this.scrollResetTimer = -1;
          if (!this.destroyed) {
            this.programmaticScrollInFlight = false;
          }
        }, 120);
      }
    }, 0);
  }

  private visibleTopicIds(): number[] {
    const result: number[] = [];
    if (this.visibleRows.length === 0) {
      return result;
    }
    const start = Math.max(0, this.visibleStartIndex);
    const end = Math.min(this.visibleRows.length - 1, Math.max(start, this.visibleEndIndex));
    for (let i = start; i <= end; i++) {
      result.push(this.visibleRows[i].id);
    }
    return result;
  }

  private requestSearchFocus(): void {
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
    }
    this.focusTimer = setTimeout((): void => {
      this.focusTimer = -1;
      if (this.destroyed || !this.searchOpen) {
        return;
      }
      try {
        this.getUIContext().getFocusController().requestFocus(SEARCH_INPUT_ID);
      } catch (_e) {}
    }, 40);
  }

  private clearSearchFocus(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_e) {}
  }

  private enterSearch(): void {
    if (this.searchOpen) {
      this.requestSearchFocus();
      return;
    }
    this.clearPendingReturnAnchor();
    this.savedBrowseIndex = Math.max(0, this.visibleStartIndex);
    const duration = this.animMs(240);
    if (duration > 0) {
      this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.88) }, (): void => {
        this.searchOpen = true;
      });
    } else {
      this.searchOpen = true;
    }
    this.syncVisibleRows();
    this.requestSearchFocus();
  }

  private clearQuery(): void {
    this.clearPendingReturnAnchor();
    this.query = '';
    this.syncVisibleRows();
    this.scheduleScrollTo(0);
    this.requestSearchFocus();
  }

  private exitSearch(): void {
    if (!this.searchOpen) {
      return;
    }
    this.clearPendingReturnAnchor();
    this.clearSearchFocus();
    const restoreIndex = this.savedBrowseIndex;
    const duration = this.animMs(220);
    if (duration > 0) {
      this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.88) }, (): void => {
        this.searchOpen = false;
        this.query = '';
      });
    } else {
      this.searchOpen = false;
      this.query = '';
    }
    this.syncVisibleRows();
    this.scheduleScrollTo(restoreIndex);
  }

  private selectFilter(next: InboxFilterMode): void {
    if (this.filter === next) {
      return;
    }
    this.clearPendingReturnAnchor();
    const duration = this.animMs(260);
    if (duration > 0) {
      this.getUIContext().animateTo({ curve: curves.interpolatingSpring(0, 1, 320, 32) }, (): void => {
        this.filter = next;
      });
    } else {
      this.filter = next;
    }
    this.savedBrowseIndex = 0;
    this.syncVisibleRows();
    this.scheduleScrollTo(0);
  }

  private goBack(): void {
    if (this.searchOpen) {
      this.exitSearch();
      return;
    }
    if (this.navStack === undefined) {
      logE('DirectMessagesTopicsPage.goBack: navStack missing, back ignored');
      return;
    }
    this.navStack.pop();
  }

  private openTopic(row: DirectMessagesTopicRow): void {
    this.preOpenVisibleIds = this.visibleRows.map((item: DirectMessagesTopicRow): number => item.id);
    this.openedTopicId = row.id;
    this.pendingReturnAnchor = true;
    this.pendingAnchorTargetId = 0;
    const params: Record<string, Object> = {
      'chatId': this.chatId,
      'directMessagesTopicId': row.id,
      'topicName': row.title
    };
    navigateToChat(params, 'content').catch(logChatNavFailure);
  }

  private rowA11y(row: DirectMessagesTopicRow): string {
    const timeText = row.lastMessageDate > 0 ? formatTime(row.lastMessageDate, this.nowSec) : '';
    return inboxRowAccessibilitySummary(
      row.title,
      row.lastMessageText,
      str('ft_no_messages'),
      timeText,
      row.unreadCount,
      row.isMarkedUnread,
      str('dm_inbox_a11y_unread_count', `${row.unreadCount}`),
      str('dm_inbox_a11y_marked_unread')
    );
  }

  private indicatorOffsetX(): number {
    if (this.filter === 'unread') {
      return this.tabUnreadX + Math.max(0, (this.tabUnreadW - INDICATOR_WIDTH_VP) / 2);
    }
    return this.tabAllX + Math.max(0, (this.tabAllW - INDICATOR_WIDTH_VP) / 2);
  }

  private shouldShowControls(): boolean {
    return this.totalCount > 0 && this.loadState !== 'loading' && this.loadState !== 'error';
  }

  @Builder
  private glassCircleButton(
    symbol: Resource,
    symbolSize: number,
    pressed: boolean,
    a11yText: string,
    onPressed: (down: boolean) => void,
    onTap: () => void
  ) {
    Stack() {
      NativeGlassHost({
        effectsEnabled: systemMaterialState.chatEnabled,
        hostWidth: 44,
        hostHeight: 44,
        hostRadius: 22,
        dark: this.appDark,
        surface: 'control'
      });
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(symbol)
          .fontSize(symbolSize)
          .fontColor([COLOR_TEXT_PRIMARY]);
      }
      .width(44)
      .height(44)
      .backgroundColor(this.glassBg())
      .border({ width: 0.7, color: this.glassBorder() })
      .borderRadius(22)
      .stateEffect(false)
      .accessibilityText(a11yText)
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          onPressed(true);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          onPressed(false);
        }
      })
      .onClick((): void => { onTap(); });
    }
    .width(44)
    .height(44)
    .opacity(pressed ? 0.78 : 1)
    .scale({ x: pressed ? 0.94 : 1, y: pressed ? 0.94 : 1 })
    .animation({
      duration: this.animMs(130),
      curve: Curve.EaseOut
    });
  }

  @Builder
  private headerBar() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 1 }) {
        Text($r('app.string.dm_inbox_title'))
          .fontSize(19)
          .lineHeight(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxFontScale(1.35)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.title !== '') {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.speaker_wave_2'))
              .fontSize(12.5)
              .fontColor([$r('app.color.home_meta_text')])
              .flexShrink(0);
            Text(this.title)
              .fontSize(12.5)
              .lineHeight(18)
              .fontColor($r('app.color.home_meta_text'))
              .maxFontScale(1.35)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center);
        }
      }
      .width('100%')
      .padding({ left: this.headerSideInset(), right: this.headerSideInset() })
      .alignItems(HorizontalAlign.Center)
      .justifyContent(FlexAlign.Center);

      Row() {
        this.glassCircleButton(
          $r('sys.symbol.chevron_left'),
          24,
          this.backPressed,
          this.searchOpen ? str('dm_inbox_a11y_exit_search') : str('back'),
          (down: boolean): void => { this.backPressed = down; },
          (): void => { this.goBack(); }
        );

        if (this.searchOpen) {
          Row() {
            Text($r('app.string.cancel'))
              .fontSize(15.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent())
              .maxFontScale(1.3)
              .maxLines(1);
          }
          .constraintSize({ minWidth: 44, minHeight: 44 })
          .padding({ left: 4, right: 4 })
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onAreaChange((_old: Area, area: Area): void => {
            const w: number = Number(area.width);
            if (w > 0 && Math.abs(w - this.cancelSlotWidth) > 0.5) {
              this.cancelSlotWidth = w;
            }
          })
          .onClick((): void => { this.exitSearch(); });
        } else if (this.shouldShowControls()) {
          this.glassCircleButton(
            $r('sys.symbol.magnifyingglass'),
            20,
            this.searchPressed,
            str('dm_inbox_a11y_search'),
            (down: boolean): void => { this.searchPressed = down; },
            (): void => { this.enterSearch(); }
          );
        } else {
          Row().width(44).height(44);
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center);
    }
    .width('100%')
    .constraintSize({ minHeight: 62 })
    .padding({
      left: this.paneWidth() < 360 ? 12 : 18,
      right: this.paneWidth() < 360 ? 12 : 18,
      top: this.topSafe + 6,
      bottom: 9
    });
  }

  @Builder
  private searchBar() {
    Row({ space: 9 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(18)
        .fontColor([$r('app.color.home_meta_text')])
        .flexShrink(0);
      TextInput({ placeholder: $r('app.string.dm_inbox_search_placeholder'), text: this.query })
        .id(SEARCH_INPUT_ID)
        .layoutWeight(1)
        .height('100%')
        .padding({ left: 0, right: 0 })
        .backgroundColor(Color.Transparent)
        .fontSize(16)
        .fontColor(COLOR_TEXT_PRIMARY)
        .placeholderColor($r('app.color.home_meta_text'))
        .caretColor(this.accent())
        .enterKeyType(EnterKeyType.Search)
        .onChange((value: string): void => {
          if (value !== this.query) {
            this.clearPendingReturnAnchor();
            this.query = value;
            this.syncVisibleRows();
            this.scheduleScrollTo(0);
          }
        })
        .onSubmit((): void => { this.clearSearchFocus(); });
      if (this.query !== '') {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(18)
            .fontColor([$r('app.color.home_meta_text')]);
        }
        .width(36)
        .height(36)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .accessibilityText($r('app.string.dm_inbox_a11y_clear'))
        .onClick((): void => { this.clearQuery(); });
      }
    }
    .width('100%')
    .height(44)
    .padding({ left: 14, right: 6 })
    .borderRadius(22)
    .backgroundColor(this.pillFill())
    .alignItems(VerticalAlign.Center)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: -8 }))
      .animation({ curve: curves.springMotion(0.32, 0.88) }));
  }

  @Builder
  private filterTabs() {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Row({ space: 24 }) {
          Row() {
            Text($r('app.string.dm_inbox_tab_all'))
              .fontSize(this.filter === 'all' ? 19 : 17)
              .fontWeight(this.filter === 'all' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.filter === 'all' ? COLOR_TEXT_PRIMARY : $r('app.color.home_meta_text'))
              .maxFontScale(1.3)
              .maxLines(1);
          }
          .constraintSize({ minWidth: 44, minHeight: 45 })
          .justifyContent(FlexAlign.Start)
          .alignItems(VerticalAlign.Center)
          .accessibilitySelected(this.filter === 'all')
          .onAreaChange((_old: Area, area: Area): void => {
            const x: number = Number(area.position.x);
            const w: number = Number(area.width);
            if (w > 0 && (Math.abs(x - this.tabAllX) > 0.5 || Math.abs(w - this.tabAllW) > 0.5)) {
              this.tabAllX = x;
              this.tabAllW = w;
            }
          })
          .onClick((): void => { this.selectFilter('all'); });

          Row() {
            Text($r('app.string.dm_inbox_tab_unread'))
              .fontSize(this.filter === 'unread' ? 19 : 17)
              .fontWeight(this.filter === 'unread' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.filter === 'unread' ? COLOR_TEXT_PRIMARY : $r('app.color.home_meta_text'))
              .maxFontScale(1.3)
              .maxLines(1);
          }
          .constraintSize({ minWidth: 44, minHeight: 45 })
          .justifyContent(FlexAlign.Start)
          .alignItems(VerticalAlign.Center)
          .accessibilitySelected(this.filter === 'unread')
          .onAreaChange((_old: Area, area: Area): void => {
            const x: number = Number(area.position.x);
            const w: number = Number(area.width);
            if (w > 0 && (Math.abs(x - this.tabUnreadX) > 0.5 || Math.abs(w - this.tabUnreadW) > 0.5)) {
              this.tabUnreadX = x;
              this.tabUnreadW = w;
            }
          })
          .onClick((): void => { this.selectFilter('unread'); });
        }
        .alignItems(VerticalAlign.Center);

        Row()
          .width(INDICATOR_WIDTH_VP)
          .height(3)
          .borderRadius(1.5)
          .backgroundColor(COLOR_TEXT_PRIMARY)
          .translate({ x: this.indicatorOffsetX() })
          .animation({
            duration: this.animMs(260),
            curve: curves.interpolatingSpring(0, 1, 320, 32)
          });
      }
      .height(47);

      if (this.filter === 'unread' && !this.searchOpen && !this.allLoaded) {
        Text($r('app.string.dm_inbox_unread_hint_loaded'))
          .fontSize(12)
          .lineHeight(16)
          .fontColor($r('app.color.home_meta_text'))
          .textAlign(TextAlign.End)
          .maxFontScale(1.2)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1);
      } else {
        Blank();
      }
    }
    .width('100%')
    .height(47)
    .padding({ left: this.sidePad(), right: this.sidePad() })
    .alignItems(VerticalAlign.Center)
    .accessibilityText($r('app.string.dm_inbox_a11y_filter_group'));
  }

  @Builder
  private skeletonList() {
    Column() {
      ForEach(SKELETON_WIDTHS, (pct: number, index: number) => {
        Row({ space: 13 }) {
          Row()
            .width(this.avatarSize())
            .height(this.avatarSize())
            .borderRadius(this.avatarSize() / 3)
            .backgroundColor(this.pillFill());
          Column({ space: 10 }) {
            Row()
              .width(`${pct - 30}%`)
              .height(12)
              .borderRadius(6)
              .backgroundColor(this.pillFill());
            Row()
              .width(`${pct}%`)
              .height(12)
              .borderRadius(6)
              .backgroundColor(this.pillFill());
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .constraintSize({ minHeight: 72 })
        .padding({ left: this.sidePad(), right: this.sidePad(), top: 10, bottom: 10 })
        .alignItems(VerticalAlign.Center);
      }, (pct: number, index: number): string => `sk_${index}_${pct}`);
    }
    .width('100%')
    .height('100%')
    .opacity(this.skeletonDim ? 0.46 : 1)
    .animation({
      duration: this.animMs(SKELETON_PULSE_MS),
      curve: Curve.EaseInOut
    })
    .accessibilityText($r('app.string.dm_inbox_a11y_loading'));
  }

  @Builder
  private stateCard(
    symbol: Resource,
    title: ResourceStr,
    detail: ResourceStr,
    isError: boolean,
    primaryLabel: ResourceStr,
    primaryAction: () => void,
    secondaryLabel: ResourceStr,
    secondaryAction: () => void,
    showPrimaryChevron: boolean
  ) {
    Scroll() {
      Column({ space: 10 }) {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width(84)
            .height(84)
            .borderRadius(42)
            .backgroundColor(isError
              ? '#18E64646'
              : (this.appDark ? '#1A3930' : '#E4F5EE'));
          SymbolGlyph(symbol)
            .fontSize(34)
            .fontColor([isError ? '#E64646' : this.accent()]);
        }
        .margin({ bottom: 6 });

        Text(title)
          .fontSize(18.5)
          .lineHeight(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .textAlign(TextAlign.Center);

        Text(detail)
          .fontSize(14)
          .lineHeight(22)
          .fontColor($r('app.color.home_meta_text'))
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: 260 });

        if (primaryLabel !== '') {
          Row({ space: 6 }) {
            if (showPrimaryChevron) {
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(16)
                .fontColor([COLOR_ON_PRIMARY]);
            }
            Text(primaryLabel)
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_ON_PRIMARY)
              .maxLines(1);
          }
          .constraintSize({ minHeight: 44 })
          .padding({ left: 24, right: 24 })
          .borderRadius(22)
          .backgroundColor(this.accent())
          .margin({ top: 14 })
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { primaryAction(); });
        }

        if (secondaryLabel !== '') {
          Row() {
            Text(secondaryLabel)
              .fontSize(13.5)
              .fontColor($r('app.color.home_meta_text'))
              .maxLines(1);
          }
          .constraintSize({ minHeight: 44 })
          .padding({ left: 16, right: 16 })
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { secondaryAction(); });
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .padding({ left: 30, right: 30, top: 20, bottom: this.bottomSafe + 72 })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
        .animation({ duration: this.animMs(180), curve: Curve.EaseOut }));
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off);
  }

  @Builder
  private tailFooter() {
    if (this.tailState() === 'more_error') {
      ListItem() {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(16)
            .fontColor([$r('app.color.home_meta_text')]);
          Text($r('app.string.dm_inbox_more_failed'))
            .fontSize(13.5)
            .fontColor($r('app.color.home_meta_text'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Row() {
            Text($r('app.string.settings_retry'))
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent());
          }
          .constraintSize({ minHeight: 44 })
          .padding({ left: 8, right: 4 })
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.store?.loadMore(); });
        }
        .width('100%')
        .padding({ left: 14, right: 10 })
        .margin({ top: 12, bottom: 4 })
        .borderRadius(14)
        .backgroundColor(this.pillFill())
        .alignItems(VerticalAlign.Center);
      }
      .padding({ left: this.sidePad(), right: this.sidePad() });
    } else if (this.tailState() === 'more_loading') {
      ListItem() {
        Row() {
          Row({ space: 8 }) {
            LoadingProgress().width(16).height(16).color(this.accent());
            Text($r('app.string.dm_inbox_loading_more'))
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent());
          }
          .constraintSize({ minHeight: 44 })
          .padding({ left: 20, right: 20 })
          .borderRadius(22)
          .backgroundColor(this.pillFill())
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center);
        }
        .width('100%')
        .padding({ top: 12, bottom: 4 })
        .justifyContent(FlexAlign.Center);
      };
    } else if (this.tailState() === 'more_button') {
      ListItem() {
        Row() {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(16)
              .fontColor([this.accent()]);
            Text($r('app.string.dm_inbox_load_more'))
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent());
          }
          .constraintSize({ minHeight: 44 })
          .padding({ left: 20, right: 20 })
          .borderRadius(22)
          .backgroundColor(this.pillFill())
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.store?.loadMore(); });
        }
        .width('100%')
        .padding({ top: 12, bottom: 4 })
        .justifyContent(FlexAlign.Center);
      };
    } else if (this.tailState() === 'end_reached') {
      ListItem() {
        Text($r('app.string.dm_inbox_end_reached'))
          .fontSize(12.5)
          .fontColor($r('app.color.home_meta_text'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ top: 24, bottom: 12 });
      };
    }
  }

  @Builder
  private bodyContent() {
    if (this.viewState() === 'initial_loading') {
      this.skeletonList();
    } else if (this.viewState() === 'initial_error') {
      this.stateCard(
        $r('sys.symbol.exclamationmark_circle'),
        $r('app.string.dm_inbox_error_title'),
        $r('app.string.dm_inbox_error_detail'),
        true,
        $r('app.string.dm_inbox_reload'),
        (): void => { this.store?.retryInitial(); },
        '',
        (): void => {},
        false
      );
    } else if (this.viewState() === 'empty_can_more') {
      this.stateCard(
        $r('sys.symbol.envelope'),
        $r('app.string.dm_inbox_empty_title'),
        $r('app.string.dm_inbox_empty_detail'),
        false,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.dm_inbox_load_more'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        '',
        (): void => {},
        !this.loadingMore
      );
    } else if (this.viewState() === 'empty_more_error') {
      this.stateCard(
        $r('sys.symbol.exclamationmark_circle'),
        $r('app.string.dm_inbox_more_failed'),
        $r('app.string.dm_inbox_error_detail'),
        true,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.settings_retry'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        '',
        (): void => {},
        false
      );
    } else if (this.viewState() === 'empty_inbox') {
      this.stateCard(
        $r('sys.symbol.envelope'),
        $r('app.string.dm_inbox_empty_title'),
        $r('app.string.dm_inbox_empty_detail'),
        false,
        '',
        (): void => {},
        '',
        (): void => {},
        false
      );
    } else if (this.viewState() === 'empty_search_can_more') {
      this.stateCard(
        $r('sys.symbol.magnifyingglass'),
        $r('app.string.dm_inbox_search_partial_title'),
        $r('app.string.dm_inbox_search_partial_detail'),
        false,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.dm_inbox_load_more'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        $r('app.string.dm_inbox_clear_search'),
        (): void => { this.clearQuery(); },
        !this.loadingMore
      );
    } else if (this.viewState() === 'empty_search_more_error') {
      this.stateCard(
        $r('sys.symbol.magnifyingglass'),
        $r('app.string.dm_inbox_more_failed'),
        $r('app.string.dm_inbox_search_partial_detail'),
        true,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.settings_retry'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        $r('app.string.dm_inbox_clear_search'),
        (): void => { this.clearQuery(); },
        false
      );
    } else if (this.viewState() === 'empty_search_done') {
      this.stateCard(
        $r('sys.symbol.magnifyingglass'),
        $r('app.string.dm_inbox_search_empty_title'),
        $r('app.string.dm_inbox_search_empty_detail'),
        false,
        $r('app.string.dm_inbox_clear_search'),
        (): void => { this.clearQuery(); },
        '',
        (): void => {},
        false
      );
    } else if (this.viewState() === 'empty_unread_can_more') {
      this.stateCard(
        $r('sys.symbol.checkmark_circle'),
        $r('app.string.dm_inbox_unread_partial_title'),
        $r('app.string.dm_inbox_unread_partial_detail'),
        false,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.dm_inbox_load_more'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        $r('app.string.dm_inbox_view_all'),
        (): void => { this.selectFilter('all'); },
        !this.loadingMore
      );
    } else if (this.viewState() === 'empty_unread_more_error') {
      this.stateCard(
        $r('sys.symbol.checkmark_circle'),
        $r('app.string.dm_inbox_more_failed'),
        $r('app.string.dm_inbox_unread_partial_detail'),
        true,
        this.loadingMore ? $r('app.string.dm_inbox_loading_more') : $r('app.string.settings_retry'),
        (): void => {
          if (!this.loadingMore) {
            this.store?.loadMore();
          }
        },
        $r('app.string.dm_inbox_view_all'),
        (): void => { this.selectFilter('all'); },
        false
      );
    } else if (this.viewState() === 'empty_unread_done') {
      this.stateCard(
        $r('sys.symbol.checkmark_circle'),
        $r('app.string.dm_inbox_unread_empty_title'),
        $r('app.string.dm_inbox_unread_empty_detail'),
        false,
        $r('app.string.dm_inbox_view_all'),
        (): void => { this.selectFilter('all'); },
        '',
        (): void => {},
        false
      );
    } else {
      List({ scroller: this.listScroller }) {
        LazyForEach(this.rowsData, (row: DirectMessagesTopicRow, index: number) => {
          ListItem() {
            DirectMessagesTopicRowView({
              senderId: row.senderId,
              title: row.title,
              initials: row.initials,
              avatarPath: row.avatarPath,
              previewText: row.lastMessageText,
              mediaKind: row.lastMessageMediaKind,
              timeText: row.lastMessageDate > 0 ? formatTime(row.lastMessageDate, this.nowSec) : '',
              unreadCount: row.unreadCount,
              isMarkedUnread: row.isMarkedUnread,
              query: this.query,
              avatarSize: this.avatarSize(),
              sidePadding: this.sidePad(),
              paneWidthVp: this.paneWidth(),
              appDark: this.appDark,
              appearanceEpoch: this.appearanceEpoch
            });
          }
          .accessibilityText(this.rowA11y(row))
          .onClick((): void => { this.openTopic(row); });
        }, (row: DirectMessagesTopicRow, index: number): string =>
          guardKey(this.rowsData.keyTableId, index, this.rowSignature(row)));

        this.tailFooter();
      }
      .width('100%')
      .height('100%')
      .cachedCount(6)
      .scrollBar(BarState.Off)
      .padding({ top: this.searchOpen ? 0 : 4, bottom: this.bottomSafe + 28 })
      .onScrollIndex((start: number, end: number): void => {
        this.visibleStartIndex = start;
        this.visibleEndIndex = end;
      })
      .onScrollStart((): void => {
        if (!this.programmaticScrollInFlight && (this.pendingReturnAnchor || this.pendingAnchorTargetId !== 0)) {
          this.clearPendingReturnAnchor();
        }
      })
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Move && (this.pendingReturnAnchor || this.pendingAnchorTargetId !== 0)) {
          this.clearPendingReturnAnchor();
        }
      })
      .onReachEnd((): void => {
        if (!this.searchOpen && this.filter === 'all' && !this.loadMoreError) {
          this.store?.loadMore();
        }
      });
    }
  }

  build() {
    HdsNavDestination() {
      Column() {
        this.headerBar();

        if (this.searchOpen && this.loadState !== 'loading' && this.loadState !== 'error') {
          Column() {
            this.searchBar();
          }
          .width('100%')
          .padding({
            left: Math.max(this.paneWidth() < 360 ? 12 : 19, this.sidePad() - 3),
            right: Math.max(this.paneWidth() < 360 ? 12 : 19, this.sidePad() - 3),
            top: 2,
            bottom: 6
          });
        }

        if (this.shouldShowControls()) {
          this.filterTabs();
        }

        if (this.searchOpen && this.loadState !== 'loading' && this.loadState !== 'error') {
          Text(this.allLoaded
            ? $r('app.string.dm_inbox_search_hint_all')
            : $r('app.string.dm_inbox_search_hint_loaded'))
            .fontSize(12.5)
            .lineHeight(18)
            .fontColor($r('app.color.home_meta_text'))
            .width('100%')
            .padding({ left: this.sidePad(), right: this.sidePad(), top: 4, bottom: 8 });
        }

        Stack() {
          this.bodyContent();
        }
        .width('100%')
        .layoutWeight(1)
        .onAreaChange((_old: Area, area: Area): void => {
          const h: number = Number(area.height);
          if (h > 0 && Math.abs(h - this.scrollViewH) > 0.5) {
            this.scrollViewH = h;
          }
        })
        .attributeModifier(this.edgeBlur.bind(
          edgeBlurRadiusOf(this.edgeBlurBottomActive()),
          this.scrollViewH,
          false,
          this.edgeBlurBottomActive()
        ));
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.pageBg())
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .onAreaChange((_old: Area, area: Area): void => {
        const w: number = Number(area.width);
        if (w > 0 && Math.abs(w - this.containerWidthVp) > 0.5) {
          this.containerWidthVp = w;
          this.onVisualContextChanged();
        }
      });
    }
    .hideTitleBar(true)
    .onBackPressed((): boolean => {
      if (collapseFloatingVideo()) {
        return true;
      }
      if (this.searchOpen) {
        this.exitSearch();
        return true;
      }
      return false;
    })
    .onReady((context: NavDestinationContext): void => {
      this.navStack = context.pathStack;
      this.navParams = context.pathInfo.param as Record<string, Object> | undefined;
      this.applyRouteParams();
    })
    .onWillShow((): void => {
      markChatDestShown(this.chatDestToken);
      this.pageVisible = true;
      this.syncSkeletonPulse();
    })
    .onShown((): void => {
      markChatDestShown(this.chatDestToken);
      this.pageVisible = true;
      if (this.chatId !== 0) {
        showNoticeListScope(this.chatDestToken, getActiveTdAccountSlot(), this.chatId, 'directInbox');
      }
      this.nowSec = Math.floor(Date.now() / 1000);
      this.armClock();
      this.bindStore();
      if (this.visibleRows.length > 0) {
        this.syncVisibleRows();
      }
      this.tryConsumePendingAnchor();
      if (this.allRows.length === 0) {
        this.store?.open(this.chatId);
      } else {
        const seq: number = ++this.returnRefreshSeq;
        const openedId: number = this.openedTopicId;
        this.store?.refreshVisible(openedId, this.visibleTopicIds()).then((): void => {
          if (this.destroyed || seq !== this.returnRefreshSeq) {
            return;
          }
          if (this.pendingReturnAnchor && this.pendingAnchorTargetId === 0 &&
            this.findVisibleIndexById(openedId) >= 0) {
            this.clearPendingReturnAnchor();
          }
        }).catch((): void => {});
      }
      this.syncSkeletonPulse();
    })
    .onHidden((): void => {
      this.pageVisible = false;
      hideNoticeListScope(this.chatDestToken);
      this.stopClock();
      this.stopSkeletonPulse();
      markChatDestHidden(this.chatDestToken, false);
    })
    .width('100%')
    .height('100%');
  }
}
