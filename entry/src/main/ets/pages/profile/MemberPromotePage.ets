import { HdsNavDestination } from '@kit.UIDesignKit';
import { getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import {
  MemberStatusInfo, demoteMember, getMemberStatus, promoteMemberStatusOnly, setMemberTag
} from '../../store/ChatAdminApi';
import {
  AdminRights, RIGHT_CHANGE_INFO, RIGHT_DELETE_MESSAGES, RIGHT_DELETE_STORIES,
  RIGHT_EDIT_MESSAGES, RIGHT_EDIT_STORIES, RIGHT_INVITE_USERS, RIGHT_IS_ANONYMOUS,
  RIGHT_MANAGE_DIRECT_MESSAGES, RIGHT_MANAGE_TAGS, RIGHT_MANAGE_TOPICS,
  RIGHT_MANAGE_VIDEO_CHATS, RIGHT_PIN_MESSAGES, RIGHT_POST_MESSAGES, RIGHT_POST_STORIES,
  RIGHT_PROMOTE_MEMBERS, RIGHT_RESTRICT_MEMBERS, RIGHT_SEND_WELCOME_MESSAGES,
  STORY_RIGHT_KEYS, adminRightValue, allAdminRights, defaultAdminRightsFor,
  limitAdminRights, storyRightsOnCount, withAdminRight
} from '../../util/adminRights';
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
  GaStatusNotice, GaToggleRow, gaDangerColor, gaErrorText, gaHorizontalPad, gaPageBg,
  gaSoftFill, gaSurfaceBg
} from '../groupadmin/GroupAdminShared';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';

// 单个成员的「提权 / 编辑管理员权限」页面（HdsNavDestination，Decision 2A）。
// TDLib 1.8.72 已移除 chatMemberStatusAdministrator.custom_title，改用外层
// chatMember.tag + setChatMemberTag，保存时仅在标题变化时额外写入标签。

interface PromoteParams {
  chatId?: number;
  userId?: number;
  memberName?: string;
  memberInitials?: string;
  memberAvatar?: string;
  memberStatus?: string;
  isChannel?: boolean;
  isBasicGroup?: boolean;
  isForum?: boolean;
}

interface RightRow {
  key: string;
  label: string;
}

function storyRows(): RightRow[] {
  return [
    { key: RIGHT_POST_STORIES, label: str('mm_story_post') },
    { key: RIGHT_EDIT_STORIES, label: str('mm_story_edit') },
    { key: RIGHT_DELETE_STORIES, label: str('mm_story_delete') }
  ];
}

@Builder
export function MemberPromotePageBuilder(): void {
  MemberPromotePage();
}

@Component
export struct MemberPromotePage {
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
  @State private rights: AdminRights = allAdminRights(false);
  @State private ownRights: AdminRights = allAdminRights(false);
  @State private customTitle: string = '';
  @State private isAdmin: boolean = false;
  @State private viewerIsCreator: boolean = false;
  @State private targetCanBeEdited: boolean = true;
  @State private isChannel: boolean = false;
  @State private isBasicGroup: boolean = false;
  @State private isForum: boolean = false;
  @State private storiesExpanded: boolean = false;
  @State private showDemoteSheet: boolean = false;
  @State private memberName: string = '';
  @State private memberInitials: string = '?';
  @State private memberAvatar: string = '';
  @State private memberStatus: string = '';
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

  private origTitle: string = '';
  private initialRights: AdminRights = allAdminRights(false);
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
    const params = ctx.pathInfo.param as PromoteParams | undefined;
    if (this.initialized && (params?.chatId ?? 0) === this.chatId && (params?.userId ?? 0) === this.userId) {
      return;
    }
    this.chatId = params?.chatId ?? 0;
    this.userId = params?.userId ?? 0;
    this.memberName = params?.memberName ?? '';
    this.memberInitials = params?.memberInitials ?? '?';
    this.memberAvatar = params?.memberAvatar ?? '';
    this.memberStatus = params?.memberStatus ?? '';
    this.isChannel = params?.isChannel ?? false;
    this.isBasicGroup = params?.isBasicGroup ?? false;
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

  private async load(): Promise<void> {
    if (this.chatId === 0 || this.userId === 0) {
      this.loadState = 'error';
      return;
    }
    this.loadState = 'loading';
    try {
      const chatReq: TdRequest = { '@type': 'getChat' };
      chatReq['chat_id'] = this.chatId;
      const pair: TdObject[] = await Promise.all([
        getTdClient().send({ '@type': 'getMe' } as TdRequest, 15000),
        getTdClient().send(chatReq, 15000).catch((): TdObject => ({}))
      ]);
      const selfId: number = (pair[0]['id'] as number | undefined) ?? 0;
      const typeObj = pair[1]['type'] as TdObject | undefined;
      if (typeObj !== undefined) {
        if (typeObj['@type'] === 'chatTypeBasicGroup') {
          this.isBasicGroup = true;
          this.isChannel = false;
          this.isForum = false;
        } else if (typeObj['@type'] === 'chatTypeSupergroup') {
          this.isBasicGroup = false;
          this.isChannel = typeObj['is_channel'] === true;
          const sgId = (typeObj['supergroup_id'] as number | undefined) ?? 0;
          if (sgId > 0) {
            const sgReq: TdRequest = { '@type': 'getSupergroup' };
            sgReq['supergroup_id'] = sgId;
            try {
              const sg: TdObject = await getTdClient().send(sgReq, 10000);
              this.isForum = sg['is_forum'] === true;
            } catch (_e) {
              // keep param fallback
            }
          }
        }
      }
      const mine: MemberStatusInfo = await getMemberStatus(this.chatId, selfId);
      const target: MemberStatusInfo = await getMemberStatus(this.chatId, this.userId);
      if (!this.active) { return; }
      this.ownRights = mine.rights;
      this.viewerIsCreator = mine.type === 'chatMemberStatusCreator' && mine.isMember;
      const targetIsCreator: boolean = target.type === 'chatMemberStatusCreator';
      this.isAdmin = target.type === 'chatMemberStatusAdministrator';
      this.targetCanBeEdited = !targetIsCreator &&
        (this.viewerIsCreator || this.ownRights.promoteMembers) &&
        (!this.isAdmin || this.viewerIsCreator || target.canBeEdited);
      this.origTitle = target.tag !== '' ? target.tag : target.customTitle;
      this.customTitle = this.origTitle;
      const proposed: AdminRights = this.isAdmin
        ? target.rights
        : defaultAdminRightsFor(this.isChannel, this.isForum);
      this.rights = limitAdminRights(proposed, this.ownRights, true);
      this.initialRights = this.rights;
      this.loadState = 'ready';
    } catch (error) {
      if (!this.active) { return; }
      logE(`MemberPromotePage.load failed: ${(error as TdError).message}`);
      this.loadState = 'error';
    }
  }

  private rightsEqual(a: AdminRights, b: AdminRights): boolean {
    return a.manageChat === b.manageChat &&
      a.changeInfo === b.changeInfo &&
      a.postMessages === b.postMessages &&
      a.editMessages === b.editMessages &&
      a.deleteMessages === b.deleteMessages &&
      a.inviteUsers === b.inviteUsers &&
      a.restrictMembers === b.restrictMembers &&
      a.pinMessages === b.pinMessages &&
      a.manageTopics === b.manageTopics &&
      a.promoteMembers === b.promoteMembers &&
      a.manageVideoChats === b.manageVideoChats &&
      a.postStories === b.postStories &&
      a.editStories === b.editStories &&
      a.deleteStories === b.deleteStories &&
      a.manageDirectMessages === b.manageDirectMessages &&
      a.manageTags === b.manageTags &&
      a.sendWelcomeMessages === b.sendWelcomeMessages &&
      a.isAnonymous === b.isAnonymous;
  }

  private canEditTag(): boolean {
    return !this.isChannel && this.targetCanBeEdited &&
      (this.viewerIsCreator || adminRightValue(this.ownRights, RIGHT_MANAGE_TAGS));
  }

  private toggleRight(key: string, value: boolean): void {
    this.rights = withAdminRight(this.rights, key, value);
  }

  private fail(error: TdError): void {
    this.busy = false;
    logE(`MemberPromotePage: ${error.message}`);
    showToast(gaErrorText(error.message, str('ga_failed')), 1800);
  }

  private async save(): Promise<void> {
    if (this.busy || !this.targetCanBeEdited || this.chatId === 0 || this.userId === 0) {
      return;
    }
    this.busy = true;
    const granted: AdminRights = limitAdminRights(this.rights, this.ownRights, true);
    if (!(this.isAdmin && this.rightsEqual(granted, this.initialRights))) {
      try {
        await promoteMemberStatusOnly(this.chatId, this.userId, granted);
        if (!this.active) { return; }
        this.isAdmin = true;
        this.initialRights = granted;
      } catch (error) {
        if (!this.active) { return; }
        this.fail(error as TdError);
        return;
      }
    }
    const nextTitle = this.customTitle.trim();
    if (this.canEditTag() && nextTitle !== this.origTitle.trim()) {
      try {
        await setMemberTag(this.chatId, this.userId, nextTitle);
        if (!this.active) { return; }
        this.origTitle = nextTitle;
      } catch (error) {
        if (!this.active) { return; }
        this.busy = false;
        logE(`MemberPromotePage.setMemberTag failed: ${(error as TdError).message}`);
        showToast(gaErrorText((error as TdError).message, str('ga_rights_saved_tag_failed')), 2200);
        return;
      }
    }
    this.busy = false;
    showToast(str('ga_saved'), 1400);
    this.navStack?.pop();
  }

  private confirmDemote(): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    demoteMember(this.chatId, this.userId).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.showDemoteSheet = false;
      showToast(str('ga_done'), 1400);
      this.navStack?.pop();
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.showDemoteSheet = false;
      this.fail(error);
    });
  }

  private canEditRight(key: string): boolean {
    if (!this.targetCanBeEdited) { return false; }
    // 非匿名管理员编辑匿名管理员时，保留对方匿名状态且不允许取消。
    if (key === RIGHT_IS_ANONYMOUS && !adminRightValue(this.ownRights, RIGHT_IS_ANONYMOUS)) {
      return false;
    }
    return adminRightValue(this.ownRights, key);
  }

  @Builder
  demoteSheetBuilder() {
    GaConfirmSheetBody({
      title: str('ga_demote_q'),
      targetName: this.memberName,
      targetSubtitle: this.origTitle !== '' ? this.origTitle : this.memberStatus,
      targetAvatar: this.memberAvatar,
      targetInitials: this.memberInitials,
      targetSeed: this.userId,
      message: str('ga_demote_hint'),
      confirmText: str('ga_confirm_demote'),
      danger: true,
      busy: this.busy,
      onConfirm: (): void => { this.confirmDemote(); },
      onCancel: (): void => { this.showDemoteSheet = false; }
    });
  }

  @Builder
  rightsSection() {
    Column() {
      GaSectionHeader({ title: str('mm_admin_rights') });
      GaToggleRow({
        title: str('ga_change_info'),
        rowValue: adminRightValue(this.rights, RIGHT_CHANGE_INFO),
        rowEnabled: this.canEditRight(RIGHT_CHANGE_INFO),
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_CHANGE_INFO, v); }
      });
      if (this.isChannel) {
        GaToggleRow({
          title: str('mm_post_messages'),
          rowValue: adminRightValue(this.rights, RIGHT_POST_MESSAGES),
          rowEnabled: this.canEditRight(RIGHT_POST_MESSAGES),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_POST_MESSAGES, v); }
        });
        GaToggleRow({
          title: str('mm_edit_messages'),
          rowValue: adminRightValue(this.rights, RIGHT_EDIT_MESSAGES),
          rowEnabled: this.canEditRight(RIGHT_EDIT_MESSAGES),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_EDIT_MESSAGES, v); }
        });
      }
      GaToggleRow({
        title: str('mm_right_delete_messages'),
        rowValue: adminRightValue(this.rights, RIGHT_DELETE_MESSAGES),
        rowEnabled: this.canEditRight(RIGHT_DELETE_MESSAGES),
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_DELETE_MESSAGES, v); }
      });
      GaToggleRow({
        title: this.isChannel ? str('ga_channel_ban_subscribers') : str('mm_right_restrict'),
        rowValue: adminRightValue(this.rights, RIGHT_RESTRICT_MEMBERS),
        rowEnabled: this.canEditRight(RIGHT_RESTRICT_MEMBERS),
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_RESTRICT_MEMBERS, v); }
      });
      if (this.isChannel) {
        GaToggleRow({
          title: str('ga_channel_manage_dm'),
          rowValue: adminRightValue(this.rights, RIGHT_MANAGE_DIRECT_MESSAGES),
          rowEnabled: this.canEditRight(RIGHT_MANAGE_DIRECT_MESSAGES),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_MANAGE_DIRECT_MESSAGES, v); }
        });
      }
      GaToggleRow({
        title: str('mm_right_invite'),
        rowValue: adminRightValue(this.rights, RIGHT_INVITE_USERS),
        rowEnabled: this.canEditRight(RIGHT_INVITE_USERS),
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_INVITE_USERS, v); }
      });
      if (!this.isChannel) {
        GaToggleRow({
          title: str('ga_pin_messages'),
          rowValue: adminRightValue(this.rights, RIGHT_PIN_MESSAGES),
          rowEnabled: this.canEditRight(RIGHT_PIN_MESSAGES),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_PIN_MESSAGES, v); }
        });
      }
      if (this.isForum && !this.isChannel && !this.isBasicGroup) {
        GaToggleRow({
          title: str('ga_manage_topics'),
          rowValue: adminRightValue(this.rights, RIGHT_MANAGE_TOPICS),
          rowEnabled: this.canEditRight(RIGHT_MANAGE_TOPICS),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_MANAGE_TOPICS, v); }
        });
      }
      if (!this.isChannel && !this.isBasicGroup) {
        GaToggleRow({
          title: str('ga_manage_tags'),
          rowValue: adminRightValue(this.rights, RIGHT_MANAGE_TAGS),
          rowEnabled: this.canEditRight(RIGHT_MANAGE_TAGS),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_MANAGE_TAGS, v); }
        });
        GaToggleRow({
          title: str('ga_send_welcome_messages'),
          rowValue: adminRightValue(this.rights, RIGHT_SEND_WELCOME_MESSAGES),
          rowEnabled: this.canEditRight(RIGHT_SEND_WELCOME_MESSAGES),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_SEND_WELCOME_MESSAGES, v); }
        });
      }
      if (!this.isBasicGroup) {
        GaNavRow({
          title: str('mm_manage_stories'),
          valueText: `${storyRightsOnCount(this.rights)}/${STORY_RIGHT_KEYS.length}`,
          showChevron: true,
          onTap: (): void => { this.storiesExpanded = !this.storiesExpanded; }
        });
        if (this.storiesExpanded) {
          ForEach(storyRows(), (row: RightRow) => {
            Row() {
              GaToggleRow({
                title: row.label,
                rowValue: adminRightValue(this.rights, row.key),
                rowEnabled: this.canEditRight(row.key),
                onToggle: (v: boolean): void => { this.toggleRight(row.key, v); }
              });
            }.padding({ left: 16 }).width('100%');
          }, (row: RightRow): string =>
            `${row.key}_${adminRightValue(this.rights, row.key)}_${this.canEditRight(row.key)}`);
        }
      }
      GaToggleRow({
        title: str('mm_manage_calls'),
        rowValue: adminRightValue(this.rights, RIGHT_MANAGE_VIDEO_CHATS),
        rowEnabled: this.canEditRight(RIGHT_MANAGE_VIDEO_CHATS),
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_MANAGE_VIDEO_CHATS, v); }
      });
      if (!this.isChannel && !this.isBasicGroup) {
        GaToggleRow({
          title: str('mm_anonymous'),
          rowValue: adminRightValue(this.rights, RIGHT_IS_ANONYMOUS),
          rowEnabled: this.canEditRight(RIGHT_IS_ANONYMOUS),
          onToggle: (v: boolean): void => { this.toggleRight(RIGHT_IS_ANONYMOUS, v); }
        });
      }
      GaToggleRow({
        title: str('mm_add_admins'),
        rowValue: adminRightValue(this.rights, RIGHT_PROMOTE_MEMBERS),
        rowEnabled: this.canEditRight(RIGHT_PROMOTE_MEMBERS),
        showDivider: false,
        onToggle: (v: boolean): void => { this.toggleRight(RIGHT_PROMOTE_MEMBERS, v); }
      });
      if (!adminRightValue(this.rights, RIGHT_PROMOTE_MEMBERS)) {
        Text($r('app.string.mm_no_add_admins_note'))
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .lineHeight(17)
          .width('100%')
          .padding({ top: 4, bottom: 8 });
      }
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
              // 成员头部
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

              if (!this.targetCanBeEdited) {
                Row() {
                  GaStatusNotice({
                    tint: 'orange',
                    message: str('ga_target_not_editable')
                  });
                }.width('100%').padding({ top: 12 });
              }

              // 自定义头衔（外层 chatMember.tag）— 基础群与超级群在有标签权限时可编辑，频道不支持
              if (!this.isChannel) {
                GaSectionHeader({ title: str('mm_custom_title') });
                TextInput({ placeholder: $r('app.string.ga_admin'), text: this.customTitle })
                  .fontSize(15)
                  .fontColor(COLOR_TEXT_PRIMARY)
                  .backgroundColor(gaSurfaceBg(this.appDark))
                  .borderRadius(14)
                  .height(46)
                  .padding({ left: 14, right: 14 })
                  .maxLength(16)
                  .enabled(this.canEditTag())
                  .onChange((value: string): void => { this.customTitle = value; });
                Text($r('app.string.mm_custom_title_hint'))
                  .fontSize(12)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .lineHeight(17)
                  .width('100%')
                  .padding({ top: 6, bottom: 4 });
                GaDivider({ indent: 0 });
              }
              this.rightsSection();

              if (this.isAdmin && this.targetCanBeEdited) {
                Button($r('app.string.ga_demote'))
                  .width('100%')
                  .height(46)
                  .fontSize(15.5)
                  .fontWeight(FontWeight.Medium)
                  .backgroundColor(gaSoftFill('red', this.appDark))
                  .fontColor(gaDangerColor(this.appDark))
                  .borderRadius(23)
                  .margin({ top: 20 })
                  .enabled(!this.busy)
                  .onClick((): void => { this.showDemoteSheet = true; });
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
          title: this.isAdmin ? str('mm_edit_admin') : str('mm_promote'),
          actionText: this.loadState === 'ready' && this.targetCanBeEdited ? str('save') : '',
          actionEnabled: !this.busy && this.targetCanBeEdited,
          busy: this.busy,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.save(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.showDemoteSheet, this.demoteSheetBuilder(), {
        detents: [SheetSize.FIT_CONTENT],
        showClose: false,
        dragBar: true,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark),
        onDisappear: (): void => { this.showDemoteSheet = false; }
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
