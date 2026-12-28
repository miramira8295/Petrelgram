import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  AdminRow, GroupAdminSnapshot, checkCanTransferOwnership, dissolveGroup,
  getAdministrators, getSupergroupMembersPage, loadGroupAdminSnapshot, transferChatOwnership
} from '../../store/ChatAdminApi';
import { getChatStore, getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { popChatStackForDeletedGroup } from '../../util/groupAdminNav';
import { TransferEligibility } from '../../util/groupEventModel';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader, GaStatusNotice,
  gaDangerColor, gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface OwnershipParam {
  chatId?: number;
}

interface TransferCandidate {
  userId: number;
  name: string;
  isAdmin: boolean;
}

function formatRetryWait(seconds: number): string {
  if (seconds <= 60) { return `${Math.max(1, seconds)}s`; }
  if (seconds < 3600) { return `${Math.ceil(seconds / 60)}m`; }
  return `${Math.ceil(seconds / 3600)}h`;
}

@Builder
export function GroupOwnershipPageBuilder(): void {
  GroupOwnershipPage();
}

@Component
export struct GroupOwnershipPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private viewMode: string = 'main'; // main | transfer | dissolve
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private eligibility: TransferEligibility = { status: 'unknown', retryAfter: 0 };
  @State private eligibilityLoading: boolean = false;
  @State private candidates: TransferCandidate[] = [];
  @State private selectedRecipient: TransferCandidate | null = null;
  @State private transferAck: boolean = false;
  @State private dissolveAck: boolean = false;
  @State private confirmTitleInput: string = '';
  @State private passwordInput: string = '';
  @State private passwordError: string = '';
  @State private busy: boolean = false;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = 'picker'; // picker | password
  @State private userEpoch: number = 0;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private unsubUsers: (() => void) | null = null;

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (!this.active) { return; }
      this.userEpoch++;
      this.pruneInvalidCandidates();
    });
  }

  private pruneInvalidCandidates(): void {
    const store = getUserStore();
    const filtered: TransferCandidate[] = this.candidates.filter((c: TransferCandidate): boolean =>
      !store.isDeleted(c.userId) && !store.isBot(c.userId));
    if (filtered.length !== this.candidates.length) {
      this.candidates = filtered;
    }
    const sel = this.selectedRecipient;
    if (sel !== null && (store.isDeleted(sel.userId) || store.isBot(sel.userId))) {
      this.selectedRecipient = null;
      this.transferAck = false;
    }
  }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as OwnershipParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.load();
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap: GroupAdminSnapshot): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      logE(`GroupOwnershipPage.load failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private kindLabel(): string {
    const snap = this.snapshot;
    if (snap === null) { return ''; }
    if (snap.chatKind === 'channel') { return str('ga_kind_channel'); }
    if (snap.chatKind === 'basic') { return str('ga_kind_basic'); }
    return snap.isForum ? str('ga_kind_forum') : str('ga_kind_supergroup');
  }

  private groupSubtitle(): string {
    const snap = this.snapshot;
    if (snap === null) { return ''; }
    return `${this.kindLabel()} · ${str('ga_count_people', String(snap.memberCount))}`;
  }

  private groupAvatarPath(): string {
    return getChatStore().entryOf(this.chatId)?.avatarPath ?? '';
  }

  private openTransferView(): void {
    this.viewMode = 'transfer';
    this.selectedRecipient = null;
    this.transferAck = false;
    this.passwordInput = '';
    this.passwordError = '';
    this.eligibilityLoading = true;
    this.loadTransferData();
  }

  private loadTransferData(): void {
    const snap = this.snapshot;
    if (snap === null) { return; }
    this.eligibilityLoading = true;
    checkCanTransferOwnership().then((elig: TransferEligibility): void => {
      if (!this.active) { return; }
      this.eligibilityLoading = false;
      this.eligibility = elig;
    }).catch((): void => {
      if (!this.active) { return; }
      this.eligibilityLoading = false;
      this.eligibility = { status: 'unknown', retryAfter: 0 };
    });
    this.loadCandidates(snap);
  }

  private async loadCandidates(snap: GroupAdminSnapshot): Promise<void> {
    const store = getUserStore();
    const out: TransferCandidate[] = [];
    const seen = new Set<number>();
    try {
      const admins: AdminRow[] = await getAdministrators(this.chatId);
      for (const a of admins) {
        if (a.userId > 0 && a.userId !== snap.selfUserId && !a.isCreator &&
          !store.isDeleted(a.userId) && !store.isBot(a.userId)) {
          store.ensure(a.userId);
          if (!seen.has(a.userId)) {
            seen.add(a.userId);
            out.push({ userId: a.userId, name: store.displayName(a.userId) || `${a.userId}`, isAdmin: true });
          }
        }
      }
      if (snap.supergroupId > 0 && out.length < 10) {
        const page = await getSupergroupMembersPage(snap.supergroupId, 'all', '', 0, 50);
        for (const m of page.members) {
          if (m.userId > 0 && m.userId !== snap.selfUserId && !m.isCreator &&
            !store.isDeleted(m.userId) && !store.isBot(m.userId) && !seen.has(m.userId)) {
            store.ensure(m.userId);
            seen.add(m.userId);
            out.push({ userId: m.userId, name: store.displayName(m.userId) || `${m.userId}`, isAdmin: m.isAdmin });
          }
        }
      } else if (snap.basicGroupId > 0 && out.length < 10) {
        const req: TdRequest = { '@type': 'getBasicGroupFullInfo' };
        req['basic_group_id'] = snap.basicGroupId;
        const fi = await getTdClient().send(req, 15000).catch((): TdObject => ({}));
        const members = (fi['members'] as TdObject[] | undefined) ?? [];
        for (const m of members) {
          const sender = m['member_id'] as TdObject | undefined;
          const uid: number = (sender?.['user_id'] as number | undefined) ?? 0;
          const statusType: string = ((m['status'] as TdObject | undefined)?.['@type'] as string | undefined) ?? '';
          if (uid > 0 && uid !== snap.selfUserId && statusType !== 'chatMemberStatusCreator' &&
            !store.isDeleted(uid) && !store.isBot(uid) && !seen.has(uid)) {
            store.ensure(uid);
            seen.add(uid);
            out.push({ userId: uid, name: store.displayName(uid) || `${uid}`, isAdmin: statusType === 'chatMemberStatusAdministrator' });
          }
        }
      }
    } catch (e) {
      logE(`GroupOwnershipPage.loadCandidates failed: ${(e as TdError).message}`);
    }
    if (!this.active) { return; }
    this.candidates = out;
    this.pruneInvalidCandidates();
  }

  private displayCandidateName(c: TransferCandidate): string {
    const resolved: string = getUserStore().displayName(c.userId);
    return resolved !== '' ? resolved : c.name;
  }

  private eligibilityMessage(): string {
    if (this.eligibilityLoading) { return str('ga_loading'); }
    if (this.eligibility.status === 'ok') { return str('ga_transfer_elig_ok'); }
    if (this.eligibility.status === 'password_needed') { return str('ga_transfer_elig_2fa_needed'); }
    if (this.eligibility.status === 'password_too_fresh') {
      return str('ga_transfer_elig_pw_fresh', formatRetryWait(this.eligibility.retryAfter));
    }
    if (this.eligibility.status === 'session_too_fresh') {
      return str('ga_transfer_elig_session_fresh', formatRetryWait(this.eligibility.retryAfter));
    }
    return str('ga_transfer_elig_unknown');
  }

  private canStartTransfer(): boolean {
    return this.selectedRecipient !== null && this.eligibility.status === 'ok' &&
      this.transferAck && !this.busy;
  }

  private submitTransfer(): void {
    const recipient = this.selectedRecipient;
    if (this.busy || recipient === null || this.passwordInput === '') { return; }
    this.busy = true;
    this.passwordError = '';
    transferChatOwnership(this.chatId, recipient.userId, this.passwordInput).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.sheetOpen = false;
      showToast(str('ga_transfer_done'), 1800);
      this.navStack?.pop();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      const msg: string = err.message.toUpperCase();
      if (msg.indexOf('PASSWORD') >= 0) {
        this.passwordError = str('ga_transfer_wrong_password');
      } else {
        this.passwordError = gaErrorText(err.message, str('ga_failed'));
      }
    });
  }

  private canDissolve(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.canBeDeletedForAllUsers === true && snap.title.trim() !== '' &&
      !this.busy && this.dissolveAck &&
      this.confirmTitleInput.trim() === snap.title.trim();
  }

  private executeDissolve(): void {
    if (!this.canDissolve()) { return; }
    this.busy = true;
    dissolveGroup(this.chatId).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      showToast(str('ga_dissolve_done'), 1800);
      popChatStackForDeletedGroup(this.chatId);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      logE(`GroupOwnershipPage.dissolve failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('ga_failed')), 2000);
    });
  }

  private headerTitle(): string {
    if (this.viewMode === 'transfer') { return str('ga_transfer_title'); }
    if (this.viewMode === 'dissolve') { return str('ga_dissolve_title'); }
    return str('ga_ownership_title');
  }

  private handleBack(): void {
    if (this.viewMode !== 'main') {
      this.viewMode = 'main';
      return;
    }
    this.navStack?.pop();
  }

  @Builder
  private groupSummaryCard(badgeText: string) {
    if (this.snapshot !== null) {
      Row({ space: 12 }) {
        AvatarView({
          avatarPath: this.groupAvatarPath(),
          animPath: '',
          animationPaused: true,
          initials: avatarInitialOf(this.snapshot.title || '?'),
          colorSeed: this.chatId,
          avatarSize: 44
        });
        Column({ space: 2 }) {
          Text(this.snapshot.title)
            .fontSize(15.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(this.groupSubtitle())
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);

        if (badgeText !== '') {
          Text(badgeText)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(gaIconFg('green', this.appDark))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(gaSoftFill('green', this.appDark));
        }
      }
      .width('100%')
      .padding({ top: 10, bottom: 10 });
    }
  }

  @Builder
  private ackCheckbox(label: string, checked: boolean, onToggle: () => void) {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (checked) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(13).fontColor([Color.White]);
        }
      }
      .width(20)
      .height(20)
      .borderRadius(10)
      .backgroundColor(checked ? COLOR_PRIMARY : Color.Transparent)
      .border({ width: checked ? 0 : 1.5, color: COLOR_TEXT_SECONDARY });

      Text(label)
        .fontSize(14)
        .fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1);
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => { onToggle(); });
  }

  @Builder
  private sheetBuilder() {
    if (this.sheetKind === 'picker') {
      Column({ space: 12 }) {
        Row() {
          Text(str('ga_transfer_pick_recipient'))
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

        if (this.candidates.length === 0) {
          Text(str('ga_no_members_found'))
            .fontSize(14)
            .fontColor(COLOR_TEXT_SECONDARY)
            .padding({ top: 24, bottom: 24 });
        } else {
          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.candidates, (item: TransferCandidate) => {
                Row({ space: 12 }) {
                  AvatarView({
                    avatarPath: getUserStore().avatarPath(item.userId),
                    animPath: '',
                    animationPaused: true,
                    initials: avatarInitialOf(this.displayCandidateName(item)),
                    colorSeed: item.userId,
                    avatarSize: 40
                  });
                  Column({ space: 2 }) {
                    Text(this.displayCandidateName(item))
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis });
                    Text(item.isAdmin ? str('ga_admin') : str('ga_ordinary_member'))
                      .fontSize(12)
                      .fontColor(COLOR_TEXT_SECONDARY);
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1);

                  if (this.selectedRecipient?.userId === item.userId) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(16)
                      .fontColor([COLOR_PRIMARY]);
                  }
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(14)
                .backgroundColor(gaSurfaceBg(this.appDark))
                .onClick((): void => {
                  if (this.selectedRecipient?.userId !== item.userId) {
                    this.transferAck = false;
                  }
                  this.selectedRecipient = item;
                  this.sheetOpen = false;
                });
              }, (item: TransferCandidate): string => `cand_${item.userId}_${this.userEpoch}`);
            }
            .width('100%');
          }
          .constraintSize({ maxHeight: 360 })
          .scrollBar(BarState.Off);
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 24 });
    } else {
      Column({ space: 14 }) {
        Row() {
          Text(str('ga_transfer_verify_2fa'))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width(30)
          .height(30)
          .enabled(!this.busy)
          .opacity(this.busy ? 0.4 : 1)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .onClick((): void => {
            if (!this.busy) { this.sheetOpen = false; }
          });
        }
        .width('100%');

        if (this.snapshot !== null && this.selectedRecipient !== null) {
          Column({ space: 4 }) {
            Text(`${this.snapshot.title} → ${this.displayCandidateName(this.selectedRecipient)}`)
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .width('100%');
            Text(str('ga_transfer_final_warning'))
              .fontSize(12.5)
              .fontColor(gaDangerColor(this.appDark))
              .width('100%');
          }
          .width('100%')
          .padding(12)
          .borderRadius(12)
          .backgroundColor(gaSoftFill('red', this.appDark));
        }

        Text(str('ga_transfer_2fa_hint'))
          .fontSize(13.5)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');

        TextInput({ placeholder: str('ga_transfer_password_hint'), text: this.passwordInput })
          .type(InputType.Password)
          .fontSize(15)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(gaSurfaceBg(this.appDark))
          .borderRadius(14)
          .height(46)
          .padding({ left: 14, right: 14 })
          .onChange((val: string): void => {
            this.passwordInput = val;
            this.passwordError = '';
          });

        if (this.passwordError !== '') {
          Text(this.passwordError)
            .fontSize(12.5)
            .fontColor(gaDangerColor(this.appDark))
            .width('100%');
        }

        Button(this.busy ? str('loading_short') : str('ga_transfer_confirm_btn'))
          .width('100%')
          .height(46)
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(COLOR_PRIMARY)
          .borderRadius(23)
          .enabled(this.passwordInput !== '' && !this.busy)
          .onClick((): void => { this.submitTransfer(); });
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
        } else if (!this.snapshot.viewerIsCreator) {
          Column() {
            GaStatusNotice({
              icon: 'sys.symbol.lock_fill',
              tint: 'orange',
              message: str('ga_ownership_creator_only')
            });
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center)
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) });
        } else if (this.viewMode === 'main') {
          Scroll() {
            Column() {
              this.groupSummaryCard(str('ga_creator'));
              GaSectionHeader({ title: str('ga_ownership_section') });
              GaNavRow({
                icon: 'sys.symbol.arrow_left_arrow_right',
                tint: 'orange',
                title: str('ga_transfer_title'),
                subtitle: str('ga_transfer_entry_sub'),
                showDivider: false,
                onTap: (): void => { this.openTransferView(); }
              });
              Text(str('ga_transfer_footer_note'))
                .fontSize(12)
                .lineHeight(18)
                .fontColor(COLOR_TEXT_SECONDARY)
                .width('100%')
                .padding({ top: 6, bottom: 4 });

              if (this.snapshot.canBeDeletedForAllUsers && this.snapshot.title.trim() !== '') {
                GaSectionHeader({ title: str('ga_danger_section') });
                GaNavRow({
                  icon: 'sys.symbol.trash',
                  tint: 'red',
                  danger: true,
                  title: str('ga_dissolve_title'),
                  subtitle: str('ga_dissolve_entry_sub'),
                  showDivider: false,
                  onTap: (): void => {
                    this.confirmTitleInput = '';
                    this.dissolveAck = false;
                    this.viewMode = 'dissolve';
                  }
                });
                Text(str('ga_dissolve_footer_note'))
                  .fontSize(12)
                  .lineHeight(18)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%')
                  .padding({ top: 6, bottom: 8 });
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
        } else if (this.viewMode === 'transfer') {
          Scroll() {
            Column() {
              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
                  .fontSize(28)
                  .fontColor([gaIconFg('orange', this.appDark)]);
              }
              .width(64).height(64).borderRadius(22)
              .backgroundColor(gaSoftFill('orange', this.appDark))
              .margin({ top: 14, bottom: 14 });

              Text(this.selectedRecipient !== null
                ? str('ga_transfer_headline', this.displayCandidateName(this.selectedRecipient))
                : str('ga_transfer_pick_recipient'))
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(COLOR_TEXT_PRIMARY)
                .textAlign(TextAlign.Center);

              Text(str('ga_transfer_desc'))
                .fontSize(13.5)
                .lineHeight(19)
                .fontColor(COLOR_TEXT_SECONDARY)
                .textAlign(TextAlign.Center)
                .margin({ top: 6, bottom: 18 });

              Column() {
                GaSectionHeader({ title: str('ga_please_verify') });
                this.groupSummaryCard('');
                GaDivider({ indent: 56 });
                Row({ space: 12 }) {
                  if (this.selectedRecipient !== null) {
                    AvatarView({
                      avatarPath: getUserStore().avatarPath(this.selectedRecipient.userId),
                      animPath: '',
                      animationPaused: true,
                      initials: avatarInitialOf(this.displayCandidateName(this.selectedRecipient)),
                      colorSeed: this.selectedRecipient.userId,
                      avatarSize: 44
                    });
                    Column({ space: 2 }) {
                      Text(this.displayCandidateName(this.selectedRecipient))
                        .fontSize(15.5)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(COLOR_TEXT_PRIMARY);
                      Text(str(this.selectedRecipient.isAdmin ? 'ga_recipient_admin' : 'ga_recipient_member'))
                        .fontSize(12.5)
                        .fontColor(COLOR_TEXT_SECONDARY);
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1);
                  } else {
                    Text(str('ga_transfer_pick_recipient'))
                      .fontSize(15)
                      .fontColor(COLOR_PRIMARY)
                      .layoutWeight(1);
                  }
                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(13)
                    .fontColor([COLOR_TEXT_SECONDARY]);
                }
                .width('100%')
                .padding({ top: 10, bottom: 10 })
                .onClick((): void => {
                  this.sheetKind = 'picker';
                  this.sheetOpen = true;
                });

                Row() {
                  GaStatusNotice({
                    icon: 'sys.symbol.checkmark_shield',
                    tint: this.eligibility.status === 'ok' ? 'orange' : 'red',
                    message: this.eligibilityMessage()
                  });
                }
                .width('100%')
                .padding({ top: 12, bottom: 4 });

                this.ackCheckbox(str('ga_transfer_ack'), this.transferAck, (): void => {
                  this.transferAck = !this.transferAck;
                });
              }
              .width('100%');

              Button(str('ga_transfer_next_verify'))
                .width('100%')
                .height(48)
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor(COLOR_PRIMARY)
                .borderRadius(24)
                .margin({ top: 18 })
                .opacity(this.canStartTransfer() ? 1 : 0.45)
                .enabled(this.canStartTransfer())
                .onClick((): void => {
                  this.passwordInput = '';
                  this.passwordError = '';
                  this.sheetKind = 'password';
                  this.sheetOpen = true;
                });
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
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
            Column() {
              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                  .fontSize(28)
                  .fontColor([gaDangerColor(this.appDark)]);
              }
              .width(64).height(64).borderRadius(22)
              .backgroundColor(gaSoftFill('red', this.appDark))
              .margin({ top: 14, bottom: 14 });

              Text(str('ga_dissolve_headline', this.snapshot.title))
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(COLOR_TEXT_PRIMARY)
                .textAlign(TextAlign.Center);

              Text(str('ga_dissolve_impact', String(this.snapshot.memberCount)))
                .fontSize(13.5)
                .lineHeight(19)
                .fontColor(COLOR_TEXT_SECONDARY)
                .textAlign(TextAlign.Center)
                .margin({ top: 6, bottom: 18 });

              Column() {
                GaSectionHeader({ title: str('ga_please_verify') });
                this.groupSummaryCard('');
                GaDivider({ indent: 0 });
                Text(str('ga_dissolve_input_label'))
                  .fontSize(12.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .width('100%')
                  .padding({ top: 14, bottom: 6 });
                TextInput({ placeholder: this.snapshot.title, text: this.confirmTitleInput })
                  .fontSize(15)
                  .fontColor(COLOR_TEXT_PRIMARY)
                  .backgroundColor(gaSurfaceBg(this.appDark))
                  .borderRadius(14)
                  .height(46)
                  .padding({ left: 14, right: 14 })
                  .onChange((val: string): void => { this.confirmTitleInput = val; });

                this.ackCheckbox(str('ga_dissolve_ack'), this.dissolveAck, (): void => {
                  this.dissolveAck = !this.dissolveAck;
                });
              }
              .width('100%');

              Button(this.busy ? str('loading_short') : str('ga_dissolve_confirm_btn'))
                .width('100%')
                .height(48)
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor('#C63838')
                .borderRadius(24)
                .margin({ top: 18 })
                .opacity(this.canDissolve() ? 1 : 0.45)
                .enabled(this.canDissolve())
                .onClick((): void => { this.executeDissolve(); });
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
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
          onBack: (): void => { this.handleBack(); }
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
        onWillDismiss: (action: DismissSheetAction): void => {
          if (!this.busy) {
            action.dismiss();
          }
        },
        onDisappear: (): void => {
          if (!this.busy) {
            this.sheetOpen = false;
          }
        }
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); })
    .onBackPressed((): boolean => {
      if (this.viewMode !== 'main') {
        this.viewMode = 'main';
        return true;
      }
      return false;
    });
  }
}
