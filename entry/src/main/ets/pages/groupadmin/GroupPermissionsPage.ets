import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  GroupAdminSnapshot, loadGroupAdminSnapshot, setChatPermissions, setSlowMode
} from '../../store/ChatAdminApi';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  GroupPermissions, MEDIA_PERMISSION_KEYS, PERM_ADD_LINK_PREVIEWS, PERM_CHANGE_INFO,
  PERM_CREATE_TOPICS, PERM_EDIT_TAG, PERM_INVITE_USERS, PERM_PIN_MESSAGES,
  PERM_REACT_TO_MESSAGES, PERM_SEND_AUDIOS, PERM_SEND_DOCUMENTS, PERM_SEND_MESSAGES,
  PERM_SEND_OTHER, PERM_SEND_PHOTOS, PERM_SEND_POLLS, PERM_SEND_VIDEOS,
  PERM_SEND_VIDEO_NOTES, PERM_SEND_VOICE_NOTES, defaultPermissions, mediaOnCount,
  permissionValue, sameGroupPermissions, withAllMedia, withPermission
} from '../../util/chatPermissions';
import {
  GROUP_MEMBERS_MANAGE_DEST, navigateToGroupAdminSub
} from '../../util/groupAdminNav';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import {
  GA_HEADER_H, GA_SLOW_MODE_VALUES, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader,
  GaStatusNotice, GaTint, GaToggleRow, gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg,
  gaSlowModeLabel, gaSlowModeLabels, gaSoftFill
} from './GroupAdminShared';

interface PermissionsParam {
  chatId?: number;
  initialTab?: string; // '' | 'media' | 'slow'
}

interface MediaToggleItem {
  key: string;
  label: string;
  icon: string;
  tint: GaTint;
}

function mediaItems(): MediaToggleItem[] {
  return [
    { key: PERM_SEND_PHOTOS, label: str('mm_photos'), icon: 'sys.symbol.picture', tint: 'blue' },
    { key: PERM_SEND_VIDEOS, label: str('mm_videos'), icon: 'sys.symbol.video', tint: 'purple' },
    { key: PERM_SEND_DOCUMENTS, label: str('mm_files'), icon: 'sys.symbol.doc', tint: 'orange' },
    { key: PERM_SEND_AUDIOS, label: str('mm_music'), icon: 'sys.symbol.music', tint: 'green' },
    { key: PERM_SEND_VOICE_NOTES, label: str('mm_voice_messages'), icon: 'sys.symbol.mic', tint: 'blue' },
    { key: PERM_SEND_VIDEO_NOTES, label: str('mm_round_videos'), icon: 'sys.symbol.play_circle', tint: 'purple' },
    { key: PERM_SEND_OTHER, label: str('mm_stickers_gifs'), icon: 'sys.symbol.face_smiling', tint: 'orange' },
    { key: PERM_SEND_POLLS, label: str('ga_send_polls'), icon: 'sys.symbol.list_bullet', tint: 'blue' },
    { key: PERM_ADD_LINK_PREVIEWS, label: str('ga_embed_links'), icon: 'sys.symbol.link', tint: 'green' }
  ];
}

@Builder
export function GroupPermissionsPageBuilder(): void {
  GroupPermissionsPage();
}

@Component
export struct GroupPermissionsPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private mode: string = 'main'; // main | media | slow
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private originalPerms: GroupPermissions = defaultPermissions();
  @State private draftPerms: GroupPermissions = defaultPermissions();
  @State private originalSlow: number = 0;
  @State private draftSlow: number = 0;
  @State private rightsLocked: boolean = false;
  @State private saving: boolean = false;

  private chatId: number = 0;
  private initialized: boolean = false;
  private openedInSlowMode: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void { this.active = true; }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as PermissionsParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    const initTab = param?.initialTab ?? '';
    this.openedInSlowMode = initTab === 'slow';
    this.mode = initTab === 'slow' ? 'slow' : (initTab === 'media' ? 'media' : 'main');
    this.initialized = true;
    this.load();
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      this.originalPerms = snap.permissions;
      this.draftPerms = snap.permissions;
      this.originalSlow = snap.slowModeDelay;
      this.draftSlow = snap.slowModeDelay;
      this.rightsLocked = !(snap.viewerIsCreator || snap.viewerRights.restrictMembers);
      this.loadState = 'ready';
    }).catch((): void => {
      if (this.active) { this.loadState = 'error'; }
    });
  }

  private hasPermChanges(): boolean {
    return !sameGroupPermissions(this.draftPerms, this.originalPerms);
  }

  private togglePerm(key: string, value: boolean): void {
    if (this.rightsLocked || this.saving) { return; }
    let next = withPermission(this.draftPerms, key, value);
    // 关闭文字消息时联动关闭链接预览，避免无效组合。
    if (key === PERM_SEND_MESSAGES && !value) {
      next = withPermission(next, PERM_ADD_LINK_PREVIEWS, false);
    }
    this.draftPerms = next;
  }

  private savePermissions(): void {
    if (this.saving || this.rightsLocked || !this.hasPermChanges()) { return; }
    this.saving = true;
    // 快照当前提交的权限，避免保存途中修改导致假成功覆盖未保存草稿。
    const sentPerms = this.draftPerms;
    setChatPermissions(this.chatId, sentPerms).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.originalPerms = sentPerms;
      showToast(str('ga_saved'), 1400);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      logE(`GroupPermissionsPage.savePermissions failed: ${err.message}`);
      const upper = err.message.toUpperCase();
      if (upper.indexOf('CHAT_ADMIN_REQUIRED') >= 0 || upper.indexOf('RIGHT_FORBIDDEN') >= 0 ||
        upper.indexOf('FORBIDDEN') >= 0) {
        this.rightsLocked = true;
      }
      showToast(gaErrorText(err.message, str('ga_permission_failed')), 1800);
    });
  }

  private saveSlow(): void {
    if (this.saving || this.rightsLocked || this.draftSlow === this.originalSlow) { return; }
    this.saving = true;
    const sentSlow = this.draftSlow;
    setSlowMode(this.chatId, sentSlow).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.originalSlow = sentSlow;
      showToast(sentSlow === 0
        ? str('ga_slow_off')
        : str('ga_slow_interval', gaSlowModeLabel(sentSlow)), 1500);
      if (this.openedInSlowMode) {
        this.navStack?.pop();
      } else {
        this.mode = 'main';
      }
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      const upper = err.message.toUpperCase();
      if (upper.indexOf('CHAT_ADMIN_REQUIRED') >= 0 || upper.indexOf('RIGHT_FORBIDDEN') >= 0 ||
        upper.indexOf('FORBIDDEN') >= 0) {
        this.rightsLocked = true;
      }
      logE(`GroupPermissionsPage.saveSlow failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('ga_slow_failed')), 1800);
    });
  }

  private headerTitle(): string {
    if (this.mode === 'media') { return str('ga_send_content'); }
    if (this.mode === 'slow') { return str('ga_slow_mode'); }
    return str('ga_member_rights');
  }

  private headerActionText(): string {
    if (this.loadState !== 'ready') { return ''; }
    if (this.mode === 'media') { return str('done'); }
    return str('save');
  }

  private headerActionEnabled(): boolean {
    if (this.saving || this.rightsLocked) { return false; }
    if (this.mode === 'media') { return true; }
    if (this.mode === 'slow') { return this.draftSlow !== this.originalSlow; }
    return this.hasPermChanges();
  }

  private handleBack(): void {
    if (this.mode === 'media' || (this.mode === 'slow' && !this.openedInSlowMode)) {
      this.mode = 'main';
      return;
    }
    this.navStack?.pop();
  }

  private handleAction(): void {
    if (this.mode === 'media') {
      this.mode = 'main';
      return;
    }
    if (this.mode === 'slow') {
      this.saveSlow();
      return;
    }
    this.savePermissions();
  }

  private allMediaAllowed(): boolean {
    const targetCount = this.draftPerms.sendMessages
      ? MEDIA_PERMISSION_KEYS.length
      : MEDIA_PERMISSION_KEYS.length - 1;
    let on: number = 0;
    for (const k of MEDIA_PERMISSION_KEYS) {
      if (k === PERM_ADD_LINK_PREVIEWS && !this.draftPerms.sendMessages) { continue; }
      if (permissionValue(this.draftPerms, k)) { on++; }
    }
    return on === targetCount;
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
        } else {
          Scroll() {
            Column() {
              if (this.rightsLocked) {
                Column() {
                  GaStatusNotice({
                    icon: 'sys.symbol.lock',
                    tint: 'orange',
                    message: str('ga_rights_changed_locked')
                  });
                }
                .margin({ bottom: 10 });
              }

              if (this.mode === 'media') {
                GaSectionHeader({
                  title: str('ga_allowed_count',
                    String(mediaOnCount(this.draftPerms)),
                    String(MEDIA_PERMISSION_KEYS.length)),
                  trailing: this.allMediaAllowed() ? str('ga_deny_all') : str('ga_allow_all'),
                  onTrailingTap: (): void => {
                    if (!this.rightsLocked) {
                      this.draftPerms = withAllMedia(this.draftPerms, !this.allMediaAllowed());
                    }
                  }
                });
                ForEach(mediaItems(), (item: MediaToggleItem, idx: number) => {
                  GaToggleRow({
                    icon: item.icon,
                    tint: item.tint,
                    title: item.label,
                    rowValue: permissionValue(this.draftPerms, item.key),
                    rowEnabled: !this.rightsLocked && !this.saving &&
                      !(item.key === PERM_ADD_LINK_PREVIEWS && !this.draftPerms.sendMessages),
                    showDivider: idx < mediaItems().length - 1,
                    onToggle: (next: boolean): void => { this.togglePerm(item.key, next); }
                  });
                }, (item: MediaToggleItem): string =>
                  `${item.key}_${permissionValue(this.draftPerms, item.key)}_${this.draftPerms.sendMessages}_${this.rightsLocked}_${this.saving}`);
                Text($r('app.string.ga_media_draft_note'))
                  .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%').padding({ top: 14 });
              } else if (this.mode === 'slow') {
                Column({ space: 10 }) {
                  Stack({ alignContent: Alignment.Center }) {
                    SymbolGlyph($r('sys.symbol.timer'))
                      .fontSize(28).fontColor([gaIconFg('green', this.appDark)]);
                  }
                  .width(64).height(64).borderRadius(20)
                  .backgroundColor(gaSoftFill('green', this.appDark));
                  Text(this.draftSlow === 0
                    ? str('slow_off')
                    : str('ga_slow_mode_headline', gaSlowModeLabel(this.draftSlow)))
                    .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
                  Text($r('app.string.ga_slow_mode_note'))
                    .fontSize(13).lineHeight(19).fontColor(COLOR_TEXT_SECONDARY)
                    .textAlign(TextAlign.Center).padding({ left: 16, right: 16 });
                }
                .width('100%').padding({ top: 16, bottom: 14 }).alignItems(HorizontalAlign.Center);

                GaSectionHeader({ title: str('ga_send_interval') });
                ForEach(gaSlowModeLabels(), (label: string, idx: number) => {
                  Column() {
                    Row() {
                      Text(label).fontSize(15.5).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                      if (this.draftSlow === GA_SLOW_MODE_VALUES[idx]) {
                        SymbolGlyph($r('sys.symbol.checkmark'))
                          .fontSize(17).fontColor([gaIconFg('green', this.appDark)]);
                      }
                    }
                    .width('100%').height(52)
                    .onClick((): void => {
                      if (!this.rightsLocked) {
                        this.draftSlow = GA_SLOW_MODE_VALUES[idx];
                      }
                    });
                    if (idx < GA_SLOW_MODE_VALUES.length - 1) {
                      GaDivider({ indent: 0 });
                    }
                  }
                }, (label: string, idx: number): string => `sl_${idx}_${label}`);
              } else {
                GaSectionHeader({ title: str('ga_members_can') });
                GaToggleRow({
                  icon: 'sys.symbol.message',
                  tint: 'green',
                  title: str('ga_send_text_messages'),
                  rowValue: this.draftPerms.sendMessages,
                  rowEnabled: !this.rightsLocked,
                  onToggle: (v: boolean): void => { this.togglePerm(PERM_SEND_MESSAGES, v); }
                });
                GaNavRow({
                  icon: 'sys.symbol.picture',
                  tint: 'blue',
                  title: str('ga_send_content'),
                  valueText: `${mediaOnCount(this.draftPerms)}/${MEDIA_PERMISSION_KEYS.length}`,
                  onTap: (): void => { this.mode = 'media'; }
                });
                GaToggleRow({
                  icon: 'sys.symbol.person_badge_plus',
                  tint: 'green',
                  title: str('ga_invite_users'),
                  rowValue: this.draftPerms.inviteUsers,
                  rowEnabled: !this.rightsLocked,
                  onToggle: (v: boolean): void => { this.togglePerm(PERM_INVITE_USERS, v); }
                });
                GaToggleRow({
                  icon: 'sys.symbol.pin',
                  tint: 'orange',
                  title: str('ga_pin_messages'),
                  rowValue: this.draftPerms.pinMessages,
                  rowEnabled: !this.rightsLocked,
                  onToggle: (v: boolean): void => { this.togglePerm(PERM_PIN_MESSAGES, v); }
                });
                GaToggleRow({
                  icon: 'sys.symbol.square_and_pencil',
                  tint: 'purple',
                  title: str('ga_change_info'),
                  rowValue: this.draftPerms.changeInfo,
                  rowEnabled: !this.rightsLocked && !this.saving,
                  showDivider: this.snapshot.isForum || this.snapshot.chatKind === 'supergroup',
                  onToggle: (v: boolean): void => { this.togglePerm(PERM_CHANGE_INFO, v); }
                });
                if (this.snapshot.isForum) {
                  GaToggleRow({
                    icon: 'sys.symbol.hash',
                    tint: 'blue',
                    title: str('ga_create_topics'),
                    rowValue: this.draftPerms.createTopics,
                    rowEnabled: !this.rightsLocked && !this.saving,
                    showDivider: this.snapshot.chatKind === 'supergroup',
                    onToggle: (v: boolean): void => { this.togglePerm(PERM_CREATE_TOPICS, v); }
                  });
                }
                if (this.snapshot.chatKind === 'supergroup') {
                  GaToggleRow({
                    icon: 'sys.symbol.face_smiling',
                    tint: 'orange',
                    title: str('ga_send_reactions'),
                    rowValue: this.draftPerms.reactToMessages,
                    rowEnabled: !this.rightsLocked && !this.saving,
                    onToggle: (v: boolean): void => { this.togglePerm(PERM_REACT_TO_MESSAGES, v); }
                  });
                  GaToggleRow({
                    icon: 'sys.symbol.label',
                    tint: 'purple',
                    title: str('ga_edit_own_tag'),
                    rowValue: this.draftPerms.editTag,
                    rowEnabled: !this.rightsLocked && !this.saving,
                    showDivider: false,
                    onToggle: (v: boolean): void => { this.togglePerm(PERM_EDIT_TAG, v); }
                  });
                }

                if (this.snapshot.chatKind === 'supergroup') {
                  GaSectionHeader({ title: str('ga_separate_settings') });
                  GaNavRow({
                    icon: 'sys.symbol.timer',
                    tint: 'orange',
                    title: str('ga_slow_mode'),
                    valueText: gaSlowModeLabel(this.originalSlow),
                    showDivider: !this.rightsLocked,
                    onTap: (): void => { this.mode = 'slow'; }
                  });
                  if (!this.rightsLocked) {
                    GaNavRow({
                      icon: 'sys.symbol.nosign',
                      tint: 'purple',
                      title: str('ga_restricted_and_banned'),
                      showDivider: false,
                      onTap: (): void => {
                        navigateToGroupAdminSub(GROUP_MEMBERS_MANAGE_DEST, {
                          'chatId': this.chatId, 'initialTab': 'restricted'
                        });
                      }
                    });
                  }
                }

                Text($r('app.string.ga_default_perms_note'))
                  .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%').padding({ top: 14 });
              }
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 4,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top);
        }

        GaPageHeader({
          title: this.headerTitle(),
          actionText: this.headerActionText(),
          actionEnabled: this.headerActionEnabled(),
          busy: this.saving,
          onBack: (): void => { this.handleBack(); },
          onAction: (): void => { this.handleAction(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onBackPressed((): boolean => {
      if (this.mode === 'media' || (this.mode === 'slow' && !this.openedInSlowMode)) {
        this.mode = 'main';
        return true;
      }
      return false;
    })
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
