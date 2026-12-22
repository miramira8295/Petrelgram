import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  AdminChatKind, GroupAdminSnapshot, getJoinRequestsPage, loadGroupAdminSnapshot
} from '../../store/ChatAdminApi';
import { getChatStore, getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { allAdminRights } from '../../util/adminRights';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { mediaOnCount, MEDIA_PERMISSION_KEYS } from '../../util/chatPermissions';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  GROUP_ADMINS_LIST_DEST, GROUP_AUTO_DELETE_DEST, GROUP_EVENT_LOG_DEST, GROUP_INFO_EDIT_DEST,
  GROUP_INVITE_LINKS_DEST, GROUP_MEMBERS_MANAGE_DEST, GROUP_OWNERSHIP_DEST,
  GROUP_PERMISSIONS_DEST, GROUP_PINNED_MANAGE_DEST, GROUP_REACTIONS_DEST, GROUP_SAFETY_DEST,
  GROUP_TOPICS_DISCUSSION_DEST, navigateToGroupAdminSub, navigateToGroupJoinRequests
} from '../../util/groupAdminNav';
import { formatMemberCount } from '../../util/formatMemberCount';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader, GaStatusNotice,
  gaAutoDeleteSummary, gaHorizontalPad, gaIconFg, gaPageBg, gaSlowModeLabel, gaSoftFill,
  gaSurfaceBg
} from '../groupadmin/GroupAdminShared';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';

interface GroupAdminParam {
  chatId?: number;
}

@Builder
export function GroupAdminPageBuilder(): void {
  GroupAdminPage();
}

@Component
export struct GroupAdminPage {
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
  @State private loadError: string = '';
  @State private refreshing: boolean = false;
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private avatarPath: string = '';
  @State private requestCount: number = 0;
  @State private requestUserIds: number[] = [];
  @State private requestError: boolean = false;
  @State private pinnedCount: number = 0;
  @State private userEpoch: number = 0;
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

  private chatId: number = 0;
  private active: boolean = false;
  private initialized: boolean = false;
  private loadSeq: number = 0;
  private unsubUsers: (() => void) | null = null;
  private unsubPending: (() => void) | null = null;
  private unsubChat: (() => void) | null = null;

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) { this.userEpoch++; }
    });
    this.unsubPending = getTdClient().onUpdate('updateChatPendingJoinRequests', (u: TdObject): void => {
      if (!this.active || ((u['chat_id'] as number | undefined) ?? 0) !== this.chatId) { return; }
      const info = u['pending_join_requests'] as TdObject | undefined;
      this.requestCount = (info?.['total_count'] as number | undefined) ?? 0;
      const ids = (info?.['user_ids'] as number[] | undefined) ?? [];
      this.requestUserIds = ids.slice(0, 3);
      for (const uid of this.requestUserIds) { getUserStore().ensure(uid); }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadSeq++;
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
    this.unsubPending?.();
    this.unsubPending = null;
    this.unsubChat?.();
    this.unsubChat = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as GroupAdminParam | undefined;
    const nextChatId = param?.chatId ?? 0;
    if (this.initialized && nextChatId === this.chatId) {
      return;
    }
    this.chatId = nextChatId;
    this.initialized = true;
    this.unsubChat?.();
    if (this.chatId !== 0) {
      this.unsubChat = getChatStore().subscribeChat(this.chatId, (): void => {
        if (!this.active) { return; }
        const entry = getChatStore().entryOf(this.chatId);
        if (entry !== undefined) {
          this.requestCount = entry.pendingJoinRequestsCount ?? this.requestCount;
          if (entry.avatarPath !== '') { this.avatarPath = entry.avatarPath; }
        }
      });
    }
    this.refresh(true);
  }

  private handleShown(): void {
    markChatDestShown(this.chatDestToken);
    if (this.initialized && this.loadState === 'ready') {
      this.refresh(false);
    }
  }

  private goBack(): void {
    this.navStack?.pop();
  }

  private refresh(initial: boolean): void {
    if (this.chatId === 0) {
      this.loadState = 'error';
      this.loadError = str('load_failed');
      return;
    }
    const seq = ++this.loadSeq;
    if (initial) {
      this.loadState = 'loading';
      this.loadError = '';
    } else {
      this.refreshing = true;
    }
    loadGroupAdminSnapshot(this.chatId).then((snap: GroupAdminSnapshot): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.snapshot = snap;
      const cachedEntry = getChatStore().entryOf(this.chatId);
      if (cachedEntry !== undefined && cachedEntry.avatarPath !== '') {
        this.avatarPath = cachedEntry.avatarPath;
      } else if (snap.avatarFileId > 0) {
        this.downloadAvatar(snap.avatarFileId, seq);
      }
      this.requestCount = snap.pendingJoinRequestsCount;
      this.requestUserIds = snap.pendingJoinRequestUserIds.slice(0, 3);
      for (const uid of this.requestUserIds) { getUserStore().ensure(uid); }
      this.loadState = 'ready';
      this.refreshing = false;
      this.loadPinnedCount(seq);
      if (this.canApproveRequests(snap)) {
        this.loadPendingRequests(seq);
      } else {
        this.requestError = false;
      }
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      logE(`GroupAdminPage.refresh failed: ${err.message}`);
      this.refreshing = false;
      if (initial || this.snapshot === null) {
        this.loadState = 'error';
        this.loadError = err.message || str('load_failed');
      }
    });
  }

  private downloadAvatar(fileId: number, seq: number): void {
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = fileId;
    req['priority'] = 1;
    req['synchronous'] = true;
    getTdClient().send(req, 15000).then((file: TdObject): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      const local = file['local'] as TdObject | undefined;
      if (local?.['is_downloading_completed'] === true) {
        const path = (local['path'] as string | undefined) ?? '';
        if (path !== '') { this.avatarPath = path; }
      }
    }).catch((): void => {});
  }

  private loadPendingRequests(seq: number): void {
    getJoinRequestsPage(this.chatId, '', '', 0, 0, 3).then((page): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.requestError = false;
      if (page.totalCount >= 0) {
        this.requestCount = page.totalCount;
      }
      this.requestUserIds = page.requests.map((r): number => r.userId).slice(0, 3);
      for (const uid of this.requestUserIds) { getUserStore().ensure(uid); }
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      logE(`GroupAdminPage.requests failed: ${err.message}`);
      this.requestError = true;
    });
  }

  private loadPinnedCount(seq: number): void {
    const req: TdRequest = { '@type': 'getChatMessageCount' };
    req['chat_id'] = this.chatId;
    req['filter'] = { '@type': 'searchMessagesFilterPinned' } as TdObject;
    req['return_local'] = false;
    getTdClient().send(req, 12000).then((res: TdObject): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.pinnedCount = (res['count'] as number | undefined) ?? 0;
    }).catch((): void => {});
  }

  private kind(): AdminChatKind {
    return this.snapshot?.chatKind ?? 'supergroup';
  }

  private canApproveRequests(snap: GroupAdminSnapshot): boolean {
    return snap.viewerIsCreator || snap.viewerRights.inviteUsers;
  }

  private isChannel(): boolean {
    return this.snapshot?.chatKind === 'channel';
  }

  private canChangeInfo(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerRights.changeInfo);
  }

  private canInvite(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerRights.inviteUsers);
  }

  private canEditPermissionsAndSlow(): boolean {
    const s = this.snapshot;
    return s !== null && s.chatKind !== 'channel' &&
      (s.viewerIsCreator || s.viewerRights.restrictMembers);
  }

  private canRestrict(): boolean {
    const s = this.snapshot;
    return s !== null && (s.chatKind === 'supergroup' || s.chatKind === 'channel') &&
      (s.viewerIsCreator || s.viewerRights.restrictMembers);
  }

  private canPin(): boolean {
    const s = this.snapshot;
    if (s === null) { return false; }
    if (s.chatKind === 'channel') {
      return s.viewerIsCreator || s.viewerRights.editMessages;
    }
    return s.viewerIsCreator || s.viewerRights.pinMessages;
  }

  private canAutoDelete(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerRights.changeInfo);
  }

  private canViewMembers(): boolean {
    const s = this.snapshot;
    return s !== null && s.canGetMembers;
  }

  private canViewAdmins(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerStatusType === 'chatMemberStatusAdministrator');
  }

  private canViewEventLog(): boolean {
    const s = this.snapshot;
    return s !== null && s.chatKind !== 'basic' &&
      (s.viewerIsCreator || s.viewerStatusType === 'chatMemberStatusAdministrator');
  }

  private canOpenSafety(): boolean {
    const s = this.snapshot;
    if (s === null) { return false; }
    if (s.viewerIsCreator) { return true; }
    return s.chatKind !== 'basic' &&
      (s.viewerRights.changeInfo || s.canToggleAggressiveAntiSpam || s.canHideMembers);
  }

  private hasMembersSection(): boolean {
    const s = this.snapshot;
    if (s === null) { return false; }
    return this.canViewMembers() || this.canViewAdmins() ||
      this.canEditPermissionsAndSlow() || this.canRestrict() ||
      (this.canApproveRequests(s) && !this.requestError && this.requestCount === 0);
  }

  private hasSettingsSection(): boolean {
    const s = this.snapshot;
    if (s === null) { return false; }
    return this.canChangeInfo() ||
      (s.chatKind === 'supergroup' && this.canEditPermissionsAndSlow()) ||
      this.canAutoDelete() || this.canPin() || this.canOpenSafety() ||
      this.canManageReactions() || this.canManageTopicsOrDiscussion();
  }

  private quickActionCount(): number {
    return (this.canInvite() ? 2 : 0) + (this.canViewEventLog() ? 1 : 0);
  }

  private canManageReactions(): boolean {
    const s = this.snapshot;
    return s !== null && (s.viewerIsCreator || s.viewerRights.changeInfo);
  }

  private canManageTopicsOrDiscussion(): boolean {
    const s = this.snapshot;
    return s !== null && s.chatKind !== 'basic' &&
      (s.viewerIsCreator || s.viewerRights.changeInfo || s.viewerRights.manageTopics);
  }

  private safetySummary(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    let count: number = 0;
    if (s.hasAggressiveAntiSpamEnabled) { count++; }
    if (s.hasHiddenMembers) { count++; }
    if (s.hasProtectedContent) { count++; }
    return count > 0 ? str('ga_safety_on_count', String(count)) : '';
  }

  private reactionsSummary(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    if (s.availableReactions.mode === 'all') { return str('ga_reactions_all'); }
    if (s.availableReactions.mode === 'none') { return str('ga_reactions_none'); }
    return str('ga_reactions_some_count', String(s.availableReactions.emojis.length));
  }

  private topicsDiscussionSummary(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    if (s.chatKind === 'channel') {
      return s.linkedChatId !== 0 ? str('ga_discussion_linked') : str('ga_discussion_unlinked');
    }
    return s.isForum ? str('ga_topics_on') : '';
  }

  private roleBadge(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    if (s.viewerIsCreator) { return str('ga_creator'); }
    return s.viewerStatusType === 'chatMemberStatusAdministrator' ? str('ga_admin') : '';
  }

  private groupTypeSubtitle(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    const kindLabel: string = s.chatKind === 'basic'
      ? str('ga_kind_basic')
      : (s.chatKind === 'channel' ? str('ga_kind_channel')
        : (s.isForum ? str('ga_kind_forum') : str('ga_kind_supergroup')));
    const countLabel: string = s.memberCount > 0
      ? str('subtitle_member_count', formatMemberCount(s.memberCount),
        s.chatKind === 'channel' ? str('subscribers_word') : str('members_word'))
      : '';
    return countLabel !== '' ? `${kindLabel} · ${countLabel}` : kindLabel;
  }

  private groupTypeValue(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    if (s.chatKind === 'basic') { return str('ga_kind_basic'); }
    return s.username !== '' ? str('ga_public_group') : str('ga_private_group');
  }

  private restrictedSummary(): string {
    const s = this.snapshot;
    if (s === null) { return ''; }
    if (s.restrictedCount === 0 && s.bannedCount === 0) {
      return '';
    }
    return str('ga_restricted_banned_summary', String(s.restrictedCount), String(s.bannedCount));
  }

  private openAddMembers(): void {
    const params: Record<string, Object> = { 'addToChatId': this.chatId };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/NewGroupPage', params })
      .catch((err: Error): void => { logE(`GroupAdminPage.openAddMembers failed: ${err.message}`); });
  }

  @Builder
  private stackedRequestAvatars() {
    Row() {
      ForEach(this.requestUserIds, (uid: number, index: number) => {
        Stack() {
          AvatarView({
            avatarPath: this.userEpoch < 0 ? '' : getUserStore().avatarPath(uid),
            animPath: '',
            animationPaused: true,
            initials: avatarInitialOf(getUserStore().displayName(uid) || '?'),
            colorSeed: uid,
            avatarSize: 26
          });
        }
        .border({ width: 1.5, color: gaSoftFill('green', this.appDark) })
        .borderRadius(10)
        .margin({ left: index === 0 ? 0 : -8 });
      }, (uid: number, index: number): string => `reqav_${index}_${uid}_${this.userEpoch}`);
    }
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  private quickActionTile(icon: string, label: string, action: () => void) {
    Column({ space: 6 }) {
      SymbolGlyph($r(icon))
        .fontSize(21)
        .fontColor([gaIconFg('green', this.appDark)]);
      Text(label)
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .layoutWeight(1)
    .height(72)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .borderRadius(16)
    .backgroundColor(gaSurfaceBg(this.appDark))
    .onClick(action);
  }

  private edgeBlurTopActive(): boolean {
    return edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop);
  }

  private edgeBlurBottomActive(): boolean {
    return edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom);
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column({ space: 10 }) {
            LoadingProgress().width(30).height(30).color(COLOR_PRIMARY);
            Text($r('app.string.ga_loading')).fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error' || this.snapshot === null) {
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(32).fontColor([COLOR_TEXT_SECONDARY]);
            Text(this.loadError !== '' ? this.loadError : $r('app.string.load_failed'))
              .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).textAlign(TextAlign.Center);
            Button($r('app.string.settings_retry'))
              .height(40)
              .padding({ left: 22, right: 22 })
              .borderRadius(20)
              .backgroundColor(COLOR_PRIMARY)
              .onClick((): void => { this.refresh(true); });
          }
          .width('100%').height('100%').padding({ left: 24, right: 24 })
          .justifyContent(FlexAlign.Center);
        } else {
          Scroll() {
            Column() {
              // ── 群身份卡 ──
              Row({ space: 12 }) {
                AvatarView({
                  avatarPath: this.avatarPath,
                  animPath: '',
                  animationPaused: true,
                  initials: avatarInitialOf(this.snapshot.title || '?'),
                  colorSeed: this.chatId,
                  avatarSize: 54
                });
                Column({ space: 3 }) {
                  Text(this.snapshot.title)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(this.groupTypeSubtitle())
                    .fontSize(13)
                    .fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1);

                if (this.canChangeInfo()) {
                  Button({ type: ButtonType.Circle }) {
                    SymbolGlyph($r('sys.symbol.square_and_pencil'))
                      .fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
                  }
                  .width(38).height(38)
                  .backgroundColor(gaSurfaceBg(this.appDark))
                  .onClick((): void => {
                    navigateToGroupAdminSub(GROUP_INFO_EDIT_DEST, { 'chatId': this.chatId });
                  });
                }
              }
              .width('100%')
              .padding({ top: 10, bottom: 14 })
              .alignItems(VerticalAlign.Center);

              if (this.snapshot.fullInfoLoaded === false) {
                Column() {
                  GaStatusNotice({
                    icon: 'sys.symbol.exclamationmark_circle',
                    tint: 'orange',
                    message: str('ga_full_info_stale'),
                    actionText: str('settings_retry'),
                    onAction: (): void => { this.refresh(true); }
                  });
                }
                .margin({ bottom: 12 });
              }

              // ── 待审申请横幅 / 分区错误重试条 ──
              if (this.canApproveRequests(this.snapshot)) {
                if (this.requestError) {
                  Column() {
                    GaStatusNotice({
                      icon: 'sys.symbol.arrow_clockwise',
                      tint: 'orange',
                      message: str('ga_requests_load_failed'),
                      actionText: str('settings_retry'),
                      onAction: (): void => { this.loadPendingRequests(this.loadSeq); }
                    });
                  }
                  .margin({ bottom: 12 });
                } else if (this.requestCount > 0) {
                  Row({ space: 10 }) {
                    if (this.requestUserIds.length > 0) {
                      this.stackedRequestAvatars();
                    }
                    Text(str('ga_pending_requests_banner', String(this.requestCount)))
                      .fontSize(14.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(gaIconFg('green', this.appDark))
                      .layoutWeight(1);
                    Text($r('app.string.ga_review_now'))
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(gaIconFg('green', this.appDark));
                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(13)
                      .fontColor([gaIconFg('green', this.appDark)]);
                  }
                  .width('100%')
                  .height(48)
                  .padding({ left: 12, right: 12 })
                  .margin({ bottom: 12 })
                  .borderRadius(14)
                  .backgroundColor(gaSoftFill('green', this.appDark))
                  .alignItems(VerticalAlign.Center)
                  .onClick((): void => {
                    navigateToGroupJoinRequests(this.chatId);
                  });
                }
              }

              // ── 快捷操作（多项用卡片，单项回归列表行）──
              if (this.quickActionCount() > 1) {
                Row({ space: 10 }) {
                  if (this.canInvite()) {
                    this.quickActionTile('sys.symbol.person_badge_plus', str('ng_add_members'), (): void => {
                      this.openAddMembers();
                    });
                    this.quickActionTile('sys.symbol.link', str('ga_invite_links_title'), (): void => {
                      navigateToGroupAdminSub(GROUP_INVITE_LINKS_DEST, { 'chatId': this.chatId });
                    });
                  }
                  if (this.canViewEventLog()) {
                    this.quickActionTile('sys.symbol.clock', str('ga_event_log_title'), (): void => {
                      navigateToGroupAdminSub(GROUP_EVENT_LOG_DEST, { 'chatId': this.chatId });
                    });
                  }
                }
                .width('100%')
                .margin({ bottom: 6 });
              } else if (this.quickActionCount() === 1 && this.canViewEventLog()) {
                GaNavRow({
                  icon: 'sys.symbol.clock',
                  tint: 'blue',
                  title: str('ga_event_log_title'),
                  showDivider: false,
                  onTap: (): void => {
                    navigateToGroupAdminSub(GROUP_EVENT_LOG_DEST, { 'chatId': this.chatId });
                  }
                });
              }

              // ── 成员与权限 ──
              if (this.hasMembersSection()) {
                GaSectionHeader({ title: this.isChannel() ? str('ga_section_subscribers_rights') : str('ga_section_members_rights') });
                if (this.canViewMembers()) {
                  GaNavRow({
                    icon: 'sys.symbol.person_2',
                    tint: 'green',
                    title: this.isChannel() ? str('ga_subscribers') : str('ga_group_members'),
                    valueText: this.snapshot.memberCount > 0 ? str('ga_count_people', String(this.snapshot.memberCount)) : '',
                    showDivider: this.canViewAdmins() || this.canEditPermissionsAndSlow() || this.canRestrict() ||
                      (this.canApproveRequests(this.snapshot) && !this.requestError && this.requestCount === 0),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_MEMBERS_MANAGE_DEST, { 'chatId': this.chatId, 'initialTab': 'all' });
                    }
                  });
                }
                if (this.canViewAdmins()) {
                  GaNavRow({
                    icon: 'sys.symbol.checkmark_shield',
                    tint: 'blue',
                    title: str('ga_admins_title'),
                    valueText: this.snapshot.adminCount > 0 ? str('ga_count_people', String(this.snapshot.adminCount)) : '',
                    showDivider: this.canEditPermissionsAndSlow() || this.canRestrict() ||
                      (this.canApproveRequests(this.snapshot) && !this.requestError && this.requestCount === 0),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_ADMINS_LIST_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canEditPermissionsAndSlow()) {
                  GaNavRow({
                    icon: 'sys.symbol.slider_horizontal_2',
                    tint: 'purple',
                    title: str('ga_member_rights'),
                    valueText: str('ga_send_content_count',
                      String(mediaOnCount(this.snapshot.permissions)),
                      String(MEDIA_PERMISSION_KEYS.length)),
                    showDivider: this.canRestrict() ||
                      (this.canApproveRequests(this.snapshot) && !this.requestError && this.requestCount === 0),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_PERMISSIONS_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canRestrict()) {
                  GaNavRow({
                    icon: 'sys.symbol.nosign',
                    tint: 'orange',
                    title: this.isChannel() ? str('ga_banned_subscribers') : str('ga_restricted_and_banned'),
                    valueText: this.isChannel()
                      ? (this.snapshot.bannedCount > 0 ? String(this.snapshot.bannedCount) : '')
                      : this.restrictedSummary(),
                    showDivider: this.canApproveRequests(this.snapshot) && !this.requestError && this.requestCount === 0,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_MEMBERS_MANAGE_DEST, {
                        'chatId': this.chatId,
                        'initialTab': this.isChannel() ? 'banned' : 'restricted'
                      });
                    }
                  });
                }
                if (this.canApproveRequests(this.snapshot) && !this.requestError && this.requestCount === 0) {
                  GaNavRow({
                    icon: 'sys.symbol.person_badge_plus',
                    tint: 'green',
                    title: this.isChannel() ? str('ga_channel_join_requests') : str('ga_join_requests_title'),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupJoinRequests(this.chatId);
                    }
                  });
                }
              }

              // ── 群/频道设置 ──
              if (this.hasSettingsSection()) {
                GaSectionHeader({ title: this.isChannel() ? str('ga_section_channel_settings') : str('ga_section_settings') });
                if (this.canChangeInfo()) {
                  GaNavRow({
                    icon: 'sys.symbol.globe_badge_message',
                    tint: 'blue',
                    title: this.isChannel() ? str('ga_channel_type_and_link') : str('ga_group_type_and_join'),
                    valueText: this.groupTypeValue(),
                    showDivider: (this.snapshot.chatKind === 'supergroup' && this.canEditPermissionsAndSlow()) ||
                      this.canAutoDelete() || this.canPin() || this.canOpenSafety() ||
                      this.canManageReactions() || this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_INFO_EDIT_DEST, { 'chatId': this.chatId, 'initialTab': 'type' });
                    }
                  });
                }
                if (this.snapshot.chatKind === 'supergroup' && this.canEditPermissionsAndSlow()) {
                  GaNavRow({
                    icon: 'sys.symbol.timer',
                    tint: 'orange',
                    title: str('ga_slow_mode'),
                    valueText: gaSlowModeLabel(this.snapshot.slowModeDelay),
                    showDivider: this.canAutoDelete() || this.canPin() || this.canOpenSafety() ||
                      this.canManageReactions() || this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_PERMISSIONS_DEST, { 'chatId': this.chatId, 'initialTab': 'slow' });
                    }
                  });
                }
                if (this.canAutoDelete()) {
                  GaNavRow({
                    icon: 'sys.symbol.clock',
                    tint: 'blue',
                    title: str('cp_auto_delete_title'),
                    valueText: gaAutoDeleteSummary(this.snapshot.autoDeleteTime),
                    showDivider: this.canPin() || this.canOpenSafety() ||
                      this.canManageReactions() || this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_AUTO_DELETE_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canPin()) {
                  GaNavRow({
                    icon: 'sys.symbol.pin',
                    tint: 'purple',
                    title: str('ga_pinned_messages'),
                    valueText: this.pinnedCount > 0 ? str('ga_count_items', String(this.pinnedCount)) : '',
                    showDivider: this.canOpenSafety() || this.canManageReactions() || this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_PINNED_MANAGE_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canOpenSafety()) {
                  GaNavRow({
                    icon: 'sys.symbol.checkmark_shield',
                    tint: 'green',
                    title: str('ga_safety_title'),
                    valueText: this.safetySummary(),
                    showDivider: this.canManageReactions() || this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_SAFETY_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canManageReactions()) {
                  GaNavRow({
                    icon: 'sys.symbol.face_smiling',
                    tint: 'purple',
                    title: str('ga_reactions_title'),
                    valueText: this.reactionsSummary(),
                    showDivider: this.canManageTopicsOrDiscussion(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_REACTIONS_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canManageTopicsOrDiscussion()) {
                  GaNavRow({
                    icon: 'sys.symbol.hash',
                    tint: 'blue',
                    title: str('ga_topics_discussion_title'),
                    valueText: this.topicsDiscussionSummary(),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_TOPICS_DISCUSSION_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
              }

              // ── 所有权（仅群主/频道所有者可见）──
              if (this.snapshot.viewerIsCreator) {
                GaSectionHeader({ title: this.isChannel() ? str('ga_channel_owner_actions') : str('ga_ownership_section') });
                GaNavRow({
                  icon: 'sys.symbol.arrow_left_arrow_right',
                  tint: 'red',
                  title: str('ga_ownership_title'),
                  showDivider: false,
                  onTap: (): void => {
                    navigateToGroupAdminSub(GROUP_OWNERSHIP_DEST, { 'chatId': this.chatId });
                  }
                });
              }

              // 身份说明页脚（只读，不提供身份切换）
              if (this.roleBadge() !== '') {
                Text(str('ga_role_footer_note', this.roleBadge()))
                  .fontSize(12)
                  .lineHeight(18)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%')
                  .padding({ top: 18, bottom: 8 });
              }
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 6,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
          .onAreaChange((_old: Area, area: Area): void => {
            const h: number = Number(area.height);
            if (h > 0 && Math.abs(h - this.scrollViewH) > 0.5) { this.scrollViewH = h; }
          })
          .attributeModifier(this.edgeBlur.bind(
            edgeBlurRadiusOf(this.edgeBlurTopActive() || this.edgeBlurBottomActive()),
            this.scrollViewH, this.edgeBlurTopActive(), this.edgeBlurBottomActive()));
        }

        GaPageHeader({
          title: this.isChannel() ? str('ga_channel_title') : str('ga_title'),
          badgeText: this.roleBadge(),
          busy: this.refreshing,
          onBack: (): void => { this.goBack(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { this.handleShown(); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
