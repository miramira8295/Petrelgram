import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  GroupAdminSnapshot, InviteLinkCreatorCount, InviteLinkRow, JoinRequestRow,
  getInviteLinkCounts, getInviteLinksPage, getJoinRequestsPage, loadGroupAdminSnapshot,
  processAllJoinRequests, processJoinRequest
} from '../../store/ChatAdminApi';
import { getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { guardKey } from '../../util/keyGuard';
import { logE } from '../../util/log';
import { navigateToProfile } from '../../util/profileNav';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaPageHeader, GaStatusNotice,
  gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaRelativeTime, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface JoinRequestsParam {
  chatId?: number;
  inviteLink?: string;
  inviteLinkName?: string;
}

interface JoinRequestDisplayItem {
  userId: number;
  date: number;
  bio: string;
  name: string;
  avatarPath: string;
  busy: boolean;
}

@Builder
export function GroupJoinRequestsPageBuilder(): void {
  GroupJoinRequestsPage();
}

@Component
export struct GroupJoinRequestsPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private loadError: string = '';
  @State private requests: JoinRequestRow[] = [];
  @State private totalCount: number = 0;
  @State private hasMore: boolean = false;
  @State private loadingMore: boolean = false;
  @State private busyIds: Set<number> = new Set();
  @State private sourceLink: string = '';
  @State private sourceName: string = '';
  @State private inviteLinks: InviteLinkRow[] = [];
  @State private loadingLinks: boolean = false;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = ''; // batch | rejectOne | sourcePicker
  @State private pendingRejectUserId: number = 0;
  @State private pendingRejectName: string = '';
  @State private pendingRejectAvatar: string = '';
  @State private isChannel: boolean = false;
  @State private batchApprove: boolean = true;
  @State private batchBusy: boolean = false;
  @State private userEpoch: number = 0;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private loadSeq: number = 0;
  private unsubUsers: (() => void) | null = null;
  private requestsData: KeyedListDataSource<JoinRequestDisplayItem> =
    new KeyedListDataSource<JoinRequestDisplayItem>('ga-join-requests');

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) {
        this.userEpoch++;
        this.syncData();
      }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadSeq++;
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as JoinRequestsParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) {
      return;
    }
    this.chatId = param?.chatId ?? 0;
    this.sourceLink = param?.inviteLink ?? '';
    this.sourceName = param?.inviteLinkName ?? '';
    this.initialized = true;
    this.reload();
    this.loadSourceLinks();
  }

  private async loadSourceLinks(): Promise<void> {
    if (this.chatId === 0) { return; }
    this.loadingLinks = true;
    try {
      const snap: GroupAdminSnapshot = await loadGroupAdminSnapshot(this.chatId);
      if (!this.active) { return; }
      this.isChannel = snap.chatKind === 'channel';
      const counts: InviteLinkCreatorCount[] = await getInviteLinkCounts(this.chatId).catch((): InviteLinkCreatorCount[] => []);
      if (!this.active) { return; }
      const creatorIds: number[] = [];
      for (const c of counts) {
        if (c.userId > 0 && creatorIds.indexOf(c.userId) < 0) {
          creatorIds.push(c.userId);
        }
      }
      if (creatorIds.length === 0 && snap.selfUserId > 0) {
        creatorIds.push(snap.selfUserId);
      }
      const allLinks: InviteLinkRow[] = [];
      const seenLinks = new Set<string>();
      for (const cid of creatorIds) {
        let offsetDate: number = 0;
        let offsetLink: string = '';
        for (let pageIdx = 0; pageIdx < 10; pageIdx++) {
          const page = await getInviteLinksPage(this.chatId, cid, false, offsetDate, offsetLink, 50)
            .catch(() => null);
          if (!this.active) { return; }
          if (page === null || page.links.length === 0) { break; }
          let added = 0;
          for (const link of page.links) {
            if (!seenLinks.has(link.link)) {
              seenLinks.add(link.link);
              allLinks.push(link);
              added++;
            }
          }
          if (!page.hasMore || added === 0) { break; }
          const last = page.links[page.links.length - 1];
          offsetDate = last.date;
          offsetLink = last.link;
        }
      }
      if (this.active) {
        this.inviteLinks = allLinks;
      }
    } finally {
      if (this.active) {
        this.loadingLinks = false;
      }
    }
  }

  private reload(): void {
    if (this.chatId === 0) {
      this.loadState = 'error';
      this.loadError = str('load_failed');
      return;
    }
    const seq = ++this.loadSeq;
    this.loadingMore = false;
    this.hasMore = false;
    this.loadState = 'loading';
    this.loadError = '';
    getJoinRequestsPage(this.chatId, this.sourceLink, '', 0, 0, 50).then((page): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.requests = page.requests;
      this.totalCount = page.totalCount;
      this.hasMore = page.hasMore;
      for (const r of page.requests) { getUserStore().ensure(r.userId); }
      this.syncData();
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      logE(`GroupJoinRequestsPage.reload failed: ${err.message}`);
      this.loadState = 'error';
      this.loadError = gaErrorText(err.message, str('ga_requests_load_failed'));
    });
  }

  private loadMore(): void {
    if (!this.hasMore || this.loadingMore || this.requests.length === 0) { return; }
    const last = this.requests[this.requests.length - 1];
    const seq = this.loadSeq;
    this.loadingMore = true;
    getJoinRequestsPage(this.chatId, this.sourceLink, '', last.date, last.userId, 50).then((page): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.loadingMore = false;
      const seen = new Set<number>(this.requests.map((r: JoinRequestRow): number => r.userId));
      const appended = page.requests.filter((r: JoinRequestRow): boolean => !seen.has(r.userId));
      this.requests = this.requests.concat(appended);
      this.hasMore = page.hasMore && appended.length > 0;
      for (const r of appended) { getUserStore().ensure(r.userId); }
      this.syncData();
    }).catch((): void => {
      if (this.active && seq === this.loadSeq) { this.loadingMore = false; }
    });
  }

  private syncData(): void {
    const items: JoinRequestDisplayItem[] = this.requests.map((r: JoinRequestRow): JoinRequestDisplayItem => ({
      userId: r.userId,
      date: r.date,
      bio: r.bio,
      name: getUserStore().displayName(r.userId) || str('ga_user_id', r.userId),
      avatarPath: getUserStore().avatarPath(r.userId),
      busy: this.busyIds.has(r.userId)
    }));
    this.requestsData.update(
      items,
      items.map((i: JoinRequestDisplayItem): string => `${i.userId}`),
      items.map((i: JoinRequestDisplayItem): string => `${i.userId}_${i.name}_${i.avatarPath}_${i.busy ? 1 : 0}`)
    );
  }

  private requestReject(userId: number): void {
    if (this.batchBusy || this.busyIds.has(userId)) { return; }
    this.pendingRejectUserId = userId;
    this.pendingRejectName = getUserStore().displayName(userId) || str('ga_user_id', userId);
    this.pendingRejectAvatar = getUserStore().avatarPath(userId);
    this.sheetKind = 'rejectOne';
    this.sheetOpen = true;
  }

  private decide(userId: number, approve: boolean): void {
    if (this.batchBusy || this.busyIds.has(userId)) { return; }
    const seq: number = this.loadSeq;
    const nextBusy = new Set<number>(this.busyIds);
    nextBusy.add(userId);
    this.busyIds = nextBusy;
    this.syncData();
    processJoinRequest(this.chatId, userId, approve).then((): void => {
      if (!this.active) { return; }
      const cleared = new Set<number>(this.busyIds);
      cleared.delete(userId);
      this.busyIds = cleared;
      if (seq !== this.loadSeq) { return; }
      this.getUIContext().animateTo({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 200),
        curve: Curve.EaseOut
      }, (): void => {
        this.requests = this.requests.filter((r: JoinRequestRow): boolean => r.userId !== userId);
        this.totalCount = Math.max(0, this.totalCount - 1);
        this.syncData();
      });
      showToast(approve ? str('ga_approved') : str('ga_declined'), 1400);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      const cleared = new Set<number>(this.busyIds);
      cleared.delete(userId);
      this.busyIds = cleared;
      this.syncData();
      showToast(gaErrorText(err.message, str('ga_handle_failed')), 1800);
    });
  }

  private openSourcePicker(): void {
    this.sheetKind = 'sourcePicker';
    this.sheetOpen = true;
  }

  private selectSource(link: string, name: string): void {
    this.sheetOpen = false;
    if (link === this.sourceLink) { return; }
    this.sourceLink = link;
    this.sourceName = name;
    this.reload();
  }

  private linkDisplayLabel(row: InviteLinkRow): string {
    return row.name !== '' ? row.name : (row.isPrimary ? str('ga_primary_link') : row.link);
  }

  private runBatch(): void {
    if (this.batchBusy) { return; }
    this.batchBusy = true;
    processAllJoinRequests(this.chatId, this.sourceLink, this.batchApprove).then((): void => {
      if (!this.active) { return; }
      this.batchBusy = false;
      this.sheetOpen = false;
      showToast(this.batchApprove ? str('ga_batch_approved_done') : str('ga_batch_declined_done'), 1600);
      this.reload();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.batchBusy = false;
      showToast(gaErrorText(err.message, str('ga_handle_failed')), 1800);
    });
  }

  private batchMessage(): string {
    const countText = String(this.totalCount > 0 ? this.totalCount : this.requests.length);
    const base = this.batchApprove
      ? str('ga_approve_all_hint', countText)
      : str('ga_decline_all_hint', countText);
    const scope = this.sourceName !== ''
      ? str('ga_batch_scope_link', this.sourceName)
      : str('ga_batch_scope_all');
    return `${base}\n${scope}`;
  }

  @Builder
  private activeSheet() {
    if (this.sheetKind === 'rejectOne') {
      GaConfirmSheetBody({
        title: str('ga_decline_one_q'),
        targetName: this.pendingRejectName,
        targetAvatar: this.pendingRejectAvatar,
        targetInitials: avatarInitialOf(this.pendingRejectName || '?'),
        targetSeed: this.pendingRejectUserId,
        message: str('ga_decline_one_hint'),
        confirmText: str('ga_decline'),
        danger: true,
        busy: this.busyIds.has(this.pendingRejectUserId),
        onCancel: (): void => { this.sheetOpen = false; },
        onConfirm: (): void => {
          this.sheetOpen = false;
          this.decide(this.pendingRejectUserId, false);
        }
      });
    } else if (this.sheetKind === 'sourcePicker') {
      Column({ space: 12 }) {
        Row() {
          Text(str('ga_filter_by_source'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width(30).height(30)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .onClick((): void => { this.sheetOpen = false; });
        }.width('100%');

        Scroll() {
          Column({ space: 8 }) {
            Row({ space: 10 }) {
              Text(str('ga_all_sources'))
                .fontSize(15)
                .fontWeight(this.sourceLink === '' ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1);
              if (this.sourceLink === '') {
                SymbolGlyph($r('sys.symbol.checkmark'))
                  .fontSize(16).fontColor([gaIconFg('green', this.appDark)]);
              }
            }
            .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
            .onClick((): void => { this.selectSource('', ''); });

            if (this.loadingLinks && this.inviteLinks.length === 0) {
              Row() { LoadingProgress().width(22).height(22).color(COLOR_PRIMARY); }
                .width('100%').padding({ top: 16, bottom: 16 }).justifyContent(FlexAlign.Center);
            } else {
              ForEach(this.inviteLinks, (row: InviteLinkRow) => {
                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Text(this.linkDisplayLabel(row))
                      .fontSize(15)
                      .fontWeight(this.sourceLink === row.link ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    if (row.pendingJoinRequestCount > 0) {
                      Text(str('ga_pending_count', String(row.pendingJoinRequestCount)))
                        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
                    }
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1);
                  if (this.sourceLink === row.link) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(16).fontColor([gaIconFg('green', this.appDark)]);
                  }
                }
                .width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 })
                .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
                .onClick((): void => { this.selectSource(row.link, this.linkDisplayLabel(row)); });
              }, (row: InviteLinkRow): string =>
                `src_${row.link}_${row.pendingJoinRequestCount}_${this.sourceLink === row.link ? 1 : 0}`);
            }
          }.width('100%');
        }
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Off);
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 24 });
    } else {
      GaConfirmSheetBody({
        title: this.batchApprove ? str('ga_approve_all_q') : str('ga_decline_all_q'),
        message: this.batchMessage(),
        confirmText: this.batchApprove ? str('ga_approve_all') : str('ga_decline_all'),
        danger: !this.batchApprove,
        busy: this.batchBusy,
        onCancel: (): void => { this.sheetOpen = false; },
        onConfirm: (): void => { this.runBatch(); }
      });
    }
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column({ space: 10 }) {
            LoadingProgress().width(30).height(30).color(COLOR_PRIMARY);
            Text($r('app.string.ga_loading')).fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error') {
          Column({ space: 12 }) {
            GaStatusNotice({
              icon: 'sys.symbol.exclamationmark_circle',
              tint: 'orange',
              message: this.loadError,
              actionText: str('settings_retry'),
              onAction: (): void => { this.reload(); }
            });
          }
          .width('100%').height('100%')
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) })
          .justifyContent(FlexAlign.Center);
        } else {
          Column() {
            // 来源筛选条始终保留在空态与列表上方，避免筛选到空来源后无法切回全部
            Row() {
              Text(str('ga_pending_count', String(Math.max(this.totalCount, this.requests.length))))
                .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
                .layoutWeight(1);
              Row({ space: 4 }) {
                Text(this.sourceName !== '' ? this.sourceName : str('ga_all_sources'))
                  .fontSize(12.5).fontWeight(FontWeight.Medium)
                  .fontColor(gaIconFg('green', this.appDark))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                SymbolGlyph($r('sys.symbol.chevron_down'))
                  .fontSize(11).fontColor([gaIconFg('green', this.appDark)]);
              }
              .onClick((): void => { this.openSourcePicker(); });
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 10,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: 8
            });

            if (this.requests.length === 0) {
              Column({ space: 12 }) {
                Stack({ alignContent: Alignment.Center }) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle'))
                    .fontSize(30).fontColor([gaIconFg('green', this.appDark)]);
                }
                .width(64).height(64).borderRadius(20)
                .backgroundColor(gaSoftFill('green', this.appDark));
                Text($r('app.string.ga_no_pending_requests'))
                  .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ga_no_pending_requests_sub'))
                  .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
                if (this.sourceLink !== '') {
                  Button(str('ga_view_all_requests'))
                    .height(42).padding({ left: 22, right: 22 }).borderRadius(21)
                    .backgroundColor(gaIconFg('green', this.appDark))
                    .fontColor(Color.White)
                    .margin({ top: 6 })
                    .onClick((): void => { this.selectSource('', ''); });
                } else {
                  Button($r('app.string.ga_back_to_admin'))
                    .height(42).padding({ left: 22, right: 22 }).borderRadius(21)
                    .backgroundColor(gaIconFg('green', this.appDark))
                    .fontColor(Color.White)
                    .margin({ top: 6 })
                    .onClick((): void => { this.navStack?.pop(); });
                }
              }
              .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
            } else {
              List() {
                ListItem() {
                  Row({ space: 10 }) {
                    Button($r('app.string.ga_decline_all'))
                      .layoutWeight(1).height(36).fontSize(13)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .backgroundColor(gaSurfaceBg(this.appDark))
                      .borderRadius(18)
                      .onClick((): void => {
                        this.batchApprove = false;
                        this.sheetKind = 'batch';
                        this.sheetOpen = true;
                      });
                    Button($r('app.string.ga_approve_all'))
                      .layoutWeight(1).height(36).fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Color.White)
                      .backgroundColor(gaIconFg('green', this.appDark))
                      .borderRadius(18)
                      .onClick((): void => {
                        this.batchApprove = true;
                        this.sheetKind = 'batch';
                        this.sheetOpen = true;
                      });
                  }.width('100%').padding({ top: 2, bottom: 10 });
                }

                LazyForEach(this.requestsData, (item: JoinRequestDisplayItem) => {
                  ListItem() {
                    JoinRequestCardRow({
                      userId: item.userId,
                      name: item.name,
                      avatarPath: item.avatarPath,
                      timeText: gaRelativeTime(item.date),
                      bio: item.bio,
                      busy: item.busy,
                      onOpenProfile: (uid: number): void => { navigateToProfile({ 'userId': uid }); },
                      onDecide: (uid: number, approve: boolean): void => {
                        if (approve) { this.decide(uid, true); }
                        else { this.requestReject(uid); }
                      }
                    });
                  }
                  .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })));
                }, (item: JoinRequestDisplayItem, index: number): string =>
                  guardKey(this.requestsData.keyTableId, index, `${item.userId}_${item.busy ? 1 : 0}_${item.name}_${item.avatarPath}`));

                if (this.hasMore) {
                  ListItem() {
                    Row() {
                      if (this.loadingMore) {
                        LoadingProgress().width(20).height(20).color(COLOR_PRIMARY);
                      } else {
                        Text($r('app.string.load_more'))
                          .fontSize(14).fontColor(gaIconFg('green', this.appDark));
                      }
                    }
                    .width('100%').height(48).justifyContent(FlexAlign.Center)
                    .onClick((): void => { this.loadMore(); });
                  }
                }

                ListItem() {
                  Text($r('app.string.ga_requests_bio_note'))
                    .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                    .width('100%').padding({ top: 14, bottom: 10 });
                }
              }
              .width('100%').layoutWeight(1).scrollBar(BarState.Off).cachedCount(6)
              .padding({
                left: gaHorizontalPad(this.screenW),
                right: gaHorizontalPad(this.screenW)
              })
              .contentEndOffset(this.bottomSafe + 28)
              .onReachEnd((): void => { this.loadMore(); });
            }
          }
          .width('100%').height('100%');
        }

        GaPageHeader({
          title: this.isChannel ? str('ga_channel_join_requests') : str('ga_join_requests_title'),
          actionIcon: 'sys.symbol.arrow_clockwise',
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.reload(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.sheetOpen, this.activeSheet(), {
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark),
        onDisappear: (): void => { this.sheetOpen = false; }
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}

@Reusable
@Component
struct JoinRequestCardRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop userId: number = 0;
  @Prop name: string = '';
  @Prop avatarPath: string = '';
  @Prop timeText: string = '';
  @Prop bio: string = '';
  @Prop busy: boolean = false;
  onOpenProfile: (uid: number) => void = (): void => {};
  onDecide: (uid: number, approve: boolean) => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        AvatarView({
          avatarPath: this.avatarPath,
          animPath: '',
          animationPaused: true,
          initials: avatarInitialOf(this.name || '?'),
          colorSeed: this.userId,
          avatarSize: 44
        });
        Column({ space: 2 }) {
          Text(this.name)
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.timeText !== '') {
            Text(this.timeText)
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.6);
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onOpenProfile(this.userId); });

      if (this.bio !== '') {
        Text(this.bio)
          .fontSize(13.5).lineHeight(19).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%').padding({ left: 56 });
      }

      Row({ space: 10 }) {
        Button(str('ga_decline'))
          .layoutWeight(1).height(38).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .borderRadius(19)
          .enabled(!this.busy)
          .onClick((): void => { this.onDecide(this.userId, false); });
        Button(this.busy ? str('loading_short') : `✓  ${str('ga_approve')}`)
          .layoutWeight(1).height(38).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(gaIconFg('green', this.appDark))
          .borderRadius(19)
          .enabled(!this.busy)
          .onClick((): void => { this.onDecide(this.userId, true); });
      }
      .width('100%').padding({ left: 56 });

      GaDivider({ indent: 56 });
    }
    .width('100%')
    .padding({ top: 12, bottom: 2 });
  }
}
