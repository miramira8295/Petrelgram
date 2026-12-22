import {
  MemberStatusInfo, banMember, deleteMessagesFromSender, getMemberStatus, removeMember,
  restrictMember, unbanMember, unrestrictMember
} from '../../store/ChatAdminApi';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { getTdClient } from '../../tdkit/Globals';
import {
  RESTRICT_DAY_SECONDS, RESTRICT_HOUR_SECONDS, RESTRICT_MONTH_SECONDS, RESTRICT_WEEK_SECONDS,
  permissionsFromTd, withPermission, PERM_SEND_MESSAGES, PERM_SEND_PHOTOS, PERM_SEND_VIDEOS,
  PERM_SEND_DOCUMENTS, PERM_SEND_AUDIOS, PERM_SEND_VOICE_NOTES, PERM_SEND_VIDEO_NOTES,
  PERM_SEND_OTHER, PERM_SEND_POLLS, PERM_ADD_LINK_PREVIEWS, restrictUntilDate
} from '../../util/chatPermissions';
import {
  MEMBER_ROLE_ADMIN, MEMBER_ROLE_CREATOR, MEMBER_ROLE_NONE
} from '../../util/memberRole';
import {
  MemberMenuOptions, ViewerAdminRights, memberMenuOptions, noMemberMenu
} from '../../util/memberMenu';
import {
  navigateToMemberPromote, navigateToMemberRestrict, navigateToMemberTag
} from '../../util/groupAdminNav';
import { showToast } from '../../util/toast';
import { str } from '../../util/strings';
import { logE } from '../../util/log';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GaConfirmSheetBody, GaNavRow, GaSectionHeader, gaFormatDateTime, gaIconFg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

export interface MemberManageTarget {
  chatId: number;
  chatTitle: string;
  userId: number;
  name: string;
  initials: string;
  avatarPath: string;
  role: string;
  tag: string;
  isChannel: boolean;
  isBasicGroup: boolean;
  isForum: boolean;
  isRestricted: boolean;
  isBanned: boolean;
  canBeEdited: boolean;
}

const MUTE_DURATIONS: number[] = [
  RESTRICT_HOUR_SECONDS, RESTRICT_DAY_SECONDS, RESTRICT_WEEK_SECONDS, RESTRICT_MONTH_SECONDS
];

function muteDurationLabels(): string[] {
  return [str('mm_one_hour'), str('mm_one_day'), str('mm_one_week'), str('mm_one_month')];
}

// 跨入口共用的单人管理半屏（聊天长按头像 / 群资料成员行 / 群管理成员列表）。
@Component
export struct MemberManageSheet {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @Prop target: MemberManageTarget;
  @Prop viewer: ViewerAdminRights;
  onDismiss: () => void = (): void => {};
  onMutated: () => void = (): void => {};

  @State private step: string = 'main'; // main | quickMute | remove | ban | deleteAll | unrestrict | unban
  @State private selectedMuteIndex: number = 0;
  @State private busy: boolean = false;
  @State private loadedStatus: MemberStatusInfo | null = null;
  @State private statusLoaded: boolean = false;
  @State private statusLoadFailed: boolean = false;
  private alive: boolean = false;
  private statusSeq: number = 0;

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  aboutToAppear(): void {
    this.alive = true;
    this.loadStatus();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.statusSeq++;
  }

  private loadStatus(): void {
    if (this.target.chatId === 0 || this.target.userId <= 0) {
      this.statusLoaded = true;
      this.statusLoadFailed = true;
      return;
    }
    const seq: number = ++this.statusSeq;
    this.statusLoaded = false;
    this.statusLoadFailed = false;
    getMemberStatus(this.target.chatId, this.target.userId).then((info: MemberStatusInfo): void => {
      if (!this.alive || seq !== this.statusSeq) { return; }
      this.loadedStatus = info;
      this.statusLoadFailed = false;
      this.statusLoaded = true;
    }).catch((): void => {
      if (!this.alive || seq !== this.statusSeq) { return; }
      this.statusLoadFailed = true;
      this.statusLoaded = true;
    });
  }

  private effectiveRole(): string {
    if (this.loadedStatus !== null) {
      if (this.loadedStatus.type === 'chatMemberStatusCreator') { return MEMBER_ROLE_CREATOR; }
      if (this.loadedStatus.type === 'chatMemberStatusAdministrator') { return MEMBER_ROLE_ADMIN; }
      return MEMBER_ROLE_NONE;
    }
    return this.target.role;
  }

  private effectiveRestricted(): boolean {
    if (this.loadedStatus !== null) {
      return this.loadedStatus.type === 'chatMemberStatusRestricted';
    }
    return this.target.isRestricted;
  }

  private effectiveBanned(): boolean {
    if (this.loadedStatus !== null) {
      return this.loadedStatus.type === 'chatMemberStatusBanned';
    }
    return this.target.isBanned;
  }

  private effectiveEditable(): boolean {
    if (this.loadedStatus !== null) {
      return this.loadedStatus.canBeEdited;
    }
    return this.target.canBeEdited;
  }

  private effectiveTag(): string {
    if (this.loadedStatus !== null && this.loadedStatus.tag !== '') {
      return this.loadedStatus.tag;
    }
    return this.target.tag;
  }

  private options(): MemberMenuOptions {
    if (this.target.chatId === 0 || this.target.userId <= 0 || this.statusLoadFailed || !this.statusLoaded) {
      return noMemberMenu();
    }
    return memberMenuOptions(
      this.viewer,
      this.effectiveRole(),
      false,
      this.target.isChannel,
      this.target.isBasicGroup,
      this.effectiveEditable(),
      this.effectiveRestricted(),
      this.effectiveBanned(),
      this.loadedStatus !== null ? this.loadedStatus.isMember : true
    );
  }

  private subtitle(): string {
    const roleLabel: string = this.effectiveBanned()
      ? str('ga_status_banned')
      : (this.effectiveRestricted()
        ? str('ga_status_restricted')
        : (this.effectiveRole() === MEMBER_ROLE_ADMIN ? str('ga_admin') : str('ga_ordinary_member')));
    return this.target.chatTitle !== '' ? `${this.target.chatTitle} · ${roleLabel}` : roleLabel;
  }

  private runQuickMute(): void {
    if (this.busy) { return; }
    this.busy = true;
    const chatReq: TdRequest = { '@type': 'getChat' };
    chatReq['chat_id'] = this.target.chatId;
    getTdClient().send(chatReq, 12000).then((chat: TdObject): Promise<void> => {
      let perms = permissionsFromTd(chat['permissions'] as TdObject | undefined);
      const keysToMute: string[] = [
        PERM_SEND_MESSAGES, PERM_SEND_PHOTOS, PERM_SEND_VIDEOS, PERM_SEND_DOCUMENTS,
        PERM_SEND_AUDIOS, PERM_SEND_VOICE_NOTES, PERM_SEND_VIDEO_NOTES,
        PERM_SEND_OTHER, PERM_SEND_POLLS, PERM_ADD_LINK_PREVIEWS
      ];
      for (const k of keysToMute) { perms = withPermission(perms, k, false); }
      const until = restrictUntilDate(Math.floor(Date.now() / 1000), MUTE_DURATIONS[this.selectedMuteIndex]);
      return restrictMember(this.target.chatId, this.target.userId, perms, until, true);
    }).then((): void => {
      this.busy = false;
      showToast(str('ga_done'), 1400);
      this.onMutated();
      this.onDismiss();
    }).catch((err: TdError): void => {
      this.busy = false;
      logE(`MemberManageSheet.quickMute failed: ${err.message}`);
      showToast(str('ga_failed'), 1700);
    });
  }

  private runConfirmedAction(task: Promise<void>): void {
    if (this.busy) { return; }
    this.busy = true;
    task.then((): void => {
      this.busy = false;
      showToast(str('ga_done'), 1400);
      this.onMutated();
      this.onDismiss();
    }).catch((err: TdError): void => {
      this.busy = false;
      logE(`MemberManageSheet action failed: ${err.message}`);
      showToast(str('ga_failed'), 1700);
    });
  }

  @Builder
  private targetHeader(title: string) {
    Column({ space: 12 }) {
      Row() {
        Text(title)
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
        }
        .width(30).height(30).backgroundColor(gaSurfaceBg(this.appDark))
        .onClick((): void => { this.onDismiss(); });
      }.width('100%').alignItems(VerticalAlign.Center);

      Row({ space: 12 }) {
        AvatarView({
          avatarPath: this.target.avatarPath,
          animPath: '',
          animationPaused: true,
          initials: this.target.initials,
          colorSeed: this.target.userId,
          avatarSize: 44
        });
        Column({ space: 2 }) {
          Text(this.target.name)
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(this.subtitle())
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        Text(str('ga_in_group_manage'))
          .fontSize(11).fontWeight(FontWeight.Medium)
          .fontColor(gaIconFg('green', this.appDark))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(8)
          .backgroundColor(gaSoftFill('green', this.appDark));
      }
      .width('100%').padding(12).borderRadius(14)
      .backgroundColor(gaSurfaceBg(this.appDark));
    }
    .width('100%');
  }

  private openSubParams(): Record<string, Object> {
    return {
      'chatId': this.target.chatId,
      'userId': this.target.userId,
      'memberName': this.target.name,
      'memberInitials': this.target.initials,
      'memberAvatar': this.target.avatarPath,
      'memberStatus': this.subtitle(),
      'memberTag': this.effectiveTag(),
      'isChannel': this.target.isChannel,
      'isForum': this.target.isForum,
      'isBasicGroup': this.target.isBasicGroup
    };
  }

  build() {
    Column({ space: 12 }) {
      if (this.step === 'quickMute') {
        this.targetHeader(str('ga_quick_mute'));
        Text(str('ga_mute_duration')).fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).width('100%');
        Row({ space: 8 }) {
          ForEach(muteDurationLabels(), (label: string, idx: number) => {
            Text(label)
              .fontSize(13.5)
              .fontWeight(this.selectedMuteIndex === idx ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.selectedMuteIndex === idx ? gaIconFg('green', this.appDark) : COLOR_TEXT_PRIMARY)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(18)
              .backgroundColor(this.selectedMuteIndex === idx ? gaSoftFill('green', this.appDark) : gaSurfaceBg(this.appDark))
              .border({
                width: this.selectedMuteIndex === idx ? 1 : 0,
                color: this.selectedMuteIndex === idx ? gaIconFg('green', this.appDark) : Color.Transparent
              })
              .onClick((): void => { this.selectedMuteIndex = idx; });
          }, (label: string, idx: number): string => `md_${idx}_${label}`);
        }.width('100%');
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.info_circle')).fontSize(16).fontColor([COLOR_TEXT_SECONDARY]);
          Text(str('ga_quick_mute_hint', this.target.chatTitle))
            .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
        }
        .width('100%').padding(12).borderRadius(12).backgroundColor(gaSurfaceBg(this.appDark));
        Button(this.busy ? str('loading_short') : str('ga_confirm_mute', muteDurationLabels()[this.selectedMuteIndex]))
          .width('100%').height(46).fontSize(15.5).fontWeight(FontWeight.Medium)
          .fontColor(Color.White).backgroundColor(this.accent()).borderRadius(23)
          .enabled(!this.busy)
          .onClick((): void => { this.runQuickMute(); });
      } else if (this.step === 'remove') {
        GaConfirmSheetBody({
          title: str('ga_remove_member_q'),
          targetName: this.target.name,
          targetSubtitle: this.subtitle(),
          targetAvatar: this.target.avatarPath,
          targetInitials: this.target.initials,
          targetSeed: this.target.userId,
          message: str('ga_remove_member_hint'),
          confirmText: str('ga_remove_member'),
          danger: true,
          busy: this.busy,
          onCancel: (): void => { this.step = 'main'; },
          onConfirm: (): void => { this.runConfirmedAction(removeMember(this.target.chatId, this.target.userId)); }
        });
      } else if (this.step === 'ban') {
        GaConfirmSheetBody({
          title: str('ga_ban_member_q'),
          targetName: this.target.name,
          targetSubtitle: this.subtitle(),
          targetAvatar: this.target.avatarPath,
          targetInitials: this.target.initials,
          targetSeed: this.target.userId,
          message: str('mm_ban_confirm'),
          confirmText: str('ga_ban'),
          danger: true,
          busy: this.busy,
          onCancel: (): void => { this.step = 'main'; },
          onConfirm: (): void => { this.runConfirmedAction(banMember(this.target.chatId, this.target.userId, false)); }
        });
      } else if (this.step === 'deleteAll') {
        GaConfirmSheetBody({
          title: str('ga_delete_all'),
          targetName: this.target.name,
          targetSubtitle: this.subtitle(),
          targetAvatar: this.target.avatarPath,
          targetInitials: this.target.initials,
          targetSeed: this.target.userId,
          message: str('mm_delete_all_confirm'),
          confirmText: str('delete'),
          danger: true,
          busy: this.busy,
          onCancel: (): void => { this.step = 'main'; },
          onConfirm: (): void => { this.runConfirmedAction(deleteMessagesFromSender(this.target.chatId, this.target.userId)); }
        });
      } else if (this.step === 'unrestrict') {
        GaConfirmSheetBody({
          title: str('ga_unrestrict_q'),
          targetName: this.target.name,
          targetSubtitle: this.loadedStatus !== null && this.loadedStatus.restrictedUntil > 0
            ? str('ga_until_time', gaFormatDateTime(this.loadedStatus.restrictedUntil))
            : str('ga_status_restricted'),
          targetAvatar: this.target.avatarPath,
          targetInitials: this.target.initials,
          targetSeed: this.target.userId,
          message: str('ga_unrestrict_hint'),
          confirmText: str('ga_restore_group_default'),
          danger: false,
          busy: this.busy,
          onCancel: (): void => { this.step = 'main'; },
          onConfirm: (): void => {
            const keepMember = this.loadedStatus !== null ? this.loadedStatus.isMember : true;
            this.runConfirmedAction(unrestrictMember(this.target.chatId, this.target.userId, keepMember));
          }
        });
      } else if (this.step === 'unban') {
        GaConfirmSheetBody({
          title: str('ga_unban_q'),
          targetName: this.target.name,
          targetSubtitle: this.subtitle(),
          targetAvatar: this.target.avatarPath,
          targetInitials: this.target.initials,
          targetSeed: this.target.userId,
          message: str('ga_unban_hint', this.target.name),
          confirmText: str('ga_confirm_unban'),
          danger: false,
          busy: this.busy,
          onCancel: (): void => { this.step = 'main'; },
          onConfirm: (): void => { this.runConfirmedAction(unbanMember(this.target.chatId, this.target.userId)); }
        });
      } else {
        this.targetHeader(str('ga_manage_member'));
        if (!this.statusLoaded) {
          Row() { LoadingProgress().width(20).height(20).color(this.accent()); }
            .width('100%').padding({ top: 14, bottom: 14 }).justifyContent(FlexAlign.Center);
        } else if (this.statusLoadFailed) {
          Column({ space: 10 }) {
            Text($r('app.string.ga_member_status_load_failed'))
              .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
            Button($r('app.string.settings_retry'))
              .height(36).fontSize(14).padding({ left: 18, right: 18 })
              .borderRadius(18).backgroundColor(this.accent()).fontColor(Color.White)
              .onClick((): void => { this.loadStatus(); });
          }
          .width('100%').padding({ top: 14, bottom: 14 }).alignItems(HorizontalAlign.Center);
        } else {
          Column() {
            if (this.options().showQuickMute) {
              GaNavRow({
                icon: 'sys.symbol.timer', tint: 'orange', title: str('ga_quick_mute'),
                onTap: (): void => { this.step = 'quickMute'; }
              });
            }
            if (this.options().showRestrict) {
              GaNavRow({
                icon: 'sys.symbol.slider_horizontal_2', tint: 'purple',
                title: this.effectiveRestricted() ? str('ga_edit_restriction') : str('mm_restrict'),
                onTap: (): void => {
                  const params = this.openSubParams();
                  this.onDismiss();
                  navigateToMemberRestrict(params);
                }
              });
            }
            if (this.options().showUnrestrict) {
              GaNavRow({
                icon: 'sys.symbol.checkmark_circle', tint: 'green', title: str('ga_unrestrict'),
                onTap: (): void => { this.step = 'unrestrict'; }
              });
            }
            if (this.options().showEditTitle) {
              GaNavRow({
                icon: 'sys.symbol.label', tint: 'blue', title: str('ga_member_tag'),
                valueText: this.effectiveTag(),
                onTap: (): void => {
                  const params = this.openSubParams();
                  this.onDismiss();
                  navigateToMemberTag(params);
                }
              });
            }
            if (this.options().showPromote) {
              GaNavRow({
                icon: 'sys.symbol.checkmark_shield', tint: 'green',
                title: this.options().promoteIsEdit ? str('mm_edit_admin') : str('mm_promote'),
                onTap: (): void => {
                  const params = this.openSubParams();
                  this.onDismiss();
                  navigateToMemberPromote(params);
                }
              });
            }
            if (this.options().showDeleteMessages) {
              GaNavRow({
                icon: 'sys.symbol.trash', tint: 'orange', title: str('ga_clean_sender_messages'),
                onTap: (): void => { this.step = 'deleteAll'; }
              });
            }
            if (this.options().showUnban) {
              GaNavRow({
                icon: 'sys.symbol.checkmark_circle', tint: 'green', title: str('ga_unban'),
                showDivider: false,
                onTap: (): void => { this.step = 'unban'; }
              });
            }
            if (this.options().showRemove || this.options().showBan) {
              GaSectionHeader({ title: str('ga_membership_section') });
              if (this.options().showRemove) {
                GaNavRow({
                  icon: 'sys.symbol.person_xmark', tint: 'red',
                  title: str('ga_remove_member'), valueText: str('ga_can_rejoin'), danger: true,
                  showDivider: this.options().showBan,
                  onTap: (): void => { this.step = 'remove'; }
                });
              }
              if (this.options().showBan) {
                GaNavRow({
                  icon: 'sys.symbol.nosign', tint: 'red',
                  title: str('ga_ban'), valueText: str('ga_cannot_rejoin'), danger: true,
                  showDivider: false,
                  onTap: (): void => { this.step = 'ban'; }
                });
              }
            }
            if (!this.options().anyVisible) {
              Text($r('app.string.ga_target_not_editable'))
                .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
                .width('100%').padding({ top: 14, bottom: 14 }).textAlign(TextAlign.Center);
            }
          }
          .width('100%');
        }
      }
    }
    .width('100%')
    .padding({
      left: 20, right: 20,
      top: this.step === 'main' || this.step === 'quickMute' ? 8 : 0,
      bottom: this.step === 'main' || this.step === 'quickMute' ? 24 : 0
    });
  }
}
