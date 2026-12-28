import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  DiscussionChatOption, GroupAdminSnapshot, getSuitableDiscussionChats,
  loadGroupAdminSnapshot, setAllHistoryAvailable, setChatDiscussionGroup,
  setSupergroupIsForum, setSupergroupJoinToSend, upgradeBasicGroupToSupergroup
} from '../../store/ChatAdminApi';
import { getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  GROUP_ADMINS_LIST_DEST, GROUP_PERMISSIONS_DEST, navigateToGroupAdminSub
} from '../../util/groupAdminNav';
import { navigateToForumTopics } from '../../util/profileNav';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader,
  GaStatusNotice, GaToggleRow, gaErrorText, gaHorizontalPad, gaPageBg, gaSurfaceBg
} from './GroupAdminShared';

interface TopicsDiscussionParam {
  chatId?: number;
}

@Builder
export function GroupTopicsDiscussionPageBuilder(): void {
  GroupTopicsDiscussionPage();
}

@Component
export struct GroupTopicsDiscussionPage {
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

  @State private loadState: string = 'loading';
  @State private saving: boolean = false;
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private draftIsForum: boolean = false;
  @State private draftJoinToSend: boolean = false;
  @State private linkedTitle: string = '';
  @State private candidates: DiscussionChatOption[] = [];
  @State private loadingCandidates: boolean = false;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = 'unlink'; // unlink | pickDiscussion | confirmLinkPrecond
  @State private pendingLinkOption: DiscussionChatOption | null = null;
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private loadSeq: number = 0;

  aboutToAppear(): void { this.active = true; }

  aboutToDisappear(): void {
    this.active = false;
    this.loadSeq++;
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as TopicsDiscussionParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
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
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    const seq: number = ++this.loadSeq;
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap: GroupAdminSnapshot): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      this.snapshot = snap;
      this.draftIsForum = snap.isForum;
      this.draftJoinToSend = snap.joinToSendMessages;
      this.linkedTitle = '';
      if (snap.linkedChatId !== 0) {
        const req: TdRequest = { '@type': 'getChat' };
        req['chat_id'] = snap.linkedChatId;
        getTdClient().send(req, 10000).then((chat: TdObject): void => {
          if (this.active && seq === this.loadSeq) {
            this.linkedTitle = (chat['title'] as string | undefined) ?? `${snap.linkedChatId}`;
          }
        }).catch((): void => {});
      }
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.loadSeq) { return; }
      logE(`GroupTopicsDiscussionPage.load failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private canEditJoinToSend(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind === 'supergroup' &&
      (snap.viewerIsCreator || snap.viewerRights.restrictMembers) &&
      (snap.linkedChatId !== 0 || snap.username !== '');
  }

  private canLinkOrUnlinkChannel(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind === 'channel' &&
      (snap.viewerIsCreator || snap.viewerRights.changeInfo);
  }

  private canUnlinkFromGroup(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind === 'supergroup' && snap.linkedChatId !== 0 &&
      (snap.viewerIsCreator || snap.viewerRights.pinMessages);
  }

  private isDirty(): boolean {
    const snap = this.snapshot;
    if (snap === null || snap.chatKind !== 'supergroup') { return false; }
    if (snap.viewerIsCreator && snap.linkedChatId === 0 && this.draftIsForum !== snap.isForum) {
      return true;
    }
    if (!this.draftIsForum && this.canEditJoinToSend() && this.draftJoinToSend !== snap.joinToSendMessages) {
      return true;
    }
    return false;
  }

  private async saveChanges(): Promise<void> {
    const snap = this.snapshot;
    if (this.saving || snap === null || snap.supergroupId <= 0 || !this.isDirty()) { return; }
    this.saving = true;
    const errors: string[] = [];
    let forumFailed: boolean = false;
    if (snap.viewerIsCreator && snap.linkedChatId === 0 && this.draftIsForum !== snap.isForum) {
      try {
        await setSupergroupIsForum(snap.supergroupId, this.draftIsForum, snap.hasForumTabs);
      } catch (e) {
        forumFailed = true;
        errors.push((e as TdError).message);
      }
    }
    const skipJoinToSend: boolean = snap.isForum && forumFailed;
    if (!skipJoinToSend && !this.draftIsForum && this.canEditJoinToSend() &&
      this.draftJoinToSend !== snap.joinToSendMessages) {
      try {
        await setSupergroupJoinToSend(snap.supergroupId, this.draftJoinToSend);
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (!this.active) { return; }
    this.saving = false;
    if (errors.length > 0) {
      showToast(gaErrorText(errors[0], str('ga_failed')), 2000);
    } else {
      showToast(str('ga_saved'), 1400);
    }
    this.load();
  }

  private openPickDiscussion(): void {
    if (!this.canLinkOrUnlinkChannel()) { return; }
    this.pendingLinkOption = null;
    this.sheetKind = 'pickDiscussion';
    this.loadingCandidates = true;
    this.candidates = [];
    this.sheetOpen = true;
    getSuitableDiscussionChats().then((list: DiscussionChatOption[]): void => {
      if (!this.active) { return; }
      this.candidates = list;
      this.loadingCandidates = false;
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.loadingCandidates = false;
      logE(`GroupTopicsDiscussionPage.getSuitableDiscussionChats failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  private onSelectDiscussion(opt: DiscussionChatOption): void {
    if (this.saving) { return; }
    if (opt.isBasicGroup || !opt.isAllHistoryAvailable) {
      this.pendingLinkOption = opt;
      this.sheetKind = 'confirmLinkPrecond';
      return;
    }
    this.linkDiscussion(opt.chatId);
  }

  private async confirmLinkWithPrecond(): Promise<void> {
    const opt = this.pendingLinkOption;
    if (this.saving || opt === null) { return; }
    this.saving = true;
    try {
      let targetChatId: number = opt.chatId;
      if (opt.isBasicGroup) {
        const upgradedId: number = await upgradeBasicGroupToSupergroup(opt.chatId);
        if (upgradedId === 0) {
          throw new TdError(400, str('ga_failed'));
        }
        targetChatId = upgradedId;
      }
      if (opt.isBasicGroup || !opt.isAllHistoryAvailable) {
        const req: TdRequest = { '@type': 'getChat' };
        req['chat_id'] = targetChatId;
        const chatObj: TdObject = await getTdClient().send(req, 10000);
        const typeObj = chatObj['type'] as TdObject | undefined;
        const sgId: number = (typeObj?.['supergroup_id'] as number | undefined) ?? 0;
        if (sgId > 0) {
          await setAllHistoryAvailable(sgId, true);
        }
      }
      await setChatDiscussionGroup(this.chatId, targetChatId);
      if (!this.active) { return; }
      this.saving = false;
      this.pendingLinkOption = null;
      this.sheetOpen = false;
      showToast(str('ga_saved'), 1400);
      this.load();
    } catch (err) {
      if (!this.active) { return; }
      this.saving = false;
      showToast(gaErrorText((err as TdError).message, str('ga_failed')), 1800);
    }
  }

  private linkPrecondMessage(): string {
    const opt = this.pendingLinkOption;
    if (opt === null) { return ''; }
    if (opt.isBasicGroup) {
      return str('ga_link_precond_upgrade_history', opt.title);
    }
    return str('ga_link_precond_history', opt.title);
  }

  private linkDiscussion(discussionChatId: number): void {
    if (this.saving) { return; }
    this.saving = true;
    setChatDiscussionGroup(this.chatId, discussionChatId).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.sheetOpen = false;
      showToast(str('ga_saved'), 1400);
      this.load();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  private confirmUnlink(): void {
    const snap = this.snapshot;
    if (this.saving || snap === null || snap.linkedChatId === 0) { return; }
    this.saving = true;
    // TDLib 双向解绑：频道侧传 (channelId, 0)，群侧传 (0, groupId)
    const call: Promise<void> = snap.chatKind === 'channel'
      ? setChatDiscussionGroup(this.chatId, 0)
      : setChatDiscussionGroup(0, this.chatId);
    call.then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.sheetOpen = false;
      showToast(str('ga_saved'), 1400);
      this.load();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.sheetOpen = false;
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  @Builder
  private sheetBuilder() {
    if (this.sheetKind === 'unlink') {
      GaConfirmSheetBody({
        title: str('ga_unlink_discussion_q'),
        targetName: this.linkedTitle,
        message: str('ga_unlink_discussion_hint'),
        confirmText: str('ga_unlink_discussion'),
        danger: true,
        busy: this.saving,
        onConfirm: (): void => { this.confirmUnlink(); },
        onCancel: (): void => { this.sheetOpen = false; }
      });
    } else if (this.sheetKind === 'confirmLinkPrecond') {
      GaConfirmSheetBody({
        title: str('ga_link_precond_title'),
        targetName: this.pendingLinkOption?.title ?? '',
        message: this.linkPrecondMessage(),
        confirmText: str('ga_link_precond_confirm'),
        danger: false,
        busy: this.saving,
        onConfirm: (): void => { this.confirmLinkWithPrecond(); },
        onCancel: (): void => {
          this.pendingLinkOption = null;
          this.sheetOpen = false;
        }
      });
    } else {
      Column({ space: 12 }) {
        Row() {
          Text(str('ga_pick_discussion_title'))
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

        if (this.loadingCandidates) {
          Column() { LoadingProgress().width(28).height(28).color(COLOR_PRIMARY); }
            .width('100%').padding({ top: 28, bottom: 28 }).justifyContent(FlexAlign.Center);
        } else if (this.candidates.length === 0) {
          Text(str('ga_no_suitable_discussions'))
            .fontSize(14)
            .fontColor(COLOR_TEXT_SECONDARY)
            .padding({ top: 24, bottom: 24 });
        } else {
          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.candidates, (opt: DiscussionChatOption) => {
                Row({ space: 12 }) {
                  AvatarView({
                    avatarPath: '',
                    animPath: '',
                    animationPaused: true,
                    initials: avatarInitialOf(opt.title),
                    colorSeed: opt.chatId,
                    avatarSize: 40
                  });
                  Column({ space: 2 }) {
                    Text(opt.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis });
                    Text(opt.username !== '' ? `@${opt.username}` : str('ga_count_people', String(opt.memberCount)))
                      .fontSize(12.5)
                      .fontColor(COLOR_TEXT_SECONDARY);
                    if (opt.isBasicGroup || !opt.isAllHistoryAvailable) {
                      Text(opt.isBasicGroup ? str('ga_link_tag_basic') : str('ga_link_tag_history'))
                        .fontSize(11.5)
                        .fontColor(COLOR_PRIMARY);
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1);
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(14)
                .backgroundColor(gaSurfaceBg(this.appDark))
                .onClick((): void => { this.onSelectDiscussion(opt); });
              }, (opt: DiscussionChatOption): string => `disc_${opt.chatId}`);
            }
            .width('100%');
          }
          .constraintSize({ maxHeight: 360 })
          .scrollBar(BarState.Off);
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 24 });
    }
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column() { LoadingProgress().width(30).height(30).color(COLOR_PRIMARY); }
            .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error' || this.snapshot === null) {
          Column({ space: 12 }) {
            GaStatusNotice({
              icon: 'sys.symbol.exclamationmark_triangle',
              tint: 'orange',
              message: str('ga_load_failed_short'),
              actionText: str('settings_retry'),
              onAction: (): void => { this.load(); }
            });
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center)
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) });
        } else {
          Scroll() {
            Column() {
              if (this.snapshot.chatKind === 'supergroup') {
                GaSectionHeader({ title: str('ga_topics_mode_section') });
                GaToggleRow({
                  icon: 'sys.symbol.hash',
                  tint: 'green',
                  title: str('ga_topics_mode_toggle'),
                  subtitle: this.snapshot.linkedChatId !== 0
                    ? str('ga_topics_disabled_linked')
                    : str('ga_topics_mode_note'),
                  rowValue: this.draftIsForum,
                  rowEnabled: this.snapshot.viewerIsCreator && this.snapshot.linkedChatId === 0 && !this.saving,
                  showDivider: this.draftIsForum,
                  onToggle: (next: boolean): void => { this.draftIsForum = next; }
                });
                if (this.snapshot.isForum && this.draftIsForum) {
                  GaNavRow({
                    icon: 'sys.symbol.hash',
                    tint: 'blue',
                    title: str('ga_manage_topics'),
                    onTap: (): void => {
                      navigateToForumTopics({ 'chatId': this.chatId, 'title': this.snapshot?.title ?? '' }, 'content');
                    }
                  });
                  GaNavRow({
                    icon: 'sys.symbol.slider_horizontal_2',
                    tint: 'purple',
                    title: str('ga_member_rights'),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_PERMISSIONS_DEST, { 'chatId': this.chatId });
                    }
                  });
                  GaNavRow({
                    icon: 'sys.symbol.checkmark_shield',
                    tint: 'green',
                    title: str('ga_admins_title'),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_ADMINS_LIST_DEST, { 'chatId': this.chatId });
                    }
                  });
                }

                GaDivider({ indent: 0 });

                GaSectionHeader({ title: str('ga_discussion_section') });
                if (this.draftIsForum) {
                  GaStatusNotice({
                    tint: 'neutral',
                    message: str('ga_discussion_unavailable_forum')
                  });
                } else {
                  if (this.snapshot.linkedChatId !== 0) {
                    GaNavRow({
                      icon: 'sys.symbol.link',
                      tint: 'blue',
                      title: str('ga_linked_channel'),
                      valueText: this.linkedTitle !== '' ? this.linkedTitle : `${this.snapshot.linkedChatId}`,
                      showChevron: false,
                      onTap: (): void => {}
                    });
                    if (this.canUnlinkFromGroup()) {
                      GaNavRow({
                        icon: 'sys.symbol.xmark_circle',
                        tint: 'red',
                        danger: true,
                        title: str('ga_unlink_discussion'),
                        showDivider: true,
                        onTap: (): void => {
                          this.sheetKind = 'unlink';
                          this.sheetOpen = true;
                        }
                      });
                    }
                  }
                  if (this.snapshot.linkedChatId !== 0 || this.snapshot.username !== '') {
                    GaToggleRow({
                      icon: 'sys.symbol.person_badge_plus',
                      tint: 'orange',
                      title: str('ga_join_to_send'),
                      subtitle: str('ga_join_to_send_sub'),
                      rowValue: this.draftJoinToSend,
                      rowEnabled: this.canEditJoinToSend() && !this.saving,
                      showDivider: false,
                      onToggle: (next: boolean): void => { this.draftJoinToSend = next; }
                    });
                  } else {
                    GaStatusNotice({
                      tint: 'neutral',
                      message: str('ga_discussion_link_from_channel')
                    });
                  }
                }
              } else if (this.snapshot.chatKind === 'channel') {
                GaSectionHeader({ title: str('ga_discussion_section') });
                GaNavRow({
                  icon: 'sys.symbol.link',
                  tint: 'blue',
                  title: str('ga_discussion_group'),
                  valueText: this.snapshot.linkedChatId !== 0
                    ? (this.linkedTitle !== '' ? this.linkedTitle : `${this.snapshot.linkedChatId}`)
                    : str('ga_not_linked'),
                  showChevron: this.canLinkOrUnlinkChannel(),
                  showDivider: this.snapshot.linkedChatId !== 0 && this.canLinkOrUnlinkChannel(),
                  onTap: (): void => {
                    if (this.canLinkOrUnlinkChannel()) {
                      this.openPickDiscussion();
                    }
                  }
                });
                if (this.snapshot.linkedChatId !== 0 && this.canLinkOrUnlinkChannel()) {
                  GaNavRow({
                    icon: 'sys.symbol.xmark_circle',
                    tint: 'red',
                    danger: true,
                    title: str('ga_unlink_discussion'),
                    showDivider: false,
                    onTap: (): void => {
                      this.sheetKind = 'unlink';
                      this.sheetOpen = true;
                    }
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
          title: str('ga_topics_discussion_title'),
          actionText: this.loadState === 'ready' && this.snapshot?.chatKind === 'supergroup' ? str('save') : '',
          actionEnabled: this.isDirty() && !this.saving,
          busy: this.saving,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.saveChanges(); }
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
