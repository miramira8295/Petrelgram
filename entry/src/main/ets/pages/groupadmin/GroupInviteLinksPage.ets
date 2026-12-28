import { HdsNavDestination } from '@kit.UIDesignKit';
import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import {
  GroupAdminSnapshot, InviteLinkCreatorCount, InviteLinkMemberRow, InviteLinkRow,
  createInviteLinkFull, deleteAllRevokedInviteLinks, deleteRevokedInviteLink,
  editInviteLink, getInviteLinkCounts, getInviteLinkMembers, getInviteLinksPage,
  loadGroupAdminSnapshot, replacePrimaryInviteLink, revokeInviteLink
} from '../../store/ChatAdminApi';
import { getUserStore } from '../../tdkit/Globals';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { navigateToGroupJoinRequests } from '../../util/groupAdminNav';
import { logE } from '../../util/log';
import { navigateToProfile } from '../../util/profileNav';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import { QrDialog } from '../common/QrDialog';
import { TelegramQrScanner } from '../../services/TelegramQrScanner';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader,
  GaSegmentedControl, GaStatusNotice, GaToggleRow, gaDangerColor, gaErrorText,
  gaFormatDateTime, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface InviteLinksParam {
  chatId?: number;
}

const EXPIRY_OPTIONS: number[] = [0, 86400, 604800, 2592000];
const LIMIT_OPTIONS: number[] = [0, 10, 50, 100];

function expiryLabels(): string[] {
  return [str('ga_expiry_forever'), str('ps_1_day'), str('ps_1_week'), str('ps_1_month')];
}

function limitLabels(): string[] {
  return [str('ga_limit_none'), '10', '50', '100'];
}

@Builder
export function GroupInviteLinksPageBuilder(): void {
  GroupInviteLinksPage();
}

@Component
export struct GroupInviteLinksPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private loadError: string = '';
  @State private mode: string = 'list'; // list | detail | form
  @State private activeTab: number = 0; // 0=active | 1=revoked
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private selectedCreatorId: number = 0;
  @State private creatorCounts: InviteLinkCreatorCount[] = [];
  @State private links: InviteLinkRow[] = [];
  @State private hasMoreLinks: boolean = false;
  @State private loadingMoreLinks: boolean = false;
  @State private selectedLink: InviteLinkRow | null = null;
  @State private linkMembers: InviteLinkMemberRow[] = [];
  @State private linkMembersLoaded: boolean = false;
  @State private linkMembersError: string = '';
  @State private hasMoreMembers: boolean = false;
  @State private loadingMoreMembers: boolean = false;
  @State private userEpoch: number = 0;

  // 创建/编辑表单草稿
  @State private editingExisting: boolean = false;
  @State private formName: string = '';
  @State private formNeedsApproval: boolean = false;
  @State private formExpiryIdx: number = 0;
  @State private formLimitIdx: number = 0;
  @State private editOriginalExpiry: number = 0;
  @State private editOriginalLimit: number = 0;
  @State private keepOriginalExpiry: boolean = false;
  @State private keepOriginalLimit: boolean = false;
  @State private busy: boolean = false;

  // 确认/选创建者半屏（单 bindSheet 复用）
  @State private confirmOpen: boolean = false;
  @State private confirmKind: string = ''; // revoke | resetPrimary | deleteOne | deleteAllRevoked | creatorPicker | confirmLoosen
  @State private confirmCreatorId: number = 0;
  @State private confirmCreatorName: string = '';
  @State private confirmTargetLink: string = '';

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private linksSeq: number = 0;
  private membersSeq: number = 0;
  private unsubUsers: (() => void) | null = null;
  private qrScanner: TelegramQrScanner = new TelegramQrScanner();
  private qrCtrl: CustomDialogController | null = null;

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) { this.userEpoch++; }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.qrScanner.cancel();
    this.qrCtrl?.close();
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as InviteLinksParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.loadAll();
  }

  private loadAll(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    this.loadError = '';
    loadGroupAdminSnapshot(this.chatId).then((snap): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      if (this.selectedCreatorId <= 0) {
        this.selectedCreatorId = snap.selfUserId;
      }
      if (snap.viewerIsCreator) {
        getInviteLinkCounts(this.chatId).then((counts): void => {
          if (!this.active) { return; }
          this.creatorCounts = counts;
          for (const c of counts) { getUserStore().ensure(c.userId); }
        }).catch((): void => {});
      }
      this.loadLinks();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.loadState = 'error';
      this.loadError = gaErrorText(err.message, str('load_failed'));
    });
  }

  private loadLinks(): void {
    const seq = ++this.linksSeq;
    const creatorId = this.selectedCreatorId > 0 ? this.selectedCreatorId : (this.snapshot?.selfUserId ?? 0);
    this.hasMoreLinks = false;
    this.loadingMoreLinks = false;
    getInviteLinksPage(this.chatId, creatorId, this.activeTab === 1, 0, '', 50).then((page): void => {
      if (!this.active || seq !== this.linksSeq) { return; }
      this.links = page.links;
      this.hasMoreLinks = page.links.length >= 50 && page.totalCount > page.links.length;
      this.loadState = 'ready';
      this.loadError = '';
    }).catch((err: TdError): void => {
      if (!this.active || seq !== this.linksSeq) { return; }
      logE(`GroupInviteLinksPage.loadLinks failed: ${err.message}`);
      this.loadState = 'error';
      this.loadError = gaErrorText(err.message, str('load_failed'));
    });
  }

  private loadMoreLinks(): void {
    if (this.loadingMoreLinks || !this.hasMoreLinks || this.links.length === 0) { return; }
    const seq = this.linksSeq;
    const last = this.links[this.links.length - 1];
    const creatorId = this.selectedCreatorId > 0 ? this.selectedCreatorId : (this.snapshot?.selfUserId ?? 0);
    this.loadingMoreLinks = true;
    getInviteLinksPage(this.chatId, creatorId, this.activeTab === 1, last.date, last.link, 50).then((page): void => {
      if (!this.active || seq !== this.linksSeq) { return; }
      this.loadingMoreLinks = false;
      const seen = new Set<string>(this.links.map((r: InviteLinkRow): string => r.link));
      const added = page.links.filter((r: InviteLinkRow): boolean => !seen.has(r.link));
      this.links = this.links.concat(added);
      this.hasMoreLinks = added.length > 0 && page.totalCount > this.links.length;
    }).catch((): void => {
      if (this.active && seq === this.linksSeq) { this.loadingMoreLinks = false; }
    });
  }

  private primaryLinkRow(): InviteLinkRow | null {
    for (const r of this.links) {
      if (r.isPrimary) { return r; }
    }
    const viewingSelf = this.snapshot !== null &&
      (this.selectedCreatorId === 0 || this.selectedCreatorId === this.snapshot.selfUserId);
    const fallback = viewingSelf ? (this.snapshot?.primaryInviteLink ?? '') : '';
    if (fallback !== '' && this.activeTab === 0) {
      return {
        link: fallback,
        name: '',
        creatorUserId: this.snapshot?.selfUserId ?? 0,
        date: 0,
        editDate: 0,
        expirationDate: 0,
        memberLimit: 0,
        memberCount: 0,
        pendingJoinRequestCount: 0,
        createsJoinRequest: false,
        isRevoked: false,
        isPrimary: true
      };
    }
    return null;
  }

  private otherLinks(): InviteLinkRow[] {
    return this.links.filter((r: InviteLinkRow): boolean => !r.isPrimary || this.activeTab === 1);
  }

  private copyLink(url: string, successToast: string = ''): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      showToast(successToast !== '' ? successToast : str('copied'), 1500);
    }).catch((): void => {
      showToast(str('ga_copy_failed'), 1600);
    });
  }

  private openQrFor(link: string): void {
    this.qrCtrl = new CustomDialogController({
      builder: QrDialog({
        chatId: this.chatId,
        link,
        title: this.snapshot?.title ?? '',
        onScan: (): void => {
          this.qrScanner.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
        },
        onClosed: (): void => {}
      }),
      customStyle: true,
      alignment: DialogAlignment.Center,
      autoCancel: true
    });
    this.qrCtrl.open();
  }

  private openDetail(row: InviteLinkRow): void {
    const seq = ++this.membersSeq;
    this.selectedLink = row;
    this.mode = 'detail';
    this.linkMembers = [];
    this.linkMembersLoaded = false;
    this.linkMembersError = '';
    this.hasMoreMembers = false;
    this.loadingMoreMembers = false;
    getInviteLinkMembers(this.chatId, row.link, 0, 0, 30).then((page): void => {
      if (!this.active || seq !== this.membersSeq || this.selectedLink?.link !== row.link) { return; }
      this.linkMembers = page.members;
      this.linkMembersLoaded = true;
      this.hasMoreMembers = page.members.length >= 30 && page.totalCount > page.members.length;
      for (const m of page.members) { getUserStore().ensure(m.userId); }
    }).catch((err: TdError): void => {
      if (this.active && seq === this.membersSeq && this.selectedLink?.link === row.link) {
        this.linkMembersLoaded = true;
        this.linkMembersError = gaErrorText(err.message, str('load_failed'));
      }
    });
  }

  private loadMoreLinkMembers(): void {
    const row = this.selectedLink;
    if (row === null || this.loadingMoreMembers || !this.hasMoreMembers || this.linkMembers.length === 0) { return; }
    const seq = this.membersSeq;
    const last = this.linkMembers[this.linkMembers.length - 1];
    this.loadingMoreMembers = true;
    getInviteLinkMembers(this.chatId, row.link, last.joinedChatDate, last.userId, 30).then((page): void => {
      if (!this.active || seq !== this.membersSeq || this.selectedLink?.link !== row.link) { return; }
      this.loadingMoreMembers = false;
      const seen = new Set<number>(this.linkMembers.map((m: InviteLinkMemberRow): number => m.userId));
      const added = page.members.filter((m: InviteLinkMemberRow): boolean => !seen.has(m.userId));
      this.linkMembers = this.linkMembers.concat(added);
      this.hasMoreMembers = added.length > 0 && page.totalCount > this.linkMembers.length;
      for (const m of added) { getUserStore().ensure(m.userId); }
    }).catch((): void => {
      if (this.active && seq === this.membersSeq) { this.loadingMoreMembers = false; }
    });
  }

  private openCreateForm(): void {
    this.editingExisting = false;
    this.formName = '';
    this.formNeedsApproval = false;
    this.formExpiryIdx = 0;
    this.formLimitIdx = 0;
    this.editOriginalExpiry = 0;
    this.editOriginalLimit = 0;
    this.keepOriginalExpiry = false;
    this.keepOriginalLimit = false;
    this.mode = 'form';
  }

  private openEditForm(row: InviteLinkRow): void {
    this.editingExisting = true;
    this.selectedLink = row;
    this.formName = row.name;
    this.formNeedsApproval = row.createsJoinRequest;
    this.editOriginalExpiry = row.expirationDate;
    this.keepOriginalExpiry = row.expirationDate > 0;
    this.formExpiryIdx = 0;
    this.editOriginalLimit = row.memberLimit;
    const limIdx = LIMIT_OPTIONS.indexOf(row.memberLimit);
    if (limIdx >= 0) {
      this.formLimitIdx = limIdx;
      this.keepOriginalLimit = false;
    } else {
      this.formLimitIdx = 0;
      this.keepOriginalLimit = row.memberLimit > 0;
    }
    this.mode = 'form';
  }

  private resolvedExpiryDate(): number {
    if (this.editingExisting && this.keepOriginalExpiry) {
      return this.editOriginalExpiry;
    }
    const expDur = EXPIRY_OPTIONS[this.formExpiryIdx];
    return expDur > 0 ? Math.floor(Date.now() / 1000) + expDur : 0;
  }

  private resolvedMemberLimit(): number {
    if (this.formNeedsApproval) { return 0; }
    if (this.editingExisting && this.keepOriginalLimit) {
      return this.editOriginalLimit;
    }
    return LIMIT_OPTIONS[this.formLimitIdx];
  }

  private loosenSummary(): string {
    const parts: string[] = [];
    if (this.editingExisting && this.editOriginalExpiry > 0 && this.resolvedExpiryDate() === 0) {
      parts.push(str('ga_loosen_expiry_forever'));
    }
    if (this.editingExisting && this.editOriginalLimit > 0 && !this.formNeedsApproval &&
      this.resolvedMemberLimit() === 0) {
      parts.push(str('ga_loosen_limit_none'));
    }
    return parts.join('\n');
  }

  private submitForm(skipLoosenConfirm: boolean = false): void {
    if (this.busy) { return; }
    if (!skipLoosenConfirm && this.editingExisting && this.loosenSummary() !== '') {
      this.confirmKind = 'confirmLoosen';
      this.confirmOpen = true;
      return;
    }
    this.busy = true;
    const expDate = this.resolvedExpiryDate();
    const memLimit = this.resolvedMemberLimit();
    if (this.editingExisting && this.selectedLink !== null) {
      editInviteLink(this.chatId, this.selectedLink.link, this.formName, expDate, memLimit, this.formNeedsApproval)
        .then((updated): void => {
          if (!this.active) { return; }
          this.busy = false;
          this.selectedLink = updated;
          this.mode = 'detail';
          showToast(str('ga_saved'), 1400);
          this.loadLinks();
        }).catch((err: TdError): void => {
          if (!this.active) { return; }
          this.busy = false;
          showToast(gaErrorText(err.message, str('ga_link_failed')), 1800);
        });
      return;
    }
    createInviteLinkFull(this.chatId, this.formName, expDate, memLimit, this.formNeedsApproval)
      .then((created): void => {
        if (!this.active) { return; }
        this.busy = false;
        this.mode = 'list';
        this.activeTab = 0;
        if (this.snapshot !== null) {
          this.selectedCreatorId = this.snapshot.selfUserId;
        }
        this.loadLinks();
        if (created.link !== '') {
          // 分开反馈创建和复制结果
          const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, created.link);
          pasteboard.getSystemPasteboard().setData(data).then((): void => {
            showToast(str('ga_link_created'), 1600);
          }).catch((): void => {
            showToast(str('ga_link_created_no_copy'), 1800);
          });
        }
      }).catch((err: TdError): void => {
        if (!this.active) { return; }
        this.busy = false;
        showToast(gaErrorText(err.message, str('ga_link_failed')), 1800);
      });
  }

  private creatorDisplayName(uid: number): string {
    const selfId = this.snapshot?.selfUserId ?? 0;
    if (uid === 0 || uid === selfId) { return str('ga_created_by_me'); }
    return getUserStore().displayName(uid) || str('ga_user_id', uid);
  }

  private openCreatorPicker(): void {
    this.confirmKind = 'creatorPicker';
    this.confirmOpen = true;
  }

  private runConfirm(): void {
    if (this.confirmKind === 'confirmLoosen') {
      this.confirmOpen = false;
      this.submitForm(true);
      return;
    }
    if (this.busy) { return; }
    this.busy = true;
    const kind = this.confirmKind;
    const targetLink = this.confirmTargetLink;
    const targetCreatorId = this.confirmCreatorId;
    let task: Promise<void>;
    if (kind === 'resetPrimary') {
      task = replacePrimaryInviteLink(this.chatId).then((row): void => {
        if (this.snapshot !== null && row.link !== '') {
          this.snapshot.primaryInviteLink = row.link;
        }
      });
    } else if (kind === 'deleteOne' && targetLink !== '') {
      task = deleteRevokedInviteLink(this.chatId, targetLink).then((): void => {
        this.mode = 'list';
      });
    } else if (kind === 'deleteAllRevoked' && targetCreatorId > 0) {
      task = deleteAllRevokedInviteLinks(this.chatId, targetCreatorId);
    } else if (kind === 'revoke' && targetLink !== '') {
      task = revokeInviteLink(this.chatId, targetLink).then((): void => {
        this.mode = 'list';
      });
    } else {
      this.busy = false;
      this.confirmOpen = false;
      return;
    }
    task.then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.confirmOpen = false;
      showToast(str('ga_done'), 1400);
      this.loadLinks();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      const fallback = kind === 'revoke' ? str('ga_revoke_failed') : str('ga_failed');
      showToast(gaErrorText(err.message, fallback), 1800);
    });
  }

  private linkSummary(row: InviteLinkRow): string {
    const parts: string[] = [];
    parts.push(row.createsJoinRequest ? str('ga_requires_approval') : str('ga_direct_join'));
    if (row.expirationDate > 0) {
      parts.push(str('ga_expires_at', gaFormatDateTime(row.expirationDate)));
    } else {
      parts.push(str('ga_expiry_forever'));
    }
    if (!row.createsJoinRequest && row.memberLimit > 0) {
      parts.push(`${row.memberCount}/${row.memberLimit}`);
    }
    return parts.join(' · ');
  }

  @Builder
  private confirmSheet() {
    Column() {
      if (this.confirmKind === 'creatorPicker') {
        Column({ space: 8 }) {
          Text($r('app.string.ga_link_creator'))
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .width('100%').padding({ bottom: 4 });
          Scroll() {
            Column({ space: 2 }) {
              Row() {
                Text(str('ga_created_by_me'))
                  .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                if (this.selectedCreatorId === (this.snapshot?.selfUserId ?? 0)) {
                  SymbolGlyph($r('sys.symbol.checkmark'))
                    .fontSize(16).fontColor([gaIconFg('green', this.appDark)]);
                }
              }
              .width('100%').height(46).padding({ left: 10, right: 10 }).borderRadius(12)
              .backgroundColor(this.selectedCreatorId === (this.snapshot?.selfUserId ?? 0)
                ? gaSoftFill('green', this.appDark) : Color.Transparent)
              .onClick((): void => {
                this.selectedCreatorId = this.snapshot?.selfUserId ?? 0;
                this.confirmOpen = false;
                this.loadLinks();
              });
              ForEach(this.creatorCounts, (c: InviteLinkCreatorCount) => {
                if (c.userId !== (this.snapshot?.selfUserId ?? 0)) {
                  Row() {
                    Text(this.userEpoch < 0 ? '' : (getUserStore().displayName(c.userId) || str('ga_user_id', c.userId)))
                      .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                    if (this.selectedCreatorId === c.userId) {
                      SymbolGlyph($r('sys.symbol.checkmark'))
                        .fontSize(16).fontColor([gaIconFg('green', this.appDark)]);
                    }
                  }
                  .width('100%').height(46).padding({ left: 10, right: 10 }).borderRadius(12)
                  .backgroundColor(this.selectedCreatorId === c.userId
                    ? gaSoftFill('green', this.appDark) : Color.Transparent)
                  .onClick((): void => {
                    this.selectedCreatorId = c.userId;
                    this.confirmOpen = false;
                    this.loadLinks();
                  });
                }
              }, (c: InviteLinkCreatorCount): string => `cc_${c.userId}_${this.userEpoch}`);
            }
          }.constraintSize({ maxHeight: 320 }).scrollBar(BarState.Off);
        }.width('100%').padding({ left: 20, right: 20, top: 8, bottom: 26 });
      } else {
        GaConfirmSheetBody({
          title: this.confirmKind === 'resetPrimary'
            ? str('ga_reset_primary_q')
            : (this.confirmKind === 'deleteAllRevoked'
              ? str('ga_clear_revoked_q')
              : (this.confirmKind === 'deleteOne'
                ? str('ga_delete_link_q')
                : (this.confirmKind === 'confirmLoosen' ? str('ga_loosen_scope_q') : str('ga_revoke_link_q')))),
          message: this.confirmKind === 'resetPrimary'
            ? str('ga_reset_primary_hint')
            : (this.confirmKind === 'deleteAllRevoked'
              ? str('ga_delete_all_revoked_for_creator', this.confirmCreatorName)
              : (this.confirmKind === 'deleteOne'
                ? str('ga_delete_revoked_hint')
                : (this.confirmKind === 'confirmLoosen' ? this.loosenSummary() : str('ga_revoke_link_hint')))),
          confirmText: this.confirmKind === 'resetPrimary'
            ? str('ga_reset_primary')
            : (this.confirmKind === 'revoke'
              ? str('ga_revoke_link')
              : (this.confirmKind === 'confirmLoosen' ? str('save') : str('delete'))),
          danger: this.confirmKind !== 'confirmLoosen',
          busy: this.busy,
          onCancel: (): void => { this.confirmOpen = false; },
          onConfirm: (): void => { this.runConfirm(); }
        });
      }
    }.width('100%');
  }

  private handleBack(): void {
    if (this.mode === 'detail' || this.mode === 'form') {
      this.mode = 'list';
      return;
    }
    this.navStack?.pop();
  }

  private headerTitle(): string {
    if (this.mode === 'detail') { return str('ga_link_detail'); }
    if (this.mode === 'form') { return this.editingExisting ? str('ga_edit_link') : str('ga_create_link'); }
    return str('ga_invite_links_title');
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
              onAction: (): void => { this.loadAll(); }
            });
          }
          .width('100%').height('100%')
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) })
          .justifyContent(FlexAlign.Center);
        } else if (this.mode === 'detail' && this.selectedLink !== null) {
          Scroll() {
            Column({ space: 14 }) {
              Column({ space: 8 }) {
                Stack({ alignContent: Alignment.Center }) {
                  SymbolGlyph($r('sys.symbol.link'))
                    .fontSize(26).fontColor([gaIconFg('green', this.appDark)]);
                }
                .width(64).height(64).borderRadius(20)
                .backgroundColor(gaSoftFill('green', this.appDark));
                Text(this.selectedLink.name !== ''
                  ? this.selectedLink.name
                  : (this.selectedLink.isPrimary ? str('ga_primary_link') : str('ga_invite_link')))
                  .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
                Text(str('ga_joined_count', String(this.selectedLink.memberCount)))
                  .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width('100%').padding({ top: 14, bottom: 4 }).alignItems(HorizontalAlign.Center);

              Row({ space: 8 }) {
                Text(this.selectedLink.link)
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(gaIconFg('green', this.appDark))
                  .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                SymbolGlyph($r('sys.symbol.doc')).fontSize(17).fontColor([gaIconFg('green', this.appDark)]);
              }
              .width('100%').padding({ left: 14, right: 14, top: 14, bottom: 14 })
              .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
              .onClick((): void => { this.copyLink(this.selectedLink!.link); });

              if (!this.selectedLink.isRevoked) {
                Row({ space: 10 }) {
                  Button($r('app.string.ga_copy_link'))
                    .layoutWeight(1).height(44).fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY)
                    .backgroundColor(gaSurfaceBg(this.appDark)).borderRadius(14)
                    .onClick((): void => { this.copyLink(this.selectedLink!.link); });
                  Button($r('app.string.mp_show_qr'))
                    .layoutWeight(1).height(44).fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY)
                    .backgroundColor(gaSurfaceBg(this.appDark)).borderRadius(14)
                    .onClick((): void => { this.openQrFor(this.selectedLink!.link); });
                }.width('100%');
              }

              GaSectionHeader({ title: str('ga_join_rules') });
              Row() {
                Text($r('app.string.ga_requires_approval')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(this.selectedLink.createsJoinRequest ? str('ga_enabled') : str('ga_disabled'))
                  .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
              }.width('100%').height(48);
              GaDivider({ indent: 0 });
              Row() {
                Text($r('app.string.ga_expiry_duration')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(this.selectedLink.expirationDate > 0
                  ? gaFormatDateTime(this.selectedLink.expirationDate)
                  : str('ga_expiry_forever'))
                  .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
              }.width('100%').height(48);
              GaDivider({ indent: 0 });
              Row() {
                Text($r('app.string.ga_member_limit')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(this.selectedLink.createsJoinRequest
                  ? str('ga_not_applicable')
                  : (this.selectedLink.memberLimit > 0 ? String(this.selectedLink.memberLimit) : str('ga_limit_none')))
                  .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
              }.width('100%').height(48);

              if (this.selectedLink.createsJoinRequest && !this.selectedLink.isRevoked) {
                GaDivider({ indent: 0 });
                GaNavRow({
                  icon: 'sys.symbol.person_badge_plus',
                  tint: 'blue',
                  title: str('ga_view_link_requests'),
                  valueText: this.selectedLink.pendingJoinRequestCount > 0
                    ? String(this.selectedLink.pendingJoinRequestCount) : '',
                  showDivider: false,
                  onTap: (): void => {
                    navigateToGroupJoinRequests(this.chatId, this.selectedLink!.link, this.selectedLink!.name);
                  }
                });
              }

              // A2: 已通过此链接加入的成员
              GaSectionHeader({ title: str('ga_link_joined_members') });
              if (!this.linkMembersLoaded) {
                Row() { LoadingProgress().width(18).height(18).color(COLOR_PRIMARY); }
                  .width('100%').padding({ top: 10, bottom: 10 }).justifyContent(FlexAlign.Center);
              } else if (this.linkMembersError !== '') {
                Column({ space: 8 }) {
                  Text(this.linkMembersError).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
                  Button($r('app.string.settings_retry'))
                    .height(34).fontSize(13).padding({ left: 16, right: 16 })
                    .borderRadius(17).backgroundColor(gaSoftFill('green', this.appDark))
                    .fontColor(gaIconFg('green', this.appDark))
                    .onClick((): void => {
                      if (this.selectedLink !== null) { this.openDetail(this.selectedLink); }
                    });
                }.width('100%').padding({ top: 8, bottom: 8 }).alignItems(HorizontalAlign.Center);
              } else if (this.linkMembers.length === 0) {
                Text($r('app.string.ga_no_link_members'))
                  .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY).width('100%').padding({ top: 6, bottom: 6 });
              } else {
                ForEach(this.linkMembers, (m: InviteLinkMemberRow, idx: number) => {
                  Column() {
                    Row({ space: 10 }) {
                      AvatarView({
                        avatarPath: this.userEpoch < 0 ? '' : getUserStore().avatarPath(m.userId),
                        animPath: '',
                        animationPaused: true,
                        initials: avatarInitialOf(getUserStore().displayName(m.userId) || '?'),
                        colorSeed: m.userId,
                        avatarSize: 36
                      });
                      Column({ space: 2 }) {
                        Text(getUserStore().displayName(m.userId) || str('ga_user_id', m.userId))
                          .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                        if (m.joinedChatDate > 0) {
                          Text(gaFormatDateTime(m.joinedChatDate))
                            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
                        }
                      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
                    }
                    .width('100%').padding({ top: 8, bottom: 8 })
                    .onClick((): void => { navigateToProfile({ 'userId': m.userId }); });
                    if (idx < this.linkMembers.length - 1) {
                      GaDivider({ indent: 46 });
                    }
                  }
                }, (m: InviteLinkMemberRow): string => `lm_${m.userId}_${this.userEpoch}`);
                if (this.hasMoreMembers) {
                  Row() {
                    if (this.loadingMoreMembers) {
                      LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
                    } else {
                      Text($r('app.string.load_more')).fontSize(13.5).fontColor(COLOR_PRIMARY);
                    }
                  }
                  .width('100%').height(44).justifyContent(FlexAlign.Center)
                  .onClick((): void => { this.loadMoreLinkMembers(); });
                }
              }

              if (this.selectedLink.isRevoked) {
                Button($r('app.string.ga_delete_revoked_link'))
                  .width('100%').height(46).fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor(gaDangerColor(this.appDark))
                  .backgroundColor(gaSoftFill('red', this.appDark))
                  .borderRadius(23).margin({ top: 10 })
                  .onClick((): void => {
                    this.confirmTargetLink = this.selectedLink!.link;
                    this.confirmKind = 'deleteOne';
                    this.confirmOpen = true;
                  });
              } else if (!this.selectedLink.isPrimary) {
                Button($r('app.string.ga_revoke_link'))
                  .width('100%').height(46).fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor(gaDangerColor(this.appDark))
                  .backgroundColor(gaSoftFill('red', this.appDark))
                  .borderRadius(23).margin({ top: 10 })
                  .onClick((): void => {
                    this.confirmTargetLink = this.selectedLink!.link;
                    this.confirmKind = 'revoke';
                    this.confirmOpen = true;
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
        } else if (this.mode === 'form') {
          Scroll() {
            Column({ space: 12 }) {
              GaSectionHeader({ title: str('ga_link_name') });
              TextInput({ placeholder: str('ga_link_name_hint'), text: this.formName })
                .maxLength(32).fontSize(15).height(46)
                .padding({ left: 14, right: 14 }).borderRadius(14)
                .backgroundColor(gaSurfaceBg(this.appDark))
                .onChange((v: string): void => { this.formName = v; });

              GaSectionHeader({ title: str('ga_join_rules') });
              GaToggleRow({
                icon: 'sys.symbol.person_badge_plus',
                tint: 'green',
                title: str('ga_requires_approval'),
                subtitle: str('ga_requires_approval_hint'),
                rowValue: this.formNeedsApproval,
                showDivider: false,
                onToggle: (v: boolean): void => { this.formNeedsApproval = v; }
              });

              GaSectionHeader({ title: str('ga_expiry_duration') });
              if (this.editingExisting && this.editOriginalExpiry > 0) {
                Row({ space: 8 }) {
                  Text(str('ga_keep_expiry_until', gaFormatDateTime(this.editOriginalExpiry)))
                    .fontSize(13)
                    .fontWeight(this.keepOriginalExpiry ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(this.keepOriginalExpiry ? gaIconFg('green', this.appDark) : COLOR_TEXT_PRIMARY)
                    .padding({ left: 12, right: 12, top: 8, bottom: 8 }).borderRadius(18)
                    .backgroundColor(this.keepOriginalExpiry ? gaSoftFill('green', this.appDark) : gaSurfaceBg(this.appDark))
                    .onClick((): void => { this.keepOriginalExpiry = true; });
                }.width('100%').padding({ bottom: 6 });
              }
              Row({ space: 8 }) {
                ForEach(expiryLabels(), (label: string, idx: number) => {
                  Text(label)
                    .fontSize(13)
                    .fontWeight(!this.keepOriginalExpiry && this.formExpiryIdx === idx ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(!this.keepOriginalExpiry && this.formExpiryIdx === idx ? gaIconFg('green', this.appDark) : COLOR_TEXT_PRIMARY)
                    .padding({ left: 12, right: 12, top: 8, bottom: 8 }).borderRadius(18)
                    .backgroundColor(!this.keepOriginalExpiry && this.formExpiryIdx === idx ? gaSoftFill('green', this.appDark) : gaSurfaceBg(this.appDark))
                    .onClick((): void => {
                      this.keepOriginalExpiry = false;
                      this.formExpiryIdx = idx;
                    });
                }, (label: string, idx: number): string => `exp_${idx}_${label}`);
              }.width('100%');

              if (!this.formNeedsApproval) {
                GaSectionHeader({ title: str('ga_member_limit') });
                if (this.editingExisting && this.editOriginalLimit > 0 &&
                  LIMIT_OPTIONS.indexOf(this.editOriginalLimit) < 0) {
                  Row({ space: 8 }) {
                    Text(str('ga_keep_limit_count', String(this.editOriginalLimit)))
                      .fontSize(13)
                      .fontWeight(this.keepOriginalLimit ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor(this.keepOriginalLimit ? gaIconFg('green', this.appDark) : COLOR_TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 8, bottom: 8 }).borderRadius(18)
                      .backgroundColor(this.keepOriginalLimit ? gaSoftFill('green', this.appDark) : gaSurfaceBg(this.appDark))
                      .onClick((): void => { this.keepOriginalLimit = true; });
                  }.width('100%').padding({ bottom: 6 });
                }
                Row({ space: 8 }) {
                  ForEach(limitLabels(), (label: string, idx: number) => {
                    Text(label)
                      .fontSize(13)
                      .fontWeight(!this.keepOriginalLimit && this.formLimitIdx === idx ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor(!this.keepOriginalLimit && this.formLimitIdx === idx ? gaIconFg('green', this.appDark) : COLOR_TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 8, bottom: 8 }).borderRadius(18)
                      .backgroundColor(!this.keepOriginalLimit && this.formLimitIdx === idx ? gaSoftFill('green', this.appDark) : gaSurfaceBg(this.appDark))
                      .onClick((): void => {
                        this.keepOriginalLimit = false;
                        this.formLimitIdx = idx;
                      });
                  }, (label: string, idx: number): string => `lim_${idx}_${label}`);
                }.width('100%');
              }

              Button(this.busy ? str('loading_short')
                : (this.editingExisting ? str('save') : str('ga_create_link')))
                .width('100%').height(46).fontSize(15.5).fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor(gaIconFg('green', this.appDark))
                .borderRadius(23).margin({ top: 18 })
                .enabled(!this.busy)
                .onClick((): void => { this.submitForm(); });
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
            Column({ space: 12 }) {
              if (this.snapshot?.viewerIsCreator && (this.creatorCounts.length > 1 ||
                (this.creatorCounts.length === 1 && this.creatorCounts[0].userId !== this.snapshot.selfUserId))) {
                Row() {
                  Text($r('app.string.ga_link_creator'))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
                  Row({ space: 4 }) {
                    Text(this.userEpoch < 0 ? '' : this.creatorDisplayName(this.selectedCreatorId))
                      .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(gaIconFg('green', this.appDark));
                    SymbolGlyph($r('sys.symbol.chevron_down'))
                      .fontSize(11).fontColor([gaIconFg('green', this.appDark)]);
                  }.onClick((): void => { this.openCreatorPicker(); });
                }.width('100%').padding({ top: 4 });
              }

              // 主链接卡片 + A2 重置主链接（仅查看自己主链接时可重置）
              if (this.activeTab === 0 && this.primaryLinkRow() !== null) {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    SymbolGlyph($r('sys.symbol.link'))
                      .fontSize(17).fontColor([gaIconFg('green', this.appDark)]);
                    Text(this.primaryLinkRow()!.link)
                      .fontSize(14).fontWeight(FontWeight.Medium).fontColor(gaIconFg('green', this.appDark))
                      .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    SymbolGlyph($r('sys.symbol.doc'))
                      .fontSize(16).fontColor([gaIconFg('green', this.appDark)])
                      .onClick((): void => { this.copyLink(this.primaryLinkRow()!.link); });
                    SymbolGlyph($r('sys.symbol.qrcode'))
                      .fontSize(17).fontColor([gaIconFg('green', this.appDark)])
                      .onClick((): void => { this.openQrFor(this.primaryLinkRow()!.link); });
                  }
                  .width('100%').padding({ left: 14, right: 14, top: 14, bottom: 14 })
                  .borderRadius(14).backgroundColor(gaSurfaceBg(this.appDark))
                  .onClick((): void => { this.openDetail(this.primaryLinkRow()!); });
                  if (this.snapshot !== null &&
                    (this.selectedCreatorId === 0 || this.selectedCreatorId === this.snapshot.selfUserId)) {
                    Row() {
                      Text($r('app.string.ga_primary_link_note'))
                        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
                      Text($r('app.string.ga_reset_primary'))
                        .fontSize(12).fontWeight(FontWeight.Medium).fontColor(gaDangerColor(this.appDark))
                        .onClick((): void => {
                          this.confirmKind = 'resetPrimary';
                          this.confirmOpen = true;
                        });
                    }.width('100%');
                  }
                }.width('100%');
              }

              GaNavRow({
                icon: 'sys.symbol.plus',
                tint: 'green',
                title: str('ga_create_link'),
                showDivider: false,
                onTap: (): void => { this.openCreateForm(); }
              });

              GaSegmentedControl({
                labels: [str('ga_links_active'), str('ga_links_revoked')],
                selectedIndex: this.activeTab,
                onSelect: (index: number): void => {
                  this.activeTab = index;
                  this.loadLinks();
                }
              });

              if (this.activeTab === 1 && this.otherLinks().length > 0) {
                Row() {
                  Text($r('app.string.ga_links_revoked')).fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
                  Text($r('app.string.ga_clear_revoked'))
                    .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(gaDangerColor(this.appDark))
                    .onClick((): void => {
                      const creatorId = this.selectedCreatorId > 0
                        ? this.selectedCreatorId : (this.snapshot?.selfUserId ?? 0);
                      this.confirmCreatorId = creatorId;
                      this.confirmCreatorName = this.creatorDisplayName(creatorId);
                      this.confirmKind = 'deleteAllRevoked';
                      this.confirmOpen = true;
                    });
                }.width('100%').padding({ top: 6 });
              } else {
                GaSectionHeader({ title: str('ga_other_links') });
              }

              if (this.otherLinks().length === 0) {
                Text($r('app.string.ga_no_invite_links'))
                  .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%').padding({ top: 12, bottom: 12 }).textAlign(TextAlign.Center);
              } else {
                ForEach(this.otherLinks(), (row: InviteLinkRow, idx: number) => {
                  Column() {
                    Row({ space: 12 }) {
                      Stack({ alignContent: Alignment.Center }) {
                        SymbolGlyph($r(row.createsJoinRequest ? 'sys.symbol.person_badge_plus' : 'sys.symbol.link'))
                          .fontSize(17).fontColor([gaIconFg(row.isRevoked ? 'neutral' : 'blue', this.appDark)]);
                      }
                      .width(36).height(36).borderRadius(11)
                      .backgroundColor(gaSoftFill(row.isRevoked ? 'neutral' : 'blue', this.appDark));
                      Column({ space: 2 }) {
                        Text(row.name !== '' ? row.name : (row.isPrimary ? str('ga_primary_link') : str('ga_invite_link')))
                          .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                        Text(this.linkSummary(row))
                          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
                      Text(str('ga_count_people', String(row.memberCount)))
                        .fontSize(11.5).fontWeight(FontWeight.Medium)
                        .fontColor(gaIconFg('green', this.appDark))
                        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                        .borderRadius(8)
                        .backgroundColor(gaSoftFill('green', this.appDark));
                    }
                    .width('100%').padding({ top: 10, bottom: 10 })
                    .onClick((): void => { this.openDetail(row); });
                    if (idx < this.otherLinks().length - 1) {
                      GaDivider({ indent: 48 });
                    }
                  }
                }, (row: InviteLinkRow): string =>
                  `il_${row.link}_${row.name}_${row.expirationDate}_${row.memberLimit}_${row.createsJoinRequest ? 1 : 0}_${row.pendingJoinRequestCount}_${row.isRevoked ? 1 : 0}_${row.memberCount}`);
                if (this.hasMoreLinks) {
                  Row() {
                    if (this.loadingMoreLinks) {
                      LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
                    } else {
                      Text($r('app.string.load_more')).fontSize(13.5).fontColor(COLOR_PRIMARY);
                    }
                  }
                  .width('100%').height(46).justifyContent(FlexAlign.Center)
                  .onClick((): void => { this.loadMoreLinks(); });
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
        }

        GaPageHeader({
          title: this.headerTitle(),
          actionText: this.mode === 'detail' && this.selectedLink !== null &&
            !this.selectedLink.isPrimary && !this.selectedLink.isRevoked ? str('edit') : '',
          actionIcon: this.mode === 'list' && this.loadState === 'ready' ? 'sys.symbol.plus' : '',
          busy: this.busy,
          onBack: (): void => { this.handleBack(); },
          onAction: (): void => {
            if (this.mode === 'detail' && this.selectedLink !== null) {
              this.openEditForm(this.selectedLink);
            } else if (this.mode === 'list') {
              this.openCreateForm();
            }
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
    .onBackPressed((): boolean => {
      if (this.mode === 'detail' || this.mode === 'form') {
        this.mode = 'list';
        return true;
      }
      return false;
    })
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
