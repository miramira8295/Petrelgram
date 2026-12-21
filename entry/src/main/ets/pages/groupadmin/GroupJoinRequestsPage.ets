import { HdsNavDestination } from '@kit.UIDesignKit';
import { promptAction } from '@kit.ArkUI';
import {
  InviteLinkRow, JoinRequestRow, getInviteLinksPage, getJoinRequestsPage,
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
  @State private batchSheetOpen: boolean = false;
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

  private loadSourceLinks(): void {
    if (this.chatId === 0) { return; }
    getInviteLinksPage(this.chatId, 0, false, 0, '', 50).then((page): void => {
      if (!this.active) { return; }
      this.inviteLinks = page.links;
    }).catch((): void => {});
  }

  private reload(): void {
    if (this.chatId === 0) {
      this.loadState = 'error';
      this.loadError = str('load_failed');
      return;
    }
    const seq = ++this.loadSeq;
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

  private decide(userId: number, approve: boolean): void {
    if (this.busyIds.has(userId)) { return; }
    const nextBusy = new Set<number>(this.busyIds);
    nextBusy.add(userId);
    this.busyIds = nextBusy;
    this.syncData();
    processJoinRequest(this.chatId, userId, approve).then((): void => {
      if (!this.active) { return; }
      const cleared = new Set<number>(this.busyIds);
      cleared.delete(userId);
      this.busyIds = cleared;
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
      this.reload();
    });
  }

  private openSourcePicker(): void {
    const labels: string[] = [str('ga_all_sources')];
    const links: string[] = [''];
    for (const row of this.inviteLinks) {
      if (labels.length >= 6) { break; }
      labels.push(row.name !== '' ? row.name : (row.isPrimary ? str('ga_primary_link') : row.link));
      links.push(row.link);
    }
    this.getUIContext().getPromptAction().showActionMenu({
      title: str('ga_filter_by_source'),
      buttons: labels.map((text: string): promptAction.Button =>
        ({ text, color: '#0D6A4E' } as promptAction.Button)) as
        [promptAction.Button, promptAction.Button?, promptAction.Button?,
          promptAction.Button?, promptAction.Button?, promptAction.Button?]
    }).then((chosen): void => {
      if (chosen.index >= 0 && chosen.index < links.length) {
        this.sourceLink = links[chosen.index];
        this.sourceName = chosen.index === 0 ? '' : labels[chosen.index];
        this.reload();
      }
    }).catch((): void => {});
  }

  private runBatch(): void {
    if (this.batchBusy) { return; }
    this.batchBusy = true;
    processAllJoinRequests(this.chatId, this.sourceLink, this.batchApprove).then((): void => {
      if (!this.active) { return; }
      this.batchBusy = false;
      this.batchSheetOpen = false;
      showToast(this.batchApprove ? str('ga_batch_approved_done') : str('ga_batch_declined_done'), 1600);
      this.reload();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.batchBusy = false;
      showToast(gaErrorText(err.message, str('ga_handle_failed')), 1800);
    });
  }

  @Builder
  private batchSheet() {
    GaConfirmSheetBody({
      title: this.batchApprove ? str('ga_approve_all_q') : str('ga_decline_all_q'),
      message: this.batchApprove
        ? str('ga_approve_all_hint', String(this.totalCount > 0 ? this.totalCount : this.requests.length))
        : str('ga_decline_all_hint', String(this.totalCount > 0 ? this.totalCount : this.requests.length)),
      confirmText: this.batchApprove ? str('ga_approve_all') : str('ga_decline_all'),
      danger: !this.batchApprove,
      busy: this.batchBusy,
      onCancel: (): void => { this.batchSheetOpen = false; },
      onConfirm: (): void => { this.runBatch(); }
    });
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
        } else if (this.requests.length === 0) {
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
            Button($r('app.string.ga_back_to_admin'))
              .height(42).padding({ left: 22, right: 22 }).borderRadius(21)
              .backgroundColor(gaIconFg('green', this.appDark))
              .fontColor(Color.White)
              .margin({ top: 6 })
              .onClick((): void => { this.navStack?.pop(); });
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else {
          List() {
            ListItem() {
              Column({ space: 10 }) {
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
                }.width('100%');

                // A1: 一键批量同意 / 拒绝
                Row({ space: 10 }) {
                  Button($r('app.string.ga_decline_all'))
                    .layoutWeight(1).height(36).fontSize(13)
                    .fontColor(COLOR_TEXT_PRIMARY)
                    .backgroundColor(gaSurfaceBg(this.appDark))
                    .borderRadius(18)
                    .onClick((): void => {
                      this.batchApprove = false;
                      this.batchSheetOpen = true;
                    });
                  Button($r('app.string.ga_approve_all'))
                    .layoutWeight(1).height(36).fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Color.White)
                    .backgroundColor(gaIconFg('green', this.appDark))
                    .borderRadius(18)
                    .onClick((): void => {
                      this.batchApprove = true;
                      this.batchSheetOpen = true;
                    });
                }.width('100%');
              }.width('100%').padding({ top: 10, bottom: 10 });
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
                  onDecide: (uid: number, approve: boolean): void => { this.decide(uid, approve); }
                });
              }
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })));
            }, (item: JoinRequestDisplayItem, index: number): string =>
              guardKey(this.requestsData.keyTableId, index, `${item.userId}_${item.busy ? 1 : 0}_${item.name}`));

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
          .width('100%').height('100%').scrollBar(BarState.Off).cachedCount(6)
          .padding({
            left: gaHorizontalPad(this.screenW),
            right: gaHorizontalPad(this.screenW)
          })
          .contentStartOffset(this.topSafe + GA_HEADER_H + 4)
          .contentEndOffset(this.bottomSafe + 28)
          .onReachEnd((): void => { this.loadMore(); });
        }

        GaPageHeader({
          title: str('ga_join_requests_title'),
          actionIcon: 'sys.symbol.arrow_clockwise',
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.reload(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.batchSheetOpen, this.batchSheet(), {
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        preferType: SheetType.BOTTOM,
        backgroundColor: gaPageBg(this.appDark)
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
