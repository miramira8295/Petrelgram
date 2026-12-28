import { HdsNavDestination } from '@kit.UIDesignKit';
import { promptAction } from '@kit.ArkUI';
import { getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import {
  MemberStatusInfo, getMemberStatus, restrictMember, unrestrictMember
} from '../../store/ChatAdminApi';
import {
  GroupPermissions, MEDIA_PERMISSION_KEYS, PERM_ADD_LINK_PREVIEWS, PERM_CHANGE_INFO,
  PERM_CREATE_TOPICS, PERM_EDIT_TAG, PERM_INVITE_USERS, PERM_PIN_MESSAGES,
  PERM_REACT_TO_MESSAGES, PERM_SEND_AUDIOS, PERM_SEND_DOCUMENTS, PERM_SEND_MESSAGES,
  PERM_SEND_OTHER, PERM_SEND_PHOTOS, PERM_SEND_POLLS, PERM_SEND_VIDEOS,
  PERM_SEND_VIDEO_NOTES, PERM_SEND_VOICE_NOTES, RESTRICT_DAY_SECONDS,
  RESTRICT_HOUR_SECONDS, RESTRICT_MONTH_SECONDS, RESTRICT_WEEK_SECONDS,
  RestrictDeadline, allPermissions, clampToChatPermissions, initialRestrictDeadline,
  mediaOnCount, permissionValue, permissionsFromTd, resolveRestrictUntilDate, withPermission
} from '../../util/chatPermissions';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader,
  GaToggleRow, gaErrorText, gaFormatDateTime, gaHorizontalPad, gaPageBg, gaSoftFill, gaSurfaceBg
} from '../groupadmin/GroupAdminShared';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';

// 单个成员的「限制权限」页面（HdsNavDestination，Decision 2A）。
// 关键修复：使用 RestrictDeadline 保留已有的精确到期时间戳（含 >30 天限制），
// 未主动改期前保存不会把有限期悄悄变成永久或缩短；并补齐解除限制入口。

interface RestrictParams {
  chatId?: number;
  userId?: number;
  memberName?: string;
  memberInitials?: string;
  memberAvatar?: string;
  memberStatus?: string;
  isForum?: boolean;
}

interface PermRow {
  key: string;
  label: string;
}

const DURATION_OPTIONS: number[] = [
  0, RESTRICT_HOUR_SECONDS, RESTRICT_DAY_SECONDS, RESTRICT_WEEK_SECONDS, RESTRICT_MONTH_SECONDS
];

function durationLabels(): string[] {
  return [
    str('mm_forever'), str('mm_one_hour'), str('mm_one_day'),
    str('mm_one_week'), str('mm_one_month')
  ];
}

function mediaRows(): PermRow[] {
  return [
    { key: PERM_SEND_PHOTOS, label: str('mm_photos') },
    { key: PERM_SEND_VIDEOS, label: str('mm_videos') },
    { key: PERM_SEND_DOCUMENTS, label: str('mm_files') },
    { key: PERM_SEND_AUDIOS, label: str('mm_music') },
    { key: PERM_SEND_VOICE_NOTES, label: str('mm_voice_messages') },
    { key: PERM_SEND_VIDEO_NOTES, label: str('mm_round_videos') },
    { key: PERM_SEND_OTHER, label: str('mm_stickers_gifs') },
    { key: PERM_ADD_LINK_PREVIEWS, label: str('ga_embed_links') },
    { key: PERM_SEND_POLLS, label: str('ga_send_polls') }
  ];
}

@Builder
export function MemberRestrictPageBuilder(): void {
  MemberRestrictPage();
}

@Component
export struct MemberRestrictPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading'; // loading | ready | error
  @State private busy: boolean = false;
  @State private perms: GroupPermissions = allPermissions(true);
  @State private chatPerms: GroupPermissions = allPermissions(true);
  @State private mediaExpanded: boolean = false;
  @State private isRestricted: boolean = false;
  @State private isForum: boolean = false;
  @State private showUnrestrictSheet: boolean = false;
  @State private deadline: RestrictDeadline = { mode: 'forever', originalUntil: 0, durationSeconds: 0 };
  @State private memberName: string = '';
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @State private memberInitials: string = '?';
  @State private memberAvatar: string = '';
  @State private memberStatus: string = '';

  private targetIsMember: boolean = true;
  private chatId: number = 0;
  private userId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
  }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const params = ctx.pathInfo.param as RestrictParams | undefined;
    if (this.initialized && (params?.chatId ?? 0) === this.chatId && (params?.userId ?? 0) === this.userId) {
      return;
    }
    this.chatId = params?.chatId ?? 0;
    this.userId = params?.userId ?? 0;
    this.memberName = params?.memberName ?? '';
    this.memberInitials = params?.memberInitials ?? '?';
    this.memberAvatar = params?.memberAvatar ?? '';
    this.memberStatus = params?.memberStatus ?? '';
    this.isForum = params?.isForum ?? false;
    this.initialized = true;
    this.load();
  }

  private edgeBlurTopActive(): boolean {
    return edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop);
  }

  private edgeBlurBottomActive(): boolean {
    return edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom);
  }

  private load(): void {
    if (this.chatId === 0 || this.userId === 0) {
      this.loadState = 'error';
      return;
    }
    this.loadState = 'loading';
    const chatRequest: TdRequest = { '@type': 'getChat' };
    chatRequest['chat_id'] = this.chatId;
    getTdClient().send(chatRequest, 15000).then((chat: TdObject): Promise<MemberStatusInfo> => {
      if (this.active) {
        this.chatPerms = permissionsFromTd(chat['permissions'] as TdObject | undefined);
        const typeObj = chat['type'] as TdObject | undefined;
        if (typeObj?.['@type'] === 'chatTypeSupergroup') {
          const sgId = (typeObj['supergroup_id'] as number | undefined) ?? 0;
          if (sgId > 0) {
            const sgReq: TdRequest = { '@type': 'getSupergroup' };
            sgReq['supergroup_id'] = sgId;
            getTdClient().send(sgReq, 10000).then((sg: TdObject): void => {
              if (this.active) {
                this.isForum = sg['is_forum'] === true;
              }
            }).catch((): void => {});
          }
        }
      }
      return getMemberStatus(this.chatId, this.userId);
    }).then((info: MemberStatusInfo): void => {
      if (!this.active) {
        return;
      }
      this.isRestricted = info.type === 'chatMemberStatusRestricted';
      this.targetIsMember = info.isMember;
      const current: GroupPermissions = this.isRestricted ? info.permissions : this.chatPerms;
      this.perms = clampToChatPermissions(current, this.chatPerms);
      this.deadline = initialRestrictDeadline(info.restrictedUntil, Math.floor(Date.now() / 1000));
      this.loadState = 'ready';
    }).catch((error: TdError): void => {
      if (!this.active) {
        return;
      }
      logE(`MemberRestrictPage.load failed: ${error.message}`);
      this.loadState = 'error';
    });
  }

  private deadlineSummary(): string {
    if (this.deadline.mode === 'keep' && this.deadline.originalUntil > 0) {
      return str('ga_until_time', gaFormatDateTime(this.deadline.originalUntil));
    }
    if (this.deadline.mode === 'forever') {
      return str('mm_forever');
    }
    const idx = DURATION_OPTIONS.indexOf(this.deadline.durationSeconds);
    return idx >= 0 ? durationLabels()[idx] : str('mm_forever');
  }

  private chooseDuration(): void {
    const labels = durationLabels();
    this.getUIContext().getPromptAction().showActionMenu({
      title: str('mm_duration'),
      buttons: labels.map((text: string): promptAction.Button =>
        ({ text, color: '#0D6A4E' } as promptAction.Button)) as
        [promptAction.Button, promptAction.Button?, promptAction.Button?,
          promptAction.Button?, promptAction.Button?, promptAction.Button?]
    }).then((chosen): void => {
      const idx = chosen.index;
      if (idx === 0) {
        this.deadline = { mode: 'forever', originalUntil: 0, durationSeconds: 0 };
      } else if (idx > 0 && idx < DURATION_OPTIONS.length) {
        this.deadline = { mode: 'relative', originalUntil: 0, durationSeconds: DURATION_OPTIONS[idx] };
      }
    }).catch((): void => {});
  }

  private togglePermission(key: string, value: boolean): void {
    this.perms = withPermission(this.perms, key, value);
  }

  private permSubtitle(key: string): string {
    return permissionValue(this.chatPerms, key) ? '' : str('ga_group_default_off');
  }

  private apply(): void {
    if (this.busy || this.chatId === 0 || this.userId === 0) {
      return;
    }
    this.busy = true;
    const until: number = resolveRestrictUntilDate(this.deadline, Math.floor(Date.now() / 1000));
    restrictMember(this.chatId, this.userId, this.perms, until, this.targetIsMember)
      .then((): void => {
        if (!this.active) { return; }
        this.busy = false;
        showToast(str('ga_saved'), 1400);
        this.navStack?.pop();
      }).catch((error: TdError): void => {
        if (!this.active) { return; }
        this.busy = false;
        logE(`MemberRestrictPage.apply failed: ${error.message}`);
        showToast(gaErrorText(error.message, str('ga_failed')), 1800);
      });
  }

  private confirmUnrestrict(): void {
    if (this.busy) { return; }
    this.busy = true;
    unrestrictMember(this.chatId, this.userId, this.targetIsMember).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.showUnrestrictSheet = false;
      showToast(str('ga_done'), 1400);
      this.navStack?.pop();
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.showUnrestrictSheet = false;
      showToast(gaErrorText(error.message, str('ga_failed')), 1800);
    });
  }

  @Builder
  unrestrictSheetBuilder() {
    GaConfirmSheetBody({
      title: str('ga_unrestrict'),
      targetName: this.memberName,
      targetSubtitle: this.memberStatus,
      targetAvatar: this.memberAvatar,
      targetInitials: this.memberInitials,
      targetSeed: this.userId,
      message: str('ga_restore_group_default'),
      confirmText: str('ga_unrestrict'),
      danger: false,
      busy: this.busy,
      onConfirm: (): void => { this.confirmUnrestrict(); },
      onCancel: (): void => { this.showUnrestrictSheet = false; }
    });
  }

  @Builder
  permissionsSection() {
    Column() {
      GaSectionHeader({ title: str('mm_access_section') });
      GaToggleRow({
        title: str('ga_send_messages'),
        subtitle: this.permSubtitle(PERM_SEND_MESSAGES),
        rowValue: permissionValue(this.perms, PERM_SEND_MESSAGES),
        rowEnabled: permissionValue(this.chatPerms, PERM_SEND_MESSAGES),
        onToggle: (v: boolean): void => { this.togglePermission(PERM_SEND_MESSAGES, v); }
      });
      GaNavRow({
        title: str('mm_send_media_files'),
        valueText: `${mediaOnCount(this.perms)}/${MEDIA_PERMISSION_KEYS.length}`,
        showChevron: true,
        onTap: (): void => { this.mediaExpanded = !this.mediaExpanded; }
      });
      if (this.mediaExpanded) {
        ForEach(mediaRows(), (row: PermRow) => {
          Row() {
            GaToggleRow({
              title: row.label,
              subtitle: this.permSubtitle(row.key),
              rowValue: permissionValue(this.perms, row.key),
              rowEnabled: permissionValue(this.chatPerms, row.key),
              onToggle: (v: boolean): void => { this.togglePermission(row.key, v); }
            });
          }.padding({ left: 16 }).width('100%');
        }, (row: PermRow): string =>
          `${row.key}_${permissionValue(this.perms, row.key)}_${permissionValue(this.chatPerms, row.key)}`);
      }
      GaToggleRow({
        title: str('ga_send_reactions'),
        subtitle: this.permSubtitle(PERM_REACT_TO_MESSAGES),
        rowValue: permissionValue(this.perms, PERM_REACT_TO_MESSAGES),
        rowEnabled: permissionValue(this.chatPerms, PERM_REACT_TO_MESSAGES),
        onToggle: (v: boolean): void => { this.togglePermission(PERM_REACT_TO_MESSAGES, v); }
      });
      GaToggleRow({
        title: str('ga_invite_users'),
        subtitle: this.permSubtitle(PERM_INVITE_USERS),
        rowValue: permissionValue(this.perms, PERM_INVITE_USERS),
        rowEnabled: permissionValue(this.chatPerms, PERM_INVITE_USERS),
        onToggle: (v: boolean): void => { this.togglePermission(PERM_INVITE_USERS, v); }
      });
      GaToggleRow({
        title: str('ga_pin_messages'),
        subtitle: this.permSubtitle(PERM_PIN_MESSAGES),
        rowValue: permissionValue(this.perms, PERM_PIN_MESSAGES),
        rowEnabled: permissionValue(this.chatPerms, PERM_PIN_MESSAGES),
        onToggle: (v: boolean): void => { this.togglePermission(PERM_PIN_MESSAGES, v); }
      });
      if (this.isForum) {
        GaToggleRow({
          title: str('ga_create_topics'),
          subtitle: this.permSubtitle(PERM_CREATE_TOPICS),
          rowValue: permissionValue(this.perms, PERM_CREATE_TOPICS),
          rowEnabled: permissionValue(this.chatPerms, PERM_CREATE_TOPICS),
          onToggle: (v: boolean): void => { this.togglePermission(PERM_CREATE_TOPICS, v); }
        });
      }
      GaToggleRow({
        title: str('ga_edit_own_tag'),
        subtitle: this.permSubtitle(PERM_EDIT_TAG),
        rowValue: permissionValue(this.perms, PERM_EDIT_TAG),
        rowEnabled: permissionValue(this.chatPerms, PERM_EDIT_TAG),
        onToggle: (v: boolean): void => { this.togglePermission(PERM_EDIT_TAG, v); }
      });
      GaToggleRow({
        title: str('ga_change_info'),
        subtitle: this.permSubtitle(PERM_CHANGE_INFO),
        rowValue: permissionValue(this.perms, PERM_CHANGE_INFO),
        rowEnabled: permissionValue(this.chatPerms, PERM_CHANGE_INFO),
        showDivider: false,
        onToggle: (v: boolean): void => { this.togglePermission(PERM_CHANGE_INFO, v); }
      });
    }
    .width('100%');
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column({ space: 9 }) {
            LoadingProgress().width(32).height(32).color(COLOR_PRIMARY);
            Text($r('app.string.ga_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error') {
          Column({ space: 12 }) {
            Text($r('app.string.load_failed')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
            Button($r('app.string.settings_reload'))
              .backgroundColor(COLOR_PRIMARY)
              .fontColor(Color.White)
              .borderRadius(20)
              .onClick((): void => { this.load(); });
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else {
          Scroll() {
            Column() {
              Row({ space: 12 }) {
                AvatarView({
                  avatarPath: this.memberAvatar,
                  animPath: '',
                  animationPaused: true,
                  initials: this.memberInitials,
                  colorSeed: this.userId,
                  avatarSize: 48
                });
                Column({ space: 2 }) {
                  Text(this.memberName)
                    .fontSize(16.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(this.memberStatus)
                    .fontSize(13)
                    .fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1);
              }
              .width('100%')
              .padding({ top: 14, bottom: 14, left: 14, right: 14 })
              .borderRadius(16)
              .backgroundColor(gaSurfaceBg(this.appDark));

              this.permissionsSection();
              GaDivider({ indent: 0 });
              GaNavRow({
                title: str('mm_duration'),
                valueText: this.deadlineSummary(),
                showChevron: true,
                showDivider: false,
                onTap: (): void => { this.chooseDuration(); }
              });

              Button($r('app.string.mm_apply'))
                .width('100%')
                .height(46)
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor(COLOR_PRIMARY)
                .borderRadius(23)
                .margin({ top: 18 })
                .enabled(!this.busy)
                .onClick((): void => { this.apply(); });

              if (this.isRestricted) {
                Button($r('app.string.ga_unrestrict'))
                  .width('100%')
                  .height(46)
                  .fontSize(15.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_PRIMARY)
                  .backgroundColor(gaSoftFill('green', this.appDark))
                  .borderRadius(23)
                  .margin({ top: 10 })
                  .enabled(!this.busy)
                  .onClick((): void => { this.showUnrestrictSheet = true; });
              }
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 10,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .align(Alignment.Top)
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .onAreaChange((_old: Area, area: Area): void => {
            const h: number = Number(area.height);
            if (h > 0 && Math.abs(h - this.scrollViewH) > 0.5) { this.scrollViewH = h; }
          })
          .attributeModifier(this.edgeBlur.bind(
            edgeBlurRadiusOf(this.edgeBlurTopActive() || this.edgeBlurBottomActive()),
            this.scrollViewH, this.edgeBlurTopActive(), this.edgeBlurBottomActive()));
        }

        GaPageHeader({
          title: str('mm_restrict'),
          busy: this.busy,
          onBack: (): void => { this.navStack?.pop(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.showUnrestrictSheet, this.unrestrictSheetBuilder(), {
        detents: [SheetSize.FIT_CONTENT],
        showClose: false,
        dragBar: true,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark),
        onDisappear: (): void => { this.showUnrestrictSheet = false; }
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
