import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  AdminRow, GroupAdminSnapshot, getAdministrators, loadGroupAdminSnapshot
} from '../../store/ChatAdminApi';
import { getUserStore } from '../../tdkit/Globals';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { GROUP_MEMBERS_MANAGE_DEST, navigateToGroupAdminSub, navigateToMemberPromote } from '../../util/groupAdminNav';
import { guardKey } from '../../util/keyGuard';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader, GaStatusNotice,
  gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface AdminsListParam {
  chatId?: number;
}

interface AdminDisplayRow {
  userId: number;
  name: string;
  avatarPath: string;
  isCreator: boolean;
  customTitle: string;
  canBeEdited: boolean;
  isSelf: boolean;
}

@Builder
export function GroupAdminsListPageBuilder(): void {
  GroupAdminsListPage();
}

@Component
export struct GroupAdminsListPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private loadError: string = '';
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private admins: AdminRow[] = [];
  @State private query: string = '';
  @State private userEpoch: number = 0;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private loadSeq: number = 0;
  private unsubUsers: (() => void) | null = null;
  private rowsData: KeyedListDataSource<AdminDisplayRow> =
    new KeyedListDataSource<AdminDisplayRow>('ga-admins-list');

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
    const param = ctx.pathInfo.param as AdminsListParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.load();
  }

  private handleShown(): void {
    markChatDestShown(this.chatDestToken);
    if (this.initialized && this.loadState === 'ready') {
      this.load();
    }
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    const seq: number = ++this.loadSeq;
    if (this.snapshot === null) { this.loadState = 'loading'; }
    this.loadError = '';
    Promise.all([
      loadGroupAdminSnapshot(this.chatId),
      getAdministrators(this.chatId)
    ]).then((pair): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.snapshot = pair[0] as GroupAdminSnapshot;
      this.admins = pair[1] as AdminRow[];
      for (const r of this.admins) { getUserStore().ensure(r.userId); }
      this.syncData();
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      logE(`GroupAdminsListPage.load failed: ${err.message}`);
      this.loadState = 'error';
      this.loadError = gaErrorText(err.message, str('load_failed'));
    });
  }

  private filteredItems(): AdminDisplayRow[] {
    const q = this.query.trim().toLowerCase();
    const selfId = this.snapshot?.selfUserId ?? 0;
    const items: AdminDisplayRow[] = this.admins.map((r: AdminRow): AdminDisplayRow => {
      const name = getUserStore().displayName(r.userId) || str('ga_user_id', r.userId);
      return {
        userId: r.userId,
        name,
        avatarPath: getUserStore().avatarPath(r.userId),
        isCreator: r.isCreator,
        customTitle: r.customTitle,
        canBeEdited: r.canBeEdited,
        isSelf: selfId !== 0 && r.userId === selfId
      };
    });
    if (q === '') { return items; }
    return items.filter((i: AdminDisplayRow): boolean =>
      i.name.toLowerCase().indexOf(q) >= 0 || i.customTitle.toLowerCase().indexOf(q) >= 0);
  }

  private syncData(): void {
    const items = this.filteredItems();
    this.rowsData.update(
      items,
      items.map((i: AdminDisplayRow): string => `${i.userId}`),
      items.map((i: AdminDisplayRow): string =>
        `${i.userId}_${i.name}_${i.customTitle}_${i.canBeEdited ? 1 : 0}_${i.avatarPath}`)
    );
  }

  private openAdmin(item: AdminDisplayRow): void {
    const s = this.snapshot;
    if (s === null) { return; }
    if (item.isCreator || item.isSelf || !item.canBeEdited || !this.canAddAdmins()) {
      return;
    }
    navigateToMemberPromote({
      'chatId': this.chatId,
      'userId': item.userId,
      'memberName': item.name,
      'memberInitials': avatarInitialOf(item.name || '?'),
      'memberAvatar': item.avatarPath,
      'memberStatus': item.customTitle !== '' ? item.customTitle : str('ga_admin'),
      'memberTag': item.customTitle,
      'isChannel': s.chatKind === 'channel',
      'isBasicGroup': s.chatKind === 'basic',
      'isForum': s.isForum
    });
  }

  private canAddAdmins(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerRights.promoteMembers);
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column() { LoadingProgress().width(30).height(30).color(COLOR_PRIMARY); }
            .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error') {
          Column() {
            GaStatusNotice({
              icon: 'sys.symbol.exclamationmark_circle',
              tint: 'orange',
              message: this.loadError !== '' ? this.loadError : str('load_failed'),
              actionText: str('settings_retry'),
              onAction: (): void => { this.load(); }
            });
          }
          .width('100%').height('100%')
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) })
          .justifyContent(FlexAlign.Center);
        } else {
          List() {
            ListItem() {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.magnifyingglass'))
                    .fontSize(16).fontColor([COLOR_TEXT_SECONDARY]);
                  TextInput({ placeholder: str('ga_search_members_hint'), text: this.query })
                    .fontSize(14.5).backgroundColor(Color.Transparent).layoutWeight(1)
                    .onChange((v: string): void => {
                      this.query = v;
                      this.syncData();
                    });
                }
                .width('100%').height(40).padding({ left: 12, right: 12 })
                .borderRadius(20).backgroundColor(gaSurfaceBg(this.appDark));

                if (this.canAddAdmins()) {
                  GaNavRow({
                    icon: 'sys.symbol.person_badge_plus',
                    tint: 'green',
                    title: str('ga_add_admin'),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_MEMBERS_MANAGE_DEST, {
                        'chatId': this.chatId, 'initialTab': 'all'
                      });
                    }
                  });
                }

                GaSectionHeader({
                  title: (this.query.trim() !== '' || this.admins.length >= 200)
                    ? str('ga_loaded_count', String(this.filteredItems().length))
                    : str('ga_admin_team_count', String(this.admins.length))
                });
              }.width('100%').padding({ top: 8 });
            }

            if (this.query.trim() !== '' && this.rowsData.totalCount() === 0) {
              ListItem() {
                Text(str('ga_no_members_found'))
                  .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%').textAlign(TextAlign.Center)
                  .padding({ top: 28, bottom: 28 });
              }
            } else {
              LazyForEach(this.rowsData, (item: AdminDisplayRow, idx: number) => {
                ListItem() {
                  AdminListCardRow({
                    item,
                    canEditAdmins: this.canAddAdmins(),
                    showDivider: idx < this.rowsData.totalCount() - 1,
                    onTap: (row: AdminDisplayRow): void => { this.openAdmin(row); }
                  });
                }
              }, (item: AdminDisplayRow, index: number): string =>
                guardKey(this.rowsData.keyTableId, index,
                  `${item.userId}_${item.name}_${item.customTitle}_${item.canBeEdited ? 1 : 0}_${item.avatarPath}`));
            }

            ListItem() {
              Text($r('app.string.ga_admin_editable_note'))
                .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                .width('100%').padding({ top: 14, bottom: 12 });
            }
          }
          .width('100%').height('100%').scrollBar(BarState.Off).cachedCount(6)
          .padding({
            left: gaHorizontalPad(this.screenW),
            right: gaHorizontalPad(this.screenW)
          })
          .contentStartOffset(this.topSafe + GA_HEADER_H + 4)
          .contentEndOffset(this.bottomSafe + 28);
        }

        GaPageHeader({
          title: str('ga_admins_title'),
          onBack: (): void => { this.navStack?.pop(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { this.handleShown(); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}

@Reusable
@Component
struct AdminListCardRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop item: AdminDisplayRow;
  @Prop canEditAdmins: boolean = false;
  @Prop showDivider: boolean = true;
  onTap: (item: AdminDisplayRow) => void = (): void => {};

  build() {
    Column() {
      Row({ space: 12 }) {
        AvatarView({
          avatarPath: this.item.avatarPath,
          animPath: '',
          animationPaused: true,
          initials: avatarInitialOf(this.item.name || '?'),
          colorSeed: this.item.userId,
          avatarSize: 42
        });
        Column({ space: 2 }) {
          Text(this.item.name)
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(this.item.isCreator
            ? (this.item.customTitle !== '' ? `${str('ga_creator')} · ${this.item.customTitle}` : str('ga_creator'))
            : (this.item.customTitle !== '' ? this.item.customTitle : str('ga_admin')))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);

        if (this.item.isSelf) {
          Text($r('app.string.ga_you_badge'))
            .fontSize(11).fontWeight(FontWeight.Medium)
            .fontColor(gaIconFg('green', this.appDark))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(gaSoftFill('green', this.appDark));
        } else if (!this.item.isCreator && this.item.canBeEdited && this.canEditAdmins) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.65);
        }
      }
      .width('100%').constraintSize({ minHeight: 58 }).padding({ top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onTap(this.item); });

      if (this.showDivider) {
        GaDivider({ indent: 54 });
      }
    }
    .width('100%');
  }
}
