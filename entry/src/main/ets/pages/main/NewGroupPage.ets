import { SymbolGlyphModifier } from '@kit.ArkUI';
import { showToast } from '../../util/toast';
import { handleMiniAppBackPress } from '../../util/miniAppRuntime';
import { ContactsStore, ContactItem } from '../../store/ContactsStore';
import { TD_SESSION_EPOCH, TD_ACCOUNT_SWITCHING } from '../../tdkit/AccountRegistry';
import {
  MemberInviteDetailedResult, loadMemberInviteContext, submitMemberInvitesDetailed
} from '../../util/chatMemberInvite';
import { gaErrorText } from '../groupadmin/GroupAdminShared';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { requestOutcomeUncertain } from '../../util/tdRequestTimeout';
import { getTdClient } from '../../tdkit/Globals';
import { TdClient } from '../../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, powerFeatureEnabled
} from '../../store/AppSettings';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import { NativeGlassHost } from '../chat/NativeGlassHost';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY,
  KEY_APP_DARK
} from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import {
  PublicUserSearchResult, searchPublicUsersDetailed
} from '../../store/PublicUserSearch';
import { parseOptionInteger } from '../../store/FolderApi';
import {
  CHANNEL_BIO_MAX_LENGTH, CHANNEL_INITIAL_INVITE_MAX, CREATE_TITLE_MAX_LENGTH,
  CreateChatKind, CreatePickerMode, CreateStep, NewBasicGroupResult,
  activeSelectionLimit, canProceedFromPicker, canSubmitCreate, channelInviteOverflowCount,
  createBioError, createErrorText, createTitleError, initialCreateStepForKind,
  isRateLimitErrorMessage, matchContactByQuery, maxSelectableBasicGroupMembers,
  newGroupCreationOutcomeUncertain, normalizeInitialCreateKind, parseChannelInviteResult,
  parseNewBasicGroupResult
} from '../../util/newGroupLogic';
import {
  CreateResultNoticeKind, dismissCreateResultNotice, publishCreateResultNotice
} from '../../util/createResultNoticeChannel';
import {
  GROUP_INVITE_LINKS_DEST, navigateToGroupAdminSub
} from '../../util/groupAdminNav';
import { CHAT_TAB_INDEX, KEY_MAIN_TAB, navigateToChat } from '../../util/chatNav';
import { stackOf } from '../../util/navStacks';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logE, logW } from '../../util/log';
import { contentSideGutter, readableContentWidth } from '../../util/contentWidth';

const HEADER_H: number = 64;
const SEARCH_DELAY_MS: number = 350;
const CHANNEL_INVITE_SHORT_WINDOW_MS: number = 2500;
const DEFAULT_BASIC_GROUP_SIZE_MAX: number = 200;
const SKELETON_ROWS: number[] = [0, 1, 2, 3, 4, 5];

interface ChannelInviteWaitOutcome {
  settled: boolean;
  noticeKind: CreateResultNoticeKind | '';
  failedUserIds: number[];
}

interface PickerListItem {
  kind: 'header' | 'contact';
  idKey: string;
  headerTitle: string;
  contact: ContactItem | null;
  preferUsername: boolean;
}

@Entry
@Component
struct NewGroupPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private edgeBlur2: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private selectedScroller: Scroller = new Scroller();
  private readonly countFlipTransition: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });

  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @StorageProp('screenHeightVp') screenH: number = 780;
  @StorageProp('keyboardHeightVp') keyboardH: number = 0;
  @StorageProp(TD_SESSION_EPOCH) @Watch('onAccountSessionChanged') private liveSessionEpoch: number = 0;
  @StorageProp(TD_ACCOUNT_SWITCHING) @Watch('onAccountSessionChanged') private liveAccountSwitching: boolean = false;

  @State @Watch('syncContactsData') contacts: ContactItem[] = [];
  @State loading: boolean = true;
  @State private listViewH: number = 0;
  @State loadError: string = '';
  @State @Watch('syncContactsData') query: string = '';
  @State @Watch('syncContactsData') remoteUsers: ContactItem[] = [];
  @State knownRemoteUsers: ContactItem[] = [];
  @State private filteredCount: number = 0;
  private contactsData: KeyedListDataSource<PickerListItem> = new KeyedListDataSource<PickerListItem>('newgroup');
  @State remoteState: string = 'idle'; // idle | loading | ready | empty | error | timeout
  @State searchFocused: boolean = false;

  @State selectedIds: number[] = [];
  @State step: CreateStep = 'picker';
  @State pickerMode: CreatePickerMode = 'create';
  @State kind: CreateChatKind = 'group';
  @State private kindMenuOpen: boolean = false;
  @State private kindAnimTrigger: number = 0;
  @State private backPressed: boolean = false;
  @State private bioFocused: boolean = false;

  @State channelDescription: string = '';
  @State title: string = '';
  @State titleError: string = '';
  @State bioError: string = '';
  @State createError: string = '';
  @State creating: boolean = false;
  @State invitingInitialMembers: boolean = false;
  @State openingCreatedChat: boolean = false;
  @State createdChatId: number = 0;
  @State creationOutcomeUnknown: boolean = false;
  @State basicGroupMaxSelectable: number = DEFAULT_BASIC_GROUP_SIZE_MAX - 1;
  @State skeletonBright: boolean = false;

  // 已有会话加人模式（addToChatId !== 0）
  @State addToChatId: number = 0;
  @State inviteReady: boolean = false;
  @State inviteTargetTitle: string = '';
  @State inviteIsBasicGroup: boolean = false;
  @State inviteIsChannel: boolean = false;
  @State inviteChannelBlocked: boolean = false;
  @State inviteCanManageLinks: boolean = false;
  @State inviteMaxSelectable: number = 100;
  @State invitePartialBanner: boolean = false;

  // 导航实际经过路径、输入脏态与账号会话锚点（防切号串稿/锁死）
  private visitedPickerStep: boolean = false;
  private titleTouched: boolean = false;
  private adjustSnapshot: number[] | null = null;
  private store: ContactsStore | null = null;
  private unsubscribe: (() => void) | null = null;
  private searchTimer: number = -1;
  private skeletonTimer: number = -1;
  private searchSequence: number = 0;
  private creationSequence: number = 0;
  private active: boolean = false;
  private accountDismissed: boolean = false;
  private inviteExcludedIds: Set<number> = new Set<number>();
  private entryClient: TdClient | null = null;
  private entryEpoch: number = 0;

  private pageBg(): string {
    return this.appDark ? '#111615' : '#FFFFFF';
  }

  private surfaceBg(): string {
    return this.appDark ? '#1B221F' : '#F3F6F4';
  }

  private dividerColor(): string {
    return this.appDark ? '#1FFFFFFF' : '#12000000';
  }

  private softPrimaryBg(): string {
    return this.appDark ? '#20382F' : '#E3F2EC';
  }

  private warnCardBg(): string {
    return this.appDark ? '#2D2418' : '#FFF7E8';
  }

  private warnCardBorder(): string {
    return this.appDark ? '#4F3C20' : '#F3DCAA';
  }

  private warnFg(): string {
    return this.appDark ? '#F5B85C' : '#B96A12';
  }

  private errCardBg(): string {
    return this.appDark ? '#3A2020' : '#FDEAEA';
  }

  private errCardBorder(): string {
    return this.appDark ? '#5C2E2E' : '#F5C6C6';
  }

  private errFg(): string {
    return this.appDark ? '#FF8080' : '#C63838';
  }

  private okCardBg(): string {
    return this.appDark ? '#1B2D25' : '#EAF5F0';
  }

  private okCardBorder(): string {
    return this.appDark ? '#2B4A3E' : '#CBE6DC';
  }

  private okFg(): string {
    return this.appDark ? '#5AD1A4' : '#0D6A4E';
  }

  private sidePad(): number {
    const base: number = this.screenW < 366 ? 16 : 22;
    return base + contentSideGutter(this.screenW);
  }

  private contentMaxW(): number {
    const pad: number = this.screenW < 366 ? 16 : 22;
    return Math.max(260, readableContentWidth(this.screenW) - pad * 2);
  }

  private compactSelectedBar(): boolean {
    return this.keyboardH > 0 || (this.screenH > 0 && this.screenH < 640);
  }

  private activeLimit(): number {
    return activeSelectionLimit(
      this.kind, this.basicGroupMaxSelectable, this.addToChatId !== 0, this.inviteMaxSelectable
    );
  }

  private isSessionMatches(client: TdClient | null, epoch: number): boolean {
    return client !== null &&
      client === getTdClient() &&
      epoch === (AppStorage.get<number>(TD_SESSION_EPOCH) ?? 0) &&
      !(AppStorage.get<boolean>(TD_ACCOUNT_SWITCHING) ?? false);
  }

  private isEntrySessionCurrent(): boolean {
    return this.active && !this.accountDismissed &&
      this.isSessionMatches(this.entryClient, this.entryEpoch);
  }

  // 账号切换时立即废弃旧页草稿、解除返回锁并关闭失效页面，避免跨账号误提交或卡死。
  private onAccountSessionChanged(): void {
    if (!this.active || this.accountDismissed || this.entryClient === null) {
      return;
    }
    if (!this.isSessionMatches(this.entryClient, this.entryEpoch)) {
      this.accountDismissed = true;
      this.creating = false;
      this.invitingInitialMembers = false;
      this.openingCreatedChat = false;
      this.searchSequence++;
      this.creationSequence++;
      if (this.searchTimer !== -1) {
        clearTimeout(this.searchTimer);
        this.searchTimer = -1;
      }
      this.selectedIds = [];
      this.title = '';
      this.channelDescription = '';
      this.remoteUsers = [];
      this.clearInputFocus();
      try {
        this.getUIContext().getRouter().back();
      } catch (_e) {
        // 页面正在销毁时忽略返回异常。
      }
    }
  }

  private clearInputFocus(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_e) {
      // 忽略页面尚未就绪时的清焦点异常。
    }
  }

  private animationDuration(fallback: number): number {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, fallback);
  }

  private numericContentTransition(): ContentTransition | undefined {
    if (powerFeatureEnabled(KEY_POWER_SMOOTH_TRANSITIONS)) {
      return this.countFlipTransition;
    }
    return undefined;
  }

  private startSkeletonPulse(): void {
    if (this.skeletonTimer !== -1 || this.animationDuration(1) === 0) { return; }
    this.skeletonTimer = setInterval((): void => {
      this.skeletonBright = !this.skeletonBright;
    }, 680);
  }

  private stopSkeletonPulse(): void {
    if (this.skeletonTimer !== -1) {
      clearInterval(this.skeletonTimer);
      this.skeletonTimer = -1;
    }
    this.skeletonBright = false;
  }

  aboutToAppear(): void {
    this.active = true;
    this.accountDismissed = false;
    this.entryClient = getTdClient();
    this.entryEpoch = AppStorage.get<number>(TD_SESSION_EPOCH) ?? 0;

    const params = this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
    this.addToChatId = (params?.['addToChatId'] as number | undefined) ?? 0;
    const rawKind = params?.['initialKind'] as string | undefined;
    this.kind = normalizeInitialCreateKind(rawKind);
    if (this.addToChatId !== 0) {
      this.kind = 'group';
      this.step = 'picker';
      this.pickerMode = 'create';
      this.visitedPickerStep = true;
      this.inviteExcludedIds = new Set<number>((params?.['existingUserIds'] as number[] | undefined) ?? []);
      this.loadInviteTarget();
    } else {
      this.step = initialCreateStepForKind(this.kind);
      this.pickerMode = 'create';
      this.visitedPickerStep = this.step === 'picker';
      this.loadBasicGroupLimit();
    }
    const store = new ContactsStore(this.entryClient);
    this.store = store;
    this.unsubscribe = store.subscribe((): void => {
      if (!this.isEntrySessionCurrent()) { return; }
      this.contacts = store.contacts;
      this.loading = store.loading;
      this.loadError = store.errorMessage;
      if (store.loading && store.contacts.length === 0) {
        this.startSkeletonPulse();
      } else {
        this.stopSkeletonPulse();
      }
    });
    this.syncContactsData();
    store.open();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.searchSequence++;
    this.creationSequence++;
    this.stopSkeletonPulse();
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.unsubscribe !== null) {
      this.unsubscribe();
      this.unsubscribe = null;
    }
    if (this.store !== null) {
      this.store.close();
      this.store = null;
    }
  }

  onBackPress(): boolean {
    if (handleMiniAppBackPress()) { return true; }
    if (this.creating || this.openingCreatedChat) { return true; }
    if (this.addToChatId === 0) {
      if (this.step === 'picker' && this.pickerMode === 'adjust') {
        this.cancelAdjustMembers();
        return true;
      }
      if (this.canReturnToVisitedPicker()) {
        this.backToPickerFromProfile();
        return true;
      }
    }
    return false;
  }

  // 按实际走过的路径决定返回：群组选人→资料→切频道→返回仍回到选人页；
  // 首页新建频道→切群组→返回直接退回首页；创建待确认/已创建后锁定快照不再退回选人页。
  private canReturnToVisitedPicker(): boolean {
    return this.addToChatId === 0 &&
      this.step === 'profile' &&
      this.visitedPickerStep &&
      this.createdChatId === 0 &&
      !this.creationOutcomeUnknown;
  }

  private async loadInviteTarget(): Promise<void> {
    const client = this.entryClient;
    if (client === null || !this.isEntrySessionCurrent()) { return; }
    this.createError = '';
    this.invitePartialBanner = false;
    try {
      const context = await loadMemberInviteContext(
        (request: TdRequest, timeoutMs: number): Promise<TdObject> => client.send(request, timeoutMs),
        this.addToChatId, (): boolean => this.isEntrySessionCurrent());
      if (!this.isEntrySessionCurrent()) { return; }
      this.inviteTargetTitle = context.title;
      this.inviteIsBasicGroup = context.isBasicGroup;
      this.inviteIsChannel = context.isChannel === true;
      this.inviteChannelBlocked = context.channelDirectAddBlocked === true;
      this.inviteCanManageLinks = context.canManageInviteLinks === true;
      this.inviteExcludedIds.add(context.selfUserId);
      if (context.existingMemberIds !== undefined) {
        for (const uid of context.existingMemberIds) {
          if (uid > 0) { this.inviteExcludedIds.add(uid); }
        }
      }
      this.inviteMaxSelectable = context.maxSelectable;
      this.inviteReady = !this.inviteChannelBlocked;
      if (this.inviteChannelBlocked) {
        this.createError = str('mi_channel_use_invite_link');
      }
      this.syncContactsData();
      if (context.isBasicGroup) {
        this.prefetchBasicGroupExistingMembers(client);
      }
    } catch (error) {
      if (!this.isEntrySessionCurrent()) { return; }
      this.createError = gaErrorText((error as Error).message, str('mi_failed_generic'));
    }
  }

  private prefetchBasicGroupExistingMembers(client: TdClient): void {
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = this.addToChatId;
    client.send(req, 8000).then((chat: TdObject): void => {
      if (!this.isEntrySessionCurrent()) { return; }
      const type = chat['type'] as TdObject | undefined;
      const basicGroupId = (type?.['basic_group_id'] as number | undefined) ?? 0;
      if (basicGroupId <= 0) { return; }
      const infoReq: TdRequest = { '@type': 'getBasicGroupFullInfo' };
      infoReq['basic_group_id'] = basicGroupId;
      client.send(infoReq, 8000).then((info: TdObject): void => {
        if (!this.isEntrySessionCurrent()) { return; }
        const members = (info['members'] as TdObject[] | undefined) ?? [];
        let changed = false;
        for (const m of members) {
          const sender = m['member_id'] as TdObject | undefined;
          const uid = (sender?.['user_id'] as number | undefined) ?? 0;
          if (uid > 0 && !this.inviteExcludedIds.has(uid)) {
            this.inviteExcludedIds.add(uid);
            changed = true;
          }
        }
        if (changed) {
          this.selectedIds = this.selectedIds.filter((id: number): boolean => !this.inviteExcludedIds.has(id));
          this.syncContactsData();
        }
      }).catch((): void => {});
    }).catch((): void => {});
  }

  private async addMembers(): Promise<void> {
    if (!this.headerActionEnabled() || this.entryClient === null || !this.isEntrySessionCurrent()) {
      return;
    }
    if (this.inviteChannelBlocked) {
      this.createError = str('mi_channel_use_invite_link');
      return;
    }
    this.clearInputFocus();
    this.creating = true;
    this.createError = '';
    this.invitePartialBanner = false;
    try {
      const client = this.entryClient;
      const result: MemberInviteDetailedResult = await submitMemberInvitesDetailed(
        (request: TdRequest, timeoutMs: number): Promise<TdObject> => client.send(request, timeoutMs),
        this.addToChatId, this.selectedIds.slice(),
        (): boolean => this.isEntrySessionCurrent(), 0);
      if (!this.isEntrySessionCurrent()) { return; }

      if (result.isChannelLimit) {
        this.inviteChannelBlocked = true;
        this.inviteReady = false;
        this.createError = str('mi_channel_use_invite_link');
        return;
      }

      for (const id of [...result.addedUserIds, ...result.existingUserIds]) {
        this.inviteExcludedIds.add(id);
      }
      if (this.inviteIsBasicGroup && result.addedUserIds.length > 0) {
        this.inviteMaxSelectable = Math.max(0, this.inviteMaxSelectable - result.addedUserIds.length);
      }

      if (result.stage === 'preflight') {
        // 仅在提交前只读核验阶段失败/超时：尚未发出任何加人请求，绝不锁定页面，保留名单允许原地重试。
        this.selectedIds = result.notAttemptedUserIds;
        this.invitePartialBanner = result.isTimeout;
        this.createError = result.isTimeout
          ? str('mi_preflight_timeout')
          : gaErrorText(result.errorMessage, str('mi_failed_generic'));
        this.syncContactsData();
        return;
      }

      if (result.stage === 'invite') {
        if (result.isTimeout) {
          // 某批次实际发出后超时：已排除之前成功批次，展示精准分项进度并锁定防重复发送待核对批次。
          this.creationOutcomeUnknown = true;
          this.invitePartialBanner = true;
          this.selectedIds = [...result.failedUserIds, ...result.uncertainUserIds, ...result.notAttemptedUserIds];
          if (result.addedUserIds.length > 0 || result.notAttemptedUserIds.length > 0) {
            this.createError = result.notAttemptedUserIds.length > 0
              ? str('mi_batch_timeout_summary',
                result.addedUserIds.length, result.uncertainUserIds.length, result.notAttemptedUserIds.length)
              : str('mi_batch_timeout_all_uncertain',
                result.addedUserIds.length, result.uncertainUserIds.length);
          } else {
            this.createError = str('mi_timeout');
          }
          this.syncContactsData();
          return;
        }
        // 分批中途遇到明确错误（如第二批 CHAT_ADMIN_REQUIRED）：排除已成功批次，仅保留未完成成员。
        const remaining = [...result.failedUserIds, ...result.notAttemptedUserIds];
        this.selectedIds = remaining;
        this.invitePartialBanner = result.addedUserIds.length > 0;
        const reason = gaErrorText(result.errorMessage, str('mi_failed_generic'));
        this.createError = result.addedUserIds.length > 0
          ? str('mi_batch_partial_error', result.addedUserIds.length, remaining.length, reason)
          : reason;
        this.syncContactsData();
        return;
      }

      // stage === 'done'
      this.selectedIds = result.failedUserIds;
      this.syncContactsData();
      if (result.failedUserIds.length > 0) {
        this.invitePartialBanner = true;
        this.createError = str('mi_partial', result.addedUserIds.length, result.failedUserIds.length);
      } else {
        if (result.addedUserIds.length > 0) {
          showToast(str('mi_added', result.addedUserIds.length));
        } else if (result.existingUserIds.length > 0) {
          showToast(str('mi_already_members'));
        }
        this.getUIContext().getRouter().back();
      }
    } catch (error) {
      if (!this.isEntrySessionCurrent()) { return; }
      const message = (error as Error).message;
      this.createError = gaErrorText(message, str('mi_failed_generic'));
    } finally {
      if (this.active) { this.creating = false; }
    }
  }

  private openInviteLinksForBlockedChannel(): void {
    if (this.addToChatId === 0 || !this.inviteCanManageLinks) { return; }
    const targetChatId: number = this.addToChatId;
    navigateToGroupAdminSub(GROUP_INVITE_LINKS_DEST, { 'chatId': targetChatId });
    this.getUIContext().getRouter().back();
  }

  private navigateToChatListHome(): void {
    AppStorage.setOrCreate<number>(KEY_MAIN_TAB, CHAT_TAB_INDEX);
    try {
      stackOf('chat')?.clear(false);
    } catch (_e) {
      // 忽略栈尚未就绪的情况。
    }
    this.getUIContext().getRouter().back();
  }

  private loadBasicGroupLimit(): void {
    const client = this.entryClient;
    const epoch = this.entryEpoch;
    if (client === null) { return; }
    const request: TdRequest = { '@type': 'getOption' };
    request['name'] = 'basic_group_size_max';
    client.send(request).then((result: TdObject): void => {
      if (!this.active || !this.isSessionMatches(client, epoch)) { return; }
      const sizeMax = parseOptionInteger(result['value'], DEFAULT_BASIC_GROUP_SIZE_MAX);
      this.basicGroupMaxSelectable = maxSelectableBasicGroupMembers(sizeMax);
    }).catch((error: TdError): void => {
      logW(`NewGroupPage basic_group_size_max failed: ${error.message}`);
    });
  }

  private retryContacts(): void {
    if (this.store !== null && !this.loading) { this.store.reload(); }
    if (this.addToChatId !== 0 && !this.inviteReady && !this.inviteChannelBlocked) {
      this.loadInviteTarget();
    }
  }

  private onQueryChanged(value: string): void {
    // 换词瞬间立即撤下上一轮公开用户行，杜绝在 350ms 防抖或请求期内误选旧结果。
    this.remoteUsers = [];
    this.query = value;
    this.scheduleRemoteSearch(value, SEARCH_DELAY_MS);
  }

  private scheduleRemoteSearch(value: string, delayMs: number): void {
    const sequence = ++this.searchSequence;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const normalized = value.trim().replace(/^@/, '');
    if (normalized.length < 2) {
      this.remoteUsers = [];
      this.remoteState = 'idle';
      return;
    }
    this.remoteState = 'loading';
    const client = this.entryClient;
    const epoch = this.entryEpoch;
    if (client === null) { return; }
    const run = (): void => {
      this.searchTimer = -1;
      searchPublicUsersDetailed(client, value).then(
        (result: PublicUserSearchResult): void => {
          if (!this.active || sequence !== this.searchSequence || !this.isSessionMatches(client, epoch)) {
            return;
          }
          this.remoteUsers = result.users;
          const known = [...this.knownRemoteUsers];
          for (const user of result.users) {
            if (!known.some((item: ContactItem): boolean => item.id === user.id)) {
              known.push(user);
            }
          }
          this.knownRemoteUsers = known;
          this.remoteState = result.state;
        }
      ).catch((error: TdError): void => {
        if (!this.active || sequence !== this.searchSequence || !this.isSessionMatches(client, epoch)) {
          return;
        }
        logW(`NewGroupPage.searchPublicUsers failed: ${error.message}`);
        this.remoteUsers = [];
        this.remoteState = 'error';
      });
    };
    if (delayMs <= 0) { run(); } else { this.searchTimer = setTimeout(run, delayMs); }
  }

  private retryRemoteSearch(): void {
    if (this.query.trim().replace(/^@/, '').length >= 2) {
      this.scheduleRemoteSearch(this.query, 0);
    }
  }

  private clearSearch(): void {
    this.onQueryChanged('');
  }

  private computePickerItems(): PickerListItem[] {
    const value = this.query.trim();
    const atMode = value.startsWith('@');
    const available = this.addToChatId !== 0
      ? this.contacts.filter((c: ContactItem): boolean => !this.inviteExcludedIds.has(c.id))
      : this.contacts;
    const localMatches = value === ''
      ? available
      : available.filter((contact: ContactItem): boolean =>
        matchContactByQuery(contact.name, contact.statusText, contact.username, value)
      );

    const remoteMatches: ContactItem[] = [];
    if (value !== '') {
      for (const user of this.remoteUsers) {
        if (this.addToChatId !== 0 && this.inviteExcludedIds.has(user.id)) { continue; }
        if (!localMatches.some((item: ContactItem): boolean => item.id === user.id) &&
          !remoteMatches.some((item: ContactItem): boolean => item.id === user.id)) {
          remoteMatches.push(user);
        }
      }
    }

    // 同名用户出现时也展示 @username，方便用户凭账号辨认身份。
    const nameCounts: Map<string, number> = new Map<string, number>();
    for (const c of [...localMatches, ...remoteMatches]) {
      const k = c.name.trim().toLowerCase();
      nameCounts.set(k, (nameCounts.get(k) ?? 0) + 1);
    }

    const items: PickerListItem[] = [];
    const showHeaders = value !== '' && remoteMatches.length > 0;
    if (showHeaders && localMatches.length > 0) {
      items.push({
        kind: 'header', idKey: 'hdr_contacts', headerTitle: str('ng_section_contacts'),
        contact: null, preferUsername: false
      });
    }
    for (const c of localMatches) {
      const dupName = (nameCounts.get(c.name.trim().toLowerCase()) ?? 0) > 1;
      items.push({
        kind: 'contact', idKey: `c_${c.id}`, headerTitle: '',
        contact: c, preferUsername: atMode || dupName
      });
    }
    if (showHeaders && remoteMatches.length > 0) {
      items.push({
        kind: 'header', idKey: 'hdr_public', headerTitle: str('ng_section_public_users'),
        contact: null, preferUsername: false
      });
    }
    for (const c of remoteMatches) {
      items.push({
        kind: 'contact', idKey: `r_${c.id}`, headerTitle: '',
        contact: c, preferUsername: true
      });
    }
    return items;
  }

  private syncContactsData(): void {
    const items: PickerListItem[] = this.computePickerItems();
    let contactTotal: number = 0;
    for (const item of items) {
      if (item.kind === 'contact') { contactTotal++; }
    }
    this.filteredCount = contactTotal;
    this.contactsData.update(items,
      items.map((it: PickerListItem): string => it.idKey),
      items.map((it: PickerListItem): string => {
        if (it.kind === 'header' || it.contact === null) {
          return `${it.idKey}_${it.headerTitle}`;
        }
        const c = it.contact;
        return `${it.idKey}_${c.avatarPath}_${c.name}_${c.statusText}_${c.username ?? ''}_${c.online ? 1 : 0}_${it.preferUsername ? 1 : 0}`;
      }));
  }

  private contactRowTransition(fresh: boolean): TransitionEffect {
    if (!fresh) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 10 }))
      .animation({ duration: this.animationDuration(170), curve: Curve.EaseOut });
  }

  private selected(userId: number): boolean {
    return this.selectedIds.indexOf(userId) >= 0;
  }

  private toggle(userId: number): void {
    if (this.addToChatId !== 0 && (!this.inviteReady || !this.isEntrySessionCurrent() || this.creationOutcomeUnknown)) {
      return;
    }
    if (this.creating || this.openingCreatedChat || this.createdChatId !== 0 || this.creationOutcomeUnknown) {
      return;
    }
    const limit: number = this.activeLimit();
    let next: number[];
    let added: boolean = false;
    if (this.selected(userId)) {
      next = this.selectedIds.filter((id: number): boolean => id !== userId);
    } else {
      if (this.selectedIds.length >= limit) {
        if (this.addToChatId === 0 && this.kind === 'channel') {
          showToast(str('ng_channel_max_reached', CHANNEL_INITIAL_INVITE_MAX), 1800);
        } else {
          showToast(plural('ng_max_members', limit, limit), 1800);
        }
        return;
      }
      next = [...this.selectedIds, userId];
      added = true;
    }
    this.getUIContext().animateTo({ duration: this.animationDuration(170), curve: Curve.EaseOut }, (): void => {
      this.selectedIds = next;
    });
    if (added) {
      setTimeout((): void => {
        if (this.active && this.step === 'picker') {
          this.selectedScroller.scrollEdge(Edge.End);
        }
      }, 40);
    }
  }

  private removeMemberOnProfile(userId: number): void {
    if (this.creating || this.openingCreatedChat || this.createdChatId !== 0 || this.creationOutcomeUnknown) {
      return;
    }
    const next = this.selectedIds.filter((id: number): boolean => id !== userId);
    this.getUIContext().animateTo({ duration: this.animationDuration(170), curve: Curve.EaseOut }, (): void => {
      this.selectedIds = next;
      if (this.createError !== '' && this.createdChatId === 0 && !this.creationOutcomeUnknown) {
        this.createError = '';
      }
    });
  }

  private contactFor(userId: number): ContactItem {
    const contact = [...this.contacts, ...this.knownRemoteUsers]
      .find((item: ContactItem): boolean => item.id === userId);
    if (contact !== undefined) { return contact; }
    return {
      id: userId, name: str('tab_contacts'), initials: '?', avatarPath: '', statusText: '',
      online: false, sortKey: 0
    };
  }

  private switchCreateKind(nextKind: CreateChatKind): void {
    this.kindMenuOpen = false;
    if (this.creating || this.openingCreatedChat || this.createdChatId !== 0 ||
      this.creationOutcomeUnknown || this.kind === nextKind) {
      return;
    }
    this.clearInputFocus();
    this.titleError = this.titleTouched ? createTitleError(this.title, nextKind) : '';
    this.bioError = nextKind === 'channel' ? createBioError(this.channelDescription) : '';
    if (!this.creationOutcomeUnknown) {
      this.createError = '';
    }
    this.getUIContext().animateTo({ duration: this.animationDuration(220), curve: Curve.EaseOut }, (): void => {
      this.kind = nextKind;
      this.kindAnimTrigger++;
      if (this.step === 'picker' && this.pickerMode === 'create' && nextKind === 'channel') {
        this.step = 'profile';
      }
    });
    if (this.step === 'profile' && this.title.trim() === '') {
      setTimeout((): void => {
        if (this.active && this.step === 'profile') {
          focusControl.requestFocus('new_group_title');
        }
      }, this.animationDuration(220) + 20);
    }
  }

  private enterAdjustMembers(): void {
    if (this.creating || this.openingCreatedChat || this.createdChatId !== 0 || this.creationOutcomeUnknown) {
      return;
    }
    this.clearInputFocus();
    // 进入调整模式时清空旧搜索词并作废旧搜索，同时保留所有已选成员。
    this.searchSequence++;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.remoteUsers = [];
    this.remoteState = 'idle';
    this.query = '';
    this.adjustSnapshot = this.selectedIds.slice();
    this.getUIContext().animateTo({ duration: this.animationDuration(220), curve: Curve.EaseOut }, (): void => {
      this.pickerMode = 'adjust';
      this.step = 'picker';
    });
  }

  private commitAdjustMembers(): void {
    if (!this.headerActionEnabled()) { return; }
    this.clearInputFocus();
    this.adjustSnapshot = null;
    this.getUIContext().animateTo({ duration: this.animationDuration(220), curve: Curve.EaseOut }, (): void => {
      this.pickerMode = 'create';
      this.step = 'profile';
      if (!this.creationOutcomeUnknown && this.createdChatId === 0) {
        this.createError = '';
      }
    });
  }

  private cancelAdjustMembers(): void {
    this.clearInputFocus();
    const restore = this.adjustSnapshot !== null ? this.adjustSnapshot.slice() : this.selectedIds.slice();
    this.adjustSnapshot = null;
    this.getUIContext().animateTo({ duration: this.animationDuration(220), curve: Curve.EaseOut }, (): void => {
      this.selectedIds = restore;
      this.pickerMode = 'create';
      this.step = 'profile';
    });
  }

  private goNextToProfile(): void {
    if (!this.headerActionEnabled()) { return; }
    this.clearInputFocus();
    this.titleError = this.titleTouched ? createTitleError(this.title, this.kind) : '';
    this.bioError = '';
    this.createError = '';
    this.visitedPickerStep = true;
    this.getUIContext().animateTo({ duration: this.animationDuration(220), curve: Curve.EaseOut }, (): void => {
      this.pickerMode = 'create';
      this.step = 'profile';
    });
    setTimeout((): void => {
      if (this.active && this.step === 'profile' && this.title.trim() === '') {
        focusControl.requestFocus('new_group_title');
      }
    }, this.animationDuration(220) + 20);
  }

  private backToPickerFromProfile(): void {
    this.clearInputFocus();
    this.getUIContext().animateTo({ duration: this.animationDuration(210), curve: Curve.EaseOut }, (): void => {
      this.pickerMode = 'create';
      this.step = 'picker';
      this.titleError = '';
      this.bioError = '';
      if (!this.creationOutcomeUnknown && this.createdChatId === 0) {
        this.createError = '';
      }
    });
  }

  private handleBackAction(): void {
    if (this.creating || this.openingCreatedChat) { return; }
    if (this.addToChatId === 0) {
      if (this.step === 'picker' && this.pickerMode === 'adjust') {
        this.cancelAdjustMembers();
        return;
      }
      if (this.canReturnToVisitedPicker()) {
        this.backToPickerFromProfile();
        return;
      }
    }
    this.getUIContext().getRouter().back();
  }

  private headerActionEnabled(): boolean {
    if (!this.isEntrySessionCurrent()) {
      return false;
    }
    if (this.addToChatId !== 0) {
      if (this.inviteChannelBlocked) { return false; }
      return this.inviteReady && !this.creating && !this.creationOutcomeUnknown &&
        this.selectedIds.length > 0 && this.selectedIds.length <= this.inviteMaxSelectable;
    }
    if (this.step === 'picker') {
      return !this.creating && !this.creationOutcomeUnknown && canProceedFromPicker(
        this.kind, this.pickerMode, this.selectedIds.length, this.activeLimit()
      );
    }
    return canSubmitCreate({
      kind: this.kind,
      title: this.title,
      bio: this.channelDescription,
      selectedCount: this.selectedIds.length,
      basicGroupMaxSelectable: this.basicGroupMaxSelectable,
      creating: this.creating,
      openingCreatedChat: this.openingCreatedChat,
      creationOutcomeUnknown: this.creationOutcomeUnknown,
      createdChatId: this.createdChatId
    });
  }

  private headerActionText(): string {
    if (this.addToChatId !== 0) {
      return str(this.creating ? 'adding' : 'add');
    }
    if (this.step === 'picker') {
      return this.pickerMode === 'adjust' ? str('done') : str('next');
    }
    if (this.openingCreatedChat) { return str('opening'); }
    if (this.invitingInitialMembers) { return str('ng_inviting'); }
    if (this.creating) { return str('creating'); }
    if (this.createdChatId !== 0) { return str('open'); }
    return str('create');
  }

  private headerTitleText(): string {
    if (this.addToChatId !== 0) {
      return this.inviteIsChannel ? str('ng_add_subscribers') : str('ng_add_members');
    }
    if (this.step === 'picker' && this.pickerMode === 'adjust') {
      return this.kind === 'channel' ? str('ng_adjust_subscribers') : str('ng_adjust_group_members');
    }
    return this.kind === 'channel' ? str('ct_new_channel') : str('ct_new_group');
  }

  private canSwitchCreateKind(): boolean {
    return this.addToChatId === 0 &&
      !(this.step === 'picker' && this.pickerMode === 'adjust') &&
      !this.creating && !this.openingCreatedChat && this.createdChatId === 0 &&
      !this.creationOutcomeUnknown;
  }

  private headerSubtitleText(): string {
    if (this.addToChatId !== 0) {
      return this.inviteTargetTitle !== '' ? this.inviteTargetTitle : str('ng_pick_members');
    }
    if (this.step === 'picker') {
      if (this.selectedIds.length === 0) {
        if (this.kind === 'channel') {
          return str('ng_channel_picker_optional_sub', CHANNEL_INITIAL_INVITE_MAX);
        }
        return str('ng_at_least_one_member');
      }
      return str('ng_selected_of', this.selectedIds.length, this.activeLimit());
    }
    if (this.kind === 'channel') {
      const overflow: number = channelInviteOverflowCount(this.selectedIds.length);
      if (overflow > 0) {
        return str('ng_channel_overflow_sub', overflow);
      }
      if (this.selectedIds.length > 0) {
        return str('ng_channel_selected_sub', this.selectedIds.length);
      }
      return str('ng_channel_empty_sub');
    }
    if (this.selectedIds.length === 0) {
      return str('ng_at_least_one_member');
    }
    return plural('ng_member_count', this.selectedIds.length, this.selectedIds.length);
  }

  private headerSubtitleIsWarning(): boolean {
    if (this.addToChatId !== 0) { return false; }
    if (this.kind === 'channel' && channelInviteOverflowCount(this.selectedIds.length) > 0) {
      return true;
    }
    return false;
  }

  private handleHeaderAction(): void {
    if (!this.isEntrySessionCurrent()) { return; }
    if (this.addToChatId !== 0) {
      this.addMembers();
      return;
    }
    if (this.step === 'picker') {
      if (this.pickerMode === 'adjust') {
        this.commitAdjustMembers();
      } else {
        this.goNextToProfile();
      }
      return;
    }
    this.submitCreate();
  }

  private submitCreate(): void {
    if (!this.isEntrySessionCurrent()) { return; }
    if (this.createdChatId !== 0) {
      this.openCreatedGroup();
      return;
    }
    if (this.creating || this.openingCreatedChat || this.creationOutcomeUnknown) { return; }
    this.titleTouched = true;
    const validation = createTitleError(this.title, this.kind);
    if (validation !== '') {
      this.titleError = validation;
      return;
    }
    if (this.kind === 'channel') {
      const bioErr = createBioError(this.channelDescription);
      if (bioErr !== '') {
        this.bioError = bioErr;
        return;
      }
      if (channelInviteOverflowCount(this.selectedIds.length) > 0) {
        return;
      }
      this.createChannel();
      return;
    }
    if (this.selectedIds.length === 0 || this.selectedIds.length > this.basicGroupMaxSelectable) {
      this.createError = str('ng_reselect_members');
      return;
    }
    this.createBasicGroup();
  }

  private createBasicGroup(): void {
    const client = this.entryClient;
    const sessionEpoch = this.entryEpoch;
    if (client === null || !this.isSessionMatches(client, sessionEpoch)) { return; }
    const groupTitle = this.title.trim();
    const selectedSnapshot = this.selectedIds.slice();
    const sequence = ++this.creationSequence;
    this.clearInputFocus();
    this.titleError = '';
    this.createError = '';
    this.creating = true;
    this.invitingInitialMembers = false;

    const request: TdRequest = { '@type': 'createNewBasicGroupChat' };
    request['user_ids'] = selectedSnapshot;
    request['title'] = groupTitle;
    request['message_auto_delete_time'] = 0;

    client.send(request, 20000).then((result: TdObject): void => {
      if (!this.active || sequence !== this.creationSequence || !this.isSessionMatches(client, sessionEpoch)) {
        if (this.active) { this.creating = false; }
        return;
      }
      this.creating = false;
      const parsed: NewBasicGroupResult = parseNewBasicGroupResult(result);
      if (parsed.chatId === 0) {
        this.creationOutcomeUnknown = true;
        this.createError = str('ng_result_unknown');
        return;
      }
      this.createdChatId = parsed.chatId;
      if (parsed.failedUserIds.length > 0) {
        const failedNames = parsed.failedUserIds.map((uid: number): string => this.contactFor(uid).name);
        publishCreateResultNotice({
          chatId: parsed.chatId,
          kind: 'group_partial',
          isChannel: false,
          failedCount: parsed.failedUserIds.length,
          failedNames,
          invitedCount: selectedSnapshot.length,
          sessionEpoch,
          createdAtMs: Date.now()
        });
      }
      this.openCreatedGroup();
    }).catch((error: TdError): void => {
      if (!this.active || sequence !== this.creationSequence || !this.isSessionMatches(client, sessionEpoch)) {
        if (this.active) { this.creating = false; }
        return;
      }
      this.creating = false;
      if (newGroupCreationOutcomeUncertain(error.message)) {
        this.creationOutcomeUnknown = true;
        this.createError = str('ng_timeout');
      } else {
        this.createError = createErrorText(error.message, 'group');
      }
      logE(`NewGroupPage.createNewBasicGroupChat failed: ${error.message}`);
    });
  }

  private createChannel(): void {
    const client = this.entryClient;
    const sessionEpoch = this.entryEpoch;
    if (client === null || !this.isSessionMatches(client, sessionEpoch)) { return; }
    const channelTitle = this.title.trim();
    const channelBio = this.channelDescription.trim();
    const selectedSnapshot = this.selectedIds.slice();
    const sequence = ++this.creationSequence;
    const nameMap: Map<number, string> = new Map<number, string>();
    for (const uid of selectedSnapshot) {
      nameMap.set(uid, this.contactFor(uid).name);
    }

    this.clearInputFocus();
    this.titleError = '';
    this.bioError = '';
    this.createError = '';
    this.creating = true;
    this.invitingInitialMembers = false;

    const request: TdRequest = { '@type': 'createNewSupergroupChat' };
    request['title'] = channelTitle;
    request['is_channel'] = true;
    request['is_forum'] = false;
    request['description'] = channelBio;

    client.send(request, 20000).then((result: TdObject): void => {
      if (!this.active || sequence !== this.creationSequence || !this.isSessionMatches(client, sessionEpoch)) {
        if (this.active) { this.creating = false; }
        return;
      }
      const chatId: number = (result['id'] as number | undefined) ?? 0;
      if (chatId === 0) {
        this.creating = false;
        this.creationOutcomeUnknown = true;
        this.createError = str('ng_result_unknown');
        return;
      }
      this.createdChatId = chatId;
      if (selectedSnapshot.length === 0) {
        this.creating = false;
        this.openCreatedGroup();
        return;
      }
      this.invitingInitialMembers = true;
      this.runChannelInitialInvite(client, sessionEpoch, sequence, chatId, selectedSnapshot, nameMap);
    }).catch((error: TdError): void => {
      if (!this.active || sequence !== this.creationSequence || !this.isSessionMatches(client, sessionEpoch)) {
        if (this.active) { this.creating = false; }
        return;
      }
      this.creating = false;
      if (newGroupCreationOutcomeUncertain(error.message)) {
        this.creationOutcomeUnknown = true;
        this.createError = str('ng_timeout');
      } else {
        this.createError = createErrorText(error.message, 'channel');
      }
      logE(`NewGroupPage.createNewSupergroupChat failed: ${error.message}`);
    });
  }

  private runChannelInitialInvite(
    client: TdClient, sessionEpoch: number, sequence: number,
    chatId: number, selectedSnapshot: number[], nameMap: Map<number, string>
  ): void {
    const invite: TdRequest = { '@type': 'addChatMembers' };
    invite['chat_id'] = chatId;
    invite['user_ids'] = selectedSnapshot;

    let windowElapsed: boolean = false;
    const invitePromise: Promise<ChannelInviteWaitOutcome> = client.send(invite, 15000).then(
      (inviteRes: TdObject): ChannelInviteWaitOutcome => {
        const parsed = parseChannelInviteResult(inviteRes, selectedSnapshot);
        if (!parsed.valid) {
          return { settled: true, noticeKind: 'channel_invite_uncertain', failedUserIds: [] };
        }
        return {
          settled: true,
          noticeKind: parsed.failedUserIds.length > 0 ? 'channel_partial' : '',
          failedUserIds: parsed.failedUserIds
        };
      }
    ).catch((error: TdError): ChannelInviteWaitOutcome => {
      logE(`NewGroupPage.addChatMembers failed: ${error.message}`);
      if (requestOutcomeUncertain(error.message)) {
        return { settled: true, noticeKind: 'channel_invite_uncertain', failedUserIds: [] };
      }
      if (isRateLimitErrorMessage(error.message)) {
        // 请求级限流绝不归因为个人隐私受限。
        return { settled: true, noticeKind: 'channel_invite_rate_limited', failedUserIds: [] };
      }
      return { settled: true, noticeKind: 'channel_invite_failed', failedUserIds: [] };
    });

    const shortWindowPromise: Promise<ChannelInviteWaitOutcome> = new Promise<ChannelInviteWaitOutcome>((resolve): void => {
      setTimeout((): void => {
        resolve({ settled: false, noticeKind: '', failedUserIds: [] });
      }, CHANNEL_INVITE_SHORT_WINDOW_MS);
    });

    Promise.race([invitePromise, shortWindowPromise]).then((first: ChannelInviteWaitOutcome): void => {
      if (!this.active || sequence !== this.creationSequence || !this.isSessionMatches(client, sessionEpoch)) {
        if (this.active) {
          this.creating = false;
          this.invitingInitialMembers = false;
        }
        return;
      }
      this.creating = false;
      this.invitingInitialMembers = false;
      if (first.settled) {
        this.applyChannelInviteNotice(chatId, sessionEpoch, selectedSnapshot.length, first, nameMap);
      } else {
        windowElapsed = true;
        publishCreateResultNotice({
          chatId,
          kind: 'channel_invite_pending',
          isChannel: true,
          failedCount: 0,
          failedNames: [],
          invitedCount: selectedSnapshot.length,
          sessionEpoch,
          createdAtMs: Date.now()
        });
      }
      this.openCreatedGroup();
    });

    invitePromise.then((finalOutcome: ChannelInviteWaitOutcome): void => {
      if (!windowElapsed || !this.isSessionMatches(client, sessionEpoch)) {
        return;
      }
      if (finalOutcome.noticeKind === '') {
        dismissCreateResultNotice(chatId);
        return;
      }
      this.applyChannelInviteNotice(chatId, sessionEpoch, selectedSnapshot.length, finalOutcome, nameMap);
    });
  }

  private applyChannelInviteNotice(
    chatId: number, sessionEpoch: number, invitedCount: number,
    outcome: ChannelInviteWaitOutcome, nameMap: Map<number, string>
  ): void {
    if (outcome.noticeKind === '') {
      return;
    }
    const failedNames = outcome.noticeKind === 'channel_partial'
      ? outcome.failedUserIds.map((uid: number): string => nameMap.get(uid) ?? '')
      : [];
    publishCreateResultNotice({
      chatId,
      kind: outcome.noticeKind,
      isChannel: true,
      failedCount: outcome.failedUserIds.length,
      failedNames,
      invitedCount,
      sessionEpoch,
      createdAtMs: Date.now()
    });
  }

  private openCreatedGroup(): void {
    const chatId = this.createdChatId;
    if (chatId === 0 || this.openingCreatedChat || !this.isEntrySessionCurrent()) { return; }
    this.openingCreatedChat = true;
    this.createError = '';
    const params: Record<string, Object> = { 'chatId': chatId };
    try {
      navigateToChat(params).then((): void => {
        if (this.active) {
          this.openingCreatedChat = false;
          this.getUIContext().getRouter().back();
        }
      }).catch((e: Error): void => {
        if (!this.active) { return; }
        this.openingCreatedChat = false;
        this.createError = this.kind === 'channel'
          ? str('ng_channel_created_cannot_open')
          : str('ng_created_cannot_open');
        logE(`NewGroupPage.openCreatedGroup failed: ${e.message}`);
      });
    } catch (e) {
      if (this.active) {
        this.openingCreatedChat = false;
        this.createError = this.kind === 'channel'
          ? str('ng_channel_created_cannot_open')
          : str('ng_created_cannot_open');
      }
      logE(`NewGroupPage.openCreatedGroup sync throw: ${(e as Error).message}`);
    }
  }

  @Styles
  pillPressedStyle() {
    .opacity(0.74)
    .scale({ x: 0.95, y: 0.95 })
  }

  @Styles
  pillNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Builder
  kindSwitchMenu() {
    Menu() {
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.person_2'))
          .fontColor([this.kind === 'group' ? COLOR_PRIMARY : COLOR_TEXT_PRIMARY]),
        content: $r('app.string.ct_new_group'),
        symbolEndIcon: this.kind === 'group'
          ? new SymbolGlyphModifier($r('sys.symbol.checkmark')).fontColor([COLOR_PRIMARY])
          : undefined
      })
        .onClick((): void => { this.switchCreateKind('group'); });
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.speaker'))
          .fontColor([this.kind === 'channel' ? COLOR_PRIMARY : COLOR_TEXT_PRIMARY]),
        content: $r('app.string.ct_new_channel'),
        symbolEndIcon: this.kind === 'channel'
          ? new SymbolGlyphModifier($r('sys.symbol.checkmark')).fontColor([COLOR_PRIMARY])
          : undefined
      })
        .onClick((): void => { this.switchCreateKind('channel'); });
    }
  }

  @Builder
  header() {
    Row() {
      // 左侧对称槽位（≥ 82vp），保证居中标题视觉严格居中。
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          NativeGlassHost({
            effectsEnabled: systemMaterialState.chatEnabled,
            hostWidth: 44,
            hostHeight: 44,
            hostRadius: 22,
            dark: this.appDark,
            surface: 'control'
          });
          Row() {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(22)
              .fontColor([COLOR_TEXT_PRIMARY]);
          }
          .width(44)
          .height(44)
          .borderRadius(22)
          .backgroundColor(systemMaterialState.chatEnabled
            ? (this.appDark ? '#24FFFFFF' : '#CCF3F6F4')
            : this.surfaceBg())
          .border({ width: 0.6, color: this.appDark ? '#2BFFFFFF' : '#14000000' })
          .justifyContent(FlexAlign.Center);
        }
        .width(44)
        .height(44)
        .enabled(!this.creating && !this.openingCreatedChat)
        .opacity((this.creating || this.openingCreatedChat) ? 0.42 : (this.backPressed ? 0.72 : 1))
        .scale({ x: this.backPressed ? 0.92 : 1, y: this.backPressed ? 0.92 : 1 })
        .animation({ duration: this.animationDuration(120), curve: Curve.EaseOut })
        .accessibilityText(
          this.canReturnToVisitedPicker()
            ? $r('app.string.ng_back_to_members')
            : $r('app.string.back')
        )
        .onTouch((event: TouchEvent): void => {
          if (this.creating || this.openingCreatedChat) { return; }
          if (event.type === TouchType.Down) { this.backPressed = true; }
          else if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.backPressed = false; }
        })
        .onClick((): void => { this.handleBackAction(); });
      }
      .constraintSize({ minWidth: 82 })
      .justifyContent(FlexAlign.Start);

      // 中央标题与副标题（新建态挂原生 bindMenu 切换群组/频道）
      Column({ space: 2 }) {
        if (this.canSwitchCreateKind()) {
          Row({ space: 4 }) {
            Text(this.headerTitleText())
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([COLOR_TEXT_SECONDARY])
              .rotate({ angle: this.kindMenuOpen ? 180 : 0 })
              .animation({ duration: this.animationDuration(180), curve: Curve.EaseOut });
          }
          .padding({ left: 8, right: 6, top: 2, bottom: 2 })
          .borderRadius(12)
          .accessibilityText($r('app.string.ng_switch_type_a11y'))
          .bindMenu(this.kindMenuOpen, this.kindSwitchMenu(), {
            onDisappear: (): void => { this.kindMenuOpen = false; }
          })
          .onClick((): void => { this.kindMenuOpen = true; });
        } else {
          Text(this.headerTitleText())
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }

        if (this.addToChatId !== 0 && this.inviteReady && !this.inviteChannelBlocked &&
          this.inviteTargetTitle !== '') {
          // 已有会话副标题：长群名优先省略，保证「已选 / 上限」计数不被挤掉。
          Row({ space: 4 }) {
            Text(this.inviteTargetTitle)
              .fontSize(12.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '58%' });
            Text(`· ${str('ng_existing_count_badge', this.selectedIds.length, this.inviteMaxSelectable)}`)
              .fontSize(12.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1)
              .flexShrink(0)
              .contentTransition(this.numericContentTransition());
          }
          .justifyContent(FlexAlign.Center);
        } else {
          Text(this.headerSubtitleText())
            .fontSize(12.5)
            .fontColor(this.headerSubtitleIsWarning() ? this.warnFg() : COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .contentTransition(this.numericContentTransition());
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .padding({ left: 4, right: 4 });

      // 右侧实色胶囊主动作（触控热区 ≥ 44vp，视觉高度 39vp）
      Row() {
        if (!(this.addToChatId !== 0 && this.inviteChannelBlocked)) {
          Row({ space: 5 }) {
            if (this.creating || this.openingCreatedChat) {
              LoadingProgress()
                .width(14)
                .height(14)
                .color(this.headerActionEnabled() ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY);
            }
            Text(this.headerActionText())
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.headerActionEnabled() ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY)
              .maxLines(1);
          }
          .height(39)
          .constraintSize({ minWidth: 68 })
          .padding({ left: 16, right: 16 })
          .borderRadius(19.5)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.headerActionEnabled() ? COLOR_PRIMARY : this.surfaceBg())
          .opacity((this.headerActionEnabled() || this.creating || this.openingCreatedChat) ? 1 : 0.72)
          .animation({ duration: this.animationDuration(160), curve: Curve.EaseOut });
        }
      }
      .height(44)
      .constraintSize({ minWidth: 82 })
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
      .enabled(this.headerActionEnabled())
      .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
      .accessibilityText(this.headerActionText())
      .onClick((): void => { this.handleHeaderAction(); });
    }
    .width('100%')
    .height(HEADER_H)
    .padding({ left: this.sidePad() - 4, right: this.sidePad() - 4 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.appDark ? '#EB111615' : '#F2FFFFFF');
  }

  @Builder
  searchBox() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(18)
        .fontColor([this.searchFocused ? COLOR_PRIMARY : COLOR_ICON_SECONDARY])
        .animation({ duration: this.animationDuration(150), curve: Curve.EaseOut });
      TextInput({ text: this.query, placeholder: $r('app.string.ct_search_hint') })
        .layoutWeight(1)
        .height(38)
        .fontSize(15.5)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(Color.Transparent)
        .padding(0)
        .borderRadius(0)
        .placeholderColor(COLOR_TEXT_SECONDARY)
        .caretColor(COLOR_PRIMARY)
        .enterKeyType(EnterKeyType.Search)
        .onFocus((): void => { this.searchFocused = true; })
        .onBlur((): void => { this.searchFocused = false; })
        .onSubmit((): void => { this.retryRemoteSearch(); })
        .onChange((value: string): void => { this.onQueryChanged(value); });
      if (this.remoteState === 'loading') {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(COLOR_PRIMARY)
          .transition(TransitionEffect.OPACITY.combine(
            TransitionEffect.scale({ x: 0.75, y: 0.75 })
          ).animation({ duration: this.animationDuration(150), curve: Curve.EaseOut }));
      }
      // 加载中也保留清空按钮，方便随时一键撤回搜索词。
      if (this.query !== '') {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(18)
            .fontColor([COLOR_ICON_SECONDARY]);
        }
        .width(34)
        .height(34)
        .borderRadius(17)
        .justifyContent(FlexAlign.Center)
        .accessibilityText($r('app.string.clear_search'))
        .onClick((): void => { this.clearSearch(); });
      }
    }
    .width('100%')
    .constraintSize({ maxWidth: this.contentMaxW() })
    .height(44)
    .padding({ left: 14, right: 8 })
    .margin({ top: 4, bottom: 8 })
    .backgroundColor(this.surfaceBg())
    .borderRadius(22)
    .border({ width: 1, color: this.searchFocused ? COLOR_PRIMARY : Color.Transparent })
    .animation({ duration: this.animationDuration(150), curve: Curve.EaseOut });
  }

  @Builder
  selectedChipAvatar(contact: ContactItem) {
    Column({ space: 4 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        AvatarView({
          avatarPath: contact.avatarPath, initials: contact.initials,
          colorSeed: contact.id, avatarSize: 45
        });
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(9.5)
            .fontColor([Color.White]);
        }
        .width(18)
        .height(18)
        .borderRadius(9)
        .backgroundColor(this.appDark ? '#4B5551' : '#7B8581')
        .border({ width: 1.5, color: this.pageBg() })
        .justifyContent(FlexAlign.Center)
        .offset({ x: 4, y: -4 });
      }
      Text(contact.name)
        .fontSize(11)
        .fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1)
        .width(58)
        .textAlign(TextAlign.Center)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .padding({ top: 4, bottom: 2 })
    .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
    .accessibilityText(str('ng_remove_member', contact.name))
    .onClick((): void => { this.toggle(contact.id); })
    .transition(TransitionEffect.OPACITY.combine(
      TransitionEffect.scale({ x: 0.78, y: 0.78 })
    ).animation({ duration: this.animationDuration(170), curve: Curve.EaseOut }));
  }

  @Builder
  selectedChipCompact(contact: ContactItem) {
    Row({ space: 6 }) {
      AvatarView({
        avatarPath: contact.avatarPath, initials: contact.initials,
        colorSeed: contact.id, avatarSize: 22
      });
      Text(contact.name)
        .fontSize(13)
        .fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1)
        .constraintSize({ maxWidth: 112 })
        .textOverflow({ overflow: TextOverflow.Ellipsis });
      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(11)
        .fontColor([COLOR_TEXT_SECONDARY]);
    }
    .height(32)
    .padding({ left: 5, right: 10 })
    .borderRadius(16)
    .backgroundColor(this.surfaceBg())
    .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
    .accessibilityText(str('ng_remove_member', contact.name))
    .onClick((): void => { this.toggle(contact.id); })
    .transition(TransitionEffect.OPACITY.combine(
      TransitionEffect.scale({ x: 0.82, y: 0.82 })
    ).animation({ duration: this.animationDuration(170), curve: Curve.EaseOut }));
  }

  @Builder
  selectedSummary() {
    if (this.selectedIds.length > 0) {
      Scroll(this.selectedScroller) {
        Row({ space: this.compactSelectedBar() ? 8 : 11 }) {
          ForEach(this.selectedIds, (userId: number) => {
            if (this.compactSelectedBar()) {
              this.selectedChipCompact(this.contactFor(userId));
            } else {
              this.selectedChipAvatar(this.contactFor(userId));
            }
          }, (userId: number): string => `${userId}`);
        }
        .padding({
          left: this.sidePad(),
          right: this.sidePad(),
          top: this.compactSelectedBar() ? 2 : 4,
          bottom: this.compactSelectedBar() ? 8 : 10
        });
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .transition(TransitionEffect.OPACITY.combine(
        TransitionEffect.translate({ y: -6 })
      ).animation({ duration: this.animationDuration(170), curve: Curve.EaseOut }));
    }
  }

  @Builder
  skeletonRow(index: number) {
    Row({ space: 14 }) {
      // API 20 安全圆角方形头像占位（不用 Circle 填充组件）
      Row()
        .width(48)
        .height(48)
        .borderRadius(15)
        .backgroundColor(this.surfaceBg());
      Column({ space: 8 }) {
        Row()
          .width(index % 2 === 0 ? '44%' : '56%')
          .height(14)
          .borderRadius(7)
          .backgroundColor(this.surfaceBg());
        Row()
          .width(index % 2 === 0 ? '62%' : '38%')
          .height(11)
          .borderRadius(5.5)
          .backgroundColor(this.surfaceBg());
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);
      Row()
        .width(23)
        .height(23)
        .borderRadius(11.5)
        .backgroundColor(this.surfaceBg());
    }
    .width('100%')
    .constraintSize({ maxWidth: this.contentMaxW() + this.sidePad() * 2 })
    .height(68)
    .padding({ left: this.sidePad(), right: this.sidePad() })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  loadingState() {
    Column() {
      ForEach(SKELETON_ROWS, (index: number): void => this.skeletonRow(index),
        (index: number): string => `sk_${index}`);
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .opacity(this.skeletonBright ? 0.56 : 0.96)
    .animation({ duration: this.animationDuration(640), curve: Curve.EaseInOut })
    .transition(TransitionEffect.OPACITY.animation({
      duration: this.animationDuration(160), curve: Curve.EaseOut
    }));
  }

  @Builder
  centeredState(icon: Resource, title: ResourceStr, detail: ResourceStr, retryKind: string) {
    Column({ space: 10 }) {
      Row() {
        SymbolGlyph(icon).fontSize(26).fontColor([COLOR_ICON_SECONDARY]);
      }
      .width(56)
      .height(56)
      .borderRadius(18)
      .backgroundColor(this.surfaceBg())
      .justifyContent(FlexAlign.Center);

      Text(title)
        .fontSize(16.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .textAlign(TextAlign.Center);
      Text(detail)
        .fontSize(13.5)
        .fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: 280 });
      if (retryKind !== '') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(14).fontColor([COLOR_ON_PRIMARY]);
          Text($r('app.string.settings_reload'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_ON_PRIMARY);
        }
        .height(40)
        .padding({ left: 18, right: 18 })
        .margin({ top: 4 })
        .borderRadius(20)
        .backgroundColor(COLOR_PRIMARY)
        .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
        .onClick((): void => {
          if (retryKind === 'contacts') { this.retryContacts(); }
          else { this.retryRemoteSearch(); }
        });
      }
    }
    .width('100%')
    .padding({
      left: this.sidePad(), right: this.sidePad(),
      top: 20, bottom: Math.max(20, this.bottomSafe + 16)
    })
    .justifyContent(FlexAlign.Center)
    .transition(TransitionEffect.OPACITY.combine(
      TransitionEffect.scale({ x: 0.97, y: 0.97 })
    ).animation({ duration: this.animationDuration(180), curve: Curve.EaseOut }));
  }

  @Builder
  blockedChannelEmptyState() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.link'))
            .fontSize(30)
            .fontColor([COLOR_PRIMARY]);
        }
        .width(68)
        .height(68)
        .borderRadius(22)
        .backgroundColor(this.softPrimaryBg())
        .justifyContent(FlexAlign.Center);

        Text($r('app.string.ng_use_invite_link_title'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .textAlign(TextAlign.Center);

        Text($r('app.string.mi_channel_use_invite_link'))
          .fontSize(14)
          .fontColor(COLOR_TEXT_SECONDARY)
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: 296 });

        if (this.inviteCanManageLinks) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.link')).fontSize(15).fontColor([COLOR_ON_PRIMARY]);
            Text($r('app.string.ng_view_invite_links'))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_ON_PRIMARY);
          }
          .height(44)
          .padding({ left: 22, right: 22 })
          .margin({ top: 6 })
          .borderRadius(22)
          .backgroundColor(COLOR_PRIMARY)
          .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
          .onClick((): void => { this.openInviteLinksForBlockedChannel(); });
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .padding({ left: this.sidePad(), right: this.sidePad(), top: 20, bottom: this.bottomSafe + 32 })
      .justifyContent(FlexAlign.Center);
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .transition(TransitionEffect.OPACITY.animation({
      duration: this.animationDuration(180), curve: Curve.EaseOut
    }));
  }

  private shouldShowRemoteError(): boolean {
    return this.remoteState === 'error' || this.remoteState === 'timeout';
  }

  private isShortRemoteQuery(): boolean {
    return this.query.trim().replace(/^@/, '').length < 2;
  }

  @Builder
  searchStatusRow() {
    if (this.remoteState === 'loading') {
      Row({ space: 8 }) {
        LoadingProgress().width(17).height(17).color(COLOR_PRIMARY);
        Text($r('app.string.ct_searching_global'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%')
      .height(52)
      .justifyContent(FlexAlign.Center);
    } else if (this.shouldShowRemoteError()) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(15)
          .fontColor([this.warnFg()]);
        Text(this.remoteState === 'timeout'
          ? $r('app.string.search_timeout')
          : $r('app.string.ng_global_search_failed'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
          .layoutWeight(1);
        Text($r('app.string.settings_retry'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_PRIMARY);
      }
      .width('100%')
      .constraintSize({ maxWidth: this.contentMaxW() })
      .margin({ top: 6, bottom: 10 })
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .borderRadius(14)
      .backgroundColor(this.warnCardBg())
      .border({ width: 0.75, color: this.warnCardBorder() })
      .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
      .onClick((): void => { this.retryRemoteSearch(); });
    }
  }

  @Builder
  pickerInlineBanners() {
    if (this.addToChatId !== 0 && this.createError !== '' && !this.inviteChannelBlocked) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(17)
          .fontColor([this.invitePartialBanner || this.creationOutcomeUnknown ? this.warnFg() : this.errFg()]);
        Text(this.createError)
          .fontSize(13)
          .fontColor(this.invitePartialBanner || this.creationOutcomeUnknown ? this.warnFg() : this.errFg())
          .layoutWeight(1);
        if (!this.inviteReady) {
          Text($r('app.string.settings_retry'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY)
            .padding({ left: 6, top: 4, bottom: 4 })
            .onClick((): void => { this.loadInviteTarget(); });
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: this.contentMaxW() })
      .margin({ bottom: 8 })
      .padding({ left: 13, right: 13, top: 10, bottom: 10 })
      .borderRadius(14)
      .backgroundColor(this.invitePartialBanner || this.creationOutcomeUnknown ? this.warnCardBg() : this.errCardBg())
      .border({
        width: 0.75,
        color: this.invitePartialBanner || this.creationOutcomeUnknown ? this.warnCardBorder() : this.errCardBorder()
      });
    } else if (this.addToChatId === 0 && this.kind === 'channel' &&
      channelInviteOverflowCount(this.selectedIds.length) > 0) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(17)
          .fontColor([this.warnFg()]);
        Column({ space: 2 }) {
          Text(str('ng_channel_overflow_title',
            this.selectedIds.length, channelInviteOverflowCount(this.selectedIds.length)))
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.warnFg());
          Text(str('ng_channel_overflow_detail', CHANNEL_INITIAL_INVITE_MAX))
            .fontSize(12)
            .fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      }
      .width('100%')
      .constraintSize({ maxWidth: this.contentMaxW() })
      .margin({ bottom: 8 })
      .padding({ left: 13, right: 13, top: 10, bottom: 10 })
      .borderRadius(14)
      .backgroundColor(this.warnCardBg())
      .border({ width: 0.75, color: this.warnCardBorder() });
    }
  }

  @Builder
  memberContentEmpty() {
    // 外包 Scroll 容器：小屏（640vp）+ 键盘展开 + 大字下空态与重试按钮仍可完整滚看，不被裁切。
    Scroll() {
      Column() {
        if (this.loading && this.contacts.length === 0 && this.query.trim() === '') {
          this.loadingState();
        } else if (this.query.trim() === '' && this.loadError !== '') {
          this.centeredState(
            $r('sys.symbol.exclamationmark_circle'), $r('app.string.contacts_load_failed'),
            $r('app.string.ng_contacts_unreadable'), 'contacts'
          );
        } else if (this.query.trim() === '') {
          this.centeredState(
            $r('sys.symbol.person_2'), $r('app.string.ct_empty'),
            $r('app.string.ng_search_by_username'), ''
          );
        } else if (this.remoteState === 'loading') {
          this.centeredState(
            $r('sys.symbol.magnifyingglass'), $r('app.string.ng_searching'),
            $r('app.string.ng_searching_sub'), ''
          );
        } else if (this.shouldShowRemoteError()) {
          this.centeredState(
            $r('sys.symbol.exclamationmark_circle'),
            this.remoteState === 'timeout' ? $r('app.string.search_timeout') : $r('app.string.search_failed'),
            $r('app.string.ng_search_failed_sub'), 'search'
          );
        } else {
          this.centeredState(
            $r('sys.symbol.person_2'),
            this.isShortRemoteQuery() ? $r('app.string.keep_typing') : $r('app.string.ng_no_users'),
            this.isShortRemoteQuery() ? $r('app.string.ng_min_chars') : $r('app.string.ct_no_results_sub'),
            ''
          );
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .justifyContent(this.loading && this.contacts.length === 0 && this.query.trim() === ''
        ? FlexAlign.Start : FlexAlign.Center);
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring);
  }

  @Builder
  memberPicker() {
    Column() {
      if (this.addToChatId !== 0 && this.inviteChannelBlocked) {
        this.blockedChannelEmptyState();
      } else {
        Column() {
          this.searchBox();
          this.pickerInlineBanners();
        }
        .width('100%')
        .padding({ left: this.sidePad(), right: this.sidePad() })
        .alignItems(HorizontalAlign.Center);

        this.selectedSummary();

        if (this.filteredCount > 0) {
          List() {
            LazyForEach(this.contactsData, (item: PickerListItem) => {
              if (item.kind === 'header') {
                ListItem() {
                  Row() {
                    Text(item.headerTitle)
                      .fontSize(12.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(COLOR_TEXT_SECONDARY);
                  }
                  .width('100%')
                  .constraintSize({ maxWidth: this.contentMaxW() + this.sidePad() * 2 })
                  .padding({ left: this.sidePad(), right: this.sidePad(), top: 10, bottom: 4 });
                }
                .width('100%');
              } else if (item.contact !== null) {
                ListItem() {
                  NewGroupContactRow({
                    contact: item.contact,
                    selected: this.selected(item.contact.id),
                    appDark: this.appDark,
                    sidePad: this.sidePad(),
                    preferUsername: item.preferUsername
                  });
                }
                .constraintSize({ maxWidth: this.contentMaxW() + this.sidePad() * 2 })
                .accessibilityText(str('a11y_labeled_state', item.contact.name,
                  this.selected(item.contact.id) ? str('ng_selected') : str('ng_not_selected')))
                .onClick((): void => {
                  if (item.contact !== null) { this.toggle(item.contact.id); }
                })
                .transition(this.contactRowTransition(this.contactsData.isFresh(item.idKey)));
              }
            }, (item: PickerListItem, index: number): string => {
              if (item.kind === 'header' || item.contact === null) {
                return guardKey(this.contactsData.keyTableId, index, `${item.idKey}_${item.headerTitle}`);
              }
              const c = item.contact;
              return guardKey(this.contactsData.keyTableId, index,
                `${item.idKey}_${c.avatarPath}_${c.name}_${c.statusText}_${c.username ?? ''}_${c.online ? 1 : 0}_${item.preferUsername ? 1 : 0}`);
            });

            if (this.remoteState === 'loading' || this.shouldShowRemoteError()) {
              ListItem() {
                Column() {
                  this.searchStatusRow();
                }
                .width('100%')
                .padding({ left: this.sidePad(), right: this.sidePad() })
                .alignItems(HorizontalAlign.Center);
              }
              .width('100%');
            }
          }
          .width('100%')
          .layoutWeight(1)
          .alignListItem(ListItemAlign.Center)
          .divider({
            strokeWidth: 0.5,
            color: this.dividerColor(),
            startMargin: this.sidePad() + 62,
            endMargin: this.sidePad()
          })
          .contentEndOffset(this.bottomSafe + 16)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .cachedCount(6)
          .attributeModifier(this.edgeBlur.bind(
            edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)),
            this.listViewH, false,
            edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
          ))
          .onAreaChange((_o: Area, n: Area): void => {
            const h: number = n.height as number;
            if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
          });
        } else {
          this.memberContentEmpty();
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.topSafe + HEADER_H })
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: -20 })),
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: -20 }))
    ).animation({ duration: this.animationDuration(220), curve: Curve.EaseOut }));
  }

  @Builder
  profileStatusCards() {
    if (this.kind === 'channel' && channelInviteOverflowCount(this.selectedIds.length) > 0 &&
      this.createdChatId === 0 && !this.creationOutcomeUnknown) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(18)
          .fontColor([this.warnFg()]);
        Column({ space: 3 }) {
          Text(str('ng_channel_overflow_title',
            this.selectedIds.length, channelInviteOverflowCount(this.selectedIds.length)))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.warnFg());
          Text(str('ng_channel_overflow_detail', CHANNEL_INITIAL_INVITE_MAX))
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
        Text($r('app.string.ng_adjust_list'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.warnFg())
          .padding({ left: 8, right: 4, top: 6, bottom: 6 })
          .onClick((): void => { this.enterAdjustMembers(); });
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(16)
      .backgroundColor(this.warnCardBg())
      .border({ width: 0.75, color: this.warnCardBorder() })
      .alignItems(VerticalAlign.Center);
    }

    if (this.kind === 'group' && this.selectedIds.length === 0 &&
      this.createdChatId === 0 && !this.creationOutcomeUnknown) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.person_2'))
          .fontSize(18)
          .fontColor([this.warnFg()]);
        Text($r('app.string.ng_group_need_member_hint'))
          .fontSize(13.5)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1);
        Text($r('app.string.ng_go_pick_members'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_PRIMARY)
          .padding({ left: 8, right: 4, top: 6, bottom: 6 })
          .onClick((): void => { this.enterAdjustMembers(); });
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(16)
      .backgroundColor(this.warnCardBg())
      .border({ width: 0.75, color: this.warnCardBorder() })
      .alignItems(VerticalAlign.Center);
    }

    if (this.creationOutcomeUnknown) {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
            .fontSize(18)
            .fontColor([this.warnFg()]);
          Column({ space: 3 }) {
            Text($r('app.string.ng_unknown_title'))
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.warnFg());
            Text(this.createError !== '' ? this.createError : $r('app.string.ng_result_unknown'))
              .fontSize(12.5)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .alignItems(VerticalAlign.Top);

        Row() {
          Text($r('app.string.ng_view_chat_list'))
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.warnFg());
        }
        .height(34)
        .padding({ left: 14, right: 14 })
        .borderRadius(17)
        .backgroundColor(this.appDark ? '#42321E' : '#F8E6C4')
        .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
        .onClick((): void => { this.navigateToChatListHome(); });
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .borderRadius(16)
      .backgroundColor(this.warnCardBg())
      .border({ width: 0.75, color: this.warnCardBorder() })
      .alignItems(HorizontalAlign.Start);
    } else if (this.createdChatId !== 0 && !this.openingCreatedChat && this.createError !== '') {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(18)
          .fontColor([this.okFg()]);
        Column({ space: 3 }) {
          Text(this.kind === 'channel'
            ? $r('app.string.ng_channel_created_title')
            : $r('app.string.ng_group_created_title'))
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.okFg());
          Text(this.createError)
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
        Text($r('app.string.open'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.okFg())
          .padding({ left: 8, right: 4, top: 6, bottom: 6 })
          .onClick((): void => { this.openCreatedGroup(); });
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 12, bottom: 12 })
      .borderRadius(16)
      .backgroundColor(this.okCardBg())
      .border({ width: 0.75, color: this.okCardBorder() })
      .alignItems(VerticalAlign.Center);
    } else if (this.createError !== '') {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(17)
          .fontColor([this.errFg()]);
        Text(this.createError)
          .fontSize(13)
          .fontColor(this.errFg())
          .layoutWeight(1);
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .borderRadius(16)
      .backgroundColor(this.errCardBg())
      .border({ width: 0.75, color: this.errCardBorder() })
      .transition(TransitionEffect.OPACITY.combine(
        TransitionEffect.translate({ y: -6 })
      ).animation({ duration: this.animationDuration(160), curve: Curve.EaseOut }));
    }
  }

  @Builder
  namingMember(contact: ContactItem, index: number) {
    if (index > 0) {
      Divider()
        .strokeWidth(0.5)
        .color(this.dividerColor())
        .margin({ left: 58 });
    }
    Row({ space: 12 }) {
      AvatarView({
        avatarPath: contact.avatarPath, initials: contact.initials,
        colorSeed: contact.id, avatarSize: 44
      });
      Column({ space: 2 }) {
        Text(contact.name)
          .fontSize(15.5)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (contact.statusText !== '') {
          Text(contact.statusText)
            .fontSize(12.5)
            .fontColor(contact.online ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      if (!this.creating && !this.openingCreatedChat && this.createdChatId === 0 && !this.creationOutcomeUnknown) {
        Row() {
          SymbolGlyph($r('sys.symbol.minus'))
            .fontSize(13)
            .fontColor([COLOR_TEXT_SECONDARY]);
        }
        .width(28)
        .height(28)
        .borderRadius(14)
        .backgroundColor(this.surfaceBg())
        .justifyContent(FlexAlign.Center)
        .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
        .accessibilityText(str('ng_remove_member', contact.name))
        .onClick((): void => { this.removeMemberOnProfile(contact.id); });
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 60 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .transition(TransitionEffect.OPACITY.combine(
      TransitionEffect.scale({ x: 0.94, y: 0.94 })
    ).animation({ duration: this.animationDuration(170), curve: Curve.EaseOut }));
  }

  @Builder
  namingPage() {
    Scroll() {
      Column({ space: 18 }) {
        // 顶部 94vp 圆角方形纯类型图标（按 UED 规范不设头像上传/相机角标）
        Column({ space: 14 }) {
          Row() {
            SymbolGlyph($r(this.kind === 'channel'
              ? 'sys.symbol.speaker' : 'sys.symbol.person_3_fill'))
              .fontSize(42)
              .fontColor([COLOR_PRIMARY])
              .symbolEffect(
                new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP),
                this.kindAnimTrigger
              );
          }
          .width(94)
          .height(94)
          .borderRadius(26)
          .backgroundColor(this.softPrimaryBg())
          .justifyContent(FlexAlign.Center);

          // 常驻字段标签 + 24fp 居中名称输入 + 底线 + 必填/计数提示
          Column({ space: 5 }) {
            Text(this.kind === 'channel'
              ? $r('app.string.ng_channel_name')
              : $r('app.string.ng_group_name'))
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.titleError !== '' ? this.errFg() : COLOR_TEXT_SECONDARY)
              .width('100%')
              .textAlign(TextAlign.Center);

            TextInput({
              text: this.title,
              placeholder: this.kind === 'channel'
                ? $r('app.string.ng_channel_name')
                : $r('app.string.ng_group_name')
            })
              .id('new_group_title')
              .width('100%')
              .height(48)
              .fontSize(24)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.Center)
              .backgroundColor(Color.Transparent)
              .padding(0)
              .borderRadius(0)
              .placeholderColor(COLOR_TEXT_SECONDARY)
              .caretColor(COLOR_PRIMARY)
              .maxLength(CREATE_TITLE_MAX_LENGTH)
              .enterKeyType(EnterKeyType.Done)
              .enabled(!this.creating && !this.openingCreatedChat && this.createdChatId === 0 && !this.creationOutcomeUnknown)
              .onChange((value: string): void => {
                this.title = value;
                this.titleTouched = true;
                this.titleError = createTitleError(value, this.kind);
                if (this.createdChatId === 0 && !this.creationOutcomeUnknown) {
                  this.createError = '';
                }
              })
              .onSubmit((): void => {
                if (this.headerActionEnabled()) { this.submitCreate(); }
              });
            Divider()
              .strokeWidth(1.5)
              .color(this.titleError !== '' ? this.errFg() : COLOR_PRIMARY);
            Row() {
              Text(this.titleError)
                .fontSize(12)
                .fontColor(this.errFg())
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
              Text(`${this.title.length} / ${CREATE_TITLE_MAX_LENGTH}`)
                .fontSize(11.5)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%');
          }
          .width('100%');
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 10 });

        if (this.kind === 'channel') {
          Column({ space: 6 }) {
            Row() {
              Text($r('app.string.ng_channel_bio_label'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_SECONDARY);
              Blank();
              Text(`${this.channelDescription.length} / ${CHANNEL_BIO_MAX_LENGTH}`)
                .fontSize(11.5)
                .fontColor(this.bioError !== '' ? this.errFg() : COLOR_TEXT_SECONDARY);
            }
            .width('100%');

            TextArea({
              text: this.channelDescription,
              placeholder: $r('app.string.ng_channel_bio')
            })
              .width('100%')
              .constraintSize({ minHeight: 82 })
              .fontSize(15)
              .fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor(COLOR_TEXT_SECONDARY)
              .caretColor(COLOR_PRIMARY)
              .maxLength(CHANNEL_BIO_MAX_LENGTH)
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .backgroundColor(this.surfaceBg())
              .borderRadius(16)
              .border({
                width: 1,
                color: this.bioError !== ''
                  ? this.errFg()
                  : (this.bioFocused ? COLOR_PRIMARY : Color.Transparent)
              })
              .enabled(!this.creating && !this.openingCreatedChat && this.createdChatId === 0 && !this.creationOutcomeUnknown)
              .onFocus((): void => { this.bioFocused = true; })
              .onBlur((): void => { this.bioFocused = false; })
              .onChange((value: string): void => {
                this.channelDescription = value;
                this.bioError = createBioError(value);
                if (this.createdChatId === 0 && !this.creationOutcomeUnknown) {
                  this.createError = '';
                }
              });

            Text(this.bioError !== '' ? this.bioError : $r('app.string.ng_channel_bio_sub'))
              .fontSize(12)
              .fontColor(this.bioError !== '' ? this.errFg() : COLOR_TEXT_SECONDARY)
              .width('100%');
          }
          .width('100%')
          .transition(TransitionEffect.OPACITY.combine(
            TransitionEffect.translate({ y: -6 })
          ).animation({ duration: this.animationDuration(180), curve: Curve.EaseOut }));
        }

        this.profileStatusCards();

        // 成员审阅与调整区：每种空态只保留一个明确动作入口，避免重复按钮。
        Column({ space: 4 }) {
          if (this.selectedIds.length > 0 || this.kind === 'channel') {
            Row() {
              Text(this.kind === 'channel' ? $r('app.string.ng_subscribers') : $r('app.string.ng_members'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_SECONDARY);
              if (this.selectedIds.length > 0) {
                Text(` · ${plural('ng_people_count', this.selectedIds.length, this.selectedIds.length)}`)
                  .fontSize(13)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .contentTransition(this.numericContentTransition());
              }
              Blank();
              if (this.selectedIds.length > 0 && !this.creating && !this.openingCreatedChat &&
                this.createdChatId === 0 && !this.creationOutcomeUnknown) {
                Row({ space: 3 }) {
                  Text($r('app.string.ng_adjust'))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(COLOR_PRIMARY);
                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(12)
                    .fontColor([COLOR_PRIMARY]);
                }
                .padding({ left: 8, right: 2, top: 6, bottom: 6 })
                .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
                .onClick((): void => { this.enterAdjustMembers(); });
              }
            }
            .width('100%')
            .height(38);
          }

          if (this.selectedIds.length > 0) {
            Column() {
              ForEach(this.selectedIds, (userId: number, index: number) => {
                this.namingMember(this.contactFor(userId), index);
              }, (userId: number): string => `selected_${userId}`);
            }
            .width('100%');
          } else if (this.kind === 'channel') {
            Row({ space: 12 }) {
              Row() {
                SymbolGlyph($r('sys.symbol.person_badge_plus'))
                  .fontSize(20)
                  .fontColor([COLOR_PRIMARY]);
              }
              .width(44)
              .height(44)
              .borderRadius(14)
              .backgroundColor(this.softPrimaryBg())
              .justifyContent(FlexAlign.Center);

              Column({ space: 2 }) {
                Text($r('app.string.ng_invite_subscribers'))
                  .fontSize(15.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ng_invite_subscribers_hint'))
                  .fontSize(12.5)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1);

              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(14)
                .fontColor([COLOR_ICON_SECONDARY]);
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 12, bottom: 12 })
            .borderRadius(16)
            .backgroundColor(this.surfaceBg())
            .enabled(!this.creating && !this.openingCreatedChat && this.createdChatId === 0 && !this.creationOutcomeUnknown)
            .stateStyles({ normal: this.pillNormalStyle, pressed: this.pillPressedStyle })
            .onClick((): void => { this.enterAdjustMembers(); });
          }
        }
        .width('100%');
      }
      .width('100%')
      .constraintSize({ maxWidth: this.contentMaxW() + this.sidePad() * 2 })
      .padding({
        left: this.sidePad(),
        right: this.sidePad(),
        top: this.topSafe + HEADER_H + 10,
        bottom: this.bottomSafe + 32
      });
    }
    .align(Alignment.Top)
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .attributeModifier(this.edgeBlur2.bind(
      edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) ||
        edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)),
      this.listViewH,
      edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop),
      edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
    ))
    .onAreaChange((_o: Area, n: Area): void => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
    })
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 20 })),
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 20 }))
    ).animation({ duration: this.animationDuration(220), curve: Curve.EaseOut }));
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.step === 'profile' && this.addToChatId === 0) {
        this.namingPage();
      } else {
        this.memberPicker();
      }
      Column() {
        this.header();
      }
      .width('100%')
      .padding({ top: this.topSafe })
      .hitTestBehavior(HitTestMode.Transparent);
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pageBg())
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}

@Reusable
@Component
struct NewGroupContactRow {
  @Prop contact: ContactItem;
  @Prop selected: boolean = false;
  @Prop appDark: boolean = false;
  @Prop sidePad: number = 22;
  @Prop preferUsername: boolean = false;

  private rowBgNormal(): string {
    return this.appDark ? '#111615' : '#FFFFFF';
  }

  private rowBgPressed(): string {
    return this.appDark ? '#1B221F' : '#F3F6F4';
  }

  private rowSubtitle(): string {
    const u = (this.contact.username ?? '').trim().replace(/^@/, '');
    if (this.preferUsername && u !== '') {
      return `@${u}`;
    }
    if (this.contact.statusText !== '') {
      return this.contact.statusText;
    }
    return u !== '' ? `@${u}` : '';
  }

  private subtitleIsOnline(): boolean {
    const u = (this.contact.username ?? '').trim();
    if (this.preferUsername && u !== '') {
      return false;
    }
    return this.contact.online;
  }

  @Styles
  rowNormalStyle() {
    .backgroundColor(this.rowBgNormal())
  }

  @Styles
  rowPressedStyle() {
    .backgroundColor(this.rowBgPressed())
  }

  build() {
    Row({ space: 14 }) {
      AvatarView({
        avatarPath: this.contact.avatarPath, initials: this.contact.initials,
        colorSeed: this.contact.id, avatarSize: 48
      });
      Column({ space: 3 }) {
        Text(this.contact.name)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.rowSubtitle() !== '') {
          Text(this.rowSubtitle())
            .fontSize(13)
            .fontColor(this.subtitleIsOnline() ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      Row() {
        if (this.selected) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(13.5)
            .fontColor([Color.White])
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.55, y: 0.55 })));
        }
      }
      .width(23)
      .height(23)
      .borderRadius(11.5)
      .border({
        width: this.selected ? 0 : 1.5,
        color: this.appDark ? '#4B5551' : '#C7CECA'
      })
      .backgroundColor(this.selected ? COLOR_PRIMARY : Color.Transparent)
      .justifyContent(FlexAlign.Center);
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: this.sidePad, right: this.sidePad, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.rowNormalStyle, pressed: this.rowPressedStyle });
  }
}
