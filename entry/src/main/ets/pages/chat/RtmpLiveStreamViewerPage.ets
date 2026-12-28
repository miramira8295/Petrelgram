import { PiPWindow, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { acquireBannerQuietReason } from '../../services/InAppBannerContext';
import { systemPipManager } from '../../services/SystemPipManager';
import { shouldBindLivePageSurface } from '../../util/systemPipPolicy';
import { LiveStreamStore } from '../../store/LiveStreamStore';
import {
  GroupCallMessageEntry, GroupCallMessageStore
} from '../../store/GroupCallMessageStore';
import { MessageEntry } from '../../store/MessageEntry';
import { MessageStore } from '../../store/MessageStore';
import {
  GroupCallStreamInfo, LiveStreamState, VideoChatRtmpUrl, emptyLiveStreamState
} from '../../tdkit/GroupCallTypes';
import { getChatStore, getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import {
  endGroupCall, getGroupCall, getVideoChatInviteLink, getVideoChatRtmpUrl,
  leaveGroupCall, replaceVideoChatRtmpUrl, setVideoChatTitle,
  toggleGroupCallAreMessagesAllowed
} from '../../tdkit/GroupCallApi';
import { groupCallGone } from '../../util/liveCallState';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import { TgcallsGroupSession, TgcallsJoinResult } from '../../services/TgcallsGroupSession';
import { liveStreamBackgroundTask } from '../../services/LiveStreamBackgroundTask';
import { setLiveStreamFullscreen, setLiveStreamKeepScreenOn } from './LiveViewerUi';
import {
  FloatingLiveDescriptor, FloatingLiveSessionHandoff, floatingLiveWindow
} from './LiveFloatingWindow';
import {
  KEY_POWER_CALL_ANIMATIONS, powerAnimationDuration
} from '../../store/AppSettings';
import {
  LIVE_PHASE_AUDIO, LIVE_PHASE_NONE, LIVE_PHASE_RECOVERING, LIVE_PHASE_WAITING,
  LiveViewerHeaderPresentation, liveViewerHeaderPresentation
} from '../../util/liveViewerHeaderPresentation';
import {
  LiveViewerMediaPresentation, liveViewerMediaPresentation
} from '../../util/liveViewerMediaPresentation';
import {
  LiveInteractionEntry, LiveInteractionPresentation, isSupportedLiveChannelMessage,
  liveInteractionLooksLikeEmojiOnly, liveInteractionPresentation, mergeLiveInteractions,
  sameLiveInteraction
} from '../../util/liveInteractionPresentation';
import { LiveInteractionBubble } from './LiveInteractionBubble';
import {
  LV_MEDIA_INSET, LV_MEDIA_RADIUS, LV_VIDEO_HUD_BG, LV_VIDEO_PILL_BG, LV_VIDEO_PILL_BORDER,
  LiveAudioStage, LiveConfirmSheetBody, LivePulseDot, LiveRoomSettingsSheetBody,
  LiveRtmpUrlSheetBody, LiveSheetHeader, LiveStateOverlay, LiveViewerHeader,
  copyTextToClipboard, lvAccent, lvAccentWash, lvHairline, lvLiveDotRed, lvOrange,
  lvPageBg, lvPeach, lvRed, lvRose, lvSheetBg, lvSurfaceBg, lvTextPrimary,
  lvTextSecondary, syncLiveStatusBar
} from './LiveV8Shared';
import { openWebUrl } from '../../util/webBrowserNav';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { KEY_APP_DARK } from '../../util/theme';
import { showToast } from '../../util/toast';
import { logE, logI } from '../../util/log';

const STREAM_RECONNECT_GRACE_MS: number = 8000;
const STREAM_STALL_MS: number = 15000;
const HEALTH_INTERVAL_MS: number = 4000;
const GROUP_CALL_POLL_MS: number = 15000;
const MAX_INTERACTIONS: number = 100;

function interactionKey(message: LiveInteractionEntry): string {
  return `${message.key}:${message.revision}`;
}
const QUICK_REACTIONS: string[] = ['❤️', '🔥', '👏', '👍'];

interface RtmpSurfaceBinding {
  surfaceId: string;
  width: number;
  height: number;
}

function isQuickReaction(text: string): boolean {
  return QUICK_REACTIONS.indexOf(text.trim()) >= 0;
}

function uniqueVideoChannelIds(streams: GroupCallStreamInfo[]): number[] {
  const seen: Set<number> = new Set();
  const result: number[] = [];
  for (const stream of streams) {
    if (stream.channelId !== 0 && !seen.has(stream.channelId)) {
      seen.add(stream.channelId);
      result.push(stream.channelId);
    }
  }
  return result;
}

function groupCallInteraction(message: GroupCallMessageEntry, arrivalOrder: number): LiveInteractionEntry {
  return {
    key: `call:${message.id}`,
    revision: `${message.revision}:${message.senderName}:${message.senderAvatarPath}`,
    source: 'call',
    id: message.id,
    senderKey: message.senderKey,
    senderName: message.senderName,
    senderInitials: message.senderInitials,
    senderAvatarPath: message.senderAvatarPath,
    colorSeed: message.colorSeed,
    date: message.date,
    text: message.text,
    photoPath: '',
    emojiOnly: isQuickReaction(message.text) || liveInteractionLooksLikeEmojiOnly(message.text),
    isFromOwner: message.isFromOwner,
    sendState: 'none',
    arrivalOrder
  };
}

function chatInteraction(
  message: MessageEntry, chatId: number, arrivalOrder: number
): LiveInteractionEntry | null {
  if (!isSupportedLiveChannelMessage(message.contentType, message.isAnimation)) { return null; }
  const name = message.senderName !== '' ? message.senderName : (message.isOutgoing ? str('lv_me') : str('gn_channel'));
  let text = message.text.trim() !== '' ? message.text : message.placeholderLabel;
  if (text === '' && message.contentType === 'sticker') { text = str('sticker_tab'); }
  if (text === '' && message.contentType === 'video' && message.isAnimation) { text = 'GIF'; }
  const emojiOnly = isQuickReaction(text) || liveInteractionLooksLikeEmojiOnly(text);
  let photoPath = emojiOnly ? '' : message.photoPath;
  if (photoPath === '' && message.contentType === 'sticker' && message.stickerFormat === 'webp') {
    photoPath = message.stickerPath;
  }
  const senderKey = message.senderIsUser
    ? `messageSenderUser:${message.senderId}` : `messageSenderChat:${message.senderId}`;
  return {
    key: `chat:${message.id}`,
    revision: `${message.sendState}:${name}:${message.senderAvatarPath}:${photoPath}:${text}`,
    source: 'chat',
    id: message.id,
    senderKey,
    senderName: name,
    senderInitials: name !== '' ? name.substring(0, 1).toUpperCase() : '?',
    senderAvatarPath: message.senderAvatarPath,
    colorSeed: message.senderId !== 0 ? message.senderId : message.id,
    date: message.date,
    text,
    photoPath,
    emojiOnly,
    isFromOwner: !message.senderIsUser && message.senderId !== 0 && message.senderId === chatId,
    sendState: message.sendState,
    arrivalOrder
  };
}

@Component
struct RtmpVideoStage {
  @Prop dark: boolean = false;
  @Prop presentation: LiveViewerMediaPresentation;
  @Prop channelTitle: string;
  @Prop channelAvatar: string = '';
  @Prop channelSeed: number = 0;
  @Prop hasVideo: boolean;
  @Prop recovering: boolean;
  @Prop fullscreen: boolean = false;
  @Prop fullscreenAvailable: boolean = false;
  @Prop canManageLive: boolean = false;
  @Prop stageHeight: number = 212;
  @Prop compact: boolean = false;
  onSurfaceReady: (surfaceId: string, width: number, height: number) => void = (): void => {};
  onSurfaceGone: (surfaceId: string) => void = (): void => {};
  onFullscreenToggle: () => void = (): void => {};
  onVideoTap: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onOpenRtmpUrl: () => void = (): void => {};
  private controller: XComponentController = new XComponentController();
  private surfaceId: string = '0';

  private refreshSurfaceSize(): void {
    if (this.surfaceId === '0') { return; }
    const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
    this.onSurfaceReady(
      this.surfaceId,
      Math.max(1, Math.round(rect.surfaceWidth)),
      Math.max(1, Math.round(rect.surfaceHeight))
    );
  }

  private releaseSurface(): void {
    const surfaceId = this.surfaceId;
    if (surfaceId === '0') { return; }
    this.surfaceId = '0';
    this.onSurfaceGone(surfaceId);
  }

  private badgeDotColor(): string {
    if (this.presentation.badgeTone === 'live' || this.presentation.badgeTone === 'danger') {
      return lvLiveDotRed();
    }
    if (this.presentation.badgeTone === 'audio') { return lvAccent(this.dark); }
    if (this.presentation.badgeTone === 'waiting') { return '#E3A23A'; }
    return lvTextSecondary(this.dark);
  }

  aboutToDisappear(): void {
    this.releaseSurface();
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: 'rtmp_live_unified_video',
        type: XComponentType.TEXTURE,
        controller: this.controller
      })
        .onLoad((): void => {
          this.surfaceId = this.controller.getXComponentSurfaceId();
          const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
          this.onSurfaceReady(
            this.surfaceId,
            Math.max(1, Math.round(rect.surfaceWidth)),
            Math.max(1, Math.round(rect.surfaceHeight))
          );
        })
        .onDestroy((): void => this.releaseSurface())
        .onClick((): void => { this.onVideoTap(); })
        .width('100%').height('100%');

      if (this.presentation.kind === 'audio' && !this.hasVideo) {
        LiveAudioStage({
          dark: this.dark,
          badgeText: this.presentation.badgeText || str('lv_audio_live_badge'),
          name: this.channelTitle || this.presentation.title,
          statusText: str('lv_listening_status'),
          avatarPath: this.channelAvatar,
          colorSeed: this.channelSeed,
          speaking: this.presentation.pulse,
          stageHeight: this.fullscreen ? 300 : this.stageHeight,
          compact: this.compact
        });
      } else if (this.presentation.kind !== 'video') {
        LiveStateOverlay({
          dark: this.dark,
          overVideo: this.hasVideo,
          loading: this.presentation.showProgress,
          icon: this.presentation.kind === 'error' || this.presentation.kind === 'invalid'
            ? 'sys.symbol.exclamationmark_circle'
            : (this.presentation.kind === 'waiting'
              ? 'sys.symbol.dot_radiowaves_left_and_right'
              : 'sys.symbol.play_circle'),
          title: this.presentation.title,
          detail: this.presentation.detail,
          actionText: this.presentation.retryable ? this.presentation.actionText : '',
          secondaryActionText: this.canManageLive && this.presentation.kind === 'waiting'
            ? str('lv_view_rtmp_key') : '',
          onAction: (): void => { this.onRetry(); },
          onSecondaryAction: (): void => { this.onOpenRtmpUrl(); }
        });
      }

      if (!this.fullscreen && this.presentation.kind === 'video' && this.presentation.badgeText !== '') {
        // HWC-safe translucent pill over XComponent (NO backdropBlur!)
        Row({ space: 6 }) {
          LivePulseDot({
            dotSize: 7,
            dotColor: this.badgeDotColor(),
            pulsing: this.presentation.pulse
          });
          Text(this.presentation.badgeText)
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White);
        }
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .borderRadius(20)
        .backgroundColor(LV_VIDEO_PILL_BG)
        .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
        .position({ x: 12, y: 12 });
      }

      if (!this.fullscreen && this.fullscreenAvailable && this.hasVideo) {
        Column() {
          Blank();
          Row() {
            Blank();
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
                .fontSize(16)
                .fontColor([Color.White]);
            }
            .width(36).height(36)
            .backgroundColor(LV_VIDEO_PILL_BG)
            .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
            .stateEffect(true)
            .accessibilityText($r('app.string.lv_enter_fullscreen'))
            .onClick((): void => this.onFullscreenToggle());
          }.width('100%');
        }
        .width('100%').height('100%').padding({ right: 10, bottom: 10 })
        .hitTestBehavior(HitTestMode.Transparent);
      }
    }
    .width('100%')
    .height(this.fullscreen ? '100%' : this.stageHeight)
    .backgroundColor(this.hasVideo ? '#0E201D' : lvSurfaceBg(this.dark))
    .borderRadius(this.fullscreen ? 0 : LV_MEDIA_RADIUS)
    .clip(true)
    .onAreaChange((_old: Area, _area: Area): void => {
      setTimeout((): void => this.refreshSurfaceSize(), 30);
    });
  }
}

@Entry
@Component
struct RtmpLiveStreamViewerPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) @Watch('onThemeOrFullscreenChange') private appDark: boolean = false;
  @StorageProp('screenHeightVp') private screenH: number = 800;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('cutoutTopSafeHeight') cutoutTopSafe: number = 0;
  @StorageProp('cutoutLeftSafeWidth') cutoutLeftSafe: number = 0;
  @StorageProp('cutoutRightSafeWidth') cutoutRightSafe: number = 0;
  @StorageProp('appIsForeground') @Watch('onAppIsForegroundChanged') private appIsForeground: boolean = true;
  @StorageProp('appForegroundEpoch') @Watch('onAppForegroundEpoch') appForegroundEpoch: number = 0;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @State private fullscreenHoverMode: boolean = false;
  @State state: LiveStreamState = emptyLiveStreamState();
  @State mediaStatus: string = str('lv_joining');
  @State mediaPhase: string = LIVE_PHASE_NONE;
  @State recovering: boolean = false;
  @State hasVideo: boolean = false;
  @State @Watch('syncMessagesData') messages: LiveInteractionEntry[] = [];
  @State draft: string = '';
  @State sending: boolean = false;
  @State isFullscreen: boolean = false;
  @State fullscreenControlsVisible: boolean = true;
  @State fullscreenTransitioning: boolean = false;
  @State fullscreenTransitionLabel: string = '';
  @State fullscreenPanelOpen: boolean = false;
  @State fullscreenMessagePreview: string = '';
  @State minimizeInProgress: boolean = false;
  @State canManageLive: boolean = false;
  @State isOwner: boolean = false;
  @State endingLive: boolean = false;
  @State visualMediaReady: boolean = false;
  @State headerStateResolved: boolean = false;
  @State headerQueryFailed: boolean = false;
  @State recoveryUiVisible: boolean = false;
  @State retrySeconds: number = 0;
  @State connectionError: string = '';
  @State terminalError: boolean = false;
  @State hadVisualMedia: boolean = false;
  @State leaveDialogOpen: boolean = false;
  @State interactionAtBottom: boolean = true;
  @State interactionUnreadCount: number = 0;
  @State interactionSendError: string = '';
  @State channelCanSendMessages: boolean = false;
  @State channelHistoryState: string = 'ready';
  @State channelHistoryError: string = '';
  @State videoAspectRatio: number = 0;
  @State private keyboardHeightVp: number = 0;
  @State private activeSheetOpen: boolean = false;
  @State private activeSheetKind: string = ''; // fallback | leave | manage | confirmEnd | rtmpUrl | roomSettings
  @State private pendingFallbackText: string = '';
  @State private rtmpUrl: VideoChatRtmpUrl = { url: '', streamKey: '' };
  @State private rtmpUrlLoading: boolean = false;
  @State private roomSettingsBusy: boolean = false;
  @State private channelAvatarPath: string = '';
  @State private channelMemberCount: number = 0;
  private groupCallId: number = 0;
  private chatId: number = 0;
  private initialTitle: string = '';
  private initialParticipantCount: number = 0;
  private pageActive: boolean = false;
  private hasJoinedOnce: boolean = false;
  private sessionSequence: number = 0;
  private recoveryInFlight: boolean = false;
  private pipActive: boolean = false;
  private pipSurfaceBinding: RtmpSurfaceBinding | null = null;
  private reconnectAttempt: number = 0;
  private reconnectTimer: number = -1;
  private reconnectDueAt: number = 0;
  private recoveryUiTimer: number = -1;
  private recoveryCountdownTimer: number = -1;
  private healthTimer: number = -1;
  private fullscreenPreviewTimer: number = -1;
  private keyboardWin: window.Window | null = null;
  private keyboardCb: ((h: number) => void) | null = null;
  private groupCallRefreshInFlight: boolean = false;
  private joinedAt: number = 0;
  private lastPartAt: number = 0;
  private streamSignature: string = '';
  private surfaceBinding: RtmpSurfaceBinding | null = null;
  private boundPageSurfaceKey: string = '';
  private skipInitialPageShowResume: boolean = false;
  private restoredHistoryHydrated: boolean = false;
  private pausedForBackground: boolean = false;
  private lastForegroundResumeAt: number = 0;
  private liveStore: LiveStreamStore | null = null;
  private messageStore: GroupCallMessageStore | null = null;
  private channelMessageStore: MessageStore | null = null;
  private groupCallMessages: GroupCallMessageEntry[] = [];
  private channelMessages: MessageEntry[] = [];
  private session: TgcallsGroupSession | null = null;
  private offLive: (() => void) | null = null;
  private offMessages: (() => void) | null = null;
  private offMessageError: (() => void) | null = null;
  private offChannelMessages: (() => void) | null = null;
  private commentScroller: Scroller = new Scroller();
  private leavingForFloating: boolean = false;
  private interactionTouchActive: boolean = false;
  // 评论区的 LazyForEach 数据源（见 syncMessagesData）。
  private messagesData: KeyedListDataSource<LiveInteractionEntry> =
    new KeyedListDataSource<LiveInteractionEntry>('rtmp-interactions');
  private interactionSnapshotReady: boolean = false;
  private interactionArrivalCounter: number = 0;
  private interactionArrivalOrders: Map<string, number> = new Map();
  private lastFailedInteractionText: string = '';
  private fullscreenTransitionTimer: number = -1;
  private lastGroupCallPollAt: number = 0;
  private interactionScrollTimer: number = -1;
  private interactionScrollSettleTimer: number = -1;
  private programmaticScrollUntil: number = 0;
  private restoredGroupCallHydrated: boolean = false;

  @Styles
  topActionNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  topActionPressedStyle() {
    .opacity(0.72)
    .scale({ x: 0.92, y: 0.92 })
  }

  private onThemeOrFullscreenChange(): void {
    syncLiveStatusBar(
      this.getUIContext().getHostContext() as common.UIAbilityContext,
      this.appDark || this.isFullscreen
    );
  }

  private bindKeyboardListener(): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window): void => {
        if (!this.pageActive) { return; }
        this.keyboardWin = win;
        this.keyboardCb = (heightPx: number): void => {
          if (!this.pageActive) { return; }
          const vp: number = Math.max(0, Math.round(this.getUIContext().px2vp(heightPx)));
          this.getUIContext().animateTo({
            duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 200),
            curve: Curve.EaseOut
          }, (): void => {
            this.keyboardHeightVp = vp;
          });
        };
        win.on('keyboardHeightChange', this.keyboardCb);
      }).catch((): void => {});
    } catch (_) {}
  }

  private unbindKeyboardListener(): void {
    if (this.keyboardWin !== null && this.keyboardCb !== null) {
      try { this.keyboardWin.off('keyboardHeightChange', this.keyboardCb); } catch (_) {}
    }
    this.keyboardWin = null;
    this.keyboardCb = null;
  }

  private openSheet(kind: string): void {
    this.activeSheetKind = kind;
    this.leaveDialogOpen = kind === 'leave' || kind === 'manage' || kind === 'confirmEnd';
    this.activeSheetOpen = true;
    if (kind === 'rtmpUrl') {
      this.loadRtmpUrl();
    }
  }

  private closeSheet(): void {
    this.activeSheetOpen = false;
    this.leaveDialogOpen = false;
    this.activeSheetKind = '';
  }

  private loadRtmpUrl(): void {
    if (this.chatId === 0 || this.rtmpUrlLoading) { return; }
    this.rtmpUrlLoading = true;
    getVideoChatRtmpUrl(getTdClient(), this.chatId).then((res: VideoChatRtmpUrl): void => {
      if (!this.pageActive) { return; }
      this.rtmpUrl = res;
      this.rtmpUrlLoading = false;
    }).catch((err: TdError): void => {
      if (!this.pageActive) { return; }
      this.rtmpUrlLoading = false;
      showToast(err.message || str('lv_rtmp_load_failed'), 1700);
    });
  }

  private resetRtmpStreamKey(): void {
    if (this.chatId === 0 || this.rtmpUrlLoading) { return; }
    this.rtmpUrlLoading = true;
    replaceVideoChatRtmpUrl(getTdClient(), this.chatId).then((res: VideoChatRtmpUrl): void => {
      if (!this.pageActive) { return; }
      this.rtmpUrl = res;
      this.rtmpUrlLoading = false;
      showToast(str('lv_rtmp_reset_done'), 1600);
    }).catch((err: TdError): void => {
      if (!this.pageActive) { return; }
      this.rtmpUrlLoading = false;
      showToast(err.message || str('ga_failed'), 1700);
    });
  }

  private saveRoomTitle(nextTitle: string): void {
    if (this.groupCallId <= 0 || this.roomSettingsBusy) { return; }
    this.roomSettingsBusy = true;
    setVideoChatTitle(getTdClient(), this.groupCallId, nextTitle).then((): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      this.initialTitle = nextTitle;
      liveStreamBackgroundTask.setTitle(nextTitle);
      showToast(str('ga_saved'), 1400);
      this.refreshGroupCall('改标题'); // i18n-exempt: diagnostic trace tag, console only
    }).catch((err: TdError): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      showToast(err.message || str('ga_failed'), 1700);
    });
  }

  private toggleRoomMessagesAllowed(allowed: boolean): void {
    if (this.groupCallId <= 0 || this.roomSettingsBusy) { return; }
    this.roomSettingsBusy = true;
    toggleGroupCallAreMessagesAllowed(getTdClient(), this.groupCallId, allowed).then((): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      this.refreshGroupCall('切换互动开关'); // i18n-exempt: diagnostic trace tag, console only
    }).catch((err: TdError): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      showToast(err.message || str('ga_failed'), 1700);
    });
  }

  private copyInviteLink(): void {
    if (this.groupCallId <= 0 || this.roomSettingsBusy) { return; }
    this.roomSettingsBusy = true;
    getVideoChatInviteLink(getTdClient(), this.groupCallId, false).then((url: string): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      if (url !== '') {
        copyTextToClipboard(url, str('lv_invite_link_copied'));
      } else {
        showToast(str('ga_failed'), 1500);
      }
    }).catch((err: TdError): void => {
      if (!this.pageActive) { return; }
      this.roomSettingsBusy = false;
      showToast(err.message || str('ga_failed'), 1700);
    });
  }

  private releaseBannerQuiet: (() => void) | null = null;

  aboutToAppear(): void {
    this.releaseBannerQuiet = acquireBannerQuietReason('live');
    this.pageActive = true;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setLiveStreamKeepScreenOn(ctx, true);
    syncLiveStatusBar(ctx, this.appDark || this.isFullscreen);
    this.bindKeyboardListener();
    this.interactionUnreadCount = 0;
    this.interactionSnapshotReady = false;
    const params = this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
    this.groupCallId = params !== undefined
      ? ((params['groupCallId'] as number | undefined) ?? 0) : 0;
    this.chatId = params !== undefined ? ((params['chatId'] as number | undefined) ?? 0) : 0;
    this.initialTitle = params !== undefined
      ? ((params['initialTitle'] as string | undefined) ?? '') : '';
    this.initialParticipantCount = params !== undefined
      ? ((params['initialParticipantCount'] as number | undefined) ?? 0) : 0;
    if (this.chatId !== 0) {
      const entry = getChatStore().entryOf(this.chatId);
      if (entry !== undefined) {
        this.channelAvatarPath = entry.avatarPath;
      }
      this.channelMemberCount = getChatStore().supergroupMemberCount(this.chatId);
    }
    if (this.groupCallId <= 0) {
      this.setMediaStatus(str('lv_invalid_room'));
      return;
    }
    const handoff = floatingLiveWindow.takeSeamlessSession(this.groupCallId, true);
    if (handoff !== null) {
      this.hydrateSeamlessUiSnapshot(handoff);
    }
    const client = getTdClient();
    this.liveStore = new LiveStreamStore(client, this.groupCallId);
    this.offLive = this.liveStore.subscribe(
      (state: LiveStreamState): void => this.onLiveState(state)
    );
    this.messageStore = new GroupCallMessageStore(client, getUserStore(), this.groupCallId);
    if (this.groupCallMessages.length > 0) {
      this.messageStore.seedMessages(this.groupCallMessages);
      this.restoredGroupCallHydrated = true;
    }
    this.offMessages = this.messageStore.subscribe(
      (messages: GroupCallMessageEntry[]): void => this.onMessages(messages)
    );
    this.offMessageError = this.messageStore.subscribeError((message: string): void => {
      this.interactionSendError = message;
    });
    this.messageStore.open();
    if (this.chatId !== 0) {
      if (!this.restoredHistoryHydrated) {
        this.channelHistoryState = 'loading';
      }
      this.channelMessageStore = new MessageStore(
        client, getUserStore(), this.chatId, 0, MAX_INTERACTIONS
      );
      this.offChannelMessages = this.channelMessageStore.subscribe(
        (messages: MessageEntry[]): void => this.onChannelMessages(messages)
      );
      // alwaysLatest = true：持有引用计数 openChat 租约确保持续接收频道实时更新，
      // 且始终只跟最新尾部，绝不被历史未读水位锚定在旧消息处导致新互动被丢弃。
      this.channelMessageStore.open(undefined, true, false, true);
      this.resolveChannelSendPermission();
    }
    this.startHealthMonitor();
    if (handoff !== null) { this.adoptSeamlessSession(handoff); }
    liveStreamBackgroundTask.start(ctx, false, false, this.displayTitle());
    if (handoff === null) { this.replaceSession('首次加入'); } // i18n-exempt: diagnostic trace tag, console only
    this.refreshGroupCall('首次查询'); // i18n-exempt: diagnostic trace tag, console only
  }

  private hydrateSeamlessUiSnapshot(handoff: FloatingLiveSessionHandoff): void {
    const snap = handoff.uiSnapshot;
    if (snap === undefined) { return; }
    if (snap.channelAvatarPath !== undefined && snap.channelAvatarPath !== '') {
      this.channelAvatarPath = snap.channelAvatarPath;
    }
    if (snap.channelMemberCount !== undefined && snap.channelMemberCount > 0) {
      this.channelMemberCount = snap.channelMemberCount;
    }
    if (snap.channelCanSendMessages !== undefined) {
      this.channelCanSendMessages = snap.channelCanSendMessages;
    }
    if (snap.channelMessages !== undefined) {
      this.channelMessages = snap.channelMessages.slice();
    }
    if (snap.groupCallMessages !== undefined) {
      this.groupCallMessages = snap.groupCallMessages.slice();
    }
    this.channelHistoryState = 'ready';
    this.restoredHistoryHydrated = true;
    this.rebuildInteractions(true);
  }

  private adoptSeamlessSession(handoff: FloatingLiveSessionHandoff): void {
    const session = handoff.session;
    const sequence = ++this.sessionSequence;
    this.session = session;
    this.liveStore?.setStreams(handoff.liveState.streams);
    this.state = handoff.liveState;
    this.hasJoinedOnce = handoff.hasJoinedOnce;
    this.recoveryInFlight = false;
    this.reconnectAttempt = 0;
    this.headerStateResolved = true;
    this.headerQueryFailed = false;
    this.hasVideo = uniqueVideoChannelIds(handoff.liveState.streams).length > 0;
    this.visualMediaReady = handoff.visualReady;
    this.hadVisualMedia = handoff.visualReady;
    this.videoAspectRatio = handoff.videoAspectRatio;
    this.streamSignature = uniqueVideoChannelIds(handoff.liveState.streams).join(',');
    this.joinedAt = Date.now();
    this.lastPartAt = handoff.visualReady ? Date.now() : 0;
    this.recovering = !handoff.mediaConnected;
    this.recoveryUiVisible = !handoff.mediaConnected;
    this.connectionError = '';
    this.terminalError = false;
    this.boundPageSurfaceKey = '';
    this.skipInitialPageShowResume = true;
    session.setListeners(
      (connected: boolean): void => this.onNetworkState(session, connected),
      (): void => {},
      (streams: GroupCallStreamInfo[], unified: boolean): void => {
        if (this.isCurrent(session, sequence) && unified) {
          this.onBroadcastStreams(session, streams);
        }
      },
      (received: boolean): void => {
        if (this.isCurrent(session, sequence)) { this.onBroadcastActivity(received); }
      },
      (): void => {},
      (endpointId: string, width: number, height: number): void =>
        this.onVideoGeometry(session, endpointId, width, height)
    );
    // 复用同一 TgcallsGroupSession 实例，小窗期间 unified 视频通道已在播，无需重复 setVideoChannel 打断画面。
    session.resumeMedia();
    if (this.recovering) {
      this.setMediaStatus(str('lv_resuming'), LIVE_PHASE_RECOVERING);
    } else if (this.hasVideo) {
      this.setMediaStatus(str('lfw_playing'));
    } else {
      this.setMediaStatus(str('lfw_audio_playing'), LIVE_PHASE_AUDIO);
    }
    this.syncSystemPip();
  }

  onPageShow(): void {
    if (this.pageActive && this.groupCallId > 0) {
      if (this.isFullscreen) {
        setLiveStreamFullscreen(
          this.getUIContext().getHostContext() as common.UIAbilityContext, true, this.videoAspectRatio
        );
      }
      if (this.skipInitialPageShowResume) {
        this.skipInitialPageShowResume = false;
        return;
      }
      this.resumeAfterForeground();
    }
  }

  private onAppForegroundEpoch(): void {
    if (this.pageActive && this.groupCallId > 0) { this.resumeAfterForeground(); }
  }

  private onAppIsForegroundChanged(): void {
    if (!this.pageActive || this.groupCallId <= 0) { return; }
    if (!this.appIsForeground) {
      this.pauseForBackgroundIfNotPip();
    }
  }

  // 用户未主动开启小窗时，上划切后台默认暂停拉流与音频播放，回到页面再自动重连。
  private pauseForBackgroundIfNotPip(): void {
    if (this.pausedForBackground || this.pipActive || this.minimizeInProgress ||
      this.leavingForFloating || this.endingLive) {
      return;
    }
    this.pausedForBackground = true;
    this.clearRecoveryTimer();
    this.clearRecoveryUi();
    this.recovering = false;
    this.sessionSequence += 1;
    const oldSession = this.session;
    this.session = null;
    this.boundPageSurfaceKey = '';
    this.streamSignature = '';
    if (oldSession !== null) {
      oldSession.setListeners();
      oldSession.clearVideo();
      oldSession.stop();
    }
    this.channelMessageStore?.suspendOpenChat();
    liveStreamBackgroundTask.stop();
    setLiveStreamKeepScreenOn(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    this.setMediaStatus(str('lv_resuming'), LIVE_PHASE_RECOVERING);
  }

  private onLiveState(next: LiveStreamState): void {
    this.state = next;
    if (next.title !== '' || next.isActive || next.error !== '') {
      this.headerStateResolved = true;
      this.headerQueryFailed = false;
    }
    if (this.pausedForBackground) { return; }
    if (next.needRejoin) {
      this.recovering = true;
      this.scheduleRecovery(0, 'TDLib 要求重新加入'); // i18n-exempt: diagnostic trace tag, console only
    } else if (this.hasJoinedOnce && next.isActive && !next.isJoined) {
      this.recovering = true;
      this.scheduleRecovery(500, '直播成员状态已断开'); // i18n-exempt: diagnostic trace tag, console only
    }
    if (this.hasJoinedOnce && !next.isActive) {
      this.setMediaStatus(str('lfw_ended'));
      this.recovering = false;
      this.clearRecoveryTimer();
      this.clearRecoveryUi();
      setLiveStreamKeepScreenOn(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    }
    this.syncSystemPip();
  }

  private onMessages(next: GroupCallMessageEntry[]): void {
    if (this.restoredGroupCallHydrated && next.length === 0) {
      return;
    }
    this.restoredGroupCallHydrated = false;
    this.groupCallMessages = next;
    this.rebuildInteractions();
  }

  private onChannelMessages(next: MessageEntry[]): void {
    const previousState = this.channelHistoryState;
    const store = this.channelMessageStore;
    if (store !== null) {
      const storeState = store.getInitialHistoryState();
      // 小窗无缝恢复时已由快照填好评论列表：后台首刷处于 loading 且空数据时不要清空或闪出加载态。
      if (this.restoredHistoryHydrated && storeState === 'loading' && next.length === 0) {
        return;
      }
      this.restoredHistoryHydrated = false;
      this.channelHistoryState = storeState;
      this.channelHistoryError = store.getInitialHistoryError();
    }
    this.channelMessages = next.filter(
      (message: MessageEntry): boolean =>
        isSupportedLiveChannelMessage(message.contentType, message.isAnimation)
    ).slice(-MAX_INTERACTIONS);
    this.rebuildInteractions(previousState === 'loading' && this.channelHistoryState !== 'loading');
  }

  private syncMessagesData(): void {
    this.messagesData.update(this.messages,
      this.messages.map((m: LiveInteractionEntry): string => m.key),
      this.messages.map((m: LiveInteractionEntry): string => interactionKey(m)));
  }

  private interactionArrival(key: string): number {
    const known = this.interactionArrivalOrders.get(key);
    if (known !== undefined) { return known; }
    this.interactionArrivalCounter += 1;
    this.interactionArrivalOrders.set(key, this.interactionArrivalCounter);
    return this.interactionArrivalCounter;
  }

  private rebuildInteractions(suppressNew: boolean = false): void {
    const previous = this.messages;
    const firstPopulatedSnapshot = previous.length === 0;
    const wasAtBottom = this.interactionAtBottom;
    const combined: LiveInteractionEntry[] = [];
    for (const message of this.channelMessages) {
      const key = `chat:${message.id}`;
      const entry = chatInteraction(message, this.chatId, this.interactionArrival(key));
      if (entry !== null) { combined.push(entry); }
    }
    for (const message of this.groupCallMessages) {
      const key = `call:${message.id}`;
      combined.push(groupCallInteraction(message, this.interactionArrival(key)));
    }
    const next = mergeLiveInteractions(combined, MAX_INTERACTIONS);
    const newEntries = !suppressNew && this.interactionSnapshotReady
      ? next.filter((candidate: LiveInteractionEntry): boolean =>
        !previous.some((entry: LiveInteractionEntry): boolean => sameLiveInteraction(entry, candidate)))
      : [];
    this.messages = next;
    this.interactionSnapshotReady = true;
    if (firstPopulatedSnapshot && next.length > 0 &&
      (!this.isFullscreen || this.fullscreenPanelOpen)) {
      this.interactionAtBottom = true;
      this.interactionUnreadCount = 0;
      this.scheduleInteractionScrollToBottom(true);
    }
    if (newEntries.length > 0) {
      const interactionVisible = !this.isFullscreen || this.fullscreenPanelOpen;
      if (interactionVisible && wasAtBottom && !this.interactionTouchActive) {
        this.interactionAtBottom = true;
        this.scheduleInteractionScrollToBottom(false);
      } else {
        this.interactionAtBottom = false;
        this.interactionUnreadCount += newEntries.length;
      }
      if (this.isFullscreen && !this.fullscreenPanelOpen) {
        const latest = newEntries[newEntries.length - 1];
        this.fullscreenMessagePreview = `${latest.senderName}：${latest.text}`;
        if (this.fullscreenPreviewTimer !== -1) { clearTimeout(this.fullscreenPreviewTimer); }
        this.fullscreenPreviewTimer = setTimeout((): void => {
          this.fullscreenPreviewTimer = -1;
          this.fullscreenMessagePreview = '';
        }, 3200);
      }
    }
  }

  private clearInteractionScrollTimers(): void {
    if (this.interactionScrollTimer !== -1) {
      clearTimeout(this.interactionScrollTimer);
      this.interactionScrollTimer = -1;
    }
    if (this.interactionScrollSettleTimer !== -1) {
      clearTimeout(this.interactionScrollSettleTimer);
      this.interactionScrollSettleTimer = -1;
    }
  }

  private scrollCommentListToTail(): void {
    if (!this.pageActive || this.messages.length === 0) { return; }
    try {
      this.commentScroller.scrollToIndex(this.messages.length - 1, false, ScrollAlign.END);
    } catch (_) {}
    this.commentScroller.scrollEdge(Edge.Bottom);
  }

  private scheduleInteractionScrollToBottom(doublePass: boolean = false): void {
    this.programmaticScrollUntil = Date.now() + 420;
    this.clearInteractionScrollTimers();
    this.interactionScrollTimer = setTimeout((): void => {
      this.interactionScrollTimer = -1;
      if (!this.pageActive || this.interactionTouchActive || !this.interactionAtBottom) { return; }
      this.scrollCommentListToTail();
    }, 32);
    if (doublePass) {
      this.interactionScrollSettleTimer = setTimeout((): void => {
        this.interactionScrollSettleTimer = -1;
        if (!this.pageActive || this.interactionTouchActive || !this.interactionAtBottom) { return; }
        this.scrollCommentListToTail();
      }, 120);
    }
  }

  private refreshInteractionAtBottom(scrollDeltaY: number = 0, userDragging: boolean = false): void {
    if (userDragging && scrollDeltaY < -2) {
      this.programmaticScrollUntil = 0;
      if (this.interactionAtBottom) { this.interactionAtBottom = false; }
      return;
    }
    const atEnd: boolean = this.messages.length === 0 || this.commentScroller.isAtEnd();
    // 程序化跟底动画/尾部插入布局期间，忽略暂时性的 isAtEnd=false 抖动，避免误切断自动跟底。
    if (!atEnd && !this.interactionTouchActive && Date.now() < this.programmaticScrollUntil) {
      return;
    }
    if (this.interactionAtBottom !== atEnd) { this.interactionAtBottom = atEnd; }
    if (atEnd && this.interactionUnreadCount !== 0) { this.interactionUnreadCount = 0; }
  }

  private scrollToInteractionTail(): void {
    this.interactionAtBottom = true;
    this.interactionUnreadCount = 0;
    this.programmaticScrollUntil = Date.now() + 420;
    this.scrollCommentListToTail();
  }

  private retryChannelHistory(): void {
    const store = this.channelMessageStore;
    if (store === null || store.getInitialHistoryState() !== 'error') { return; }
    this.channelHistoryState = 'loading';
    this.channelHistoryError = '';
    store.retryInitialHistory();
  }

  private permissionAllowsText(permissions: TdObject | undefined, fallback: boolean): boolean {
    if (permissions === undefined) { return fallback; }
    const modern = permissions['can_send_basic_messages'] as boolean | undefined;
    if (modern !== undefined) { return modern; }
    const legacy = permissions['can_send_messages'] as boolean | undefined;
    return legacy !== undefined ? legacy : fallback;
  }

  private memberStatusAllowsChannelSend(
    status: TdObject | undefined, isChannel: boolean, defaultPermission: boolean
  ): boolean {
    const type = (status?.['@type'] as string | undefined) ?? '';
    if (type === 'chatMemberStatusCreator') { return true; }
    if (type === 'chatMemberStatusAdministrator') {
      if (!isChannel) { return true; }
      const rights = status?.['rights'] as TdObject | undefined;
      return (rights?.['can_post_messages'] as boolean | undefined) ?? false;
    }
    if (type === 'chatMemberStatusMember') {
      return !isChannel && defaultPermission;
    }
    if (type === 'chatMemberStatusRestricted') {
      const isMember = (status?.['is_member'] as boolean | undefined) ?? false;
      const restrictedPermissions = status?.['permissions'] as TdObject | undefined;
      return !isChannel && isMember &&
        this.permissionAllowsText(restrictedPermissions, defaultPermission);
    }
    return false;
  }

  private resolveChannelSendPermission(): void {
    const chatId = this.chatId;
    if (chatId === 0) { return; }
    const request: TdRequest = { '@type': 'getChat' };
    request['chat_id'] = chatId;
    getTdClient().send(request).then((chat: TdObject): void => {
      if (!this.pageActive || this.chatId !== chatId) { return; }
      const type = chat['type'] as TdObject | undefined;
      const typeName = (type?.['@type'] as string | undefined) ?? '';
      const defaultPermission = this.permissionAllowsText(
        chat['permissions'] as TdObject | undefined, true
      );
      if (typeName === 'chatTypeSupergroup') {
        const supergroupId = (type?.['supergroup_id'] as number | undefined) ?? 0;
        const isChannel = (type?.['is_channel'] as boolean | undefined) ?? false;
        if (supergroupId === 0) { return; }
        const groupRequest: TdRequest = { '@type': 'getSupergroup' };
        groupRequest['supergroup_id'] = supergroupId;
        getTdClient().send(groupRequest).then((group: TdObject): void => {
          if (!this.pageActive || this.chatId !== chatId) { return; }
          this.channelCanSendMessages = this.memberStatusAllowsChannelSend(
            group['status'] as TdObject | undefined, isChannel, defaultPermission
          );
        }).catch((error: TdError): void => {
          logE(`RtmpLiveStream getSupergroup permission failed: ${error.message}`);
        });
        return;
      }
      if (typeName === 'chatTypeBasicGroup') {
        const basicGroupId = (type?.['basic_group_id'] as number | undefined) ?? 0;
        if (basicGroupId === 0) { return; }
        const groupRequest: TdRequest = { '@type': 'getBasicGroup' };
        groupRequest['basic_group_id'] = basicGroupId;
        getTdClient().send(groupRequest).then((group: TdObject): void => {
          if (!this.pageActive || this.chatId !== chatId) { return; }
          this.channelCanSendMessages = this.memberStatusAllowsChannelSend(
            group['status'] as TdObject | undefined, false, defaultPermission
          );
        }).catch((error: TdError): void => {
          logE(`RtmpLiveStream getBasicGroup permission failed: ${error.message}`);
        });
        return;
      }
      this.channelCanSendMessages = defaultPermission;
    }).catch((error: TdError): void => {
      logE(`RtmpLiveStream getChat permission failed: ${error.message}`);
    });
  }

  private replaceSession(reason: string): void {
    if (!this.pageActive || this.groupCallId <= 0 || this.terminalError) { return; }
    if (this.recoveryInFlight) {
      this.scheduleRecovery(750, reason);
      return;
    }
    this.recoveryInFlight = true;
    this.clearRecoveryTimer();
    this.recovering = this.hasJoinedOnce;
    this.connectionError = '';
    if (this.hasJoinedOnce) { this.showRecoveryUi(0); }
    if (this.hasJoinedOnce) {
      this.setMediaStatus(str('lv_recovering'), LIVE_PHASE_RECOVERING);
    } else {
      this.setMediaStatus(str('lv_joining'));
    }
    const sequence = ++this.sessionSequence;
    if (this.session !== null) {
      this.session.clearVideo();
      this.session.stop();
    }
    this.session = null;
    this.hadVisualMedia = this.hadVisualMedia || this.visualMediaReady;
    this.streamSignature = '';
    this.hasVideo = false;
    this.visualMediaReady = false;
    this.lastPartAt = 0;

    const client = getTdClient();
    const session = new TgcallsGroupSession(
      (connected: boolean): void => this.onNetworkState(session, connected),
      (): void => {},
      (streams: GroupCallStreamInfo[], unified: boolean): void => {
        if (this.isCurrent(session, sequence) && unified) {
          this.onBroadcastStreams(session, streams);
        }
      },
      (received: boolean): void => {
        if (this.isCurrent(session, sequence)) { this.onBroadcastActivity(received); }
      },
      (): void => {},
      (endpointId: string, width: number, height: number): void =>
        this.onVideoGeometry(session, endpointId, width, height)
    );
    this.session = session;
    this.boundPageSurfaceKey = '';
    logI(`[RtmpLiveStream] session ${sequence} start reason=${reason}`);
    session.join(client, this.groupCallId, true).then((result: TgcallsJoinResult): void => {
      if (!this.isCurrent(session, sequence)) { return; }
      if (!result.isBroadcast || !result.isUnifiedBroadcast) {
        this.setMediaStatus(str('lv_mode_changed'));
        this.recovering = false;
        this.terminalError = true;
        this.connectionError = str('lv_type_changed');
        this.clearRecoveryTimer();
        this.clearRecoveryUi();
        this.state = {
          title: this.state.title, isActive: this.state.isActive,
          isRtmpStream: this.state.isRtmpStream, isJoined: false,
          needRejoin: false, canSendMessages: this.state.canSendMessages,
          areMessagesAllowed: this.state.areMessagesAllowed,
          participantCount: this.state.participantCount, streams: this.state.streams,
          error: str('lv_type_changed')
        };
        session.stop();
        this.session = null;
        return;
      }
      this.hasJoinedOnce = true;
      this.terminalError = false;
      this.connectionError = '';
      this.reconnectAttempt = 0;
      this.joinedAt = Date.now();
      this.lastPartAt = Date.now();
      const joinedState = this.state;
      this.liveStore?.setStreams(result.streams);
      this.state = {
        title: joinedState.title,
        isActive: joinedState.isActive,
        isRtmpStream: true,
        isJoined: true,
        needRejoin: false,
        canSendMessages: joinedState.canSendMessages,
        areMessagesAllowed: joinedState.areMessagesAllowed,
        participantCount: joinedState.participantCount,
        streams: result.streams,
        error: ''
      };
      this.onBroadcastStreams(session, result.streams);
      this.restoreSurface();
      session.resumeMedia();
      this.recovering = false;
      this.clearRecoveryUi();
      if (result.streams.length > 0) {
        this.setMediaStatus(str('lfw_playing'));
      } else {
        this.setMediaStatus(str('lv_waiting_host_stream'), LIVE_PHASE_WAITING);
      }
      this.refreshGroupCall('加入完成'); // i18n-exempt: diagnostic trace tag, console only
      this.channelMessageStore?.refreshLatest();
      this.syncSystemPip();
    }).catch((caught: Error): void => {
      if (!this.isCurrent(session, sequence)) { return; }
      session.stop();
      this.session = null;
      this.recovering = true;
      this.setMediaStatus(str('lv_reconnecting'), LIVE_PHASE_RECOVERING);
      this.connectionError = caught.message;
      this.state = {
        title: this.state.title, isActive: this.state.isActive,
        isRtmpStream: true, isJoined: false, needRejoin: this.state.needRejoin,
        canSendMessages: this.state.canSendMessages,
        areMessagesAllowed: this.state.areMessagesAllowed,
        participantCount: this.state.participantCount, streams: this.state.streams,
        error: caught.message
      };
      this.showRecoveryUi(0);
      this.reconnectAttempt += 1;
      const delay = Math.min(30000, 1000 * Math.pow(2, Math.min(this.reconnectAttempt - 1, 5)));
      this.scheduleRecovery(delay, str('lv_join_failed', caught.message));
    }).finally((): void => {
      if (sequence === this.sessionSequence) { this.recoveryInFlight = false; }
    });
  }

  private isCurrent(session: TgcallsGroupSession, sequence: number): boolean {
    return this.pageActive && this.session === session && this.sessionSequence === sequence;
  }

  private onBroadcastStreams(session: TgcallsGroupSession, streams: GroupCallStreamInfo[]): void {
    if (this.session !== session) { return; }
    const streamState = this.state;
    this.liveStore?.setStreams(streams);
    this.state = {
      title: streamState.title,
      isActive: streamState.isActive,
      isRtmpStream: true,
      isJoined: true,
      needRejoin: false,
      canSendMessages: streamState.canSendMessages,
      areMessagesAllowed: streamState.areMessagesAllowed,
      participantCount: streamState.participantCount,
      streams,
      error: streamState.error
    };
    const videoChannelIds = uniqueVideoChannelIds(streams);
    this.hasVideo = videoChannelIds.length > 0;
    if (!this.hasVideo) {
      this.streamSignature = '';
      this.visualMediaReady = false;
      if (!this.recovering) { this.setMediaStatus(str('lv_waiting_host_stream'), LIVE_PHASE_WAITING); }
      return;
    }
    const signature = videoChannelIds.join(',');
    if (signature === this.streamSignature) { return; }
    this.streamSignature = signature;
    this.visualMediaReady = false;
    const groups = `SIM=${videoChannelIds.join(',')}`;
    session.setVideoChannel('unified', 0, groups);
    if (this.recovering) {
      this.setMediaStatus(str('lv_recovering'), LIVE_PHASE_RECOVERING);
    } else {
      this.setMediaStatus(str('lfw_playing'));
    }
    this.syncSystemPip();
    if (this.pipActive) {
      this.bindPipSurface();
    }
  }

  private onBroadcastActivity(received: boolean): void {
    if (received) {
      this.lastPartAt = Date.now();
      if (this.hasVideo) {
        this.visualMediaReady = true;
        this.hadVisualMedia = true;
      }
      if (this.recovering) {
        this.recovering = false;
        this.clearRecoveryTimer();
        this.clearRecoveryUi();
        this.connectionError = '';
      }
      if (this.hasVideo) {
        this.setMediaStatus(str('lfw_playing'));
      } else {
        this.setMediaStatus(str('lfw_audio_playing'), LIVE_PHASE_AUDIO);
      }
      return;
    }
    if (this.state.streams.length > 0 && Date.now() - this.lastPartAt >= STREAM_STALL_MS) {
      this.recovering = true;
      this.setMediaStatus(str('lv_buffering'), LIVE_PHASE_RECOVERING);
      this.showRecoveryUi(0);
    }
  }

  private onNetworkState(session: TgcallsGroupSession, connected: boolean): void {
    if (this.session !== session) { return; }
    if (connected) {
      session.resumeMedia();
      this.restoreSurface();
      this.applyCurrentVideoChannel(true);
      return;
    }
    if (this.hasJoinedOnce) {
      this.recovering = true;
      this.setMediaStatus(str('lv_resuming'), LIVE_PHASE_RECOVERING);
      this.showRecoveryUi(700);
      this.scheduleRecovery(STREAM_RECONNECT_GRACE_MS, '媒体网络断开'); // i18n-exempt: diagnostic trace tag, console only
    }
  }

  private applyCurrentVideoChannel(force: boolean): void {
    const session = this.session;
    if (session === null) { return; }
    const streams = this.state.streams;
    const previous = this.streamSignature;
    if (force) { this.streamSignature = ''; }
    this.onBroadcastStreams(session, streams);
    if (!force) { this.streamSignature = this.streamSignature !== '' ? this.streamSignature : previous; }
  }

  private setSurface(surfaceId: string, width: number, height: number): void {
    this.surfaceBinding = { surfaceId, width, height };
    if (shouldBindLivePageSurface(this.pipActive)) {
      const key = `unified:${surfaceId}:${width}x${height}`;
      if (this.boundPageSurfaceKey === key) { return; }
      this.boundPageSurfaceKey = key;
      this.session?.setVideoSurface('unified', surfaceId, width, height);
    }
  }

  private clearSurface(surfaceId: string): void {
    if (this.surfaceBinding === null || this.surfaceBinding.surfaceId !== surfaceId) { return; }
    this.surfaceBinding = null;
    this.boundPageSurfaceKey = '';
    if (shouldBindLivePageSurface(this.pipActive)) {
      this.session?.setVideoSurface('unified', '0');
    }
  }

  private onVideoGeometry(
    session: TgcallsGroupSession, _endpointId: string, width: number, height: number
  ): void {
    if (!this.pageActive || this.session !== session || width <= 0 || height <= 0) { return; }
    const aspectRatio = width / height;
    if (Math.abs(this.videoAspectRatio - aspectRatio) < 0.01) { return; }
    this.videoAspectRatio = aspectRatio;
    this.syncSystemPip();
    if (this.isFullscreen) {
      setLiveStreamFullscreen(
        this.getUIContext().getHostContext() as common.UIAbilityContext, true, this.videoAspectRatio
      );
    }
  }

  private bindPipSurface(): void {
    if (!this.pipActive || this.pipSurfaceBinding === null) { return; }
    this.boundPageSurfaceKey = '';
    this.session?.setVideoSurface(
      'unified',
      this.pipSurfaceBinding.surfaceId,
      this.pipSurfaceBinding.width,
      this.pipSurfaceBinding.height
    );
  }

  private restoreSurface(): void {
    if (!shouldBindLivePageSurface(this.pipActive)) {
      this.bindPipSurface();
      return;
    }
    const binding = this.surfaceBinding;
    if (binding !== null) {
      const key = `unified:${binding.surfaceId}:${binding.width}x${binding.height}`;
      if (this.boundPageSurfaceKey === key) { return; }
      this.boundPageSurfaceKey = key;
      this.session?.setVideoSurface('unified', binding.surfaceId, binding.width, binding.height);
    }
  }

  private scheduleRecovery(delayMs: number, reason: string): void {
    if (!this.pageActive || this.groupCallId <= 0 || this.terminalError ||
      (!this.state.isActive && this.hasJoinedOnce)) { return; }
    const dueAt = Date.now() + Math.max(0, delayMs);
    if (this.reconnectTimer !== -1 && this.reconnectDueAt <= dueAt) { return; }
    this.clearRecoveryTimer();
    this.reconnectDueAt = dueAt;
    this.startRecoveryCountdown();
    this.reconnectTimer = setTimeout((): void => {
      this.reconnectTimer = -1;
      this.reconnectDueAt = 0;
      this.stopRecoveryCountdown();
      if (!this.pageActive || this.terminalError ||
        (!this.state.isActive && this.hasJoinedOnce)) { return; }
      this.replaceSession(reason);
    }, Math.max(0, delayMs));
  }

  private clearRecoveryTimer(): void {
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
      this.reconnectDueAt = 0;
    }
    this.stopRecoveryCountdown();
  }

  private startRecoveryCountdown(): void {
    this.stopRecoveryCountdown();
    const refresh = (): void => {
      this.retrySeconds = this.reconnectDueAt > 0
        ? Math.max(0, Math.ceil((this.reconnectDueAt - Date.now()) / 1000)) : 0;
    };
    refresh();
    if (this.retrySeconds > 0) {
      this.recoveryCountdownTimer = setInterval((): void => refresh(), 250);
    }
  }

  private stopRecoveryCountdown(): void {
    if (this.recoveryCountdownTimer !== -1) {
      clearInterval(this.recoveryCountdownTimer);
      this.recoveryCountdownTimer = -1;
    }
    this.retrySeconds = 0;
  }

  private showRecoveryUi(delayMs: number): void {
    if (this.recoveryUiVisible) { return; }
    if (this.recoveryUiTimer !== -1) { clearTimeout(this.recoveryUiTimer); }
    if (delayMs <= 0) {
      this.recoveryUiTimer = -1;
      this.recoveryUiVisible = true;
      return;
    }
    this.recoveryUiTimer = setTimeout((): void => {
      this.recoveryUiTimer = -1;
      if (this.pageActive && this.recovering && !this.terminalError &&
        (!this.headerStateResolved || this.state.isActive)) {
        this.recoveryUiVisible = true;
      }
    }, delayMs);
  }

  private clearRecoveryUi(): void {
    if (this.recoveryUiTimer !== -1) {
      clearTimeout(this.recoveryUiTimer);
      this.recoveryUiTimer = -1;
    }
    this.recoveryUiVisible = false;
  }

  private startHealthMonitor(): void {
    if (this.healthTimer !== -1) { return; }
    this.lastGroupCallPollAt = Date.now();
    this.healthTimer = setInterval((): void => {
      if (this.pausedForBackground) { return; }
      const now: number = Date.now();
      if (now - this.lastGroupCallPollAt >= GROUP_CALL_POLL_MS) {
        this.lastGroupCallPollAt = now;
        this.refreshGroupCall('定时健康检查'); // i18n-exempt: diagnostic trace tag, console only
      }
      if (!this.hasJoinedOnce || this.state.streams.length === 0) { return; }
      const reference = this.lastPartAt > 0 ? this.lastPartAt : this.joinedAt;
      if (reference > 0 && Date.now() - reference >= STREAM_STALL_MS) {
        this.recovering = true;
        this.setMediaStatus(str('lv_resyncing'), LIVE_PHASE_RECOVERING);
        this.showRecoveryUi(0);
        this.session?.resumeMedia();
        this.restoreSurface();
        this.applyCurrentVideoChannel(true);
        this.scheduleRecovery(3000, '直播分片长时间无数据'); // i18n-exempt: diagnostic trace tag, console only
      }
    }, HEALTH_INTERVAL_MS);
  }

  private async refreshGroupCall(reason: string): Promise<void> {
    if (!this.pageActive || this.groupCallId <= 0 || this.groupCallRefreshInFlight) { return; }
    this.groupCallRefreshInFlight = true;
    try {
      const groupCall = await getGroupCall(getTdClient(), this.groupCallId);
      if (!this.pageActive) { return; }
      this.headerStateResolved = true;
      this.headerQueryFailed = false;
      const canBeManaged = (groupCall['can_be_managed'] as boolean | undefined) ?? false;
      const isOwned = (groupCall['is_owned'] as boolean | undefined) ?? false;
      this.canManageLive = canBeManaged || isOwned;
      this.isOwner = isOwned;
      const nextTitle = (groupCall['title'] as string | undefined) ?? this.state.title;
      if (nextTitle !== '') { liveStreamBackgroundTask.setTitle(nextTitle); }
      const next: LiveStreamState = {
        title: nextTitle,
        isActive: (groupCall['is_active'] as boolean | undefined) ?? this.state.isActive,
        isRtmpStream: (groupCall['is_rtmp_stream'] as boolean | undefined) ?? true,
        isJoined: (groupCall['is_joined'] as boolean | undefined) ?? this.state.isJoined,
        needRejoin: (groupCall['need_rejoin'] as boolean | undefined) ?? this.state.needRejoin,
        canSendMessages: (groupCall['can_send_messages'] as boolean | undefined) ?? false,
        areMessagesAllowed: (groupCall['are_messages_allowed'] as boolean | undefined) ?? false,
        participantCount: (groupCall['participant_count'] as number | undefined) ??
          this.state.participantCount,
        streams: this.state.streams,
        error: this.state.error,
        canBeManaged,
        isOwned,
        canToggleAreMessagesAllowed: (groupCall['can_toggle_are_messages_allowed'] as boolean | undefined) ?? false,
        muteNewParticipants: (groupCall['mute_new_participants'] as boolean | undefined) ?? false,
        canToggleMuteNewParticipants: (groupCall['can_toggle_mute_new_participants'] as boolean | undefined) ?? false,
        scheduledStartDate: (groupCall['scheduled_start_date'] as number | undefined) ?? 0,
        enabledStartNotification: (groupCall['enabled_start_notification'] as boolean | undefined) ?? false,
        recordDuration: (groupCall['record_duration'] as number | undefined) ?? 0,
        isVideoRecorded: (groupCall['is_video_recorded'] as boolean | undefined) ?? false,
        canDeleteMessages: (groupCall['can_delete_messages'] as boolean | undefined) ?? false
      };
      if (this.liveStore !== null) {
        this.liveStore.applyGroupCall(groupCall);
      } else {
        this.onLiveState(next);
      }
      logI(
        `[RtmpLiveStream] health reason=${reason} active=${next.isActive} joined=${next.isJoined} ` +
        `needRejoin=${next.needRejoin} admin=${this.canManageLive} ` +
        `canBeManaged=${canBeManaged} isOwned=${isOwned} ` +
        `lastPartAgo=${this.lastPartAt > 0 ? Date.now() - this.lastPartAt : -1}`
      );
    } catch (caught) {
      const error = caught as TdError;
      if (groupCallGone(error.code ?? 0)) {
        this.headerStateResolved = true;
        this.headerQueryFailed = false;
        this.clearRecoveryTimer();
        this.clearRecoveryUi();
        const endedState: LiveStreamState = {
          title: this.state.title,
          isActive: false,
          isRtmpStream: true,
          isJoined: false,
          needRejoin: false,
          canSendMessages: false,
          areMessagesAllowed: false,
          participantCount: 0,
          streams: this.state.streams,
          error: ''
        };
        this.onLiveState(endedState);
        return;
      }
      if (!this.hasJoinedOnce) { this.headerQueryFailed = true; }
      logE(`[RtmpLiveStream] health check failed reason=${reason}: ${error.message}`);
    } finally {
      this.groupCallRefreshInFlight = false;
    }
  }

  private resumeAfterForeground(): void {
    if (!this.appIsForeground) { return; }
    const now = Date.now();
    if (now - this.lastForegroundResumeAt < 400) { return; }
    this.lastForegroundResumeAt = now;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (this.pausedForBackground) {
      this.pausedForBackground = false;
      setLiveStreamKeepScreenOn(ctx, true);
      liveStreamBackgroundTask.start(ctx, false, false, this.displayTitle());
      this.channelMessageStore?.resumeOpenChat();
      this.channelMessageStore?.refreshLatest();
      this.replaceSession('切回前台重连'); // i18n-exempt: diagnostic trace tag, console only
      this.refreshGroupCall('切回前台重连'); // i18n-exempt: diagnostic trace tag, console only
      return;
    }
    liveStreamBackgroundTask.start(ctx, false, false, this.displayTitle());
    this.channelMessageStore?.resumeOpenChat();
    this.channelMessageStore?.refreshLatest();
    this.session?.resumeMedia();
    this.restoreSurface();
    this.applyCurrentVideoChannel(true);
    this.refreshGroupCall('回到前台'); // i18n-exempt: diagnostic trace tag, console only
    if (this.hasJoinedOnce && this.state.streams.length > 0 &&
      Date.now() - this.lastPartAt >= STREAM_STALL_MS) {
      this.recovering = true;
      this.showRecoveryUi(0);
      this.scheduleRecovery(2500, '前台恢复后直播流未恢复'); // i18n-exempt: diagnostic trace tag, console only
    }
  }

  private sendMessage(text?: string): void {
    if (this.sending || !this.interactionPresentation().composerEnabled) { return; }
    const value = (text ?? this.draft).trim();
    if (value === '') { return; }
    this.lastFailedInteractionText = value;
    this.interactionSendError = '';
    const callStore = this.messageStore;
    const callCanSend = this.state.areMessagesAllowed && this.state.canSendMessages && callStore !== null;
    if (!callCanSend) {
      // Decision 1A: NEVER silently post live comments/emojis to channel history.
      if (this.channelCanSendMessages && this.channelMessageStore !== null) {
        this.pendingFallbackText = value;
        this.openSheet('fallback');
      } else {
        this.interactionSendError = str('lv_no_message_channel');
      }
      return;
    }
    this.sending = true;
    callStore.send(value).then((): void => {
      if (text === undefined) { this.draft = ''; }
      this.pendingFallbackText = '';
    }).catch((caught: Error): void => {
      // Preserve draft & surface explicit retry + optional confirmed fallback to channel.
      this.pendingFallbackText = value;
      this.interactionSendError = str('lv_send_failed', caught.message);
    }).finally((): void => {
      this.sending = false;
    });
  }

  private confirmSendFallbackToChannel(): void {
    const value = this.pendingFallbackText.trim();
    const channelStore = this.channelMessageStore;
    this.closeSheet();
    if (value === '' || !this.channelCanSendMessages || channelStore === null || this.sending) {
      return;
    }
    this.sending = true;
    channelStore.sendAsync(value).then((): void => {
      if (this.draft.trim() === value) { this.draft = ''; }
      this.interactionSendError = '';
      this.pendingFallbackText = '';
      showToast(str('lv_fallback_sent'), 1400);
    }).catch((caught: Error): void => {
      this.interactionSendError = str('lv_send_failed', caught.message);
    }).finally((): void => {
      this.sending = false;
    });
  }

  private retryInteractionSend(): void {
    if (this.lastFailedInteractionText === '' || this.sending) { return; }
    this.sendMessage(this.lastFailedInteractionText);
  }

  private leave(): void {
    if (this.groupCallId <= 0) {
      this.getUIContext().getRouter().back();
      return;
    }
    if (this.leaveDialogOpen || this.minimizeInProgress || this.endingLive) { return; }
    this.openSheet(this.canManageLive ? 'manage' : 'leave');
  }

  private endLiveForEveryone(): void {
    if (this.endingLive || this.groupCallId <= 0) { return; }
    this.endingLive = true;
    this.setMediaStatus(str('lv_ending'));
    endGroupCall(getTdClient(), this.groupCallId).then((): void => {
      this.setMediaStatus(str('lfw_ended'));
      this.leaveNow();
    }).catch((error: Error): void => {
      this.endingLive = false;
      this.setMediaStatus(str('lv_end_failed', error.message));
    });
  }

  private leaveNow(): void {
    if (this.isFullscreen) {
      this.isFullscreen = false;
      this.fullscreenPanelOpen = false;
      setLiveStreamFullscreen(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    }
    this.getUIContext().getRouter().back();
  }

  private async minimizeToPip(): Promise<void> {
    if (!systemPipManager.isSupported()) { return; }
    const session = this.session;
    if (session === null) {
      this.setMediaStatus(str('lv_not_ready'));
      return;
    }
    if (this.minimizeInProgress || this.leaveDialogOpen || this.endingLive ||
      this.groupCallId <= 0 || !this.headerPresentation().actionsEnabled) { return; }
    this.minimizeInProgress = true;
    const descriptor: FloatingLiveDescriptor = {
      groupCallId: this.groupCallId,
      chatId: this.chatId,
      isRtmp: true,
      title: this.displayTitle(),
      participantCount: this.displayParticipantCount(),
      primarySource: null
    };
    const handoff: FloatingLiveSessionHandoff = {
      descriptor,
      session,
      liveState: this.state,
      isMuted: true,
      mediaConnected: !this.recovering,
      hasJoinedOnce: this.hasJoinedOnce,
      visualReady: this.visualMediaReady,
      videoAspectRatio: this.videoAspectRatio,
      localVideoMode: 0,
      localVideoActive: false,
      desiredLocalVideoMode: 0,
      screenShareActive: false,
      screenShareDesired: false,
      uiSnapshot: {
        channelAvatarPath: this.channelAvatarPath,
        channelMemberCount: this.channelMemberCount,
        channelCanSendMessages: this.channelCanSendMessages,
        channelMessages: this.channelMessages.slice(),
        groupCallMessages: this.groupCallMessages.slice()
      }
    };
    const abilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    await systemPipManager.unregisterAsync('rtmp_live_viewer');
    if (!this.pageActive || this.session !== session || this.endingLive) {
      this.minimizeInProgress = false;
      return;
    }
    this.pipActive = false;
    this.pipSurfaceBinding = null;
    const started = await floatingLiveWindow.startSystemPipSeamless(abilityContext, handoff);
    if (!started) {
      this.minimizeInProgress = false;
      this.restoreSurface();
      this.syncSystemPip();
      this.setMediaStatus(str('lv_no_floating_window'));
      return;
    }
    this.session = null;
    this.pageActive = false;
    this.sessionSequence += 1;
    this.clearRecoveryTimer();
    if (this.isFullscreen) {
      this.isFullscreen = false;
      this.fullscreenPanelOpen = false;
      setLiveStreamFullscreen(abilityContext, false);
    }
    if (this.fullscreenTransitionTimer !== -1) {
      clearTimeout(this.fullscreenTransitionTimer);
      this.fullscreenTransitionTimer = -1;
    }
    this.fullscreenTransitioning = false;
    this.leavingForFloating = true;
    this.getUIContext().getRouter().back();
  }

  private toggleFullscreen(): void {
    if (this.fullscreenTransitioning) { return; }
    const next = !this.isFullscreen;
    if (next && !this.canEnterFullscreen()) { return; }
    this.fullscreenPanelOpen = false;
    this.fullscreenControlsVisible = true;
    this.fullscreenMessagePreview = '';
    this.fullscreenTransitioning = true;
    this.fullscreenTransitionLabel = next ? str('lv_entering_fullscreen') : str('lv_exiting_fullscreen');
    this.isFullscreen = next;
    setLiveStreamFullscreen(
      this.getUIContext().getHostContext() as common.UIAbilityContext, next,
      next ? this.videoAspectRatio : 0
    );
    syncLiveStatusBar(
      this.getUIContext().getHostContext() as common.UIAbilityContext,
      this.appDark || next
    );
    if (this.fullscreenTransitionTimer !== -1) {
      clearTimeout(this.fullscreenTransitionTimer);
    }
    this.fullscreenTransitionTimer = setTimeout((): void => {
      this.fullscreenTransitionTimer = -1;
      if (!this.pageActive) { return; }
      this.fullscreenTransitioning = false;
      this.fullscreenTransitionLabel = '';
    }, powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 320));
  }

  private canEnterFullscreen(): boolean {
    return this.groupCallId > 0 && this.displayHasVideo() &&
      (this.visualMediaReady || (this.hasJoinedOnce && this.recovering));
  }

  private displayHasVideo(): boolean {
    return this.hasVideo || (this.recovering && this.hadVisualMedia);
  }

  private displayTitle(): string {
    if (this.state.title !== '') { return this.state.title; }
    if (this.initialTitle !== '') { return this.initialTitle; }
    return this.groupCallId > 0 ? str('lv_channel_stream') : str('lv_cannot_open');
  }

  // Text and phase are set together and only here, so the two cannot drift
  // apart. The header classifies state from the phase; before this it matched
  // substrings of the sentence, which both misfired and would have broken
  // silently once this page was translated.
  private setMediaStatus(text: string, phase: string = LIVE_PHASE_NONE): void {
    this.mediaStatus = text;
    this.mediaPhase = phase;
  }

  private displayParticipantCount(): number {
    return this.headerStateResolved
      ? this.state.participantCount
      : Math.max(this.state.participantCount, this.initialParticipantCount);
  }

  private headerPresentation(): LiveViewerHeaderPresentation {
    return liveViewerHeaderPresentation({
      valid: this.groupCallId > 0,
      resolved: this.headerStateResolved,
      queryFailed: this.headerQueryFailed,
      active: this.state.isActive,
      joined: this.state.isJoined,
      joinedOnce: this.hasJoinedOnce,
      recovering: this.recoveryUiVisible || this.recoveryInFlight,
      ending: this.endingLive,
      terminalError: this.terminalError,
      reconnectAttempt: this.reconnectAttempt,
      retrySeconds: this.retrySeconds,
      canMinimize: this.session !== null && !this.terminalError,
      participantCount: this.displayParticipantCount(),
      mediaPhase: this.mediaPhase
    });
  }

  private mediaPresentation(): LiveViewerMediaPresentation {
    return liveViewerMediaPresentation({
      mode: 'rtmp',
      valid: this.groupCallId > 0,
      resolved: this.headerStateResolved,
      active: this.state.isActive,
      joined: this.state.isJoined,
      joinedOnce: this.hasJoinedOnce,
      recovering: this.recoveryUiVisible || this.recoveryInFlight,
      ending: this.endingLive,
      terminalError: this.terminalError,
      reconnectAttempt: this.reconnectAttempt,
      retrySeconds: this.retrySeconds,
      retryable: !this.recoveryInFlight && !this.terminalError,
      hasVideo: this.displayHasVideo(),
      visualReady: this.visualMediaReady || (this.recovering && this.hadVisualMedia),
      participantCount: this.displayParticipantCount(),
      mediaPhase: this.mediaPhase,
      error: this.connectionError !== '' ? this.connectionError : this.state.error
    });
  }

  private interactionPresentation(): LiveInteractionPresentation {
    const callCanSend = this.state.areMessagesAllowed && this.state.canSendMessages;
    return liveInteractionPresentation({
      valid: this.groupCallId > 0,
      resolved: this.headerStateResolved,
      active: this.state.isActive,
      joined: this.state.isJoined,
      joinedOnce: this.hasJoinedOnce,
      recovering: this.recovering,
      messagesAllowed: this.state.areMessagesAllowed || this.channelCanSendMessages,
      canSendMessages: callCanSend || this.channelCanSendMessages,
      messageCount: this.messages.length,
      channelAttached: this.channelMessageStore !== null,
      channelHistoryState: this.channelHistoryState,
      channelHistoryError: this.channelHistoryError
    });
  }

  private interactionStatusColor(): string {
    const tone = this.interactionPresentation().statusTone;
    if (tone === 'live') { return lvAccent(this.appDark); }
    if (tone === 'accent') { return lvAccent(this.appDark); }
    return lvTextSecondary(this.appDark);
  }

  private interactionStatusBackground(): string {
    const tone = this.interactionPresentation().statusTone;
    if (tone === 'live' || tone === 'accent') { return lvAccentWash(this.appDark); }
    return lvSurfaceBg(this.appDark);
  }

  private headerDotColor(): string {
    const kind = this.headerPresentation().kind;
    if (kind === 'error' || kind === 'ending') { return lvLiveDotRed(); }
    if (kind === 'ended' || kind === 'invalid') { return lvTextSecondary(this.appDark); }
    if (kind === 'waiting') { return '#DC9334'; }
    if (kind === 'audio') { return lvAccent(this.appDark); }
    return lvLiveDotRed();
  }

  private portraitMediaHeight(): number {
    if (this.keyboardHeightVp > 0) {
      return this.screenH < 790 ? 98 : 134;
    }
    return this.screenH < 790 ? 184 : 212;
  }

  private retryLiveConnection(): void {
    if (!this.headerPresentation().retryable && !this.mediaPresentation().retryable) { return; }
    const queryOnly = this.headerQueryFailed && this.session !== null &&
      this.connectionError === '' && !this.recoveryUiVisible;
    this.headerQueryFailed = false;
    this.connectionError = '';
    this.refreshGroupCall('顶部状态手动重试'); // i18n-exempt: diagnostic trace tag, console only
    if (queryOnly || this.recoveryInFlight || this.terminalError) { return; }
    this.clearRecoveryTimer();
    this.recovering = this.hasJoinedOnce;
    this.showRecoveryUi(this.hasJoinedOnce ? 0 : 700);
    this.replaceSession('用户手动重试'); // i18n-exempt: diagnostic trace tag, console only
  }

  @Builder
  headerMoreMenu() {
    Menu() {
      if (this.canManageLive) {
        MenuItem({ content: $r('app.string.lv_rtmp_credentials_title') })
          .onClick((): void => { this.openSheet('rtmpUrl'); });
        MenuItem({ content: $r('app.string.lv_room_settings_title') })
          .onClick((): void => { this.openSheet('roomSettings'); });
      }
      if (systemPipManager.isSupported()) {
        MenuItem({ content: $r('app.string.pip_system_window') })
          .enabled(this.headerPresentation().actionsEnabled && !this.minimizeInProgress && !this.leaveDialogOpen)
          .onClick((): void => { this.minimizeToPip(); });
      }
      MenuItem({ content: this.canManageLive ? $r('app.string.lv_manage_or_leave') : $r('app.string.lv_leave') })
        .enabled(!this.leaveDialogOpen && !this.endingLive)
        .onClick((): void => this.leave());
    }
  }

  private syncSystemPip(): void {
    if (
      !this.pageActive ||
      this.session === null ||
      this.groupCallId <= 0 ||
      this.leavingForFloating ||
      this.endingLive ||
      this.terminalError ||
      (this.hasJoinedOnce && this.headerStateResolved && !this.state.isActive)
    ) {
      systemPipManager.unregister('rtmp_live_viewer');
      return;
    }
    const hasVideo = this.hasVideo ||
      this.state.streams.some((s: GroupCallStreamInfo): boolean => s.channelId !== 0);
    const ratio = this.videoAspectRatio > 0 ? this.videoAspectRatio : (16 / 9);
    systemPipManager.registerOrUpdate({
      ownerId: 'rtmp_live_viewer',
      kind: hasVideo ? 'live_video' : 'live_audio',
      templateType: PiPWindow.PiPTemplateType.VIDEO_LIVE,
      controlGroups: [],
      contentWidth: hasVideo ? Math.round(720 * Math.max(0.5, ratio)) : 640,
      contentHeight: hasVideo ? 720 : 360,
      // 未主动点小窗时，上划切后台不自动弹系统小窗，默认暂停并在回前台重连。
      autoStartEnabled: false,
      audioCard: hasVideo ? undefined : {
        title: this.displayTitle(),
        subtitle: this.headerPresentation().statusText,
        badge: 'LIVE',
        accentColor: '#FF78DFBF'
      },
      onAttachPipSurface: (surfaceId: string, width: number, height: number): void => {
        this.pipSurfaceBinding = { surfaceId, width, height };
        this.bindPipSurface();
      },
      onPipSizeChanged: (width: number, height: number): void => {
        if (this.pipSurfaceBinding !== null && width > 0 && height > 0) {
          this.pipSurfaceBinding = { surfaceId: this.pipSurfaceBinding.surfaceId, width, height };
          this.bindPipSurface();
        }
      },
      onDetachPipSurface: (): void => {
        this.pipActive = false;
        this.pipSurfaceBinding = null;
        this.restoreSurface();
      },
      onPipActiveChanged: (active: boolean): void => {
        this.pipActive = active;
        if (active) {
          this.bindPipSurface();
        } else {
          this.pipSurfaceBinding = null;
          this.restoreSurface();
        }
      },
      onPipDismissed: (): void => {
        this.leaveNow();
      }
    });
  }

  onBackPress(): boolean {
    if (this.minimizeInProgress) {
      return true;
    }
    if (this.activeSheetOpen) {
      this.closeSheet();
      return true;
    }
    if (this.fullscreenPanelOpen) {
      this.fullscreenPanelOpen = false;
      return true;
    }
    if (this.isFullscreen) {
      this.toggleFullscreen();
      return true;
    }
    this.leave();
    return true;
  }

  aboutToDisappear(): void {
    this.releaseBannerQuiet?.();
    this.releaseBannerQuiet = null;
    this.unbindKeyboardListener();
    systemPipManager.unregister('rtmp_live_viewer');
    this.interactionSnapshotReady = false;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (!this.leavingForFloating) {
      setLiveStreamKeepScreenOn(ctx, false);
      syncLiveStatusBar(ctx, this.appDark);
    }
    if (this.isFullscreen) {
      this.isFullscreen = false;
      this.fullscreenPanelOpen = false;
      setLiveStreamFullscreen(ctx, false);
    }
    if (this.fullscreenTransitionTimer !== -1) {
      clearTimeout(this.fullscreenTransitionTimer);
      this.fullscreenTransitionTimer = -1;
    }
    this.fullscreenTransitioning = false;
    this.pageActive = false;
    this.sessionSequence += 1;
    this.clearRecoveryTimer();
    this.clearRecoveryUi();
    this.clearInteractionScrollTimers();
    if (this.healthTimer !== -1) { clearInterval(this.healthTimer); this.healthTimer = -1; }
    if (this.fullscreenPreviewTimer !== -1) {
      clearTimeout(this.fullscreenPreviewTimer);
      this.fullscreenPreviewTimer = -1;
    }
    if (this.offLive !== null) { this.offLive(); this.offLive = null; }
    if (this.offMessages !== null) { this.offMessages(); this.offMessages = null; }
    if (this.offMessageError !== null) { this.offMessageError(); this.offMessageError = null; }
    if (this.offChannelMessages !== null) { this.offChannelMessages(); this.offChannelMessages = null; }
    this.liveStore?.dispose();
    this.liveStore = null;
    this.messageStore?.close();
    this.messageStore = null;
    this.channelMessageStore?.close();
    this.channelMessageStore = null;
    this.groupCallMessages = [];
    this.channelMessages = [];
    if (this.session !== null) {
      this.session.clearVideo();
      this.session.stop();
      this.session = null;
    }
    this.surfaceBinding = null;
    if (!this.leavingForFloating) { liveStreamBackgroundTask.stop(); }
    if (this.groupCallId > 0 && !this.leavingForFloating) {
      leaveGroupCall(getTdClient(), this.groupCallId).catch((error: Error): void => {
        logE(`RtmpLiveStream.leaveGroupCall failed: ${error.message}`);
      });
    }
  }

  @Builder
  header() {
    LiveViewerHeader({
      dark: this.appDark,
      title: this.displayTitle(),
      statusText: this.headerPresentation().statusText,
      dotColor: this.headerDotColor(),
      dotPulsing: this.headerPresentation().pulse,
      badgeText: this.canManageLive ? str('ga_admin') : '',
      showPip: systemPipManager.isSupported(),
      pipEnabled: this.headerPresentation().actionsEnabled && !this.minimizeInProgress && !this.leaveDialogOpen,
      retryable: this.headerPresentation().retryable,
      onBack: (): void => this.leave(),
      onPip: (): void => { this.minimizeToPip(); },
      onMore: (): void => {},
      onRetryStatus: (): void => this.retryLiveConnection()
    });
  }

  @Builder
  headerBarWithMenu() {
    Stack({ alignContent: Alignment.End }) {
      this.header();
      // Bind menu directly onto the right-most 42vp circular button hit zone
      Row() {}
        .width(42).height(42).margin({ right: 13, bottom: 4 })
        .borderRadius(21)
        .backgroundColor(Color.Transparent)
        .enabled(this.groupCallId > 0 && !this.minimizeInProgress)
        .accessibilityText($r('app.string.lv_more_actions'))
        .bindMenu(this.headerMoreMenu());
    }.width('100%').height(64);
  }

  @Builder
  interactionHeader() {
    Row({ space: 10 }) {
      Text($r('app.string.lv_interactions'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(lvTextPrimary(this.appDark));
      Column().layoutWeight(1).height(1).backgroundColor(lvHairline(this.appDark));
      Row({ space: 5 }) {
        LivePulseDot({
          dotSize: 5,
          dotColor: this.interactionStatusColor(),
          pulsing: this.interactionPresentation().statusTone === 'live'
        });
        Text(this.interactionPresentation().statusText)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.interactionStatusColor());
      }
      .padding({ left: 8, right: 9, top: 3, bottom: 3 })
      .backgroundColor(this.interactionStatusBackground())
      .borderRadius(12);
    }
    .width('100%')
    .height(this.keyboardHeightVp > 0 ? 40 : 48)
    .padding({ left: 18, right: 18 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(lvPageBg(this.appDark));
  }

  private openInteractionLink(url: string): void {
    openWebUrl(this.getUIContext().getHostContext() as common.UIAbilityContext, url);
  }

  @Builder
  comments() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.messages.length === 0) {
        Column({ space: 7 }) {
          if (this.interactionPresentation().showProgress) {
            LoadingProgress().width(28).height(28).color(lvAccent(this.appDark));
          } else {
            SymbolGlyph($r('sys.symbol.message')).fontSize(30).fontColor([lvTextSecondary(this.appDark)]);
          }
          Text(this.interactionPresentation().emptyTitle)
            .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.appDark));
          Text(this.interactionPresentation().emptyDetail)
            .fontSize(12.5).fontColor(lvTextSecondary(this.appDark));
          if (this.interactionPresentation().showHistoryRetry) {
            Button($r('app.string.lv_retry_history'))
              .height(34).fontSize(12.5)
              .padding({ left: 14, right: 14 }).borderRadius(17)
              .backgroundColor(lvAccentWash(this.appDark))
              .fontColor(lvAccent(this.appDark))
              .onClick((): void => this.retryChannelHistory());
          }
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center);
      }
      List({ scroller: this.commentScroller, space: 2 }) {
        if (this.messages.length > 0 && this.interactionPresentation().showHistoryRetry) {
          ListItem() {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(14).fontColor([lvOrange(this.appDark)]);
              Text($r('app.string.lv_history_failed'))
                .fontSize(12.5).fontColor(lvOrange(this.appDark)).layoutWeight(1);
              Text($r('app.string.settings_retry'))
                .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(lvOrange(this.appDark));
            }
            .width('100%').height(38).padding({ left: 12, right: 12 }).margin({ bottom: 6 })
            .backgroundColor(lvPeach(this.appDark)).borderRadius(12)
            .onClick((): void => this.retryChannelHistory());
          }
        }
        LazyForEach(this.messagesData, (message: LiveInteractionEntry) => {
          ListItem() {
            LiveInteractionBubble({
              message: message,
              animateIn: this.messagesData.isFresh(message.key),
              onLinkTap: (url: string): void => this.openInteractionLink(url)
            });
          }
        }, (message: LiveInteractionEntry, index: number): string =>
          guardKey(this.messagesData.keyTableId, index, interactionKey(message)))
      }
      .width('100%').height('100%').cachedCount(6)
      .padding({ left: 18, right: 18, top: 4, bottom: 8 })
      .edgeEffect(EdgeEffect.Spring)
      .scrollBar(BarState.Off)
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.interactionTouchActive = true;
          this.programmaticScrollUntil = 0;
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.interactionTouchActive = false;
          this.refreshInteractionAtBottom();
        }
      })
      .onScrollIndex((): void => this.refreshInteractionAtBottom())
      .onDidScroll((scrollOffset: number, scrollState: ScrollState): void => {
        this.refreshInteractionAtBottom(scrollOffset, scrollState === ScrollState.Scroll);
      });

      if (this.interactionUnreadCount > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(13).fontColor([lvAccent(this.appDark)]);
          Text(plural('lv_new_interactions', this.interactionUnreadCount, this.interactionUnreadCount))
            .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(lvAccent(this.appDark));
        }
        .height(34).padding({ left: 12, right: 13 }).margin({ bottom: 10 })
        .backgroundColor(lvPageBg(this.appDark)).borderRadius(17)
        .border({ width: 1, color: lvHairline(this.appDark) })
        .shadow({ radius: 10, color: '#1A0B3022', offsetX: 0, offsetY: 3 })
        .onClick((): void => this.scrollToInteractionTail())
        .transition(
          TransitionEffect.translate({ y: 8 }).combine(TransitionEffect.OPACITY).animation({
            duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 160), curve: Curve.EaseOut
          })
        );
      }
    }
    .width('100%').layoutWeight(1).backgroundColor(lvPageBg(this.appDark));
  }

  @Builder
  composer() {
    if (this.interactionPresentation().composerEnabled) {
      Column({ space: 8 }) {
        if (this.interactionSendError !== '') {
          Column({ space: 4 }) {
            Row({ space: 7 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(14).fontColor([lvRed(this.appDark)]);
              Text(this.interactionSendError)
                .fontSize(12).fontColor(lvRed(this.appDark))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
              Text($r('app.string.settings_retry'))
                .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor(lvRed(this.appDark))
                .padding({ left: 8, right: 4, top: 4, bottom: 4 })
                .onClick((): void => this.retryInteractionSend());
            }
            .width('100%').padding({ left: 12, right: 10, top: 8, bottom: 8 })
            .borderRadius(12).backgroundColor(lvRose(this.appDark));

            if (this.channelCanSendMessages && this.pendingFallbackText !== '') {
              Row() {
                Blank();
                Text(str('lv_send_to_channel_instead'))
                  .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(lvAccent(this.appDark))
                  .padding({ left: 8, right: 4, top: 2, bottom: 2 })
                  .onClick((): void => { this.openSheet('fallback'); });
              }.width('100%');
            }
          }.width('100%');
        }

        if (this.keyboardHeightVp === 0) {
          Row({ space: 10 }) {
            ForEach(QUICK_REACTIONS, (emoji: string) => {
              Text(emoji).fontSize(20).textAlign(TextAlign.Center)
                .width(44).height(34)
                .backgroundColor(lvSurfaceBg(this.appDark))
                .borderRadius(15)
                .enabled(!this.sending)
                .onClick((): void => this.sendMessage(emoji));
            }, (emoji: string): string => emoji)
            Blank();
            Text($r('app.string.lv_dest_live_room'))
              .fontSize(11.5)
              .fontColor(lvTextSecondary(this.appDark));
          }
          .width('100%').alignItems(VerticalAlign.Center);
        }

        Row({ space: 9 }) {
          TextInput({ text: this.draft, placeholder: $r('app.string.lv_say_something') })
            .layoutWeight(1).height(46)
            .fontSize(15.5)
            .fontColor(lvTextPrimary(this.appDark))
            .placeholderColor(lvTextSecondary(this.appDark))
            .backgroundColor(lvSurfaceBg(this.appDark))
            .borderRadius(23)
            .padding({ left: 16, right: 16 })
            .enterKeyType(EnterKeyType.Send)
            .onChange((value: string): void => { this.draft = value; })
            .onSubmit((): void => this.sendMessage());

          Button({ type: ButtonType.Circle }) {
            if (this.sending) {
              LoadingProgress().width(18).height(18).color(this.appDark ? '#151B19' : Color.White);
            } else {
              SymbolGlyph($r('sys.symbol.arrow_up'))
                .fontSize(18)
                .fontColor([this.draft.trim() === ''
                  ? lvTextSecondary(this.appDark)
                  : (this.appDark ? '#151B19' : Color.White)]);
            }
          }
          .width(46).height(46)
          .backgroundColor(this.draft.trim() === '' || this.sending
            ? lvSurfaceBg(this.appDark) : lvAccent(this.appDark))
          .enabled(this.draft.trim() !== '' && !this.sending)
          .onClick((): void => this.sendMessage());
        }.width('100%').alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .padding({
        left: 15, right: 15, top: 8,
        bottom: this.keyboardHeightVp > 0 ? 10 : Math.max(14, this.bottomSafe + 6)
      })
      .backgroundColor(lvPageBg(this.appDark))
      .border({ width: { top: 0.5 }, color: lvHairline(this.appDark) });
    } else {
      Row({ space: 7 }) {
        if (this.interactionPresentation().showProgress) {
          LoadingProgress().width(16).height(16).color(lvAccent(this.appDark));
        } else {
          SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(15).fontColor([lvTextSecondary(this.appDark)]);
        }
        Text(this.interactionPresentation().composerHint)
          .fontSize(13.5).fontColor(lvTextSecondary(this.appDark));
      }
      .width('100%').height(52 + Math.max(0, this.bottomSafe))
      .padding({ left: 16, right: 16, bottom: Math.max(0, this.bottomSafe) })
      .justifyContent(FlexAlign.Center)
      .backgroundColor(lvPageBg(this.appDark))
      .border({ width: { top: 0.5 }, color: lvHairline(this.appDark) });
    }
  }

  @Builder
  activeSheetBuilder() {
    if (this.activeSheetKind === 'fallback') {
      LiveConfirmSheetBody({
        dark: this.appDark,
        title: str('lv_fallback_title'),
        targetName: this.displayTitle(),
        targetSubtitle: this.channelMemberCount > 0
          ? str('ga_count_people', String(this.channelMemberCount)) : '',
        targetAvatar: this.channelAvatarPath,
        targetSeed: this.chatId,
        previewText: this.pendingFallbackText,
        noticeText: str('lv_fallback_warn'),
        noticeTone: 'warn',
        cancelText: str('lv_fallback_cancel'),
        confirmText: str('lv_fallback_confirm'),
        danger: false,
        busy: this.sending,
        onCancel: (): void => { this.closeSheet(); },
        onConfirm: (): void => { this.confirmSendFallbackToChannel(); }
      });
    } else if (this.activeSheetKind === 'rtmpUrl') {
      LiveRtmpUrlSheetBody({
        dark: this.appDark,
        rtmpUrl: this.rtmpUrl,
        loading: this.rtmpUrlLoading,
        isOwner: this.isOwner,
        onClose: (): void => { this.closeSheet(); },
        onReload: (): void => { this.loadRtmpUrl(); },
        onResetKey: (): void => { this.resetRtmpStreamKey(); }
      });
    } else if (this.activeSheetKind === 'roomSettings') {
      LiveRoomSettingsSheetBody({
        dark: this.appDark,
        isRtmp: true,
        initialTitle: this.displayTitle(),
        canToggleMessages: this.state.canToggleAreMessagesAllowed ?? this.canManageLive,
        areMessagesAllowed: this.state.areMessagesAllowed,
        canToggleMuteNew: false,
        muteNewParticipants: false,
        busy: this.roomSettingsBusy,
        onClose: (): void => { this.closeSheet(); },
        onSaveTitle: (t: string): void => { this.saveRoomTitle(t); },
        onToggleMessages: (v: boolean): void => { this.toggleRoomMessagesAllowed(v); },
        onCopyInviteLink: (): void => { this.copyInviteLink(); }
      });
    } else if (this.activeSheetKind === 'manage') {
      Column({ space: 12 }) {
        LiveSheetHeader({
          dark: this.appDark,
          title: str('lv_manage_live_title'),
          onClose: (): void => { this.closeSheet(); }
        });
        Row({ space: 12 }) {
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.arrow_right_circle')).fontSize(20).fontColor([lvAccent(this.appDark)]);
          }.width(40).height(40).borderRadius(14).backgroundColor(lvAccentWash(this.appDark));
          Column({ space: 2 }) {
            Text($r('app.string.lv_leave_only_me')).fontSize(16).fontWeight(FontWeight.Medium)
              .fontColor(lvTextPrimary(this.appDark));
            Text($r('app.string.lv_leave_only_me_sub')).fontSize(12.5)
              .fontColor(lvTextSecondary(this.appDark));
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([lvTextSecondary(this.appDark)]);
        }.width('100%').padding({ top: 8, bottom: 8 })
          .onClick((): void => {
            this.closeSheet();
            this.leaveNow();
          });

        Row({ space: 12 }) {
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.stop_circle')).fontSize(20).fontColor([lvRed(this.appDark)]);
          }.width(40).height(40).borderRadius(14).backgroundColor(lvRose(this.appDark));
          Column({ space: 2 }) {
            Text($r('app.string.cpp_end_live_all')).fontSize(16).fontWeight(FontWeight.Medium)
              .fontColor(lvRed(this.appDark));
            Text($r('app.string.lv_end_all_sub')).fontSize(12.5)
              .fontColor(lvTextSecondary(this.appDark));
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([lvTextSecondary(this.appDark)]);
        }.width('100%').padding({ top: 8, bottom: 8 })
          .onClick((): void => { this.activeSheetKind = 'confirmEnd'; });

        Button(str('lv_continue_live'))
          .width('100%').height(46).borderRadius(23)
          .backgroundColor(lvSurfaceBg(this.appDark)).fontColor(lvTextPrimary(this.appDark))
          .onClick((): void => { this.closeSheet(); });
      }.width('100%').padding({ left: 20, right: 20, top: 8, bottom: 26 });
    } else if (this.activeSheetKind === 'confirmEnd') {
      LiveConfirmSheetBody({
        dark: this.appDark,
        title: str('lv_end'),
        targetName: this.displayTitle(),
        targetSubtitle: this.displayParticipantCount() > 0
          ? str('lv_online_count_short', String(this.displayParticipantCount())) : '',
        targetAvatar: this.channelAvatarPath,
        targetSeed: this.chatId,
        noticeText: str('cpp_end_live_body'),
        noticeTone: 'danger',
        cancelText: str('cancel'),
        confirmText: str('lv_end_confirm_all'),
        danger: true,
        busy: this.endingLive,
        onCancel: (): void => { this.closeSheet(); },
        onConfirm: (): void => {
          this.closeSheet();
          this.endLiveForEveryone();
        }
      });
    } else {
      LiveConfirmSheetBody({
        dark: this.appDark,
        title: str('lv_leave_live_q'),
        targetName: this.displayTitle(),
        targetSubtitle: this.displayParticipantCount() > 0
          ? str('lv_online_count_short', String(this.displayParticipantCount())) : '',
        targetAvatar: this.channelAvatarPath,
        targetSeed: this.chatId,
        noticeText: str('lv_leave_live_hint'),
        noticeTone: 'info',
        cancelText: str('lv_continue_live'),
        confirmText: str('lv_leave'),
        danger: false,
        onCancel: (): void => { this.closeSheet(); },
        onConfirm: (): void => {
          this.closeSheet();
          this.leaveNow();
        }
      });
    }
  }

  @Builder
  fullscreenSidePanel() {
    Column() {
      Row({ space: 8 }) {
        Text($r('app.string.lv_interactions'))
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor(lvTextPrimary(this.appDark))
          .layoutWeight(1);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([lvTextSecondary(this.appDark)]);
        }
        .width(32).height(32).backgroundColor(lvSurfaceBg(this.appDark))
        .onClick((): void => {
          this.getUIContext().animateTo({
            duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 220),
            curve: Curve.EaseOut
          }, (): void => {
            this.fullscreenPanelOpen = false;
          });
        });
      }
      .width('100%').height(52).padding({ left: 16, right: 14 })
      .backgroundColor(lvPageBg(this.appDark));
      this.comments();
      this.composer();
    }
    .width(this.videoAspectRatio > 0 && this.videoAspectRatio < 0.87 ? '85%' : '41%')
    .constraintSize({ maxWidth: 360 })
    .height('100%')
    .backgroundColor(lvPageBg(this.appDark))
    .border({ width: { left: 0.5 }, color: lvHairline(this.appDark) });
  }

  private toggleFullscreenControls(): void {
    if (!this.isFullscreen || this.fullscreenTransitioning) { return; }
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180),
      curve: Curve.EaseOut
    }, (): void => {
      this.fullscreenControlsVisible = !this.fullscreenControlsVisible;
    });
  }

  @Builder
  fullscreenVideo() {
    Row() {
      // Split-shrink: video occupies remaining width cleanly so the interaction panel never covers it.
      Column() {
        FolderStack({ upperItems: ['rtmp_fullscreen_stage'] }) {
          Stack({ alignContent: Alignment.Center }) {
            RtmpVideoStage({
              dark: true,
              presentation: this.mediaPresentation(),
              channelTitle: this.displayTitle(),
              channelAvatar: this.channelAvatarPath,
              channelSeed: this.chatId,
              hasVideo: this.displayHasVideo(),
              recovering: this.recovering,
              fullscreen: true,
              fullscreenAvailable: true,
              canManageLive: this.canManageLive,
              onSurfaceReady: (surfaceId: string, width: number, height: number): void =>
                this.setSurface(surfaceId, width, height),
              onSurfaceGone: (surfaceId: string): void => this.clearSurface(surfaceId),
              onFullscreenToggle: (): void => this.toggleFullscreen(),
              onVideoTap: (): void => this.toggleFullscreenControls(),
              onRetry: (): void => this.retryLiveConnection(),
              onOpenRtmpUrl: (): void => { this.openSheet('rtmpUrl'); }
            });
          }
          .width('100%').height('100%')
          .id('rtmp_fullscreen_stage');

        Column() {
          if (this.fullscreenControlsVisible) {
            Row({ space: 8 }) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(19).fontColor([Color.White]);
              }
              .width(41).height(41).backgroundColor(LV_VIDEO_HUD_BG)
              .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
              .enabled(!this.fullscreenTransitioning)
              .accessibilityText($r('app.string.lv_exit_fullscreen'))
              .onClick((): void => this.toggleFullscreen());

              Row({ space: 6 }) {
                LivePulseDot({
                  dotSize: 6,
                  dotColor: this.headerDotColor(),
                  pulsing: this.headerPresentation().pulse
                });
                Text(this.headerPresentation().fullscreenText)
                  .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(Color.White);
              }
              .height(36).padding({ left: 11, right: 12 })
              .backgroundColor(LV_VIDEO_HUD_BG)
              .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
              .borderRadius(18);

              Blank();

              if (systemPipManager.isSupported() && !this.fullscreenPanelOpen) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.plus_square_on_square')).fontSize(17).fontColor([Color.White]);
                }
                .width(41).height(41).backgroundColor(LV_VIDEO_HUD_BG)
                .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
                .enabled(this.headerPresentation().actionsEnabled && !this.minimizeInProgress &&
                  !this.leaveDialogOpen && !this.fullscreenTransitioning)
                .accessibilityText($r('app.string.pip_system_window'))
                .onClick((): void => { this.minimizeToPip(); });
              }

              if (!this.fullscreenPanelOpen) {
                Button() {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.message')).fontSize(16).fontColor([Color.White]);
                    Text(str('lv_interactions_n', this.messages.length))
                      .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White);
                  }
                }
                .height(41).padding({ left: 14, right: 14 })
                .backgroundColor(LV_VIDEO_HUD_BG)
                .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
                .borderRadius(21)
                .onClick((): void => {
                  this.fullscreenMessagePreview = '';
                  this.fullscreenControlsVisible = true;
                  this.getUIContext().animateTo({
                    duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 220),
                    curve: Curve.EaseOut
                  }, (): void => {
                    this.fullscreenPanelOpen = true;
                  });
                  if (this.interactionAtBottom) {
                    this.scheduleInteractionScrollToBottom(true);
                  }
                });
              }
            }
            .width('100%')
            .transition(TransitionEffect.OPACITY.animation({
              duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
            }));
          }

          Blank();

          if (this.fullscreenMessagePreview !== '' && !this.fullscreenPanelOpen) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.message')).fontSize(15).fontColor(['#B0F7DF']);
              Text(this.fullscreenMessagePreview)
                .fontSize(13.5).fontColor(Color.White).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .constraintSize({ maxWidth: 360 })
            .padding({ left: 12, right: 14, top: 8, bottom: 8 })
            .backgroundColor(LV_VIDEO_HUD_BG)
            .border({ width: 1, color: LV_VIDEO_PILL_BORDER })
            .borderRadius(20)
            .alignSelf(ItemAlign.Start)
            .transition(TransitionEffect.OPACITY.animation({
              duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
            }));
          }
        }
        .width('100%').height('100%')
        .padding({
          left: Math.max(14, this.cutoutLeftSafe + 8),
          right: this.fullscreenPanelOpen ? 12 : Math.max(14, this.cutoutRightSafe + 8),
          // 全屏态系统状态栏已隐藏，只避让实际挖孔（cutoutTopSafe），不再叠加残留的竖屏 topSafeHeight。
          top: Math.max(12, this.cutoutTopSafe + 10),
          bottom: Math.max(14, this.cutoutTopSafe > 0 ? this.bottomSafe + 10 : 14)
        })
        .hitTestBehavior(HitTestMode.Transparent);

        if (this.fullscreenTransitioning) {
          Column({ space: 10 }) {
            LoadingProgress().width(30).height(30).color(Color.White);
            Text(this.fullscreenTransitionLabel)
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White);
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor('#A6000000');
        }
        }
        .alignContent(Alignment.Center)
        .enableAnimation(true)
        .autoHalfFold(true)
        .onHoverStatusChange((param: HoverEventParam): void => {
          this.fullscreenHoverMode = param.isHoverMode;
        })
        .width('100%')
        .height('100%');
      }
      .layoutWeight(1)
      .height('100%')
      .backgroundColor('#060A09');

      if (this.fullscreenPanelOpen) {
        this.fullscreenSidePanel();
      }
    }
    .width('100%').height('100%').backgroundColor('#060A09');
  }

  build() {
    Stack() {
      if (this.isFullscreen) {
        this.fullscreenVideo();
      } else {
        Column() {
          this.headerBarWithMenu();
          Column() {
            RtmpVideoStage({
              dark: this.appDark,
              presentation: this.mediaPresentation(),
              channelTitle: this.displayTitle(),
              channelAvatar: this.channelAvatarPath,
              channelSeed: this.chatId,
              hasVideo: this.displayHasVideo(),
              recovering: this.recovering,
              fullscreen: false,
              fullscreenAvailable: this.canEnterFullscreen(),
              canManageLive: this.canManageLive,
              stageHeight: this.portraitMediaHeight(),
              compact: this.keyboardHeightVp > 0 || this.screenH < 790,
              onSurfaceReady: (surfaceId: string, width: number, height: number): void =>
                this.setSurface(surfaceId, width, height),
              onSurfaceGone: (surfaceId: string): void => this.clearSurface(surfaceId),
              onFullscreenToggle: (): void => this.toggleFullscreen(),
              onRetry: (): void => this.retryLiveConnection(),
              onOpenRtmpUrl: (): void => { this.openSheet('rtmpUrl'); }
            });
          }
          .width('100%')
          .padding({ left: this.keyboardHeightVp > 0 ? 0 : LV_MEDIA_INSET, right: this.keyboardHeightVp > 0 ? 0 : LV_MEDIA_INSET });

          this.interactionHeader();
          this.comments();
          this.composer();
        }
        .width('100%').height('100%');
      }

      if (this.fullscreenTransitioning && !this.isFullscreen) {
        Column({ space: 10 }) {
          LoadingProgress().width(30).height(30).color(Color.White);
          Text(this.fullscreenTransitionLabel)
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White);
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center)
        .backgroundColor('#B8000000');
      }
    }
    .width('100%').height('100%')
    .backgroundColor(this.isFullscreen ? '#060A09' : lvPageBg(this.appDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .padding({ top: this.isFullscreen ? 0 : this.topSafe })
    .bindSheet($$this.activeSheetOpen, this.activeSheetBuilder(), {
      detents: [SheetSize.FIT_CONTENT],
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      showClose: false,
      dragBar: true,
      backgroundColor: lvSheetBg(this.appDark),
      onDisappear: (): void => { this.closeSheet(); }
    });
  }
}
