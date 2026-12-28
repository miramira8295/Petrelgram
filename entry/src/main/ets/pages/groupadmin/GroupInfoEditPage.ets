import { HdsNavDestination } from '@kit.UIDesignKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import {
  GroupAdminSnapshot, checkUsernameAvailable, loadGroupAdminSnapshot,
  setAllHistoryAvailable, setChatDescription, setChatPhotoFromFile, setChatTitle,
  setJoinByRequest, setPublicUsername, upgradeBasicGroupToSupergroup
} from '../../store/ChatAdminApi';
import { getChatStore, getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  GROUP_INVITE_LINKS_DEST, navigateToGroupAdminSub, navigateToGroupJoinRequests,
  replaceChatStackForUpgradedGroup
} from '../../util/groupAdminNav';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaNavRow, GaPageHeader, GaSectionHeader, GaStatusNotice,
  GaToggleRow, gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface InfoEditParam {
  chatId?: number;
  initialTab?: string; // '' | 'type'
}

@Builder
export function GroupInfoEditPageBuilder(): void {
  GroupInfoEditPage();
}

@Component
export struct GroupInfoEditPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private mode: string = 'info'; // info | type
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private avatarPath: string = '';
  @State private origTitle: string = '';
  @State private draftTitle: string = '';
  @State private origBio: string = '';
  @State private draftBio: string = '';
  @State private origUsername: string = '';
  @State private draftUsername: string = '';
  @State private usernameIssue: string = '';
  @State private isPublicDraft: boolean = false;
  @State private joinByRequest: boolean = false;
  @State private allHistory: boolean = false;
  @State private saving: boolean = false;
  @State private confirmOpen: boolean = false;
  @State private confirmKind: string = ''; // clearBio | makePrivate | upgradeSupergroup

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private openedDirectlyInType: boolean = false;
  private usernameTimer: number = -1;

  aboutToAppear(): void { this.active = true; }

  aboutToDisappear(): void {
    this.active = false;
    if (this.usernameTimer !== -1) { clearTimeout(this.usernameTimer); this.usernameTimer = -1; }
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as InfoEditParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.openedDirectlyInType = param?.initialTab === 'type';
    this.mode = this.openedDirectlyInType ? 'type' : 'info';
    this.initialized = true;
    this.load();
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      this.origTitle = snap.title;
      this.draftTitle = snap.title;
      this.origBio = snap.description;
      this.draftBio = snap.description;
      this.origUsername = snap.username;
      this.draftUsername = snap.username;
      this.isPublicDraft = snap.username !== '';
      this.joinByRequest = snap.joinByRequest;
      this.allHistory = snap.isAllHistoryAvailable;
      const entry = getChatStore().entryOf(this.chatId);
      this.avatarPath = entry?.avatarPath ?? '';
      if (this.avatarPath === '' && snap.avatarFileId > 0) {
        this.downloadAvatar(snap.avatarFileId);
      }
      this.loadState = 'ready';
    }).catch((): void => {
      if (this.active) { this.loadState = 'error'; }
    });
  }

  private downloadAvatar(fileId: number): void {
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = fileId;
    req['priority'] = 1;
    req['synchronous'] = true;
    getTdClient().send(req, 15000).then((file: TdObject): void => {
      if (!this.active) { return; }
      const local = file['local'] as TdObject | undefined;
      if (local?.['is_downloading_completed'] === true) {
        const path = (local['path'] as string | undefined) ?? '';
        if (path !== '') { this.avatarPath = path; }
      }
    }).catch((): void => {});
  }

  private canEditInfo(): boolean {
    const snap = this.snapshot;
    return snap !== null && (snap.viewerIsCreator || snap.viewerRights.changeInfo);
  }

  private canEditJoinByRequest(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind === 'supergroup' &&
      (snap.viewerIsCreator || snap.viewerRights.restrictMembers);
  }

  private canEditAllHistory(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind === 'supergroup' && this.origUsername === '' &&
      (snap.viewerIsCreator || snap.viewerRights.changeInfo);
  }

  private canManageInvites(): boolean {
    const snap = this.snapshot;
    return snap !== null && (snap.viewerIsCreator || snap.viewerRights.inviteUsers);
  }

  private pickAvatar(): void {
    if (this.saving || this.chatId === 0 || !this.canEditInfo()) { return; }
    const picker = new photoAccessHelper.PhotoViewPicker();
    const opts = new photoAccessHelper.PhotoSelectOptions();
    opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opts.maxSelectNumber = 1;
    picker.select(opts).then((res): void => {
      if (!this.active || res.photoUris.length === 0) { return; }
      const uri = res.photoUris[0];
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const dst = `${ctx.cacheDir}/group_avatar_${this.chatId}_${Date.now()}.jpg`;
      try {
        const srcFile = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
        const dstFile = fileIo.openSync(dst, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        fileIo.copyFileSync(srcFile.fd, dstFile.fd);
        fileIo.closeSync(srcFile);
        fileIo.closeSync(dstFile);
      } catch (e) {
        logE(`GroupInfoEditPage.copyAvatar failed: ${(e as Error).message}`);
        showToast(str('ga_failed'), 1600);
        return;
      }
      this.saving = true;
      setChatPhotoFromFile(this.chatId, dst).then((): void => {
        if (!this.active) { return; }
        this.saving = false;
        this.avatarPath = dst;
        showToast(str('ga_avatar_updated'), 1400);
      }).catch((err: TdError): void => {
        if (!this.active) { return; }
        this.saving = false;
        showToast(gaErrorText(err.message, str('ga_failed')), 1800);
      });
    }).catch((): void => {});
  }

  private hasInfoChanges(): boolean {
    return this.canEditInfo() && (
      this.draftTitle.trim() !== this.origTitle.trim() ||
      this.draftBio.trim() !== this.origBio.trim()
    );
  }

  private hasTypeChanges(): boolean {
    const snap = this.snapshot;
    if (snap === null || !snap.viewerIsCreator ||
      (snap.chatKind !== 'supergroup' && snap.chatKind !== 'channel')) {
      return false;
    }
    const targetUsername = this.isPublicDraft ? this.draftUsername.trim() : '';
    return targetUsername !== this.origUsername;
  }

  private async saveInfo(confirmedClearBio: boolean = false): Promise<void> {
    if (this.saving || !this.canEditInfo() || !this.hasInfoChanges()) { return; }
    const nextTitle = this.draftTitle.trim();
    const nextBio = this.draftBio.trim();
    if (nextTitle === '') {
      showToast(str('ng_group_name'), 1400);
      return;
    }
    if (this.origBio.trim() !== '' && nextBio === '' && !confirmedClearBio) {
      this.confirmKind = 'clearBio';
      this.confirmOpen = true;
      return;
    }
    this.saving = true;
    const errors: string[] = [];
    if (nextTitle !== this.origTitle.trim()) {
      try {
        await setChatTitle(this.chatId, nextTitle);
        this.origTitle = nextTitle;
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (nextBio !== this.origBio.trim()) {
      try {
        await setChatDescription(this.chatId, nextBio);
        this.origBio = nextBio;
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (!this.active) { return; }
    this.saving = false;
    if (errors.length > 0) {
      showToast(gaErrorText(errors[0], str('ga_failed')), 1800);
    } else {
      showToast(str('ga_saved'), 1400);
    }
  }

  private onUsernameInput(value: string): void {
    this.draftUsername = value;
    this.usernameIssue = '';
    if (this.usernameTimer !== -1) { clearTimeout(this.usernameTimer); }
    const trimmed = value.trim();
    if (trimmed === '' || trimmed === this.origUsername) { return; }
    this.usernameTimer = setTimeout((): void => {
      checkUsernameAvailable(this.chatId, trimmed).then((issue: string): void => {
        if (this.active && this.draftUsername.trim() === trimmed) {
          this.usernameIssue = issue;
        }
      }).catch((): void => {});
    }, 350);
  }

  private saveType(confirmedPrivate: boolean = false): void {
    const snap = this.snapshot;
    if (this.saving || snap === null || snap.supergroupId === 0 || !snap.viewerIsCreator) { return; }
    const nextUsername = this.isPublicDraft ? this.draftUsername.trim() : '';
    if (this.origUsername !== '' && nextUsername === '' && !confirmedPrivate) {
      this.confirmKind = 'makePrivate';
      this.confirmOpen = true;
      return;
    }
    if (nextUsername !== '' && this.usernameIssue !== '') {
      showToast(this.usernameIssue, 1800);
      return;
    }
    this.saving = true;
    const check: Promise<string> = nextUsername === '' || nextUsername === this.origUsername
      ? Promise.resolve('') : checkUsernameAvailable(this.chatId, nextUsername);
    check.then((issue: string): Promise<void> => {
      if (issue !== '') { return Promise.reject(new TdError(400, issue)); }
      return setPublicUsername(snap.supergroupId, nextUsername);
    }).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.origUsername = nextUsername;
      this.draftUsername = nextUsername;
      this.isPublicDraft = nextUsername !== '';
      showToast(nextUsername === '' ? str('ga_now_private') : str('ga_public_link_set', nextUsername), 1700);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  private toggleJoinApproval(next: boolean): void {
    const snap = this.snapshot;
    if (snap === null || snap.supergroupId === 0 || !this.canEditJoinByRequest()) { return; }
    const prev = this.joinByRequest;
    this.joinByRequest = next;
    setJoinByRequest(snap.supergroupId, next).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.joinByRequest = prev;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  private toggleAllHistory(next: boolean): void {
    const snap = this.snapshot;
    if (snap === null || snap.supergroupId === 0 || !this.canEditAllHistory()) { return; }
    const prev = this.allHistory;
    this.allHistory = next;
    setAllHistoryAvailable(snap.supergroupId, next).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.allHistory = prev;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  private runUpgradeSupergroup(): void {
    if (this.saving || this.chatId === 0) { return; }
    this.saving = true;
    upgradeBasicGroupToSupergroup(this.chatId).then((newChatId: number): void => {
      if (!this.active) { return; }
      this.saving = false;
      if (newChatId === 0) {
        showToast(str('ga_failed'), 1800);
        return;
      }
      showToast(str('ga_upgrade_done'), 1600);
      replaceChatStackForUpgradedGroup(this.chatId, newChatId);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  @Builder
  private confirmSheet() {
    GaConfirmSheetBody({
      title: this.confirmKind === 'clearBio'
        ? str('ga_clear_bio_q')
        : (this.confirmKind === 'upgradeSupergroup' ? str('ga_upgrade_supergroup_q') : str('ga_make_private_q')),
      message: this.confirmKind === 'clearBio'
        ? str('ga_clear_bio_hint')
        : (this.confirmKind === 'upgradeSupergroup' ? str('ga_upgrade_supergroup_hint') : str('ga_make_private_hint')),
      confirmText: this.confirmKind === 'clearBio'
        ? str('ga_clear_bio')
        : (this.confirmKind === 'upgradeSupergroup' ? str('ga_upgrade_confirm') : str('ga_confirm_private')),
      danger: this.confirmKind !== 'upgradeSupergroup',
      busy: this.saving,
      onCancel: (): void => { this.confirmOpen = false; },
      onConfirm: (): void => {
        this.confirmOpen = false;
        if (this.confirmKind === 'clearBio') { this.saveInfo(true); }
        else if (this.confirmKind === 'upgradeSupergroup') { this.runUpgradeSupergroup(); }
        else { this.saveType(true); }
      }
    });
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
            Button($r('app.string.settings_retry')).onClick((): void => { this.load(); });
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.mode === 'type') {
          Scroll() {
            Column({ space: 10 }) {
              if (this.snapshot.chatKind === 'basic') {
                Column({ space: 10 }) {
                  Stack({ alignContent: Alignment.Center }) {
                    SymbolGlyph($r('sys.symbol.person_2'))
                      .fontSize(28).fontColor([gaIconFg('green', this.appDark)]);
                  }
                  .width(64).height(64).borderRadius(20)
                  .backgroundColor(gaSoftFill('green', this.appDark));
                  Text($r('app.string.ga_kind_basic'))
                    .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
                  Text($r('app.string.ga_basic_group_type_note'))
                    .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY)
                    .textAlign(TextAlign.Center).padding({ left: 10, right: 10 });
                }.width('100%').padding({ top: 18, bottom: 10 }).alignItems(HorizontalAlign.Center);

                if (this.canManageInvites()) {
                  GaNavRow({
                    icon: 'sys.symbol.link',
                    tint: 'green',
                    title: str('ga_invite_links_title'),
                    showDivider: this.snapshot.viewerIsCreator,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_INVITE_LINKS_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.snapshot.viewerIsCreator) {
                  GaNavRow({
                    icon: 'sys.symbol.arrow_up_circle',
                    tint: 'blue',
                    title: str('ga_upgrade_supergroup_title'),
                    subtitle: str('ga_upgrade_supergroup_desc'),
                    showDivider: false,
                    onTap: (): void => {
                      this.confirmKind = 'upgradeSupergroup';
                      this.confirmOpen = true;
                    }
                  });
                  Text($r('app.string.ga_upgrade_note'))
                    .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                    .width('100%').padding({ top: 4, left: 4, right: 4 });
                }
              } else {
                if (!this.snapshot.fullInfoLoaded) {
                  GaStatusNotice({
                    icon: 'sys.symbol.exclamationmark_triangle',
                    tint: 'orange',
                    message: str('ga_full_info_stale'),
                    actionText: str('settings_retry'),
                    onAction: (): void => { this.load(); }
                  });
                }
                GaSectionHeader({ title: this.snapshot.chatKind === 'channel' ? str('ga_channel_type_and_link') : str('ga_group_type_title') });
                GaToggleRow({
                  icon: 'sys.symbol.globe_badge_message',
                  tint: 'blue',
                  title: str('ga_public_group'),
                  subtitle: this.isPublicDraft ? str('ga_public_group_desc') : str('ga_private_group_desc'),
                  rowValue: this.isPublicDraft,
                  rowEnabled: this.snapshot.viewerIsCreator && !this.saving,
                  showDivider: false,
                  onToggle: (v: boolean): void => { this.isPublicDraft = v; }
                });
                if (!this.snapshot.viewerIsCreator) {
                  GaStatusNotice({
                    icon: 'sys.symbol.info_circle',
                    tint: 'neutral',
                    message: str('ga_owner_only_username_hint')
                  });
                }
                if (this.snapshot.hasMultipleUsernames) {
                  GaStatusNotice({
                    icon: 'sys.symbol.info_circle',
                    tint: 'neutral',
                    message: str('ga_multi_usernames_note')
                  });
                }

                if (this.isPublicDraft) {
                  GaSectionHeader({ title: str('ga_public_address') });
                  Row({ space: 6 }) {
                    Text('t.me/').fontSize(15).fontColor(COLOR_TEXT_SECONDARY);
                    TextInput({ placeholder: str('ga_public_username'), text: this.draftUsername })
                      .fontSize(15).backgroundColor(Color.Transparent).layoutWeight(1)
                      .enabled(this.snapshot.viewerIsCreator && !this.saving)
                      .onChange((v: string): void => { this.onUsernameInput(v); });
                  }
                  .width('100%').height(46).padding({ left: 14, right: 14 })
                  .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
                  .alignItems(VerticalAlign.Center);
                  if (this.usernameIssue !== '') {
                    GaStatusNotice({
                      icon: 'sys.symbol.exclamationmark_circle',
                      tint: 'red',
                      message: this.usernameIssue
                    });
                  }
                }

                if (this.snapshot.chatKind === 'supergroup' || this.canManageInvites()) {
                  GaSectionHeader({ title: str('ga_join_conditions') });
                  if (this.snapshot.chatKind === 'supergroup') {
                    GaToggleRow({
                      icon: 'sys.symbol.person_badge_plus',
                      tint: 'green',
                      title: str('ga_direct_join_approval'),
                      subtitle: str('ga_direct_join_approval_note'),
                      rowValue: this.joinByRequest,
                      rowEnabled: this.canEditJoinByRequest(),
                      showDivider: this.canManageInvites(),
                      onToggle: (v: boolean): void => { this.toggleJoinApproval(v); }
                    });
                  }
                  if (this.canManageInvites()) {
                    GaNavRow({
                      icon: 'sys.symbol.link',
                      tint: 'purple',
                      title: str('ga_invite_links_title'),
                      onTap: (): void => {
                        navigateToGroupAdminSub(GROUP_INVITE_LINKS_DEST, { 'chatId': this.chatId });
                      }
                    });
                    GaNavRow({
                      icon: 'sys.symbol.person_badge_plus',
                      tint: 'orange',
                      title: this.snapshot.chatKind === 'channel' ? str('ga_channel_join_requests') : str('ga_join_requests_title'),
                      valueText: this.snapshot.pendingJoinRequestsCount > 0
                        ? String(this.snapshot.pendingJoinRequestsCount) : '',
                      showDivider: false,
                      onTap: (): void => { navigateToGroupJoinRequests(this.chatId); }
                    });
                  }
                }

                if (this.snapshot.chatKind === 'supergroup') {
                  GaSectionHeader({ title: str('ga_chat_history') });
                  GaToggleRow({
                    icon: 'sys.symbol.clock',
                    tint: 'neutral',
                    title: str('ga_history_visible_new'),
                    subtitle: this.origUsername !== '' ? str('ga_history_public_locked') : str('ga_history_private_note'),
                    rowValue: this.origUsername !== '' ? true : this.allHistory,
                    rowEnabled: this.canEditAllHistory(),
                    showDivider: false,
                    onToggle: (v: boolean): void => { this.toggleAllHistory(v); }
                  });
                }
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
          .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top);
        } else {
          Scroll() {
            Column({ space: 10 }) {
              if (!this.snapshot.fullInfoLoaded) {
                GaStatusNotice({
                  icon: 'sys.symbol.exclamationmark_triangle',
                  tint: 'orange',
                  message: str('ga_full_info_stale'),
                  actionText: str('settings_retry'),
                  onAction: (): void => { this.load(); }
                });
              }
              Column({ space: 8 }) {
                AvatarView({
                  avatarPath: this.avatarPath,
                  animPath: '',
                  animationPaused: true,
                  initials: avatarInitialOf(this.draftTitle || this.snapshot.title || '?'),
                  colorSeed: this.chatId,
                  avatarSize: 78
                });
                if (this.canEditInfo()) {
                  Row({ space: 5 }) {
                    SymbolGlyph($r('sys.symbol.camera')).fontSize(15).fontColor([gaIconFg('green', this.appDark)]);
                    Text($r('app.string.ga_change_avatar'))
                      .fontSize(14).fontWeight(FontWeight.Medium).fontColor(gaIconFg('green', this.appDark));
                  }
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick((): void => { this.pickAvatar(); });
                }
              }
              .width('100%').padding({ top: 12, bottom: 8 }).alignItems(HorizontalAlign.Center);

              GaSectionHeader({ title: str('ng_group_name') });
              TextInput({ placeholder: str('ng_group_name'), text: this.draftTitle })
                .fontSize(15.5).height(46).padding({ left: 14, right: 14 })
                .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
                .enabled(this.canEditInfo() && !this.saving)
                .onChange((v: string): void => { this.draftTitle = v; });

              GaSectionHeader({ title: str('ga_group_bio') });
              TextArea({ placeholder: str('ga_group_bio'), text: this.draftBio })
                .fontSize(15).height(96).padding(12)
                .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
                .enabled(this.canEditInfo() && !this.saving)
                .onChange((v: string): void => { this.draftBio = v; });

              Text($r('app.string.ga_info_visible_note'))
                .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                .width('100%').padding({ top: 2 });

              GaSectionHeader({ title: str('ga_joining_group') });
              GaNavRow({
                icon: 'sys.symbol.globe_badge_message',
                tint: 'blue',
                title: this.snapshot.chatKind === 'channel' ? str('ga_channel_type_and_link') : str('ga_group_type_and_join'),
                valueText: this.snapshot.chatKind === 'basic'
                  ? str('ga_kind_basic')
                  : (this.origUsername !== '' ? str('ga_public_group') : str('ga_private_group')),
                showDivider: this.canManageInvites(),
                onTap: (): void => { this.mode = 'type'; }
              });
              if (this.canManageInvites()) {
                GaNavRow({
                  icon: 'sys.symbol.link',
                  tint: 'purple',
                  title: str('ga_invite_links_title'),
                  showDivider: false,
                  onTap: (): void => {
                    navigateToGroupAdminSub(GROUP_INVITE_LINKS_DEST, { 'chatId': this.chatId });
                  }
                });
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
          .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top);
        }

        GaPageHeader({
          title: this.mode === 'type'
            ? (this.snapshot?.chatKind === 'channel' ? str('ga_channel_type_and_link') : str('ga_group_type_and_join'))
            : str('ga_edit_group_info'),
          actionText: this.loadState === 'ready' && (
            this.mode === 'type'
              ? (this.snapshot !== null && this.snapshot.chatKind !== 'basic' && this.snapshot.viewerIsCreator)
              : this.canEditInfo()
          ) ? str('save') : '',
          actionEnabled: this.mode === 'type'
            ? (this.hasTypeChanges() && !this.saving)
            : (this.hasInfoChanges() && !this.saving),
          busy: this.saving,
          onBack: (): void => {
            if (this.mode === 'type' && !this.openedDirectlyInType) { this.mode = 'info'; }
            else { this.navStack?.pop(); }
          },
          onAction: (): void => {
            if (this.mode === 'type') { this.saveType(false); }
            else { this.saveInfo(false); }
          }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.confirmOpen, this.confirmSheet(), {
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark)
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => {
      markChatDestShown(this.chatDestToken);
      if (this.initialized && this.loadState === 'ready' &&
        !this.hasInfoChanges() && !this.hasTypeChanges() && !this.saving) {
        this.load();
      }
    })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); })
    .onBackPressed((): boolean => {
      if (this.mode === 'type' && !this.openedDirectlyInType) {
        this.mode = 'info';
        return true;
      }
      return false;
    });
  }
}
