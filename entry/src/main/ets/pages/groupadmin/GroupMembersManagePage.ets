import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  AdminChatKind, GroupAdminSnapshot, SupergroupMemberRow, getSupergroupMembersPage,
  loadGroupAdminSnapshot, unbanMember, unrestrictMember
} from '../../store/ChatAdminApi';
import { getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { guardKey } from '../../util/keyGuard';
import { logE } from '../../util/log';
import { MEMBER_ROLE_ADMIN, MEMBER_ROLE_CREATOR, MEMBER_ROLE_NONE } from '../../util/memberRole';
import { ViewerAdminRights } from '../../util/memberMenu';
import { navigateToProfile } from '../../util/profileNav';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaPageHeader, GaSegmentedControl,
  GaStatusNotice, gaErrorText, gaFormatDateTime, gaHorizontalPad, gaIconFg, gaPageBg,
  gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';
import { MemberManageSheet, MemberManageTarget } from './MemberManageSheet';

interface MembersManageParam {
  chatId?: number;
  initialTab?: string;
}

interface ManagedMemberItem {
  userId: number;
  name: string;
  avatarPath: string;
  subtitle: string;
  tag: string;
  isCreator: boolean;
  isAdmin: boolean;
  isRestricted: boolean;
  isBanned: boolean;
  isMember: boolean;
  canBeEdited: boolean;
  restrictedUntil: number;
  bannedUntil: number;
}

@Builder
export function GroupMembersManagePageBuilder(): void {
  GroupMembersManagePage();
}

@Component
export struct GroupMembersManagePage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private listError: string = '';
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private activeTab: number = 0; // 0=all, 1=restricted, 2=banned
  @State private searchQuery: string = '';
  @State private rows: SupergroupMemberRow[] = [];
  @State private hasMore: boolean = false;
  @State private loadingMore: boolean = false;
  @State private loadingList: boolean = false;
  @State private userEpoch: number = 0;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = ''; // '' | 'manage' | 'confirm'
  @State private manageTarget: MemberManageTarget | null = null;
  @State private confirmMode: string = ''; // unrestrict | unban
  @State private confirmItem: ManagedMemberItem | null = null;
  @State private confirmBusy: boolean = false;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private listSeq: number = 0;
  private searchTimer: number = -1;
  private unsubUsers: (() => void) | null = null;
  private rowsData: KeyedListDataSource<ManagedMemberItem> =
    new KeyedListDataSource<ManagedMemberItem>('ga-members');

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) {
        this.userEpoch++;
        this.syncRows();
      }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.listSeq++;
    if (this.searchTimer !== -1) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as MembersManageParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    const initTab = param?.initialTab ?? 'all';
    this.activeTab = initTab === 'restricted' ? 1 : (initTab === 'banned' ? 2 : 0);
    this.initialized = true;
    this.loadSnapshot();
  }

  private handleShown(): void {
    markChatDestShown(this.chatDestToken);
    if (this.initialized && this.loadState === 'ready') {
      this.reloadList();
    }
  }

  private loadSnapshot(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      if (snap.chatKind === 'basic') {
        this.activeTab = 0;
      } else if (snap.chatKind === 'channel') {
        // Channel has 2 tabs: 0=all, 1=banned.
        this.activeTab = this.activeTab >= 1 ? 1 : 0;
      }
      this.loadState = 'ready';
      this.reloadList();
    }).catch((): void => {
      if (this.active) { this.loadState = 'error'; }
    });
  }

  private currentFilter(): string {
    if (this.kind() === 'channel') {
      if (this.activeTab === 1) { return 'banned'; }
      return this.searchQuery.trim() !== '' ? 'search' : 'recent';
    }
    if (this.activeTab === 1) { return 'restricted'; }
    if (this.activeTab === 2) { return 'banned'; }
    return this.searchQuery.trim() !== '' ? 'search' : 'recent';
  }

  private reloadList(): void {
    const snap = this.snapshot;
    if (snap === null) { return; }
    const seq = ++this.listSeq;
    this.loadingList = true;
    this.loadingMore = false;
    this.hasMore = false;
    this.listError = '';
    if (snap.chatKind === 'basic') {
      const req: TdRequest = { '@type': 'getBasicGroupFullInfo' };
      req['basic_group_id'] = snap.basicGroupId;
      getTdClient().send(req, 15000).then((fi: TdObject): void => {
        if (!this.active || seq !== this.listSeq) { return; }
        this.loadingList = false;
        const q = this.searchQuery.trim().toLowerCase();
        const raw = (fi['members'] as TdObject[] | undefined) ?? [];
        const parsed: SupergroupMemberRow[] = raw.map((m: TdObject): SupergroupMemberRow => {
          const sender = m['member_id'] as TdObject | undefined;
          const uid = (sender?.['user_id'] as number | undefined) ?? 0;
          const status = m['status'] as TdObject | undefined;
          const st = (status?.['@type'] as string | undefined) ?? '';
          const isCreator = st === 'chatMemberStatusCreator';
          const isAdmin = st === 'chatMemberStatusAdministrator';
          if (uid > 0) { getUserStore().ensure(uid); }
          return {
            userId: uid,
            tag: ((m['tag'] as string | undefined) ?? (status?.['custom_title'] as string | undefined) ?? '').trim(),
            statusType: st,
            isMember: true,
            canBeEdited: !isCreator && (status?.['can_be_edited'] !== false),
            isCreator,
            isAdmin,
            restrictedUntil: 0,
            bannedUntil: 0,
            joinedDate: (m['joined_chat_date'] as number | undefined) ?? 0
          };
        }).filter((r: SupergroupMemberRow): boolean => {
          if (r.userId <= 0) { return false; }
          if (q === '') { return true; }
          const n = getUserStore().displayName(r.userId).toLowerCase();
          return n.indexOf(q) >= 0;
        });
        this.rows = parsed;
        this.hasMore = false;
        this.syncRows();
      }).catch((err: TdError): void => {
        if (!this.active || seq !== this.listSeq) { return; }
        this.loadingList = false;
        this.listError = gaErrorText(err.message, str('load_failed'));
      });
      return;
    }
    getSupergroupMembersPage(snap.supergroupId, this.currentFilter(), this.searchQuery.trim(), 0, 50)
      .then((page): void => {
        if (!this.active || seq !== this.listSeq) { return; }
        this.loadingList = false;
        this.rows = page.members;
        this.hasMore = page.hasMore;
        for (const r of page.members) { getUserStore().ensure(r.userId); }
        this.syncRows();
      }).catch((err: TdError): void => {
        if (!this.active || seq !== this.listSeq) { return; }
        this.loadingList = false;
        this.listError = gaErrorText(err.message, str('load_failed'));
      });
  }

  private loadMore(): void {
    const snap = this.snapshot;
    if (snap === null || snap.chatKind === 'basic' || !this.hasMore || this.loadingMore) { return; }
    const seq = this.listSeq;
    this.loadingMore = true;
    getSupergroupMembersPage(
      snap.supergroupId, this.currentFilter(), this.searchQuery.trim(), this.rows.length, 50
    ).then((page): void => {
      if (!this.active || seq !== this.listSeq) { return; }
      this.loadingMore = false;
      const seen = new Set<number>(this.rows.map((r: SupergroupMemberRow): number => r.userId));
      const appended = page.members.filter((r: SupergroupMemberRow): boolean => !seen.has(r.userId));
      this.rows = this.rows.concat(appended);
      this.hasMore = page.hasMore && appended.length > 0;
      for (const r of appended) { getUserStore().ensure(r.userId); }
      this.syncRows();
    }).catch((): void => {
      if (this.active && seq === this.listSeq) { this.loadingMore = false; }
    });
  }

  private syncRows(): void {
    const items: ManagedMemberItem[] = this.rows.map((r: SupergroupMemberRow): ManagedMemberItem => {
      // 保留注销账号，确保管理员可以看到并清理已注销成员。
      const rawName = getUserStore().displayName(r.userId);
      const name = rawName !== '' ? rawName : str('ga_deleted_account');
      let subtitle: string = '';
      if (r.statusType === 'chatMemberStatusRestricted') {
        subtitle = r.restrictedUntil > 0
          ? str('ga_until_time', gaFormatDateTime(r.restrictedUntil))
          : str('ga_restricted_forever');
      } else if (r.statusType === 'chatMemberStatusBanned') {
        subtitle = r.bannedUntil > 0
          ? str('ga_until_time', gaFormatDateTime(r.bannedUntil))
          : str('ga_status_banned');
      } else if (r.isCreator) {
        subtitle = str('ga_creator');
      } else if (r.isAdmin) {
        subtitle = str('ga_admin');
      } else {
        subtitle = str('ga_ordinary_member');
      }
      return {
        userId: r.userId,
        name,
        avatarPath: getUserStore().avatarPath(r.userId),
        subtitle,
        tag: r.tag,
        isCreator: r.isCreator,
        isAdmin: r.isAdmin,
        isRestricted: r.statusType === 'chatMemberStatusRestricted',
        isBanned: r.statusType === 'chatMemberStatusBanned',
        isMember: r.isMember,
        canBeEdited: r.canBeEdited,
        restrictedUntil: r.restrictedUntil,
        bannedUntil: r.bannedUntil
      };
    });
    this.rowsData.update(
      items,
      items.map((i: ManagedMemberItem): string => `${i.userId}`),
      items.map((i: ManagedMemberItem): string => `${i.userId}_${i.name}_${i.subtitle}_${i.tag}_${i.avatarPath}`)
    );
  }

  private onSearchChange(value: string): void {
    this.searchQuery = value;
    if (this.searchTimer !== -1) { clearTimeout(this.searchTimer); }
    this.searchTimer = setTimeout((): void => {
      if (this.active) { this.reloadList(); }
    }, 250);
  }

  private viewerRights(): ViewerAdminRights {
    const s = this.snapshot;
    return {
      isCreator: s?.viewerIsCreator ?? false,
      canPromoteMembers: s?.viewerRights.promoteMembers ?? false,
      canRestrictMembers: s?.viewerRights.restrictMembers ?? false,
      canDeleteMessages: s?.viewerRights.deleteMessages ?? false,
      canManageTags: s?.viewerRights.manageTags ?? false
    };
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.sheetKind = '';
    this.manageTarget = null;
    this.confirmItem = null;
  }

  private openManage(item: ManagedMemberItem): void {
    const s = this.snapshot;
    if (s === null) { return; }
    if (item.isBanned) {
      this.confirmItem = item;
      this.confirmMode = 'unban';
      this.sheetKind = 'confirm';
      this.sheetOpen = true;
      return;
    }
    if (item.isCreator || item.userId === s.selfUserId) {
      navigateToProfile({ 'userId': item.userId });
      return;
    }
    this.manageTarget = {
      chatId: this.chatId,
      chatTitle: s.title,
      userId: item.userId,
      name: item.name,
      initials: avatarInitialOf(item.name || '?'),
      avatarPath: item.avatarPath,
      role: item.isCreator ? MEMBER_ROLE_CREATOR : (item.isAdmin ? MEMBER_ROLE_ADMIN : MEMBER_ROLE_NONE),
      tag: item.tag,
      isChannel: s.chatKind === 'channel',
      isBasicGroup: s.chatKind === 'basic',
      isForum: s.isForum,
      isRestricted: item.isRestricted,
      isBanned: item.isBanned,
      canBeEdited: item.canBeEdited
    };
    this.sheetKind = 'manage';
    this.sheetOpen = true;
  }

  private runConfirm(): void {
    const item = this.confirmItem;
    if (item === null || this.confirmBusy) { return; }
    this.confirmBusy = true;
    const task: Promise<void> = this.confirmMode === 'unban'
      ? unbanMember(this.chatId, item.userId)
      : unrestrictMember(this.chatId, item.userId, item.isMember);
    task.then((): void => {
      if (!this.active) { return; }
      this.confirmBusy = false;
      this.closeSheet();
      showToast(str('ga_done'), 1400);
      this.reloadList();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.confirmBusy = false;
      showToast(gaErrorText(err.message, str('ga_failed')), 1700);
    });
  }

  private tabLabels(): string[] {
    const s = this.snapshot;
    const allLabel = s !== null && s.memberCount > 0
      ? `${str('ga_tab_all')} ${s.memberCount}` : str('ga_tab_all');
    const restLabel = s !== null && s.restrictedCount > 0
      ? `${str('ga_tab_restricted')} ${s.restrictedCount}` : str('ga_tab_restricted');
    const banLabel = s !== null && s.bannedCount > 0
      ? `${str('ga_tab_banned')} ${s.bannedCount}` : str('ga_tab_banned');
    if (this.kind() === 'channel') {
      return [allLabel, banLabel];
    }
    return [allLabel, restLabel, banLabel];
  }

  private openAddMembers(): void {
    const existingIds: number[] = this.rows
      .filter((r: SupergroupMemberRow): boolean => r.isMember && r.userId > 0)
      .map((r: SupergroupMemberRow): number => r.userId);
    const params: Record<string, Object> = {
      'addToChatId': this.chatId,
      'existingUserIds': existingIds
    };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/NewGroupPage', params })
      .catch((err: Error): void => { logE(`GroupMembersManagePage.openAddMembers failed: ${err.message}`); });
  }

  @Builder
  private activeSheetContent() {
    Column() {
      if (this.sheetKind === 'manage' && this.manageTarget !== null) {
        MemberManageSheet({
          target: this.manageTarget,
          viewer: this.viewerRights(),
          onDismiss: (): void => { this.closeSheet(); },
          onMutated: (): void => { this.loadSnapshot(); }
        });
      } else if (this.sheetKind === 'confirm' && this.confirmItem !== null) {
        GaConfirmSheetBody({
          title: this.confirmMode === 'unban' ? str('ga_unban_q') : str('ga_unrestrict_q'),
          targetName: this.confirmItem.name,
          targetSubtitle: this.confirmItem.subtitle,
          targetAvatar: this.confirmItem.avatarPath,
          targetInitials: avatarInitialOf(this.confirmItem.name || '?'),
          targetSeed: this.confirmItem.userId,
          message: this.confirmMode === 'unban'
            ? str('ga_unban_hint', this.confirmItem.name)
            : str('ga_unrestrict_hint'),
          confirmText: this.confirmMode === 'unban' ? str('ga_confirm_unban') : str('ga_restore_group_default'),
          busy: this.confirmBusy,
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => { this.runConfirm(); }
        });
      }
    }.width('100%');
  }

  private kind(): AdminChatKind {
    return this.snapshot?.chatKind ?? 'supergroup';
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column() { LoadingProgress().width(30).height(30).color(COLOR_PRIMARY); }
            .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error' || this.snapshot === null) {
          Column({ space: 12 }) {
            Text($r('app.string.load_failed')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY);
            Button($r('app.string.settings_retry')).onClick((): void => { this.loadSnapshot(); });
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else {
          Column() {
            // 搜索 + 三段筛选
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(16).fontColor([COLOR_TEXT_SECONDARY]);
                TextInput({ placeholder: str('ga_search_members_hint'), text: this.searchQuery })
                  .fontSize(14.5)
                  .backgroundColor(Color.Transparent)
                  .layoutWeight(1)
                  .onChange((v: string): void => { this.onSearchChange(v); });
              }
              .width('100%').height(40).padding({ left: 12, right: 12 })
              .borderRadius(20).backgroundColor(gaSurfaceBg(this.appDark))
              .alignItems(VerticalAlign.Center);

              if (this.kind() !== 'basic' && (this.snapshot.viewerIsCreator || this.snapshot.viewerRights.restrictMembers)) {
                GaSegmentedControl({
                  labels: this.tabLabels(),
                  selectedIndex: this.activeTab,
                  onSelect: (index: number): void => {
                    this.activeTab = index;
                    this.reloadList();
                  }
                });
              }
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 8,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: 8
            });

            if (this.listError !== '') {
              Column() {
                GaStatusNotice({
                  icon: 'sys.symbol.exclamationmark_circle',
                  tint: 'orange',
                  message: this.listError,
                  actionText: str('settings_retry'),
                  onAction: (): void => { this.reloadList(); }
                });
              }
              .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW), top: 12 });
            } else if (this.loadingList && this.rows.length === 0) {
              Column() { LoadingProgress().width(26).height(26).color(COLOR_PRIMARY); }
                .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else if (this.rows.length === 0) {
              Column({ space: 8 }) {
                Text(this.kind() === 'channel'
                  ? (this.activeTab === 1 ? str('ga_no_banned_members') : str('ga_no_members_found'))
                  : (this.activeTab === 1
                    ? str('ga_no_restricted_members')
                    : (this.activeTab === 2 ? str('ga_no_banned_members') : str('ga_no_members_found'))))
                  .fontSize(14.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else {
              List() {
                LazyForEach(this.rowsData, (item: ManagedMemberItem, idx: number) => {
                  ListItem() {
                    ManagedMemberListRow({
                      item,
                      showDivider: idx < this.rows.length - 1,
                      onOpenProfile: (uid: number): void => { navigateToProfile({ 'userId': uid }); },
                      onMore: (it: ManagedMemberItem): void => { this.openManage(it); }
                    });
                  }
                }, (item: ManagedMemberItem, index: number): string =>
                  guardKey(this.rowsData.keyTableId, index, `${item.userId}_${item.name}_${item.subtitle}_${item.tag}`));

                if (this.hasMore) {
                  ListItem() {
                    Row() {
                      if (this.loadingMore) {
                        LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
                      } else {
                        Text($r('app.string.load_more')).fontSize(13.5).fontColor(COLOR_PRIMARY);
                      }
                    }
                    .width('100%').height(46).justifyContent(FlexAlign.Center)
                    .onClick((): void => { this.loadMore(); });
                  }
                }
              }
              .layoutWeight(1)
              .width('100%')
              .scrollBar(BarState.Off)
              .cachedCount(6)
              .padding({
                left: gaHorizontalPad(this.screenW),
                right: gaHorizontalPad(this.screenW)
              })
              .contentEndOffset(this.bottomSafe + 24)
              .onReachEnd((): void => { this.loadMore(); });
            }
          }
          .width('100%').height('100%');
        }

        GaPageHeader({
          title: this.kind() === 'channel' ? str('ga_subscribers') : str('ga_group_members'),
          actionIcon: this.snapshot !== null && (this.snapshot.viewerIsCreator || this.snapshot.viewerRights.inviteUsers)
            ? 'sys.symbol.person_badge_plus' : '',
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.openAddMembers(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.sheetOpen, this.activeSheetContent(), {
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark),
        onDisappear: (): void => {
          this.sheetKind = '';
          this.manageTarget = null;
          this.confirmItem = null;
        }
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { this.handleShown(); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}

@Reusable
@Component
struct ManagedMemberListRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop item: ManagedMemberItem;
  @Prop showDivider: boolean = true;
  onOpenProfile: (uid: number) => void = (): void => {};
  onMore: (item: ManagedMemberItem) => void = (): void => {};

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
          Text(this.item.subtitle)
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);

        if (this.item.tag !== '' || this.item.isCreator || this.item.isAdmin) {
          Text(this.item.tag !== '' ? this.item.tag
            : (this.item.isCreator ? str('ga_creator') : str('ga_admin')))
            .fontSize(11).fontWeight(FontWeight.Medium)
            .fontColor(gaIconFg(this.item.isCreator || this.item.isAdmin ? 'green' : 'blue', this.appDark))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(gaSoftFill(this.item.isCreator || this.item.isAdmin ? 'green' : 'blue', this.appDark));
        }

        Row({ space: 2.5 }) {
          Row().width(3.2).height(3.2).borderRadius(1.6).backgroundColor(COLOR_TEXT_SECONDARY);
          Row().width(3.2).height(3.2).borderRadius(1.6).backgroundColor(COLOR_TEXT_SECONDARY);
          Row().width(3.2).height(3.2).borderRadius(1.6).backgroundColor(COLOR_TEXT_SECONDARY);
        }
        .width(28).height(36).justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
        .onClick((): void => { this.onMore(this.item); });
      }
      .width('100%').constraintSize({ minHeight: 58 }).padding({ top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onOpenProfile(this.item.userId); });

      if (this.showDivider) {
        GaDivider({ indent: 54 });
      }
    }
    .width('100%');
  }
}
