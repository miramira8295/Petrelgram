import { showToast } from '../util/toast';
import { collapseFloatingVideo } from '../util/floatingVideoRuntime';
import { installPipFallbackViewer } from './chat/VideoPipRestoreOverlay';
import { installMiniAppOverlayHost } from './web/MiniAppOverlayHost';
import { installInAppBannerHost } from './common/InAppBannerHost';
import {
  acquireBannerQuietReason, setAppAuthReady, setBannerActiveAccountSlot, triggerBannerHardClear
} from '../services/InAppBannerContext';
import { installTelegramTargetPicker } from './common/TelegramTargetPickerSheet';
import { accountRegistry, TdAccountSummary } from '../tdkit/AccountRegistry';
import { notifySlotAction, NOTIFY_DROP, NOTIFY_SWITCH } from '../util/notifySlot';
import { switchAccountWithLiveWindow } from '../util/accountSwitch';
import { common } from '@kit.AbilityKit';
import { str } from '../util/strings';
import { promptAction, router } from '@kit.ArkUI';
import { AuthStage } from '../tdkit/AuthService';
import {
  activeSummaryHasUser, canReturnToPreviousTdAccount, getActiveTdAccountSlot, getAuthService, healActiveSlotIfSignedOut, returnToPreviousTdAccount
} from '../tdkit/Globals';
import { PhoneNumberPage } from './login/PhoneNumberPage';
import { CodePage } from './login/CodePage';
import { PasswordPage } from './login/PasswordPage';
import { RegisterPage } from './login/RegisterPage';
import { loginStageTransition } from './login/LoginUiParts';
import { containerBlur, overlayBackdropBlur, overlayMaterial } from '../util/overlayMaterial';
import { QrLoginPage } from './login/QrLoginPage';
import { MainScreen } from './main/MainScreen';
import { MainScreenPoolHost } from './main/MainScreenPoolHost';
import { globalReusePoolAvailable } from '../util/messageReusePool';
import { handleIncomingLink, normalizeTgScheme, parseOpenMessageLink } from '../util/deepLink';
import {
  COLOR_ON_PRIMARY, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../util/theme';
import { checkHmsConsentPromptEligible, ensureHmsPushRegistered } from '../services/HmsRelayRegistration';
import { KEY_HMS_CONSENT_DISMISSED, KEY_WEBPUSH_ACCEPTED, setBoolean, settingsReady } from '../store/AppSettings';
import { refreshNetworkState } from '../services/NetworkStateService';
import { logChatNavFailure, navigateToChat } from '../util/chatNav';
import { getTdClient } from '../tdkit/Globals';
import { resumeBackgroundCachesOnce } from '../services/BackgroundCache';
import { uploadKeepAlive } from '../services/UploadKeepAlive';
import { DOWNLOAD_CENTER_DEST, KEY_PENDING_DOWNLOAD_CENTER } from '../util/downloadCenterWant';
import { navigateToSetting } from '../util/settingsNav';
import { KEY_ARCHIVE_PANE_OPEN } from '../util/profileNav';
import { closeLeftPane } from '../util/leftPaneState';
import { TdObject } from '../tdkit/TdTypes';
import { logE, logW } from '../util/log';
import { StartupSplash } from './common/StartupSplash';
import { backToAccountTopPadding, indexRootTopPadding, isStartupStage } from '../util/startupStage';
import { ShareTargetSheet } from './share/ShareTargetSheet';
import { dismissAllSheets, pushSheetDismiss } from '../util/sheetDismissStack';
import {
  ShareTargetClaimStatus, clearPendingShareIf, hasPendingShare, notifyShareTargeted,
  peekPendingShare, pendingShareAccountSlot, pendingShareBatchId
} from '../services/ShareInbox';
import { resetShareTargets } from '../services/ShareTargetService';
import { clearRecentOutgoing } from '../util/recentOutgoing';
import { WebProxyCarrierView } from './common/WebProxyCarrierView';
import { parseWebProxyLink } from '../util/webProxyConfig';
import { closeForumDrawer } from '../util/forumDrawerState';
import { forgetAccountStacks, stackOf, TabKind } from '../util/navStacks';
import { SharedPayload, previewOf } from '../util/sharedContent';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../util/adaptiveSheet';

// 冷启动时等连接就绪的上限。超过就照常放行——离线时压着链接不处理更糟。
const DEEP_LINK_CONNECT_WAIT_MS: number = 8000;

@Entry
@Preview
@Component
struct Index {
  @State stage: AuthStage = AuthStage.Init;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @StorageLink('tdSessionEpoch') @Watch('onTdSessionEpoch') tdSessionEpoch: number = 0;
  @StorageLink('tdAccountRegistryEpoch') tdAccountRegistryEpoch: number = 0;
  @StorageLink('tdAccountSwitching') @Watch('onNotifyChat') tdAccountSwitching: boolean = false;
  // Set by EntryAbility when the app is opened via a tg:// deep link. Held here
  // until auth is Ready (routing needs a logged-in session + a live router).
  @StorageLink('pendingDeepLink') @Watch('onDeepLink') pendingDeepLink: string = '';
  // 点击本地通知进入的目标会话（EntryAbility 写入，登录就绪后路由）。
  @StorageLink('pendingNotifyChatId') @Watch('onNotifyChat') pendingNotifyChatId: number = 0;
  // 同一次点击带来的目标消息（EntryAbility 在 chatId 之前写入），>0 时走 jumpTo 定位。
  @StorageLink('pendingNotifyMessageId') pendingNotifyMessageId: number = 0;
  @StorageLink('pendingNotifySlotId') pendingNotifySlotId: string = '';
  // 后台缓存的通知栏点进来：打开「设置 › 下载中心」（util/downloadCenterWant）。
  @StorageLink(KEY_PENDING_DOWNLOAD_CENTER) @Watch('onOpenDownloadCenter') pendingOpenDownloadCenter: number = 0;
  @StorageLink('pendingShareEpoch') @Watch('onShare') pendingShareEpoch: number = 0;
  @StorageLink('pendingShareChatId') pendingShareChatId: number = 0;
  @StorageLink('pendingShareAutoSend') pendingShareAutoSend: boolean = false;
  @StorageLink('pendingShareBatchId') pendingShareBatchId: number = 0;
  @StorageLink('pendingShareAccountSlot') pendingShareAccountSlot: string = '';
  @StorageLink('pendingShareCapacityChatId') pendingShareCapacityChatId: number = 0;
  @StorageLink('shareReadFailureEpoch') @Watch('onShareReadFailure') shareReadFailureEpoch: number = 0;
  @State private showShareReadFailureBanner: boolean = false;
  private shareReadFailureTimer: number = -1;
  @State @Watch('onShareSheetChanged') private showShareSheet: boolean = false;
  @State private shareSheetSuspended: boolean = false;
  @State private shareInitialCapacityChatId: number = 0;
  @State private shareCapacityNonce: number = 0;
  private shareSheetOff: (() => void) | null = null;
  private releaseShareBannerQuiet: (() => void) | null = null;
  private shareSheetBackHandler: (() => boolean) | null = null;
  private shareSheetPayload: SharedPayload | null = null;
  private shareSheetBatchId: number = 0;
  // 本进程里到达过 Ready。分享名单的清理要靠它区分"换账号"和"刚开机"。
  private hadReadySession: boolean = false;
  private switchingForNotice: boolean = false;
  private offAuth: (() => void) | null = null;
  // 深链要等的是**连接**就绪，不是登录就绪。见 consumeDeepLink 的说明。
  private offConn: (() => void) | null = null;
  private connReady: boolean = false;
  private deepLinkTimer: number = -1;
  @State private hmsConsentShown: boolean = false;
  @State private hmsConsentBusy: boolean = false;
  private hmsPromptChecked: boolean = false;
  private hmsConsentTimer: number = -1;

  aboutToAppear(): void {
    installPipFallbackViewer();
    installMiniAppOverlayHost();
    installInAppBannerHost();
    installTelegramTargetPicker();
    this.bindAuthService();
    this.offConn = getTdClient().onUpdate('updateConnectionState', (u: TdObject): void => {
      const st: TdObject | undefined = u['state'] as TdObject | undefined;
      const name: string = st !== undefined ? ((st['@type'] as string | undefined) ?? '') : '';
      // Updating 也算连上了：那时已经能发请求，只是还在补历史。
      this.connReady = name === 'connectionStateReady' || name === 'connectionStateUpdating';
      if (this.connReady) {
        this.consumeDeepLink();
      }
    });
  }

  aboutToDisappear(): void {
    if (this.offConn !== null) {
      this.offConn();
      this.offConn = null;
    }
    if (this.deepLinkTimer !== -1) {
      clearTimeout(this.deepLinkTimer);
      this.deepLinkTimer = -1;
    }
    if (this.shareReadFailureTimer !== -1) {
      clearTimeout(this.shareReadFailureTimer);
      this.shareReadFailureTimer = -1;
    }
    if (this.hmsConsentTimer !== -1) {
      clearTimeout(this.hmsConsentTimer);
      this.hmsConsentTimer = -1;
    }
    if (this.offAuth !== null) {
      this.offAuth();
      this.offAuth = null;
    }
    this.releaseShareBannerQuiet?.();
    this.releaseShareBannerQuiet = null;
  }

  private onTdSessionEpoch(): void {
    triggerBannerHardClear();
    setBannerActiveAccountSlot(getActiveTdAccountSlot());
    forgetAccountStacks();
    this.bindAuthService();
    // Account switching replaces the TDLib client while the Ability can stay in
    // foreground. Republish the current bearer to the new client immediately.
    refreshNetworkState(true);
    // 换账号 = 换了一整套会话 id。分享目标名单和"最近主动聊过"都是上一个
    // 账号的，留着会把陌生人的名字显示在分享面板里（快照还落在磁盘上，
    // 连没登录都能被读到）。
    //
    // **只在本进程真的登录过之后才清**：冷启动时这个 epoch 也会跳一次，
    // 那时候清等于每次开机都把攒好的名单丢掉，用户不打开应用就永远没有推荐。
    if (this.hadReadySession) {
      this.hadReadySession = false;
      this.dismissShareSheet();
      this.pendingShareEpoch = 0;
      this.pendingShareChatId = 0;
      this.pendingShareAutoSend = false;
      this.pendingShareBatchId = 0;
      this.pendingShareAccountSlot = '';
      this.pendingShareCapacityChatId = 0;
      resetShareTargets();
      clearRecentOutgoing();
    }
  }

  private bindAuthService(): void {
    if (this.offAuth !== null) {
      this.offAuth();
      this.offAuth = null;
    }
    this.stage = AuthStage.Init;
    this.offAuth = getAuthService().onStageChange((s: AuthStage): void => {
      this.stage = s;
      // 停在登录页却写着已登录 = 活跃槽和 TDLib 对不上，自动切回去（见方法说明）。
      this.healSignedOutSlotIfNeeded();
      // A link that arrived (or waited) through cold start / login flow.
      this.consumeDeepLink();
      this.consumeNotifyChat();
      this.consumeShare();
      this.consumeDownloadCenter();
      if (s === AuthStage.Ready) {
        this.hadReadySession = true;
        setBannerActiveAccountSlot(getActiveTdAccountSlot());
        setAppAuthReady(true);
        // 续上上次没缓存完的后台缓存（services/BackgroundCache，每个进程只跑一次），并绑定活跃上传后台保活。
        const hostCtx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        resumeBackgroundCachesOnce(hostCtx);
        uploadKeepAlive.bind(hostCtx, getTdClient());
        this.scheduleHmsConsentCheck();
      } else if (s === AuthStage.LoggedOut) {
        setAppAuthReady(false);
        // 真退登：无条件抹掉磁盘上的名单并收起系统分享抽屉，避免浮在登录页之上。
        this.hadReadySession = false;
        this.dismissShareSheet();
        this.pendingShareEpoch = 0;
        this.pendingShareChatId = 0;
        this.pendingShareAutoSend = false;
        this.pendingShareBatchId = 0;
        this.pendingShareAccountSlot = '';
        this.pendingShareCapacityChatId = 0;
        resetShareTargets(true);
        clearRecentOutgoing();
      }
    });
  }

  // Fires when a deep link arrives while the app is already running.
  private onDeepLink(): void {
    this.consumeDeepLink();
  }

  private onNotifyChat(): void {
    this.consumeNotifyChat();
  }

  private onOpenDownloadCenter(): void {
    this.consumeDownloadCenter();
  }

  private consumeDownloadCenter(): void {
    if (this.stage !== AuthStage.Ready || this.pendingOpenDownloadCenter === 0) {
      return;
    }
    this.pendingOpenDownloadCenter = 0;
    navigateToSetting(DOWNLOAD_CENTER_DEST);
  }

  private onShare(): void {
    this.consumeShare();
  }

  private onShareReadFailure(): void {
    if (this.shareReadFailureEpoch === 0) { return; }
    this.showShareReadFailureBanner = true;
    if (this.shareReadFailureTimer !== -1) {
      clearTimeout(this.shareReadFailureTimer);
    }
    this.shareReadFailureTimer = setTimeout((): void => {
      this.shareReadFailureTimer = -1;
      this.showShareReadFailureBanner = false;
    }, 4500);
  }

  // 「分享到…」选择器也要进「返回键该关谁」那张表。
  //
  // 【为什么只挂在 Index.onBackPress 上不够】那是最外面的兜底。会话页的
  // HdsNavDestination 自己接管了返回键（ChatPage.handleBackPressed），它不认识
  // 这个面板就返回 false，框架直接把会话出栈，选择器留在原地——用户 2026-10-30：
  // 「分享弹窗不会响应返回事件」。登记之后，那个 handler 的第一句
  // dismissTopSheet() 就会先关它。
  //
  // 登记/注销都挂在 showShareSheet 这一个状态上：不管是 ✕、点抽屉外面、
  // 还是返回键关的，最后都会走回这里，不会留下一条指向已关面板的登记
  // （那会让下一次返回键"按了没反应"）。
  private dismissShareSheet(): void {
    const payload: SharedPayload | null = this.shareSheetPayload;
    const batchId: number = this.shareSheetBatchId;
    this.shareSheetPayload = null;
    this.shareSheetBatchId = 0;
    this.shareSheetSuspended = false;
    this.shareInitialCapacityChatId = 0;
    this.showShareSheet = false;
    if (payload !== null) {
      clearPendingShareIf(payload, batchId);
    }
  }

  private registerShareSheetDismiss(): void {
    if (!this.showShareSheet || this.shareSheetSuspended || this.shareSheetOff !== null) {
      return;
    }
    this.shareSheetOff = pushSheetDismiss((): void => {
      // dismissTopSheet 触发回调前已先移除本条目；若内部子页/搜索消费了本次返回且抽屉仍可见，
      // 必须立即重新登记，保证下一次从 ChatPage 返回仍由抽屉接收而非误退底层会话页。
      this.shareSheetOff = null;
      if (this.shareSheetBackHandler !== null && this.shareSheetBackHandler()) {
        if (this.showShareSheet && !this.shareSheetSuspended) {
          this.registerShareSheetDismiss();
        }
        return;
      }
      this.dismissShareSheet();
    });
  }

  private detachShareSheetDismiss(): void {
    if (this.shareSheetOff !== null) {
      this.shareSheetOff();
      this.shareSheetOff = null;
    }
  }

  private onShareSheetChanged(): void {
    if (this.showShareSheet && !this.shareSheetSuspended) {
      if (this.releaseShareBannerQuiet === null) {
        this.releaseShareBannerQuiet = acquireBannerQuietReason('share');
      }
      this.registerShareSheetDismiss();
      return;
    }
    this.releaseShareBannerQuiet?.();
    this.releaseShareBannerQuiet = null;
    this.detachShareSheetDismiss();
    if (!this.showShareSheet) {
      this.shareSheetBackHandler = null;
    }
  }

  private consumeShare(): void {
    if (this.stage !== AuthStage.Ready || this.tdAccountSwitching || this.pendingShareEpoch === 0) {
      return;
    }
    if (!hasPendingShare()) {
      // 载荷解析失败（文件读不了、格式不认）。标志清掉，什么都不做。
      this.pendingShareEpoch = 0;
      this.pendingShareChatId = 0;
      this.pendingShareAutoSend = false;
      this.pendingShareBatchId = 0;
      this.pendingShareAccountSlot = '';
      this.pendingShareCapacityChatId = 0;
      return;
    }
    this.pendingShareEpoch = 0;
    const batchId: number = this.pendingShareBatchId;
    const accountSlot: string = this.pendingShareAccountSlot;
    const capacityChatId: number = this.pendingShareCapacityChatId;
    let chatId: number = this.pendingShareChatId;
    let autoSend: boolean = this.pendingShareAutoSend;
    this.pendingShareChatId = 0;
    this.pendingShareAutoSend = false;
    this.pendingShareBatchId = 0;
    this.pendingShareAccountSlot = '';
    this.pendingShareCapacityChatId = 0;

    const liveBatchId: number = pendingShareBatchId();
    if (batchId > 0 && liveBatchId > 0 && batchId !== liveBatchId) {
      return;
    }
    const currentSlot: string = getActiveTdAccountSlot();
    const inboxSlot: string = pendingShareAccountSlot();
    const expectedSlot: string = accountSlot !== '' ? accountSlot : inboxSlot;
    if (expectedSlot !== '' && currentSlot !== '' && expectedSlot !== currentSlot) {
      // 账号变化时停止旧的自动提交，落回选人页让用户重新确认。
      chatId = 0;
      autoSend = false;
    }

    // 先把其他已经开着的 bindSheet 收掉，但不要把分享抽屉自己的返回回调误当作其他弹层弹掉。
    this.detachShareSheetDismiss();
    dismissAllSheets();

    if (chatId !== 0) {
      this.openShareTarget(chatId, autoSend, liveBatchId, currentSlot);
      return;
    }
    this.shareSheetSuspended = false;
    this.shareSheetPayload = peekPendingShare();
    this.shareSheetBatchId = liveBatchId;
    if (capacityChatId !== 0) {
      this.shareInitialCapacityChatId = capacityChatId;
      this.shareCapacityNonce++;
    } else {
      this.shareInitialCapacityChatId = 0;
    }
    this.showShareSheet = true;
    this.registerShareSheetDismiss();
  }

  // 进目标会话。载荷留在 ShareInbox 里，由 ChatPage 在应用路由参数时取走
  // （见 util/shareStaging）——不走路由参数是因为里面有一串路径和长文本，
  // 而路由参数会被序列化进导航栈。
  private openShareTarget(
    chatId: number, autoSend: boolean = false,
    batchId: number = pendingShareBatchId(),
    accountSlot: string = getActiveTdAccountSlot()
  ): void {
    // 先广播并同步携带 autoSend/batchId/accountSlot：目标会话已在栈顶时绝不复用上一次残留模式；
    // 若目标会话正在编辑旧消息，保持选择器打开并给出明确提示，不打断原编辑。
    const claim: ShareTargetClaimStatus = notifyShareTargeted(chatId, autoSend, batchId, accountSlot);
    if (claim === 'editing') {
      showToast($r('app.string.ss_target_editing_message'), 2600);
      return;
    }
    this.shareSheetPayload = null;
    this.shareSheetBatchId = 0;
    this.shareSheetSuspended = false;
    this.shareInitialCapacityChatId = 0;
    this.showShareSheet = false;
    const params: Record<string, Object> = {
      'chatId': chatId,
      'sharePending': true,
      'shareAutoSend': autoSend,
      'shareBatchId': batchId,
      'shareAccountSlot': accountSlot
    };
    navigateToChat(params).catch(logChatNavFailure);
  }

  // 「查看/核对」与「结束本批」分离：挂起分享结果页而非销毁，核对完可一键返回继续处理其他失败项。
  private openChatToInspectShare(chatId: number): void {
    if (chatId === 0) { return; }
    this.shareSheetSuspended = true;
    this.detachShareSheetDismiss();
    navigateToChat({ 'chatId': chatId }).catch(logChatNavFailure);
  }

  private resumeSuspendedShareSheet(): void {
    if (!this.showShareSheet || !this.shareSheetSuspended) { return; }
    this.shareSheetSuspended = false;
    this.registerShareSheetDismiss();
  }

  private sharePreview(): string {
    const payload: SharedPayload | null = peekPendingShare();
    return payload === null ? '' : previewOf(payload);
  }

  private consumeNotifyChat(): void {
    if (this.stage !== AuthStage.Ready || this.tdAccountSwitching || this.switchingForNotice || this.pendingNotifyChatId === 0) {
      return;
    }
    const chatId: number = this.pendingNotifyChatId;
    const messageId: number = this.pendingNotifyMessageId;
    const slotId: string = this.pendingNotifySlotId;
    // 这条通知属于哪个账号（util/notifySlot）。切过账号之后再点旧通知，不能把
    // 那个 chatId 丢给当前账号——它在别的库里是另一个会话，或者根本不存在。
    const known: string[] = accountRegistry.all()
      .map((a: TdAccountSummary): string => a.slotId);
    const action: string = notifySlotAction(slotId, accountRegistry.activeSlotId(), known);
    if (action === NOTIFY_DROP) {
      this.clearNotifyTarget();
      logW(`[Notify] dropped: slot ${slotId} is gone (chat ${chatId})`);
      return;
    }
    if (action === NOTIFY_SWITCH) {
      // Keep the intent in storage while the new account and its UI come up.
      // A second tap replaces it and is consumed on the next pass.
      this.switchingForNotice = true;
      logW(`[Notify] switching to slot ${slotId} before opening chat ${chatId}`);
      switchAccountWithLiveWindow(slotId).catch((e: Error): void => {
        if (this.pendingNotifySlotId === slotId && this.pendingNotifyChatId === chatId &&
          this.pendingNotifyMessageId === messageId) { this.clearNotifyTarget(); }
        logE(`[Notify] account switch failed: ${e.message}`);
      }).finally((): void => {
        this.switchingForNotice = false;
        this.consumeNotifyChat();
      });
      return;
    }
    this.clearNotifyTarget();
    const params: Record<string, Object> = { 'chatId': chatId };
    if (messageId > 0) {
      params['jumpTo'] = messageId;
    }
    navigateToChat(params).catch(logChatNavFailure);
  }

  private clearNotifyTarget(): void {
    this.pendingNotifyChatId = 0;
    this.pendingNotifyMessageId = 0;
    this.pendingNotifySlotId = '';
  }

  // 路由待处理的深链。条件是**登录就绪 + 连接就绪**，两个都要。
  //
  // 只等 AuthStage.Ready 是不够的：那对应 TDLib 的 authorizationStateReady，
  // 意思是"你已登录"——它从本地库读出登录态就立刻发出来，比真正连上服务器早
  // 得多，走代理时差得更远。而 t.me/<用户名> 这类链接的解析（searchPublicChat）
  // 必须走一次实时往返，连接没建好就会失败，最后弹一句"无法识别该链接"。
  // 用户看到的现象正是：同一个链接应用内点能跳，从浏览器冷启动进来就说不认识。
  //
  // 兜底超时：真的离线时也不能把链接一直压着不处理，到点照常放行，让它走正常
  // 的失败路径给出提示。
  private consumeDeepLink(): void {
    if (this.stage !== AuthStage.Ready || this.pendingDeepLink === '') {
      return;
    }
    // WEB 代理链接与远程推送带来的 tg://openmessage 都是纯本地路由，不需要网络解析。
    // 原来 openmessage 也要等「连接就绪」（弱网/代理未就绪时最多卡 8 秒），点推送冷启动
    // 迟迟不进会话；放行后登录就绪即刻跳转。
    const localOnly: boolean = parseWebProxyLink(this.pendingDeepLink) !== null ||
      parseOpenMessageLink(normalizeTgScheme(this.pendingDeepLink.trim())) !== null;
    if (!this.connReady && !localOnly) {
      if (this.deepLinkTimer === -1) {
        this.deepLinkTimer = setTimeout((): void => {
          this.deepLinkTimer = -1;
          this.connReady = true; // 等够了就按"能发请求"处理，失败自有提示
          this.consumeDeepLink();
        }, DEEP_LINK_CONNECT_WAIT_MS);
      }
      return;
    }
    if (this.deepLinkTimer !== -1) {
      clearTimeout(this.deepLinkTimer);
      this.deepLinkTimer = -1;
    }
    if (this.shareReadFailureTimer !== -1) {
      clearTimeout(this.shareReadFailureTimer);
      this.shareReadFailureTimer = -1;
    }
    if (this.hmsConsentTimer !== -1) {
      clearTimeout(this.hmsConsentTimer);
      this.hmsConsentTimer = -1;
    }
    const uri = this.pendingDeepLink;
    this.pendingDeepLink = '';
    handleIncomingLink(this.getUIContext().getHostContext() as common.UIAbilityContext, uri);
  }

  // 登录/加账号阶段，只要注册表里还有别的登录过的槽，就给一个回去的出口。
  // 原来只认「当前槽是 pendingLogin 且记着来路」，漏掉了清理重复登录失败留下的
  // 那种状态，用户被锁在登录页（真机事故，见 Globals.healActiveSlotIfSignedOut）。
  private isAddingAccount(): boolean {
    return this.stage !== AuthStage.Ready && canReturnToPreviousTdAccount();
  }

  // 停在登录页、而活跃槽的摘要里还写着用户身份：两边对不上，自动切回去。
  // 一次会话只尝试一次，失败就把出口留给上面那个按钮。
  private healedSignedOutSlot: boolean = false;

  private healSignedOutSlotIfNeeded(): void {
    if (this.healedSignedOutSlot || this.tdAccountSwitching) {
      return;
    }
    if (this.stage !== AuthStage.WaitPhone && this.stage !== AuthStage.LoggedOut) {
      return;
    }
    if (!activeSummaryHasUser()) {
      return;
    }
    this.healedSignedOutSlot = true;
    if (healActiveSlotIfSignedOut()) {
      showToast(str('ar_recovered_account'), 1800);
    }
  }

  private returnToOriginalAccount(): void {
    if (this.tdAccountSwitching || !this.isAddingAccount()) { return; }
    returnToPreviousTdAccount().catch((caught: Error): void => {
      logE(`Index.returnToOriginalAccount failed: ${caught.message}`);
      showToast(str('ar_back_to_account_failed'), 1800);
    });
  }

  onBackPress(): boolean {
    if (collapseFloatingVideo()) { return true; }
    // 分享选择器开着时先吃掉返回键。它是画在 Index 这一层的浮层，不在
    // Navigation 的栈里——不拦的话返回键会去弹 Navigation 的目的地，
    // 抽屉留在原地不动（用户实测"不受返回键控制"）。
    if (this.showShareSheet && !this.shareSheetSuspended && this.shareSheetBackHandler) {
      if (this.shareSheetBackHandler()) {
        return true;
      }
    }
    if (this.showShareSheet && !this.shareSheetSuspended) {
      this.dismissShareSheet();
      return true;
    }
    if (this.showShareReadFailureBanner) {
      this.showShareReadFailureBanner = false;
      return true;
    }
    if (this.isAddingAccount()) {
      this.returnToOriginalAccount();
      return true;
    }
    if (this.stage !== AuthStage.Ready) {
      return false;
    }
    // Navigation 未消费、落到根页面的返回事件，先退出当前页签的目的页。
    // 不切页签、不关闭归档或文件夹；一次事件只弹一层。
    const tab: number = AppStorage.get<number>('mainTabIndex') ?? 0;
    const kind: TabKind = tab === 1 ? 'contacts' : tab === 2 ? 'settings' : tab === 3 ? 'profile' : 'chat';
    const currentStack = stackOf(kind);
    if (currentStack !== undefined && currentStack.size() > 0) {
      currentStack.pop(true);
      return true;
    }
    // 主屏返回键两级递退：设置/联系人/个人资料 → 聊天页签；聊天页签在别的
    // 文件夹 → 先回"所有"；都在原位了就放行，应用直接退到后台。
    //
    // 2026-10-30：原来还有第三级「两秒内再按一次才退出」（issue #71/#48 的防误触）。
    // 用户要求去掉——回到原位后按一下就该走，不要停在这儿弹提示。
    if (tab !== 0) {
      AppStorage.setOrCreate<number>('mainTabIndex', 0);
      return true;
    }
    if (closeForumDrawer()) {
      return true;
    }
    // 左栏三视图（资料/联系人/设置）是页内态、不在 Navigation 栈里，所以必须
    // 先于归档与文件夹处理；一次返回只收一层（左栏视图 → 归档 → 文件夹 → 退后台）。
    if (closeLeftPane()) {
      return true;
    }
    if (AppStorage.get<boolean>(KEY_ARCHIVE_PANE_OPEN)) {
      AppStorage.setOrCreate<boolean>(KEY_ARCHIVE_PANE_OPEN, false);
      return true;
    }
    const folder: number = AppStorage.get<number>('chatFolderIndex') ?? 0;
    if (folder !== 0) {
      AppStorage.setOrCreate<number>('chatFolderIndex', 0);
      return true;
    }
    return false;
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        if (isStartupStage(this.stage, this.tdAccountSwitching)) {
          // 系统启动窗刚消失、TDLib 还没就绪的那一帧。它照抄系统启动窗，为的就是
          // 让这一次交接看不出来——详见 StartupSplash。
          StartupSplash()
        } else if (this.tdAccountSwitching) {
          LoadingProgress().width(48).height(48)
        } else if (this.stage === AuthStage.WaitPhone) {
          PhoneNumberPage()
            .transition(loginStageTransition(false))
        } else if (this.stage === AuthStage.WaitQrCode) {
          QrLoginPage()
            .transition(loginStageTransition(true))
        } else if (this.stage === AuthStage.WaitCode) {
          CodePage()
            .transition(loginStageTransition(true))
        } else if (this.stage === AuthStage.WaitPassword) {
          PasswordPage()
            .transition(loginStageTransition(true))
        } else if (this.stage === AuthStage.WaitRegistration) {
          RegisterPage()
            .transition(loginStageTransition(true))
        } else if (this.stage === AuthStage.Ready) {
          if (globalReusePoolAvailable()) {
            MainScreenPoolHost()
          } else {
            MainScreen()
          }
        } else {
          // LoggedOut 与其余情况都回到手机号登录页。上面那条 isStartupStage
          // 已经把"还没有界面可画"的阶段挑走了，走到这里的一定是有界面的。
          PhoneNumberPage()
            .transition(loginStageTransition(false))
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center);

      if (this.showShareSheet) {
        ShareTargetSheet({
          preview: this.sharePreview(),
          initialCapacityChatId: this.shareInitialCapacityChatId,
          capacityTriggerNonce: this.shareCapacityNonce,
          onPick: (chatId: number): void => this.openShareTarget(chatId),
          onCancel: (): void => { this.dismissShareSheet(); },
          onOpenChatToCheck: (chatId: number): void => { this.openChatToInspectShare(chatId); },
          onRegisterBackHandler: (handler: (() => boolean) | null): void => {
            this.shareSheetBackHandler = handler;
          }
        })
          .visibility(this.shareSheetSuspended ? Visibility.None : Visibility.Visible)
          .hitTestBehavior(this.shareSheetSuspended ? HitTestMode.None : HitTestMode.Default)
      }

      if (this.showShareSheet && this.shareSheetSuspended) {
        Column() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(15).fontColor([COLOR_ON_PRIMARY]);
            Text($r('app.string.ss_return_to_results'))
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_ON_PRIMARY);
          }
          .height(44).padding({ left: 16, right: 18 }).borderRadius(22)
          .backgroundColor(COLOR_PRIMARY)
          .shadow({ radius: 12, color: '#38000000', offsetX: 0, offsetY: 4 })
          .accessibilityText($r('app.string.ss_return_to_results'))
          .onClick((): void => { this.resumeSuspendedShareSheet(); });
        }
        .width('100%')
        .padding({ top: this.topSafe + 54 })
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent);
      }

      if (this.showShareReadFailureBanner) {
        Column() {
          Column({ space: 4 }) {
            Text($r('app.string.share_failed'))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White);
            Text($r('app.string.ss_read_failed_recovery_body'))
              .fontSize(13).fontColor('#D6E0DC');
          }
          .width('calc(100% - 24vp)')
          .constraintSize({ maxWidth: 460 })
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .borderRadius(16)
          .backgroundColor('#EB1B2623')
          .alignItems(HorizontalAlign.Start)
          .shadow({ radius: 14, color: '#38000000', offsetX: 0, offsetY: 6 })
          .onClick((): void => { this.showShareReadFailureBanner = false; });
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .padding({ bottom: 20 })
        .hitTestBehavior(HitTestMode.Transparent);
      }

      if (this.isAddingAccount() && !this.tdAccountSwitching) {
        Row() {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(17).fontColor([COLOR_TEXT_PRIMARY]);
            Text($r('app.string.ar_back_to_account'))
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '100%' });
          }
          .height(40)
          .constraintSize({ minWidth: 44, minHeight: 40, maxWidth: 'calc(100% - 88vp)' })
          .padding({ left: 10, right: 14 })
          .borderRadius(20)
          .backgroundColor($r('app.color.login_pill_bg'))
          .backdropBlur(overlayBackdropBlur('bar') > 0 ? 12 : 0)
          .border({ width: 0.8, color: $r('app.color.login_pill_border') })
          .shadow({ radius: 10, color: '#10000000', offsetY: 2 });
        }
        .constraintSize({ minWidth: 44, minHeight: 44 })
        .padding({
          left: 16,
          top: backToAccountTopPadding(this.stage, this.tdAccountSwitching, this.topSafe),
          bottom: 2
        })
        .alignItems(VerticalAlign.Center)
        .accessibilityText($r('app.string.ar_back_to_account'))
        .onClick((): void => this.returnToOriginalAccount());
      }

      // WEB 代理（tproxy）的隐藏载体页：只有启用 WEB 代理时才会有地址，平时不加载。
      WebProxyCarrierView()
    }
    .width('100%')
    .height('100%')
    // ChatListPage does its own full-screen top inset; pad only the login stages.
    // 启动图也不能留这段：它要顶到屏幕最上沿才能和系统启动窗对齐，下移一个状态栏
    // 高度就会先错位一下再跳回来——正是这一版要消掉的那种割裂。
    .padding({
      top: indexRootTopPadding(this.stage, this.tdAccountSwitching, this.topSafe)
    })
    .bindSheet($$this.hmsConsentShown, this.hmsConsentSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      backgroundColor: COLOR_SURFACE,
      blurStyle: containerBlur('dialog'),
      systemMaterial: overlayMaterial('dialog'),
      onWillDismiss: (action: DismissSheetAction): void => {
        if (this.hmsConsentBusy) { return; }
        setBoolean(KEY_HMS_CONSENT_DISMISSED, true);
        action.dismiss();
      }
    })
  }

  private scheduleHmsConsentCheck(): void {
    if (this.hmsPromptChecked) {
      return;
    }
    this.hmsPromptChecked = true;
    if (this.hmsConsentTimer !== -1) {
      clearTimeout(this.hmsConsentTimer);
    }
    // 延后 900ms 等待首屏启动转场落定，避免在登录/启动画面上抢弹。
    this.hmsConsentTimer = setTimeout((): void => {
      this.hmsConsentTimer = -1;
      if (this.stage !== AuthStage.Ready || this.showShareSheet) {
        return;
      }
      settingsReady().then((): Promise<boolean> => checkHmsConsentPromptEligible())
        .then((eligible: boolean): void => {
          if (!eligible || this.stage !== AuthStage.Ready || this.showShareSheet) {
            return;
          }
          this.hmsConsentShown = true;
        }).catch((e: Object): void => {
          logW(`[HMS] consent prompt check threw: ${JSON.stringify(e)}`);
        });
    }, 900);
  }

  private dismissHmsConsent(): void {
    if (this.hmsConsentBusy) {
      return;
    }
    setBoolean(KEY_HMS_CONSENT_DISMISSED, true);
    this.hmsConsentShown = false;
  }

  private acceptHmsConsent(): void {
    if (this.hmsConsentBusy) {
      return;
    }
    this.hmsConsentBusy = true;
    setBoolean(KEY_WEBPUSH_ACCEPTED, true);
    setBoolean(KEY_HMS_CONSENT_DISMISSED, true);
    ensureHmsPushRegistered(getTdClient(), true).then((ok: boolean): void => {
      this.hmsConsentBusy = false;
      this.hmsConsentShown = false;
      showToast(ok ? str('hms_push_enabled_toast') : str('hms_push_enable_failed'), 2400);
    }).catch((): void => {
      this.hmsConsentBusy = false;
      this.hmsConsentShown = false;
      showToast(str('hms_push_enable_failed'), 2400);
    });
  }

  @Builder
  private hmsConsentSheet() {
    Column({ space: 14 }) {
      Text($r('app.string.hms_consent_title'))
        .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.hms_consent_body'))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).lineHeight(20);
      Row({ space: 10 }) {
        Button($r('app.string.hms_consent_later'))
          .fontSize(15).layoutWeight(1).height(44)
          .backgroundColor(COLOR_PAGE_BG).fontColor(COLOR_TEXT_PRIMARY)
          .enabled(!this.hmsConsentBusy)
          .onClick((): void => { this.dismissHmsConsent(); });
        Button(this.hmsConsentBusy ? $r('app.string.processing') : $r('app.string.hms_consent_accept'))
          .fontSize(15).layoutWeight(1).height(44)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .enabled(!this.hmsConsentBusy)
          .onClick((): void => { this.acceptHmsConsent(); });
      }.width('100%').margin({ top: 4 });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 24 })
    .alignItems(HorizontalAlign.Start);
  }
}
