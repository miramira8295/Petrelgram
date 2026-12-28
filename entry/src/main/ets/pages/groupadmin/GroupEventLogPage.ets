import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  AdminRow, GroupAdminSnapshot, getAdministrators, getChatEventLogPage,
  loadGroupAdminSnapshot, reportAntiSpamFalsePositive
} from '../../store/ChatAdminApi';
import { getUserStore } from '../../tdkit/Globals';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  ChatEventItem, EVENT_FILTER_ALL, EVENT_FILTER_LINKS, EVENT_FILTER_MEMBERS,
  EVENT_FILTER_MESSAGES, EVENT_FILTER_PERMISSIONS, EVENT_FILTER_SETTINGS, EVENT_FILTER_TOPICS
} from '../../util/groupEventModel';
import { guardKey } from '../../util/keyGuard';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  GA_HEADER_H, GaDivider, GaPageHeader, GaSegmentedControl, GaStatusNotice,
  gaDangerColor, gaErrorText, gaFormatDateTime, gaHorizontalPad, gaIconFg, gaPageBg,
  gaRelativeTime, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface EventLogParam {
  chatId?: number;
}

const TOP_FILTER_PRESETS: string[] = [
  EVENT_FILTER_ALL, EVENT_FILTER_PERMISSIONS, EVENT_FILTER_MEMBERS, EVENT_FILTER_SETTINGS
];

const SHEET_FILTER_PRESETS: string[] = [
  EVENT_FILTER_ALL, EVENT_FILTER_PERMISSIONS, EVENT_FILTER_MEMBERS,
  EVENT_FILTER_SETTINGS, EVENT_FILTER_MESSAGES, EVENT_FILTER_LINKS, EVENT_FILTER_TOPICS
];

function presetLabel(preset: string): string {
  if (preset === EVENT_FILTER_PERMISSIONS) { return str('ga_event_filter_perms'); }
  if (preset === EVENT_FILTER_MEMBERS) { return str('ga_event_filter_members'); }
  if (preset === EVENT_FILTER_SETTINGS) { return str('ga_event_filter_settings'); }
  if (preset === EVENT_FILTER_MESSAGES) { return str('ga_event_filter_messages'); }
  if (preset === EVENT_FILTER_LINKS) { return str('ga_event_filter_links'); }
  if (preset === EVENT_FILTER_TOPICS) { return str('ga_event_filter_topics'); }
  return str('ga_tab_all');
}

function eventItemKey(item: ChatEventItem, actorName: string, actorAvatar: string): string {
  return `${item.id}_${actorName}_${actorAvatar}_${item.summary}_${item.beforeText}_${item.afterText}`;
}

@Reusable
@Component
struct EventLogRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop actorName: string = '';
  @Prop actorInitials: string = '?';
  @Prop actorAvatar: string = '';
  @Prop actorSeed: number = 0;
  @Prop titleText: string = '';
  @Prop timeText: string = '';
  @Prop summaryText: string = '';
  @Prop beforeText: string = '';
  @Prop afterText: string = '';
  @Prop hasAntiSpamAppeal: boolean = false;
  @Prop showDivider: boolean = true;
  onTap: () => void = (): void => {};

  build() {
    Column() {
      Row({ space: 12 }) {
        AvatarView({
          avatarPath: this.actorAvatar,
          animPath: '',
          animationPaused: true,
          initials: this.actorInitials,
          colorSeed: this.actorSeed,
          avatarSize: 38
        });
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(`${this.actorName} · ${this.titleText}`)
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
            Text(this.timeText)
              .fontSize(11.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .flexShrink(0);
          }
          .width('100%')
          .alignItems(VerticalAlign.Center);

          if (this.summaryText !== '') {
            Text(this.summaryText)
              .fontSize(13)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }

          if (this.beforeText !== '' || this.afterText !== '') {
            Row({ space: 6 }) {
              if (this.beforeText !== '') {
                Text(this.beforeText)
                  .fontSize(12)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 110 });
              }
              if (this.beforeText !== '' && this.afterText !== '') {
                Text('→')
                  .fontSize(12)
                  .fontColor(COLOR_TEXT_SECONDARY);
              }
              if (this.afterText !== '') {
                Text(this.afterText)
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(gaIconFg('green', this.appDark))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 130 });
              }
            }
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor(gaSurfaceBg(this.appDark));
          }

          if (this.hasAntiSpamAppeal) {
            Text(str('ga_event_antispam_badge'))
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(gaIconFg('orange', this.appDark))
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(8)
              .backgroundColor(gaSoftFill('orange', this.appDark));
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      }
      .width('100%')
      .padding({ top: 11, bottom: 11 })
      .alignItems(VerticalAlign.Top)
      .onClick((): void => { this.onTap(); });

      if (this.showDivider) {
        GaDivider({ indent: 50 });
      }
    }
    .width('100%');
  }
}

@Builder
export function GroupEventLogPageBuilder(): void {
  GroupEventLogPage();
}

@Component
export struct GroupEventLogPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;

  @State private loadState: string = 'loading'; // loading | ready | error
  @State private loadingMore: boolean = false;
  @State private hasMore: boolean = false;
  @State private events: ChatEventItem[] = [];
  @State private admins: AdminRow[] = [];
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private query: string = '';
  @State private filterPreset: string = EVENT_FILTER_ALL;
  @State private actorFilterId: number = 0;
  @State private draftPreset: string = EVENT_FILTER_ALL;
  @State private draftActorId: number = 0;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = 'filter'; // filter | detail
  @State private selectedEvent: ChatEventItem | null = null;
  @State private appealing: boolean = false;
  @State private userEpoch: number = 0;
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

  private eventsData: KeyedListDataSource<ChatEventItem> = new KeyedListDataSource<ChatEventItem>('ga-events');
  private chatId: number = 0;
  private lastEventId: string = '0';
  private searchTimer: number = -1;
  private loadSeq: number = 0;
  private active: boolean = false;
  private initialized: boolean = false;
  private unsubUsers: (() => void) | null = null;

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) {
        this.userEpoch++;
        this.syncEventsData();
      }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadSeq++;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as EventLogParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) {
      return;
    }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.loadInitial();
  }

  private edgeBlurTopActive(): boolean {
    return edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop);
  }

  private edgeBlurBottomActive(): boolean {
    return edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom);
  }

  private loadInitial(): void {
    if (this.chatId === 0) {
      this.loadState = 'error';
      return;
    }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap: GroupAdminSnapshot): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      if (snap.supergroupId > 0) {
        getAdministrators(this.chatId).then((rows: AdminRow[]): void => {
          if (!this.active) { return; }
          this.admins = rows;
          for (const r of rows) { getUserStore().ensure(r.userId); }
        }).catch((): void => {});
      }
      this.reloadEvents();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      logE(`GroupEventLogPage.loadInitial failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private reloadEvents(): void {
    if (this.chatId === 0) { return; }
    const seq: number = ++this.loadSeq;
    this.loadState = 'loading';
    this.lastEventId = '0';
    this.hasMore = false;
    const userIds: number[] = this.actorFilterId > 0 ? [this.actorFilterId] : [];
    getChatEventLogPage(this.chatId, this.query, '0', 30, this.filterPreset, userIds)
      .then((page): void => {
        if (!this.active || seq !== this.loadSeq) { return; }
        this.events = page.events;
        this.lastEventId = page.lastEventId;
        this.hasMore = page.hasMore;
        for (const ev of page.events) {
          if (ev.actorUserId > 0) { getUserStore().ensure(ev.actorUserId); }
          if (ev.targetUserId > 0) { getUserStore().ensure(ev.targetUserId); }
        }
        this.syncEventsData();
        this.loadState = 'ready';
      })
      .catch((err: TdError): void => {
        if (!this.active || seq !== this.loadSeq) { return; }
        logE(`GroupEventLogPage.reloadEvents failed: ${err.message}`);
        this.loadState = 'error';
      });
  }

  private loadMore(): void {
    if (this.loadingMore || !this.hasMore || this.loadState !== 'ready') { return; }
    const seq: number = this.loadSeq;
    this.loadingMore = true;
    const userIds: number[] = this.actorFilterId > 0 ? [this.actorFilterId] : [];
    getChatEventLogPage(this.chatId, this.query, this.lastEventId, 30, this.filterPreset, userIds)
      .then((page): void => {
        if (!this.active || seq !== this.loadSeq) { return; }
        this.loadingMore = false;
        const existing = new Set<string>(this.events.map((e: ChatEventItem): string => e.id));
        const merged: ChatEventItem[] = [...this.events];
        for (const item of page.events) {
          if (!existing.has(item.id)) {
            merged.push(item);
            if (item.actorUserId > 0) { getUserStore().ensure(item.actorUserId); }
            if (item.targetUserId > 0) { getUserStore().ensure(item.targetUserId); }
          }
        }
        this.events = merged;
        this.lastEventId = page.lastEventId;
        this.hasMore = page.hasMore;
        this.syncEventsData();
      })
      .catch((): void => {
        if (!this.active || seq !== this.loadSeq) { return; }
        this.loadingMore = false;
      });
  }

  private syncEventsData(): void {
    const store = getUserStore();
    this.eventsData.update(
      this.events,
      this.events.map((item: ChatEventItem): string => item.id),
      this.events.map((item: ChatEventItem): string => {
        const name: string = item.actorUserId > 0 ? store.displayName(item.actorUserId) : '';
        const avatar: string = item.actorUserId > 0 ? store.avatarPath(item.actorUserId) : '';
        return eventItemKey(item, name, avatar);
      })
    );
  }

  private onQueryChange(val: string): void {
    this.query = val;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
    }
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      if (this.active) {
        this.reloadEvents();
      }
    }, 250);
  }

  private actorNameOf(userId: number): string {
    if (userId <= 0) { return str('ga_event_system_actor'); }
    if (userId === (this.snapshot?.selfUserId ?? 0)) { return str('ga_you_badge'); }
    const name: string = getUserStore().displayName(userId);
    return name !== '' ? name : str('ga_deleted_account');
  }

  private actorRoleLabel(userId: number): string {
    const hit = this.admins.find((a: AdminRow): boolean => a.userId === userId);
    if (hit !== undefined) {
      return hit.isCreator ? str('ga_creator') : (hit.customTitle !== '' ? hit.customTitle : str('ga_admin'));
    }
    return str('ga_ordinary_member');
  }

  private eventSummaryOf(item: ChatEventItem): string {
    if (item.targetUserId > 0) {
      const targetName: string = getUserStore().displayName(item.targetUserId) || str('ga_deleted_account');
      return item.summary !== '' ? `${targetName} · ${item.summary}` : targetName;
    }
    return item.summary;
  }

  private activeTopTabIndex(): number {
    const idx: number = TOP_FILTER_PRESETS.indexOf(this.filterPreset);
    return idx >= 0 ? idx : 0;
  }

  private actorFilterLabel(): string {
    if (this.actorFilterId <= 0) { return str('ga_event_all_admins'); }
    return this.actorNameOf(this.actorFilterId);
  }

  private openFilterSheet(): void {
    this.draftPreset = this.filterPreset;
    this.draftActorId = this.actorFilterId;
    this.sheetKind = 'filter';
    this.sheetOpen = true;
  }

  private openDetailSheet(item: ChatEventItem): void {
    this.selectedEvent = item;
    this.sheetKind = 'detail';
    this.sheetOpen = true;
  }

  private appealAntiSpam(item: ChatEventItem): void {
    const sgId: number = this.snapshot?.supergroupId ?? 0;
    if (this.appealing || sgId <= 0 || item.antiSpamMessageId <= 0) { return; }
    this.appealing = true;
    reportAntiSpamFalsePositive(sgId, item.antiSpamMessageId).then((): void => {
      if (!this.active) { return; }
      this.appealing = false;
      showToast(str('ga_event_appeal_sent'), 1800);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.appealing = false;
      logE(`GroupEventLogPage.appeal failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  @Builder
  private chipItem(label: string, selected: boolean, onTap: () => void) {
    Text(label)
      .fontSize(13.5)
      .fontWeight(selected ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(selected ? Color.White : COLOR_TEXT_PRIMARY)
      .padding({ left: 13, right: 13, top: 7, bottom: 7 })
      .borderRadius(16)
      .backgroundColor(selected ? COLOR_PRIMARY : gaSurfaceBg(this.appDark))
      .margin({ right: 8, bottom: 8 })
      .onClick((): void => { onTap(); });
  }

  @Builder
  private filterSheetBody() {
    Column({ space: 14 }) {
      Row() {
        Text(str('ga_event_filter_title'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
        }
        .width(30)
        .height(30)
        .backgroundColor(gaSurfaceBg(this.appDark))
        .onClick((): void => { this.sheetOpen = false; });
      }
      .width('100%');

      Column({ space: 6 }) {
        Text(str('ga_admins_title'))
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_SECONDARY);
        Flex({ wrap: FlexWrap.Wrap }) {
          this.chipItem(str('ga_tab_all'), this.draftActorId === 0, (): void => {
            this.draftActorId = 0;
          });
          ForEach(this.admins, (admin: AdminRow) => {
            this.chipItem(
              this.actorNameOf(admin.userId),
              this.draftActorId === admin.userId,
              (): void => { this.draftActorId = admin.userId; }
            );
          }, (admin: AdminRow): string => `adm_${admin.userId}_${this.userEpoch}`);
        }
        .width('100%');
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start);

      Column({ space: 6 }) {
        Text(str('ga_event_type_label'))
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_SECONDARY);
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(SHEET_FILTER_PRESETS, (preset: string) => {
            this.chipItem(
              presetLabel(preset),
              this.draftPreset === preset,
              (): void => { this.draftPreset = preset; }
            );
          }, (preset: string): string => `preset_${preset}`);
        }
        .width('100%');
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start);

      Button(str('ga_event_apply_filter'))
        .width('100%')
        .height(46)
        .fontSize(15.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(COLOR_PRIMARY)
        .borderRadius(23)
        .onClick((): void => {
          this.filterPreset = this.draftPreset;
          this.actorFilterId = this.draftActorId;
          this.sheetOpen = false;
          this.reloadEvents();
        });

      Button(str('ga_event_reset_filter'))
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(gaSurfaceBg(this.appDark))
        .borderRadius(22)
        .onClick((): void => {
          this.draftPreset = EVENT_FILTER_ALL;
          this.draftActorId = 0;
          this.filterPreset = EVENT_FILTER_ALL;
          this.actorFilterId = 0;
          this.sheetOpen = false;
          this.reloadEvents();
        });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 });
  }

  @Builder
  private detailSheetBody() {
    if (this.selectedEvent !== null) {
      Column({ space: 14 }) {
        Row() {
          Text(str('ga_event_detail_title'))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width(30)
          .height(30)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .onClick((): void => { this.sheetOpen = false; });
        }
        .width('100%');

        Row({ space: 12 }) {
          AvatarView({
            avatarPath: this.selectedEvent.actorUserId > 0
              ? getUserStore().avatarPath(this.selectedEvent.actorUserId) : '',
            animPath: '',
            animationPaused: true,
            initials: avatarInitialOf(this.actorNameOf(this.selectedEvent.actorUserId)),
            colorSeed: this.selectedEvent.actorUserId,
            avatarSize: 42
          });
          Column({ space: 2 }) {
            Text(this.actorNameOf(this.selectedEvent.actorUserId))
              .fontSize(15.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY);
            Text(`${gaFormatDateTime(this.selectedEvent.date)} · ${str(this.selectedEvent.titleKey)}`)
              .fontSize(12.5)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);

          Text(this.actorRoleLabel(this.selectedEvent.actorUserId))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(gaIconFg('green', this.appDark))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(gaSoftFill('green', this.appDark));
        }
        .width('100%');

        if (this.eventSummaryOf(this.selectedEvent) !== '') {
          Column({ space: 6 }) {
            Text(str('ga_event_impact'))
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_SECONDARY);
            Text(this.eventSummaryOf(this.selectedEvent))
              .fontSize(14)
              .fontColor(COLOR_TEXT_PRIMARY)
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor(gaSurfaceBg(this.appDark));
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start);
        }

        if (this.selectedEvent.beforeText !== '' || this.selectedEvent.afterText !== '') {
          Column({ space: 8 }) {
            Row() {
              Text(str('ga_event_before'))
                .fontSize(14)
                .fontColor(COLOR_TEXT_SECONDARY)
                .layoutWeight(1);
              Text(this.selectedEvent.beforeText !== '' ? this.selectedEvent.beforeText : '—')
                .fontSize(13)
                .fontColor(COLOR_TEXT_SECONDARY)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .borderRadius(8)
                .backgroundColor(gaSurfaceBg(this.appDark))
                .constraintSize({ maxWidth: 220 })
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .width('100%');

            Row() {
              Text(str('ga_event_after'))
                .fontSize(14)
                .fontColor(COLOR_TEXT_SECONDARY)
                .layoutWeight(1);
              Text(this.selectedEvent.afterText !== '' ? this.selectedEvent.afterText : '—')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(gaIconFg('green', this.appDark))
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .borderRadius(8)
                .backgroundColor(gaSoftFill('green', this.appDark))
                .constraintSize({ maxWidth: 220 })
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .width('100%');
          }
          .width('100%');
        }

        if (this.selectedEvent.canReportAntiSpamFalsePositive &&
          this.selectedEvent.antiSpamMessageId > 0 &&
          (this.snapshot?.supergroupId ?? 0) > 0) {
          Button(this.appealing ? str('loading_short') : str('ga_event_appeal_antispam'))
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(gaDangerColor(this.appDark))
            .backgroundColor(gaSoftFill('red', this.appDark))
            .borderRadius(22)
            .enabled(!this.appealing)
            .onClick((): void => {
              if (this.selectedEvent !== null) {
                this.appealAntiSpam(this.selectedEvent);
              }
            });
        }

        Button(str('done'))
          .width('100%')
          .height(46)
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .borderRadius(23)
          .onClick((): void => { this.sheetOpen = false; });
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 24 });
    }
  }

  @Builder
  private sheetBuilder() {
    if (this.sheetKind === 'filter') {
      this.filterSheetBody();
    } else {
      this.detailSheetBody();
    }
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        Column() {
          Column({ space: 10 }) {
            // 搜索框
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.magnifyingglass'))
                .fontSize(17)
                .fontColor([COLOR_TEXT_SECONDARY]);
              TextInput({ placeholder: str('ga_event_search_hint'), text: this.query })
                .fontSize(15)
                .fontColor(COLOR_TEXT_PRIMARY)
                .backgroundColor(Color.Transparent)
                .layoutWeight(1)
                .height(38)
                .padding(0)
                .onChange((val: string): void => { this.onQueryChange(val); });
              if (this.query !== '') {
                SymbolGlyph($r('sys.symbol.xmark_circle'))
                  .fontSize(17)
                  .fontColor([COLOR_TEXT_SECONDARY])
                  .onClick((): void => { this.onQueryChange(''); });
              }
            }
            .width('100%')
            .height(42)
            .padding({ left: 12, right: 12 })
            .borderRadius(21)
            .backgroundColor(gaSurfaceBg(this.appDark))
            .alignItems(VerticalAlign.Center);

            // 分段筛选胶囊
            GaSegmentedControl({
              labels: TOP_FILTER_PRESETS.map((p: string): string => presetLabel(p)),
              selectedIndex: this.activeTopTabIndex(),
              onSelect: (index: number): void => {
                if (index >= 0 && index < TOP_FILTER_PRESETS.length) {
                  this.filterPreset = TOP_FILTER_PRESETS[index];
                  this.reloadEvents();
                }
              }
            });

            // 副栏：最近操作 + 管理员筛选
            Row() {
              Text(str('ga_event_recent'))
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_SECONDARY)
                .layoutWeight(1);
              Row({ space: 4 }) {
                Text(this.actorFilterLabel())
                  .fontSize(12.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(gaIconFg('green', this.appDark));
                SymbolGlyph($r('sys.symbol.chevron_down'))
                  .fontSize(12)
                  .fontColor([gaIconFg('green', this.appDark)]);
              }
              .padding({ left: 8, top: 4, bottom: 4 })
              .onClick((): void => { this.openFilterSheet(); });
            }
            .width('100%')
            .padding({ top: 4, bottom: 2 });
          }
          .width('100%')
          .padding({
            top: this.topSafe + GA_HEADER_H + 8,
            left: gaHorizontalPad(this.screenW),
            right: gaHorizontalPad(this.screenW),
            bottom: 6
          });

          if (this.loadState === 'loading') {
            Column() {
              LoadingProgress().width(30).height(30).color(COLOR_PRIMARY);
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center);
          } else if (this.loadState === 'error') {
            Column({ space: 12 }) {
              GaStatusNotice({
                icon: 'sys.symbol.exclamationmark_triangle',
                tint: 'orange',
                message: str('ga_load_failed_short'),
                actionText: str('settings_retry'),
                onAction: (): void => { this.reloadEvents(); }
              });
            }
            .width('100%')
            .layoutWeight(1)
            .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW), top: 24 });
          } else if (this.events.length === 0) {
            Column({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.clock'))
                .fontSize(32)
                .fontColor([COLOR_TEXT_SECONDARY])
                .opacity(0.6);
              Text(str('ga_event_empty'))
                .fontSize(15)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center);
          } else {
            List() {
              LazyForEach(this.eventsData, (item: ChatEventItem, index: number) => {
                ListItem() {
                  EventLogRow({
                    actorName: this.actorNameOf(item.actorUserId),
                    actorInitials: avatarInitialOf(this.actorNameOf(item.actorUserId)),
                    actorAvatar: item.actorUserId > 0 ? getUserStore().avatarPath(item.actorUserId) : '',
                    actorSeed: item.actorUserId,
                    titleText: str(item.titleKey),
                    timeText: gaRelativeTime(item.date),
                    summaryText: this.eventSummaryOf(item),
                    beforeText: item.beforeText,
                    afterText: item.afterText,
                    hasAntiSpamAppeal: item.canReportAntiSpamFalsePositive && item.antiSpamMessageId > 0,
                    showDivider: index < this.events.length - 1,
                    onTap: (): void => { this.openDetailSheet(item); }
                  });
                }
              }, (item: ChatEventItem, index: number): string =>
                guardKey(this.eventsData.keyTableId, index, `${item.id}_${this.userEpoch}`));

              if (this.loadingMore) {
                ListItem() {
                  Row() {
                    LoadingProgress().width(20).height(20).color(COLOR_PRIMARY);
                  }
                  .width('100%')
                  .padding({ top: 14, bottom: 14 })
                  .justifyContent(FlexAlign.Center);
                }
              }
            }
            .width('100%')
            .layoutWeight(1)
            .cachedCount(6)
            .scrollBar(BarState.Off)
            .padding({
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 24
            })
            .onReachEnd((): void => { this.loadMore(); });
          }
        }
        .width('100%')
        .height('100%')
        .onAreaChange((_old: Area, area: Area): void => {
          const h: number = Number(area.height);
          if (h > 0 && Math.abs(h - this.scrollViewH) > 0.5) { this.scrollViewH = h; }
        })
        .attributeModifier(this.edgeBlur.bind(
          edgeBlurRadiusOf(this.edgeBlurTopActive() || this.edgeBlurBottomActive()),
          this.scrollViewH, this.edgeBlurTopActive(), this.edgeBlurBottomActive()));

        GaPageHeader({
          title: str('ga_event_log_title'),
          actionIcon: 'sys.symbol.slider_horizontal_2',
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.openFilterSheet(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.sheetOpen, this.sheetBuilder(), {
        detents: [SheetSize.FIT_CONTENT],
        showClose: false,
        dragBar: true,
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
