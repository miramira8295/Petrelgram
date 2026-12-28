import { display, PiPWindow, router, window } from '@kit.ArkUI';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { acquireBannerQuietReason } from '../../services/InAppBannerContext';
import { systemPipManager } from '../../services/SystemPipManager';
import { shouldBindLivePageSurface } from '../../util/systemPipPolicy';
import { LiveStreamStore } from '../../store/LiveStreamStore';
import { GroupCallParticipantsStore } from '../../store/GroupCallParticipantsStore';
import {
  GroupCallMessageEntry, GroupCallMessageStore
} from '../../store/GroupCallMessageStore';
import {
  GroupCallParticipantInfo, GroupCallStreamInfo, GroupCallVideoSource, LiveStreamState, emptyLiveStreamState
} from '../../tdkit/GroupCallTypes';
import { getTdClient, getUserStore } from '../../tdkit/Globals';
import {
  endGroupCall, getGroupCall, getVideoChatInviteLink, leaveGroupCall,
  setGroupCallParticipantIsSpeaking, setVideoChatTitle,
  toggleGroupCallAreMessagesAllowed, toggleGroupCallParticipantIsMuted,
  toggleVideoChatMuteNewParticipants
} from '../../tdkit/GroupCallApi';
import { TgcallsGroupSession, TgcallsJoinResult } from '../../services/TgcallsGroupSession';
import { liveStreamBackgroundTask } from '../../services/LiveStreamBackgroundTask';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import { TdClient } from '../../tdkit/TdClient';
import { setLiveStreamFullscreen, setLiveStreamKeepScreenOn } from './LiveViewerUi';
import {
  FloatingLiveDescriptor, FloatingLiveSessionHandoff, floatingLiveWindow
} from './LiveFloatingWindow';
import {
  KEY_POWER_CALL_ANIMATIONS, powerAnimationDuration
} from '../../store/AppSettings';
import {
  LIVE_PHASE_AUDIO, LIVE_PHASE_NONE, LIVE_PHASE_RECOVERING,
  LiveViewerHeaderPresentation, liveViewerHeaderPresentation
} from '../../util/liveViewerHeaderPresentation';
import {
  LiveViewerMediaPresentation, liveViewerMediaPresentation
} from '../../util/liveViewerMediaPresentation';
import {
  LiveInteractionEntry, LiveInteractionPresentation, liveInteractionLooksLikeEmojiOnly,
  liveInteractionPresentation, mergeLiveInteractions
} from '../../util/liveInteractionPresentation';
import { groupCallGone } from '../../util/liveCallState';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import { LiveInteractionBubble } from './LiveInteractionBubble';
import {
  LV_CONTROL_MIC, LV_CONTROL_SIDE, LV_MEDIA_INSET, LV_MEDIA_RADIUS,
  LV_VIDEO_HUD_BG, LV_VIDEO_PILL_BG, LV_VIDEO_PILL_BORDER,
  LiveAudioStage, LiveConfirmSheetBody, LivePulseDot, LiveRoomSettingsSheetBody,
  LiveSheetHeader, LiveSpeakingWave, LiveStateOverlay, LiveViewerHeader,
  copyTextToClipboard, lvAccent, lvAccentWash, lvHairline, lvLiveDotRed,
  lvOrange, lvPageBg, lvPeach, lvRed, lvRose, lvSheetBg, lvSurfaceBg,
  lvTextPrimary, lvTextSecondary, syncLiveStatusBar
} from './LiveV8Shared';
import { AvatarView } from '../chatlist/AvatarView';
import { avatarInitialOf } from '../../util/avatarInitial';
import { openWebUrl } from '../../util/webBrowserNav';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { KEY_APP_DARK } from '../../util/theme';
import { showToast } from '../../util/toast';
import { logE, logI } from '../../util/log';
import { unreadBadgeText } from '../../util/unreadBadge';

const MICROPHONE_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';
const CAMERA_PERMISSION: Permissions = 'ohos.permission.CAMERA';
const MEDIA_RECONNECT_GRACE_MS: number = 8000;
const MEDIA_HEALTH_INTERVAL_MS: number = 15000;
const LOCAL_VIDEO_START_TIMEOUT_MS: number = 20000;
const CALL_INTERACTION_LIMIT: number = 60;
const PARTICIPANT_ROW_HEIGHT: number = 60;
const PARTICIPANT_ROW_GAP: number = 0;
const PARTICIPANT_LIST_CHROME: number = 12;
const PARTICIPANT_LIST_FALLBACK_HEIGHT: number = 480;

function participantRowKey(participant: GroupCallParticipantInfo): string {
  return `${participant.key}:${participant.revision}`;
}

function interactionKey(message: LiveInteractionEntry): string {
  return `${message.key}:${message.revision}`;
}
const CALL_QUICK_REACTIONS: string[] = ['❤️', '🔥', '👏', '👍'];

function groupMessageInteraction(
  message: GroupCallMessageEntry, arrivalOrder: number
): LiveInteractionEntry {
  return {
    key: `call:${message.id}`,
    revision: `${message.revision}:${message.senderName}:${message.senderAvatarPath}`,
    source: 'call', id: message.id, senderKey: message.senderKey,
    senderName: message.senderName, senderInitials: message.senderInitials,
    senderAvatarPath: message.senderAvatarPath, colorSeed: message.colorSeed,
    date: message.date, text: message.text, photoPath: '',
    emojiOnly: CALL_QUICK_REACTIONS.indexOf(message.text.trim()) >= 0 ||
      liveInteractionLooksLikeEmojiOnly(message.text),
    isFromOwner: message.isFromOwner, sendState: 'none', arrivalOrder
  };
}

interface LiveVideoSurfaceBinding {
  surfaceId: string;
  width: number;
  height: number;
}

@Component
struct LiveVideoTile {
  @Prop source: GroupCallVideoSource;
  @Prop tileHeight: number = 212;
  @Prop tileRadius: number = LV_MEDIA_RADIUS;
  @Prop fillParent: boolean = false;
  @Prop compact: boolean = false;
  @Prop showFullscreenButton: boolean = false;
  @Prop fullscreen: boolean = false;
  onSurfaceReady: (
    endpointId: string, surfaceId: string, surfaceWidth: number, surfaceHeight: number
  ) => void = (): void => {};
  onSurfaceGone: (endpointId: string, surfaceId: string) => void = (): void => {};
  onFullscreenToggle: () => void = (): void => {};
  private controller: XComponentController = new XComponentController();
  private boundSurfaceId: string = '0';
  private boundSurfaceWidth: number = 0;
  private boundSurfaceHeight: number = 0;

  aboutToDisappear(): void {
    if (this.boundSurfaceId !== '0') {
      this.onSurfaceGone(this.source.endpointId, this.boundSurfaceId);
    }
    this.boundSurfaceId = '0';
    this.boundSurfaceWidth = 0;
    this.boundSurfaceHeight = 0;
  }

  private refreshSurfaceSize(): void {
    if (this.boundSurfaceId === '0') { return; }
    const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
    const width = Math.max(1, Math.round(rect.surfaceWidth));
    const height = Math.max(1, Math.round(rect.surfaceHeight));
    if (width === this.boundSurfaceWidth && height === this.boundSurfaceHeight) { return; }
    this.boundSurfaceWidth = width;
    this.boundSurfaceHeight = height;
    this.onSurfaceReady(this.source.endpointId, this.boundSurfaceId, width, height);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: `group_call_video_${this.source.endpointId}`,
        // TEXTURE participates in ArkUI composition, so speaking borders,
        // labels and rounded clipping can safely sit above the video.
        type: XComponentType.TEXTURE,
        controller: this.controller
      })
        .onLoad((): void => {
          const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
          this.boundSurfaceId = this.controller.getXComponentSurfaceId();
          this.boundSurfaceWidth = Math.max(1, Math.round(rect.surfaceWidth));
          this.boundSurfaceHeight = Math.max(1, Math.round(rect.surfaceHeight));
          this.onSurfaceReady(
            this.source.endpointId, this.boundSurfaceId,
            this.boundSurfaceWidth, this.boundSurfaceHeight
          );
        })
        .onDestroy((): void => {
          if (this.boundSurfaceId !== '0') {
            this.onSurfaceGone(this.source.endpointId, this.boundSurfaceId);
          }
          this.boundSurfaceId = '0';
          this.boundSurfaceWidth = 0;
          this.boundSurfaceHeight = 0;
        })
        .width('100%').height('100%');

      if (this.source.isSpeaking) {
        Row()
          .width('100%').height('100%')
          .border({ width: 2.5, color: '#76D7B8' })
          .borderRadius(this.tileRadius);
      }

      if (this.source.isPaused) {
        Column({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.camera')).fontSize(26).fontColor([Color.White]);
          Text($r('app.string.lv_video_paused')).fontSize(12).fontColor(Color.White);
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center)
        .backgroundColor(LV_VIDEO_HUD_BG)
        .transition(TransitionEffect.OPACITY.animation({
          duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 160), curve: Curve.EaseOut
        }));
      }

      // HWC-safe translucent dark pills (no backdropBlur over video texture)
      Column() {
        Blank();
        Row({ space: 5 }) {
          if (this.source.isSpeaking) {
            LiveSpeakingWave({
              barColor: '#76D7B8',
              waveHeight: 12,
              barWidth: 2,
              barGap: 1.5,
              speaking: true
            });
          } else if (this.source.isMuted) {
            SymbolGlyph($r('sys.symbol.mic_slash_fill'))
              .fontSize(12)
              .fontColor(['#FFD7DC']);
          } else {
            SymbolGlyph($r('sys.symbol.mic_fill'))
              .fontSize(12)
              .fontColor(['#FFFFFF']);
          }
          Text(this.source.name !== '' ? this.source.name :
            (this.source.isScreenSharing ? $r('app.string.lv_screen_share') : $r('app.string.lv_stream_video')))
            .fontSize(this.compact ? 11 : 12)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .padding({ left: 8, right: 9, top: 4, bottom: 4 })
        .backgroundColor(LV_VIDEO_PILL_BG)
        .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
        .borderRadius(12)
        .margin({ left: this.compact ? 6 : 10, bottom: this.compact ? 6 : 10 })
        .alignSelf(ItemAlign.Start);
      }
      .width('100%').height('100%');

      if (this.showFullscreenButton) {
        Column() {
          Blank();
          Row() {
            Blank();
            Button({ type: ButtonType.Circle }) {
              if (this.fullscreen) {
                SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
                  .fontSize(18).fontColor([Color.White]);
              } else {
                SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
                  .fontSize(18).fontColor([Color.White]);
              }
            }
            .width(36).height(36).padding(0)
            .backgroundColor(LV_VIDEO_PILL_BG)
            .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
            .accessibilityText(this.fullscreen ? $r('app.string.lv_exit_fullscreen') : $r('app.string.lv_enter_fullscreen'))
            .onClick((): void => this.onFullscreenToggle());
          }.width('100%');
        }
        .width('100%').height('100%').padding({ right: 10, bottom: 10 });
      }
    }
    .width('100%').height(this.fillParent ? '100%' : `${this.tileHeight}vp`)
    .backgroundColor(Color.Black)
    .borderRadius(this.tileRadius).clip(true)
    .onAreaChange((_old: Area, _area: Area): void => {
      setTimeout((): void => this.refreshSurfaceSize(), 30);
    })
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 190), curve: Curve.EaseOut
    }));
  }
}

@Component
struct LocalVideoPreviewTile {
  @Prop mode: number = 1;
  @Prop tileWidth: string = '100%';
  @Prop tileHeight: string = '212vp';
  @Prop tileRadius: number = LV_MEDIA_RADIUS;
  @Prop compact: boolean = false;
  @Prop showFullscreenButton: boolean = false;
  @Prop fullscreen: boolean = false;
  onSurfaceReady: (
    surfaceId: string, surfaceWidth: number, surfaceHeight: number
  ) => void = (): void => {};
  onSurfaceGone: (surfaceId: string) => void = (): void => {};
  onFullscreenToggle: () => void = (): void => {};
  private controller: XComponentController = new XComponentController();
  private boundSurfaceId: string = '0';
  private boundSurfaceWidth: number = 0;
  private boundSurfaceHeight: number = 0;

  aboutToDisappear(): void {
    if (this.boundSurfaceId !== '0') {
      this.onSurfaceGone(this.boundSurfaceId);
      this.boundSurfaceId = '0';
    }
    this.boundSurfaceWidth = 0;
    this.boundSurfaceHeight = 0;
  }

  private refreshSurfaceSize(): void {
    if (this.boundSurfaceId === '0') { return; }
    const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
    const width = Math.max(1, Math.round(rect.surfaceWidth));
    const height = Math.max(1, Math.round(rect.surfaceHeight));
    if (width === this.boundSurfaceWidth && height === this.boundSurfaceHeight) { return; }
    this.boundSurfaceWidth = width;
    this.boundSurfaceHeight = height;
    this.onSurfaceReady(this.boundSurfaceId, width, height);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: `group_call_local_video_${this.mode}`,
        type: XComponentType.TEXTURE,
        controller: this.controller
      })
        .onLoad((): void => {
          const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
          this.boundSurfaceId = this.controller.getXComponentSurfaceId();
          this.boundSurfaceWidth = Math.max(1, Math.round(rect.surfaceWidth));
          this.boundSurfaceHeight = Math.max(1, Math.round(rect.surfaceHeight));
          this.onSurfaceReady(
            this.boundSurfaceId,
            this.boundSurfaceWidth,
            this.boundSurfaceHeight
          );
        })
        .onDestroy((): void => {
          if (this.boundSurfaceId !== '0') {
            this.onSurfaceGone(this.boundSurfaceId);
            this.boundSurfaceId = '0';
          }
          this.boundSurfaceWidth = 0;
          this.boundSurfaceHeight = 0;
        })
        .width('100%').height('100%');

      Column() {
        Blank();
        Row({ space: 5 }) {
          Circle({ width: 6, height: 6 }).fill('#76D7B8');
          Text(this.mode === 1 ? $r('app.string.lv_you_front') : $r('app.string.lv_you_rear'))
            .fontSize(this.compact ? 10.5 : 12)
            .fontColor(Color.White).fontWeight(FontWeight.Medium);
        }
        .padding({
          left: this.compact ? 7 : 9, right: this.compact ? 7 : 9,
          top: 4, bottom: 4
        })
        .backgroundColor(LV_VIDEO_PILL_BG)
        .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
        .borderRadius(12)
        .margin({ left: this.compact ? 6 : 10, bottom: this.compact ? 6 : 10 })
        .alignSelf(ItemAlign.Start);
      }
      .width('100%').height('100%');

      if (this.showFullscreenButton) {
        Column() {
          Blank();
          Row() {
            Blank();
            Button({ type: ButtonType.Circle }) {
              if (this.fullscreen) {
                SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
                  .fontSize(18).fontColor([Color.White]);
              } else {
                SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
                  .fontSize(18).fontColor([Color.White]);
              }
            }
            .width(36).height(36).padding(0)
            .backgroundColor(LV_VIDEO_PILL_BG)
            .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
            .accessibilityText(this.fullscreen ? $r('app.string.lv_exit_fullscreen') : $r('app.string.lv_enter_fullscreen'))
            .onClick((): void => this.onFullscreenToggle());
          }.width('100%');
        }
        .width('100%').height('100%').padding({ right: 10, bottom: 10 });
      }
    }
    .width(this.tileWidth).height(this.tileHeight)
    .backgroundColor(Color.Black)
    .borderRadius(this.tileRadius).clip(true)
    .onAreaChange((_old: Area, _area: Area): void => {
      setTimeout((): void => this.refreshSurfaceSize(), 30);
    })
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
    }));
  }
}

@Entry
@Component
struct LiveStreamViewerPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) @Watch('onDarkChanged') isDark: boolean = false;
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
  @State @Watch('syncParticipantsData') participants: GroupCallParticipantInfo[] = [];
  @State participantViewportHeight: number = 0;
  @State videoSources: GroupCallVideoSource[] = [];
  @State isMuted: boolean = true;
  @State selfCanUnmute: boolean = true;
  @State microphoneScale: number = 1;
  @State videoAreaOpacity: number = 1;
  @State preferredPrimaryEndpointId: string = '';
  @State isFullscreen: boolean = false;
  @State fullscreenControlsVisible: boolean = true;
  @State fullscreenTransitioning: boolean = false;
  @State fullscreenTransitionLabel: string = '';
  @State fullscreenPanelOpen: boolean = false;
  @State minimizeInProgress: boolean = false;
  @State localVideoMode: number = 0;
  @State localVideoActive: boolean = false;
  @State localVideoBusy: boolean = false;
  @State screenShareActive: boolean = false;
  @State screenShareBusy: boolean = false;
  @State desiredLocalVideoMode: number = 0;
  @State screenShareDesired: boolean = false;
  @State primaryVideoAspectRatio: number = 0;
  @State canManageLive: boolean = false;
  @State endingLive: boolean = false;
  @State headerStateResolved: boolean = false;
  @State headerQueryFailed: boolean = false;
  @State recoveryUiVisible: boolean = false;
  @State retrySeconds: number = 0;
  @State connectionError: string = '';
  @State activeSheetOpen: boolean = false;
  @State activeSheetKind: string = '';
  @State muteTarget: GroupCallParticipantInfo | null = null;
  @State settingsBusy: boolean = false;
  @State keyboardHeight: number = 0;
  @State @Watch('syncInteractionData') interactionMessages: LiveInteractionEntry[] = [];
  @State interactionDrawerOpen: boolean = false;
  @State interactionUnreadCount: number = 0;
  @State interactionAtBottom: boolean = true;
  @State interactionDraft: string = '';
  @State interactionSending: boolean = false;
  @State interactionSendError: string = '';
  private groupCallId: number = 0;
  private chatId: number = 0;
  private initialTitle: string = '';
  private initialParticipantCount: number = 0;
  private store: LiveStreamStore | null = null;
  private participantStore: GroupCallParticipantsStore | null = null;
  private interactionStore: GroupCallMessageStore | null = null;
  private restoredInteractionMessages: LiveInteractionEntry[] = [];
  private off: (() => void) | null = null;
  private offParticipants: (() => void) | null = null;
  private offInteractionMessages: (() => void) | null = null;
  private pipActive: boolean = false;
  private pipSurfaceBinding: LiveVideoSurfaceBinding | null = null;
  private pipPrimaryEndpoint: string = '';
  private boundPageSurfaceKeys: Map<string, string> = new Map<string, string>();
  private skipInitialPageShowResume: boolean = false;
  private pausedForBackground: boolean = false;
  private lastForegroundResumeAt: number = 0;
  private offInteractionError: (() => void) | null = null;
  private tgcallsSession: TgcallsGroupSession | null = null;
  private requestedEndpoints: Set<string> = new Set();
  private unifiedSource: GroupCallVideoSource | null = null;
  private selfParticipantId: TdObject | null = null;
  private videoSwitchSequence: number = 0;
  private pageActive: boolean = false;
  private mediaConnected: boolean = false;
  private hasJoinedOnce: boolean = false;
  private recoveryInFlight: boolean = false;
  private sessionSequence: number = 0;
  private reconnectAttempt: number = 0;
  private reconnectTimer: number = -1;
  private reconnectDueAt: number = 0;
  private recoveryUiTimer: number = -1;
  private recoveryCountdownTimer: number = -1;
  private healthTimer: number = -1;
  private groupCallRefreshInFlight: boolean = false;
  private surfaceBindings: Map<string, LiveVideoSurfaceBinding> = new Map();
  private leavingForFloating: boolean = false;
  private localVideoOperationSequence: number = 0;
  private screenShareOperationSequence: number = 0;
  private localPreviewSurfaceId: string = '0';
  private videoAspectRatios: Map<string, number> = new Map();
  private primaryVideoPinned: boolean = false;
  private interactionArrivalCounter: number = 0;
  private interactionArrivalOrders: Map<string, number> = new Map();
  private interactionSnapshotReady: boolean = false;
  private interactionScroller: Scroller = new Scroller();
  private interactionTouchActive: boolean = false;
  private participantsData: KeyedListDataSource<GroupCallParticipantInfo> =
    new KeyedListDataSource<GroupCallParticipantInfo>('live-participants');
  private fullscreenParticipantsData: KeyedListDataSource<GroupCallParticipantInfo> =
    new KeyedListDataSource<GroupCallParticipantInfo>('live-participants-fullscreen');
  private interactionData: KeyedListDataSource<LiveInteractionEntry> =
    new KeyedListDataSource<LiveInteractionEntry>('live-interactions');
  private interactionScrollTimer: number = -1;
  private interactionScrollSettleTimer: number = -1;
  private programmaticScrollUntil: number = 0;
  private lastFailedInteractionText: string = '';
  private fullscreenTransitionTimer: number = -1;
  private kbWindow: window.Window | null = null;
  private kbListener: ((height: number) => void) | null = null;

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

  private releaseBannerQuiet: (() => void) | null = null;

  aboutToAppear(): void {
    this.releaseBannerQuiet = acquireBannerQuietReason('live');
    this.pageActive = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setLiveStreamKeepScreenOn(context, true);
    this.syncStatusBar();
    this.attachKeyboardListener(context);
    this.interactionDrawerOpen = false;
    this.interactionUnreadCount = 0;
    this.interactionAtBottom = true;
    this.interactionTouchActive = false;
    this.interactionSnapshotReady = false;
    const params = this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
    this.groupCallId = params !== undefined ? ((params['groupCallId'] as number | undefined) ?? 0) : 0;
    this.chatId = params !== undefined ? ((params['chatId'] as number | undefined) ?? 0) : 0;
    this.initialTitle = params !== undefined
      ? ((params['initialTitle'] as string | undefined) ?? '') : '';
    this.initialParticipantCount = params !== undefined
      ? ((params['initialParticipantCount'] as number | undefined) ?? 0) : 0;
    if (this.groupCallId <= 0) {
      this.setMediaStatus(str('lv_invalid_room'));
      return;
    }
    const client = getTdClient();
    this.store = new LiveStreamStore(client, this.groupCallId);
    this.off = this.store.subscribe((value: LiveStreamState): void => this.onLiveState(value));
    this.state = this.store.getState();
    this.participantStore = new GroupCallParticipantsStore(client, this.groupCallId);
    this.offParticipants = this.participantStore.subscribe(
      (value: GroupCallParticipantInfo[]): void => this.onParticipants(value)
    );
    this.interactionStore = new GroupCallMessageStore(client, getUserStore(), this.groupCallId);
    this.offInteractionMessages = this.interactionStore.subscribe(
      (messages: GroupCallMessageEntry[]): void => this.onInteractionMessages(messages)
    );
    this.offInteractionError = this.interactionStore.subscribeError((message: string): void => {
      this.interactionSendError = message;
    });
    this.interactionStore.open();

    const handoff = floatingLiveWindow.takeSeamlessSession(this.groupCallId, false);
    if (handoff !== null) {
      this.adoptSeamlessSession(handoff, client);
    }
    liveStreamBackgroundTask.start(context, !this.isMuted, false, this.displayTitle());
    this.startHealthMonitor();
    if (handoff === null) { this.replaceSession('首次加入'); } // i18n-exempt: diagnostic trace tag, console only
    this.refreshGroupCall('首次查询'); // i18n-exempt: diagnostic trace tag, console only
  }

  private onDarkChanged(): void {
    this.syncStatusBar();
  }

  private syncStatusBar(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | null;
    syncLiveStatusBar(context, this.isDark || this.isFullscreen);
  }

  private attachKeyboardListener(context: common.UIAbilityContext): void {
    try {
      window.getLastWindow(context).then((win: window.Window): void => {
        if (!this.pageActive) { return; }
        this.kbWindow = win;
        const listener = (height: number): void => {
          if (!this.pageActive) { return; }
          const vpHeight: number = height > 0 ? this.getUIContext().px2vp(height) : 0;
          this.keyboardHeight = vpHeight;
        };
        this.kbListener = listener;
        win.on('keyboardHeightChange', listener);
      }).catch((): void => {});
    } catch (_) {}
  }

  private detachKeyboardListener(): void {
    if (this.kbWindow !== null && this.kbListener !== null) {
      try { this.kbWindow.off('keyboardHeightChange', this.kbListener); } catch (_) {}
    }
    this.kbWindow = null;
    this.kbListener = null;
    this.keyboardHeight = 0;
  }

  private adoptSeamlessSession(
    handoff: FloatingLiveSessionHandoff, client: TdClient
  ): void {
    const session = handoff.session;
    this.tgcallsSession = session;
    this.sessionSequence += 1;
    this.store?.setStreams(handoff.liveState.streams);
    this.state = handoff.liveState;
    this.isMuted = handoff.isMuted;
    this.mediaConnected = handoff.mediaConnected;
    this.hasJoinedOnce = handoff.hasJoinedOnce;
    this.recoveryInFlight = false;
    this.recoveryUiVisible = !handoff.mediaConnected;
    this.connectionError = '';
    this.reconnectAttempt = 0;
    this.headerStateResolved = true;
    this.headerQueryFailed = false;
    this.localVideoMode = handoff.localVideoMode;
    this.localVideoActive = handoff.localVideoActive;
    this.localVideoBusy = false;
    this.desiredLocalVideoMode = handoff.desiredLocalVideoMode;
    this.screenShareActive = handoff.screenShareActive;
    this.screenShareDesired = handoff.screenShareDesired;
    this.screenShareBusy = false;
    this.primaryVideoAspectRatio = handoff.videoAspectRatio;
    this.boundPageSurfaceKeys.clear();
    this.skipInitialPageShowResume = true;
    const snap = handoff.uiSnapshot;
    if (snap !== undefined) {
      if (snap.participants !== undefined && snap.participants.length > 0) {
        this.participants = snap.participants.slice();
      }
      if (snap.interactionMessages !== undefined && snap.interactionMessages.length > 0) {
        this.restoredInteractionMessages = snap.interactionMessages.slice();
        this.interactionMessages = snap.interactionMessages.slice();
      }
    }
    const primarySource = handoff.descriptor.primarySource;
    if (primarySource !== null) {
      this.preferredPrimaryEndpointId = primarySource.endpointId;
      this.videoSources = [primarySource];
      this.requestedEndpoints.add(primarySource.endpointId);
      if (primarySource.endpointId === 'unified') { this.unifiedSource = primarySource; }
      if (handoff.videoAspectRatio > 0) {
        this.videoAspectRatios.set(primarySource.endpointId, handoff.videoAspectRatio);
      }
    }
    session.setListeners(
      (connected: boolean): void => this.onMediaNetworkState(session, connected),
      (audioSourceId: number, speaking: boolean): void => {
        this.onRemoteAudioActivity(session, client, audioSourceId, speaking);
      },
      (): void => {},
      (): void => {},
      (mode: number, active: boolean, error: number): void => {
        this.onLocalVideoState(session, mode, active, error);
      },
      (endpointId: string, width: number, height: number): void => {
        this.onVideoGeometry(session, endpointId, width, height);
      }
    );
    if (primarySource !== null) {
      session.setVideoChannel(
        primarySource.endpointId, primarySource.audioSourceId, primarySource.sourceGroups
      );
    }
    session.resumeMedia();
    if (!handoff.mediaConnected) {
      this.setMediaStatus(str('lv_media_recovering'), LIVE_PHASE_RECOVERING);
    } else if (this.videoSources.length > 0) {
      this.setMediaStatus(str('lv_av_connected'));
    } else {
      this.setMediaStatus(str('lv_audio_connected'), LIVE_PHASE_AUDIO);
    }
    this.participantStore?.load(100).catch((caught: Error): void => {
      logE(`LiveStreamViewer.adopt load participants failed: ${caught.message}`);
    });
    this.syncSystemPip();
  }

  onPageShow(): void {
    if (this.pageActive && this.groupCallId > 0) {
      this.syncStatusBar();
      if (this.isFullscreen) {
        setLiveStreamFullscreen(
          this.getUIContext().getHostContext() as common.UIAbilityContext, true, this.primaryVideoAspectRatio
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
    this.mediaConnected = false;
    this.sessionSequence += 1;
    const oldSession = this.tgcallsSession;
    this.tgcallsSession = null;
    this.boundPageSurfaceKeys.clear();
    this.requestedEndpoints.clear();
    if (oldSession !== null) {
      oldSession.setListeners();
      oldSession.clearVideo();
      oldSession.stop();
    }
    liveStreamBackgroundTask.stop();
    setLiveStreamKeepScreenOn(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    this.setMediaStatus(str('lv_media_recovering'), LIVE_PHASE_RECOVERING);
  }

  private onLiveState(value: LiveStreamState): void {
    this.state = value;
    liveStreamBackgroundTask.setTitle(this.displayTitle());
    if (value.title !== '' || value.isActive || value.error !== '') {
      this.headerStateResolved = true;
      this.headerQueryFailed = false;
    }
    if (this.hasJoinedOnce && this.headerStateResolved && !value.isActive) {
      this.clearRecoveryTimer();
      this.clearRecoveryUi();
      this.setMediaStatus(str('lfw_ended'));
      setLiveStreamKeepScreenOn(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
      this.syncSystemPip();
      return;
    }
    if (this.pausedForBackground) { return; }
    if (value.needRejoin) {
      this.showRecoveryUi(0);
      this.scheduleRecovery(0, 'TDLib 要求重新加入'); // i18n-exempt: diagnostic trace tag, console only
    } else if (this.hasJoinedOnce && value.isActive && !value.isJoined) {
      this.showRecoveryUi(0);
      this.scheduleRecovery(500, '直播成员状态已断开'); // i18n-exempt: diagnostic trace tag, console only
    }
    this.syncSystemPip();
  }

  private interactionArrival(key: string): number {
    const known = this.interactionArrivalOrders.get(key);
    if (known !== undefined) { return known; }
    this.interactionArrivalCounter += 1;
    this.interactionArrivalOrders.set(key, this.interactionArrivalCounter);
    return this.interactionArrivalCounter;
  }

  private syncInteractionData(): void {
    this.interactionData.update(this.interactionMessages,
      this.interactionMessages.map((m: LiveInteractionEntry): string => m.key),
      this.interactionMessages.map((m: LiveInteractionEntry): string => interactionKey(m)));
  }

  private onInteractionMessages(messages: GroupCallMessageEntry[]): void {
    const previous = this.interactionMessages;
    const entries: LiveInteractionEntry[] = [];
    const seenKeys: Set<string> = new Set();
    for (const message of messages) {
      const key = `call:${message.id}`;
      seenKeys.add(key);
      entries.push(groupMessageInteraction(message, this.interactionArrival(key)));
    }
    for (const restored of this.restoredInteractionMessages) {
      if (!seenKeys.has(restored.key)) {
        seenKeys.add(restored.key);
        entries.push(restored);
      }
    }
    const next = mergeLiveInteractions(entries, CALL_INTERACTION_LIMIT);
    const newCount = this.interactionSnapshotReady
      ? next.filter((candidate: LiveInteractionEntry): boolean =>
        !previous.some((entry: LiveInteractionEntry): boolean => entry.key === candidate.key)).length
      : 0;
    this.interactionMessages = next;
    this.interactionSnapshotReady = true;
    if (newCount <= 0) { return; }
    if (this.interactionDrawerOpen && this.interactionAtBottom && !this.interactionTouchActive) {
      this.scheduleInteractionScrollToBottom(false);
    } else {
      this.interactionUnreadCount += newCount;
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

  private scrollInteractionListToTail(): void {
    if (!this.pageActive || this.interactionMessages.length === 0) { return; }
    try {
      this.interactionScroller.scrollToIndex(
        this.interactionMessages.length - 1, false, ScrollAlign.END
      );
    } catch (_) {}
    this.interactionScroller.scrollEdge(Edge.Bottom);
  }

  private scheduleInteractionScrollToBottom(doublePass: boolean = false): void {
    this.programmaticScrollUntil = Date.now() + 420;
    this.clearInteractionScrollTimers();
    this.interactionScrollTimer = setTimeout((): void => {
      this.interactionScrollTimer = -1;
      if (!this.pageActive || this.interactionTouchActive || !this.interactionAtBottom) { return; }
      this.scrollInteractionListToTail();
    }, 32);
    if (doublePass) {
      this.interactionScrollSettleTimer = setTimeout((): void => {
        this.interactionScrollSettleTimer = -1;
        if (!this.pageActive || this.interactionTouchActive || !this.interactionAtBottom) { return; }
        this.scrollInteractionListToTail();
      }, 120);
    }
  }

  private openInteractionDrawer(): void {
    this.interactionAtBottom = true;
    this.interactionUnreadCount = 0;
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 220), curve: Curve.EaseOut
    }, (): void => { this.interactionDrawerOpen = true; });
    this.scheduleInteractionScrollToBottom(true);
  }

  private closeInteractionDrawer(): void {
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
    }, (): void => { this.interactionDrawerOpen = false; });
  }

  private closeInteractionDrawerOnSwipe(offsetY: number): void {
    if (offsetY > 54) { this.closeInteractionDrawer(); }
  }

  private refreshInteractionAtBottom(scrollDeltaY: number = 0, userDragging: boolean = false): void {
    if (userDragging && scrollDeltaY < -2) {
      this.programmaticScrollUntil = 0;
      if (this.interactionAtBottom) { this.interactionAtBottom = false; }
      return;
    }
    const atEnd: boolean = this.interactionMessages.length === 0 || this.interactionScroller.isAtEnd();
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
    this.scrollInteractionListToTail();
  }

  private callInteractionPresentation(): LiveInteractionPresentation {
    return liveInteractionPresentation({
      valid: this.groupCallId > 0, resolved: this.headerStateResolved,
      active: this.state.isActive, joined: this.state.isJoined, joinedOnce: this.hasJoinedOnce,
      recovering: this.recoveryInFlight && this.hasJoinedOnce,
      messagesAllowed: this.state.areMessagesAllowed,
      canSendMessages: this.state.canSendMessages,
      messageCount: this.interactionMessages.length,
      channelAttached: false, channelHistoryState: 'ready', channelHistoryError: ''
    });
  }

  private shouldShowInteractionSection(): boolean {
    return this.state.areMessagesAllowed || this.state.canSendMessages || this.interactionMessages.length > 0;
  }

  private callInteractionStatusColor(): string {
    const tone = this.callInteractionPresentation().statusTone;
    if (tone === 'live' || tone === 'accent') { return lvAccent(this.isDark); }
    return lvTextSecondary(this.isDark);
  }

  private callInteractionStatusBackground(): string {
    const tone = this.callInteractionPresentation().statusTone;
    if (tone === 'live' || tone === 'accent') { return lvAccentWash(this.isDark); }
    return lvSurfaceBg(this.isDark);
  }

  private sendInteraction(text?: string): void {
    const store = this.interactionStore;
    if (store === null || this.interactionSending ||
      !this.callInteractionPresentation().composerEnabled) { return; }
    const value = (text ?? this.interactionDraft).trim();
    if (value === '') { return; }
    this.lastFailedInteractionText = value;
    this.interactionSendError = '';
    this.interactionSending = true;
    store.send(value).then((): void => {
      if (text === undefined) { this.interactionDraft = ''; }
    }).catch((caught: Error): void => {
      this.interactionSendError = str('lv_send_failed', caught.message);
    }).finally((): void => {
      this.interactionSending = false;
    });
  }

  private retryInteractionSend(): void {
    if (this.lastFailedInteractionText !== '' && !this.interactionSending) {
      this.sendInteraction(this.lastFailedInteractionText);
    }
  }

  private replaceSession(reason: string): void {
    if (!this.pageActive || this.groupCallId <= 0) { return; }
    if (this.recoveryInFlight) {
      this.scheduleRecovery(750, reason);
      return;
    }
    this.recoveryInFlight = true;
    this.clearRecoveryTimer();
    this.mediaConnected = false;
    this.connectionError = '';
    if (this.hasJoinedOnce) { this.showRecoveryUi(0); }
    const sequence = ++this.sessionSequence;
    const previous = this.tgcallsSession;
    // Ignore synchronous capturer-stop callbacks from the session being
    // replaced, while keeping the desired camera/screen mode for recovery.
    this.tgcallsSession = null;
    if (previous !== null) {
      previous.clearVideo();
      previous.stop();
    }
    this.requestedEndpoints.clear();
    this.unifiedSource = null;
    this.videoAspectRatios.clear();
    this.primaryVideoAspectRatio = 0;
    this.onParticipants(this.participants);
    if (this.hasJoinedOnce) {
      this.setMediaStatus(str('lv_restoring_connection'), LIVE_PHASE_RECOVERING);
    } else {
      this.setMediaStatus(str('lv_joining'));
    }

    const client = getTdClient();
    const session = new TgcallsGroupSession(
      (connected: boolean): void => this.onMediaNetworkState(session, connected),
      (audioSourceId: number, speaking: boolean): void => {
        this.onRemoteAudioActivity(session, client, audioSourceId, speaking);
      },
      (): void => {},
      (): void => {},
      (mode: number, active: boolean, error: number): void => {
        this.onLocalVideoState(session, mode, active, error);
      },
      (endpointId: string, width: number, height: number): void => {
        this.onVideoGeometry(session, endpointId, width, height);
      }
    );
    this.tgcallsSession = session;
    this.boundPageSurfaceKeys.clear();
    logI(`[LiveStreamViewer] session ${sequence} start reason=${reason}`);
    session.join(client, this.groupCallId, this.isMuted).then((result: TgcallsJoinResult): void => {
      if (!this.pageActive || this.tgcallsSession !== session || sequence !== this.sessionSequence) { return; }
      this.hasJoinedOnce = true;
      this.reconnectAttempt = 0;
      this.clearRecoveryTimer();
      this.store?.setStreams(result.streams);
      this.state = {
        title: this.state.title,
        isActive: this.state.isActive,
        isRtmpStream: this.state.isRtmpStream,
        isJoined: true,
        needRejoin: false,
        canSendMessages: this.state.canSendMessages,
        areMessagesAllowed: this.state.areMessagesAllowed,
        participantCount: this.state.participantCount,
        streams: result.streams,
        error: '',
        canBeManaged: this.state.canBeManaged,
        isOwned: this.state.isOwned,
        canToggleAreMessagesAllowed: this.state.canToggleAreMessagesAllowed,
        muteNewParticipants: this.state.muteNewParticipants,
        canToggleMuteNewParticipants: this.state.canToggleMuteNewParticipants,
        scheduledStartDate: this.state.scheduledStartDate,
        enabledStartNotification: this.state.enabledStartNotification,
        recordDuration: this.state.recordDuration,
        isVideoRecorded: this.state.isVideoRecorded,
        canDeleteMessages: this.state.canDeleteMessages
      };
      this.setMediaStatus(result.isBroadcast
        ? (result.isUnifiedBroadcast ? str('lv_rtmp_connected') : str('lv_av_connected'))
        : str('lv_connecting_media'));
      this.syncSystemPip();
      const unifiedVideoIds: number[] = [];
      const seenUnifiedVideoIds: Set<number> = new Set();
      for (const stream of result.streams) {
        if (stream.channelId !== 0 && !seenUnifiedVideoIds.has(stream.channelId)) {
          seenUnifiedVideoIds.add(stream.channelId);
          unifiedVideoIds.push(stream.channelId);
        }
      }
      if (result.isUnifiedBroadcast && unifiedVideoIds.length > 0) {
        this.unifiedSource = {
          endpointId: 'unified',
          participantKey: 'unified',
          name: this.state.title !== '' ? this.state.title : str('lv_main_video'),
          audioSourceId: 0,
          sourceGroups: `SIM=${unifiedVideoIds.join(',')}`,
          isPaused: false,
          isScreenSharing: false,
          isSpeaking: true,
          isMuted: false
        };
      }
      this.onParticipants(this.participants);
      this.participantStore?.load(100).catch((error: Error): void => {
        logE(`loadGroupCallParticipants: ${error.message}`);
      });
      this.applyVideoSources(this.videoSources);
      this.restoreSurfaceBindings();
      session.resumeMedia();
      this.restoreLocalVideo(session, result);
      if (!this.mediaConnected && !result.isBroadcast) {
        this.scheduleRecovery(MEDIA_RECONNECT_GRACE_MS, '加入后媒体连接超时'); // i18n-exempt: diagnostic trace tag, console only
      }
      this.refreshGroupCall('加入完成'); // i18n-exempt: diagnostic trace tag, console only
    }).catch((error: Error): void => {
      if (!this.pageActive || this.tgcallsSession !== session || sequence !== this.sessionSequence) { return; }
      session.stop();
      this.tgcallsSession = null;
      this.setMediaStatus(str('lv_reconnecting'), LIVE_PHASE_RECOVERING);
      this.connectionError = error.message;
      if (!this.hasJoinedOnce) { this.headerQueryFailed = true; }
      this.showRecoveryUi(0);
      this.state = {
        title: this.state.title,
        isActive: this.state.isActive,
        isRtmpStream: this.state.isRtmpStream,
        isJoined: false,
        needRejoin: this.state.needRejoin,
        canSendMessages: this.state.canSendMessages,
        areMessagesAllowed: this.state.areMessagesAllowed,
        participantCount: this.state.participantCount,
        streams: [],
        error: error.message,
        canBeManaged: this.state.canBeManaged,
        isOwned: this.state.isOwned,
        canToggleAreMessagesAllowed: this.state.canToggleAreMessagesAllowed,
        muteNewParticipants: this.state.muteNewParticipants,
        canToggleMuteNewParticipants: this.state.canToggleMuteNewParticipants,
        scheduledStartDate: this.state.scheduledStartDate,
        enabledStartNotification: this.state.enabledStartNotification,
        recordDuration: this.state.recordDuration,
        isVideoRecorded: this.state.isVideoRecorded,
        canDeleteMessages: this.state.canDeleteMessages
      };
      this.reconnectAttempt += 1;
      const delay = Math.min(30000, 1000 * Math.pow(2, Math.min(this.reconnectAttempt - 1, 5)));
      this.scheduleRecovery(delay, str('lv_join_failed', error.message));
    }).finally((): void => {
      if (sequence === this.sessionSequence) { this.recoveryInFlight = false; }
    });
  }

  private onMediaNetworkState(session: TgcallsGroupSession, connected: boolean): void {
    if (!this.pageActive || this.tgcallsSession !== session) { return; }
    this.mediaConnected = connected;
    if (connected) {
      this.reconnectAttempt = 0;
      this.clearRecoveryTimer();
      this.clearRecoveryUi();
      this.connectionError = '';
      this.setMediaStatus(str('lv_av_connected'));
      session.resumeMedia();
      this.restoreSurfaceBindings();
      return;
    }
    this.setMediaStatus(str('lv_media_recovering'), LIVE_PHASE_RECOVERING);
    this.showRecoveryUi(700);
    this.scheduleRecovery(MEDIA_RECONNECT_GRACE_MS, '媒体连接超时'); // i18n-exempt: diagnostic trace tag, console only
  }

  private onRemoteAudioActivity(
    session: TgcallsGroupSession, client: TdClient,
    audioSourceId: number, speaking: boolean
  ): void {
    if (!this.pageActive || this.tgcallsSession !== session) { return; }
    logI(`[LiveStreamViewer] audio activity source=${audioSourceId} speaking=${speaking}`);
    this.participantStore?.applyAudioActivity(audioSourceId, speaking);
    setGroupCallParticipantIsSpeaking(
      client, this.groupCallId, audioSourceId, speaking
    ).then((sender: TdObject): void => {
      if (!this.pageActive || this.tgcallsSession !== session) { return; }
      this.participantStore?.applyAudioActivity(audioSourceId, speaking, sender);
    }).catch((error: Error): void => {
      logE(
        `[LiveStreamViewer] set speaking source=${audioSourceId} failed: ${error.message}`
      );
    });
  }

  private onLocalVideoState(
    session: TgcallsGroupSession, mode: number, active: boolean, error: number
  ): void {
    if (!this.pageActive || this.tgcallsSession !== session) { return; }
    logI(
      `[LiveStreamViewer] local video mode=${mode} active=${active} error=${error}`
    );
    if (mode === 3) {
      if (active) {
        this.screenShareDesired = true;
        this.screenShareActive = true;
        this.screenShareBusy = false;
        this.setMediaStatus(this.localVideoActive
          ? str('lv_camera_and_screen')
          : str('lv_sharing_screen'));
        return;
      }
      if (!this.screenShareDesired) { return; }
      this.screenShareActive = false;
      this.screenShareBusy = false;
      this.screenShareDesired = false;
      this.screenShareOperationSequence += 1;
      session.stopScreenSharing().catch((caught: Error): void => {
        logE(`[LiveStreamViewer] screen-share cleanup failed: ${caught.message}`);
      });
      this.setMediaStatus(error !== 0
        ? str('lv_screen_not_started')
        : (this.localVideoActive ? str('lv_screen_off_camera_on') : str('lv_screen_off')));
      return;
    }
    if (active) {
      // A replaced camera can report its final state after the new camera has
      // already been requested. Never let that stale callback steal the UI
      // selection from the current mode.
      if (this.desiredLocalVideoMode !== 0 && mode !== this.desiredLocalVideoMode) {
        return;
      }
      this.desiredLocalVideoMode = mode;
      this.localVideoMode = mode;
      this.localVideoActive = true;
      this.localVideoBusy = false;
      this.refreshPrimaryVideoAspect();
      this.setMediaStatus(this.screenShareActive
        ? str('lv_camera_and_screen')
        : (mode === 1 ? str('lv_front_camera_live') : str('lv_rear_camera_live')));
      return;
    }
    // Switching front/back stops the old capturer after the new one has been
    // installed. Ignore that stale stop callback.
    if (mode !== this.desiredLocalVideoMode) { return; }
    this.localVideoMode = 0;
    this.localVideoActive = false;
    this.localVideoBusy = false;
    this.desiredLocalVideoMode = 0;
    this.refreshPrimaryVideoAspect();
    this.localVideoOperationSequence += 1;
    session.stopCamera().catch((caught: Error): void => {
      logE(`[LiveStreamViewer] camera cleanup failed: ${caught.message}`);
    });
    if (error !== 0) {
      this.setMediaStatus(str('lv_camera_start_failed'));
    } else {
      this.setMediaStatus(this.screenShareActive
        ? str('lv_camera_off_screen_on')
        : str('lv_camera_off'));
    }
    this.exitFullscreenIfEmpty();
  }

  private onVideoGeometry(
    session: TgcallsGroupSession, endpointId: string, width: number, height: number
  ): void {
    if (!this.pageActive || this.tgcallsSession !== session ||
      endpointId === '' || width <= 0 || height <= 0) {
      return;
    }
    const aspectRatio = width / height;
    this.videoAspectRatios.set(endpointId, aspectRatio);
    const primaryEndpoint = this.videoSources.length > 0
      ? this.videoSources[0].endpointId
      : (this.isLocalCameraActive() ? '__local_camera__' : '');
    if (endpointId !== primaryEndpoint) { return; }
    if (Math.abs(this.primaryVideoAspectRatio - aspectRatio) < 0.01) { return; }
    this.primaryVideoAspectRatio = aspectRatio;
    logI(
      `[LiveStreamViewer] primary video geometry endpoint=${endpointId} ` +
      `${width}x${height} aspect=${aspectRatio}`
    );
    if (this.isFullscreen) {
      setLiveStreamFullscreen(
        this.getUIContext().getHostContext() as common.UIAbilityContext, true, this.primaryVideoAspectRatio
      );
    }
  }

  private refreshPrimaryVideoAspect(): void {
    const primaryEndpoint = this.videoSources.length > 0
      ? this.videoSources[0].endpointId
      : (this.isLocalCameraActive() ? '__local_camera__' : '');
    const aspectRatio = primaryEndpoint === ''
      ? 0
      : (this.videoAspectRatios.get(primaryEndpoint) ?? 0);
    if (Math.abs(this.primaryVideoAspectRatio - aspectRatio) < 0.01) { return; }
    this.primaryVideoAspectRatio = aspectRatio;
    if (this.isFullscreen) {
      setLiveStreamFullscreen(
        this.getUIContext().getHostContext() as common.UIAbilityContext, true, this.primaryVideoAspectRatio
      );
    }
  }

  private restoreLocalVideo(
    session: TgcallsGroupSession, result: TgcallsJoinResult
  ): void {
    const cameraMode = this.desiredLocalVideoMode;
    const restoreScreenShare = this.screenShareDesired;
    if (cameraMode === 0 && !restoreScreenShare) { return; }
    if (result.isBroadcast) {
      this.localVideoMode = 0;
      this.localVideoActive = false;
      this.localVideoBusy = false;
      this.desiredLocalVideoMode = 0;
      this.screenShareActive = false;
      this.screenShareBusy = false;
      this.screenShareDesired = false;
      this.setMediaStatus(str('lv_rtmp_one_way'));
      return;
    }
    if (cameraMode === 1 || cameraMode === 2) {
      this.localVideoBusy = true;
      this.startCameraVideo(cameraMode);
    }
    if (restoreScreenShare) {
      this.screenShareBusy = true;
      this.startScreenShareVideo();
    }
  }

  private scheduleRecovery(delayMs: number, reason: string): void {
    if (!this.pageActive || this.groupCallId <= 0 ||
      (this.hasJoinedOnce && this.headerStateResolved && !this.state.isActive)) { return; }
    const dueAt = Date.now() + Math.max(0, delayMs);
    if (this.reconnectTimer !== -1 && this.reconnectDueAt <= dueAt) { return; }
    this.clearRecoveryTimer();
    this.reconnectDueAt = dueAt;
    this.startRecoveryCountdown();
    this.reconnectTimer = setTimeout((): void => {
      this.reconnectTimer = -1;
      this.reconnectDueAt = 0;
      this.stopRecoveryCountdown();
      if (!this.pageActive || (this.hasJoinedOnce && this.headerStateResolved &&
        !this.state.isActive)) { return; }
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
      if (this.pageActive && this.hasJoinedOnce && !this.mediaConnected &&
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
    this.healthTimer = setInterval((): void => {
      if (this.pausedForBackground) { return; }
      this.refreshGroupCall('定时健康检查'); // i18n-exempt: diagnostic trace tag, console only
    }, MEDIA_HEALTH_INTERVAL_MS);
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
      this.selfParticipantId = (groupCall['message_sender_id'] as TdObject | undefined) ??
        this.selfParticipantId;
      const next: LiveStreamState = {
        title: (groupCall['title'] as string | undefined) ?? this.state.title,
        isActive: (groupCall['is_active'] as boolean | undefined) ?? this.state.isActive,
        isRtmpStream: (groupCall['is_rtmp_stream'] as boolean | undefined) ?? this.state.isRtmpStream,
        isJoined: (groupCall['is_joined'] as boolean | undefined) ?? this.state.isJoined,
        needRejoin: (groupCall['need_rejoin'] as boolean | undefined) ?? this.state.needRejoin,
        canSendMessages: (groupCall['can_send_messages'] as boolean | undefined) ??
          this.state.canSendMessages,
        areMessagesAllowed: (groupCall['are_messages_allowed'] as boolean | undefined) ??
          this.state.areMessagesAllowed,
        participantCount: (groupCall['participant_count'] as number | undefined) ??
          this.state.participantCount,
        streams: this.state.streams,
        error: this.state.error,
        canBeManaged,
        isOwned,
        canToggleAreMessagesAllowed: (groupCall['can_toggle_are_messages_allowed'] as boolean | undefined) ??
          this.state.canToggleAreMessagesAllowed,
        muteNewParticipants: (groupCall['mute_new_participants'] as boolean | undefined) ??
          this.state.muteNewParticipants,
        canToggleMuteNewParticipants: (groupCall['can_toggle_mute_new_participants'] as boolean | undefined) ??
          this.state.canToggleMuteNewParticipants,
        scheduledStartDate: (groupCall['scheduled_start_date'] as number | undefined) ??
          this.state.scheduledStartDate,
        enabledStartNotification: (groupCall['enabled_start_notification'] as boolean | undefined) ??
          this.state.enabledStartNotification,
        recordDuration: (groupCall['record_duration'] as number | undefined) ??
          this.state.recordDuration,
        isVideoRecorded: (groupCall['is_video_recorded'] as boolean | undefined) ??
          this.state.isVideoRecorded,
        canDeleteMessages: (groupCall['can_delete_messages'] as boolean | undefined) ??
          this.state.canDeleteMessages
      };
      if (this.store !== null) {
        this.store.applyGroupCall(groupCall);
      } else {
        this.onLiveState(next);
      }
      if (!next.isActive) { this.setMediaStatus(str('lfw_ended')); }
      logI(
        `[LiveStreamViewer] health reason=${reason} active=${next.isActive} ` +
        `joined=${next.isJoined} needRejoin=${next.needRejoin} media=${this.mediaConnected} ` +
        `admin=${this.canManageLive} canBeManaged=${canBeManaged} isOwned=${isOwned}`
      );
    } catch (caught) {
      const error = caught as TdError;
      if (groupCallGone(error.code ?? 0)) {
        this.clearRecoveryTimer();
        this.clearRecoveryUi();
        this.headerStateResolved = true;
        this.state = {
          title: this.state.title,
          isActive: false,
          isRtmpStream: this.state.isRtmpStream,
          isJoined: false,
          needRejoin: false,
          canSendMessages: false,
          areMessagesAllowed: false,
          participantCount: 0,
          streams: [],
          error: '',
          canBeManaged: false,
          isOwned: false,
          canToggleAreMessagesAllowed: false,
          muteNewParticipants: this.state.muteNewParticipants,
          canToggleMuteNewParticipants: false,
          scheduledStartDate: 0,
          enabledStartNotification: false,
          recordDuration: 0,
          isVideoRecorded: false,
          canDeleteMessages: false
        };
        this.setMediaStatus(str('lfw_ended'));
        this.syncSystemPip();
        return;
      }
      if (!this.hasJoinedOnce) { this.headerQueryFailed = true; }
      logE(`[LiveStreamViewer] health check failed reason=${reason}: ${error.message}`);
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
      liveStreamBackgroundTask.start(ctx, !this.isMuted, false, this.displayTitle());
      this.replaceSession('切回前台重连'); // i18n-exempt: diagnostic trace tag, console only
      this.refreshGroupCall('切回前台重连'); // i18n-exempt: diagnostic trace tag, console only
      return;
    }
    liveStreamBackgroundTask.start(ctx, !this.isMuted, false, this.displayTitle());
    const session = this.tgcallsSession;
    if (session !== null) {
      session.resumeMedia();
      this.applyVideoSources(this.videoSources);
      this.restoreSurfaceBindings();
    }
    this.refreshGroupCall('回到前台'); // i18n-exempt: diagnostic trace tag, console only
    if (this.hasJoinedOnce && !this.mediaConnected) {
      this.scheduleRecovery(3000, '前台恢复后媒体未连接'); // i18n-exempt: diagnostic trace tag, console only
    }
  }

  private onParticipants(value: GroupCallParticipantInfo[]): void {
    this.participants = value;
    const current = value.find(
      (participant: GroupCallParticipantInfo): boolean => participant.isCurrentUser
    );
    if (current !== undefined) {
      this.selfParticipantId = this.participantSender(current);
      this.selfCanUnmute = current.canUnmuteSelf ?? true;
    }
    if (current !== undefined && this.hasJoinedOnce && current.isMuted !== this.isMuted) {
      this.isMuted = current.isMuted;
      this.tgcallsSession?.setMuted(this.isMuted);
      liveStreamBackgroundTask.setRecording(!this.isMuted);
    }
    const sources: GroupCallVideoSource[] = [];
    if (this.unifiedSource !== null) { sources.push(this.unifiedSource); }
    for (const participant of value) {
      for (const source of participant.videoSources) {
        // Telegram advertises the current user's camera endpoint in the
        // participant list but does not loop that media back through the SFU.
        // Rendering it as an incoming channel therefore creates a black main
        // tile and pushes the real local preview into picture-in-picture.
        // Screen sharing is a separate presentation session and can still be
        // rendered through the normal incoming path.
        if (participant.isCurrentUser && !source.isScreenSharing) { continue; }
        sources.push(source);
      }
    }
    sources.sort((a: GroupCallVideoSource, b: GroupCallVideoSource): number => {
      if (a.isScreenSharing !== b.isScreenSharing) { return a.isScreenSharing ? -1 : 1; }
      return a.endpointId.localeCompare(b.endpointId);
    });
    let preferred = sources.find(
      (source: GroupCallVideoSource): boolean =>
        source.endpointId === this.preferredPrimaryEndpointId
    );
    if (preferred === undefined) {
      this.primaryVideoPinned = false;
      preferred = sources.length > 0 ? sources[0] : undefined;
    } else if (!this.primaryVideoPinned) {
      const screen = sources.find(
        (source: GroupCallVideoSource): boolean => source.isScreenSharing
      );
      if (screen !== undefined) { preferred = screen; }
    }
    const ordered: GroupCallVideoSource[] = [];
    if (preferred !== undefined) {
      this.preferredPrimaryEndpointId = preferred.endpointId;
      ordered.push(preferred);
    } else {
      this.preferredPrimaryEndpointId = '';
    }
    for (const source of sources) {
      if (preferred === undefined || source.endpointId !== preferred.endpointId) {
        ordered.push(source);
      }
    }
    this.videoSources = ordered;
    this.refreshPrimaryVideoAspect();
    this.applyVideoSources(ordered);
    this.exitFullscreenIfEmpty();
    this.syncSystemPip();
    if (this.pipActive) {
      this.bindPipSurface();
    }
  }

  private exitFullscreenIfEmpty(): void {
    if (this.isFullscreen && this.videoSources.length === 0 && !this.isLocalCameraActive()) {
      this.isFullscreen = false;
      this.fullscreenPanelOpen = false;
      setLiveStreamFullscreen(
        this.getUIContext().getHostContext() as common.UIAbilityContext, false
      );
      this.syncStatusBar();
    }
  }

  private applyVideoSources(sources: GroupCallVideoSource[]): void {
    const next: Set<string> = new Set();
    for (const source of sources) {
      next.add(source.endpointId);
      this.tgcallsSession?.setVideoChannel(source.endpointId, source.audioSourceId, source.sourceGroups);
    }
    for (const old of this.requestedEndpoints) {
      if (!next.has(old)) { this.tgcallsSession?.removeVideoChannel(old); }
    }
    this.requestedEndpoints = next;
  }

  private setSurface(endpointId: string, surfaceId: string, surfaceWidth: number, surfaceHeight: number): void {
    this.surfaceBindings.set(endpointId, {
      surfaceId,
      width: surfaceWidth,
      height: surfaceHeight
    });
    if (shouldBindLivePageSurface(this.pipActive)) {
      const key = `${surfaceId}:${surfaceWidth}x${surfaceHeight}`;
      if (this.boundPageSurfaceKeys.get(endpointId) === key) { return; }
      this.boundPageSurfaceKeys.set(endpointId, key);
      this.tgcallsSession?.setVideoSurface(endpointId, surfaceId, surfaceWidth, surfaceHeight);
    }
  }

  private clearSurface(endpointId: string, surfaceId: string): void {
    const current = this.surfaceBindings.get(endpointId);
    if (current !== undefined && current.surfaceId !== surfaceId) { return; }
    this.surfaceBindings.delete(endpointId);
    this.boundPageSurfaceKeys.delete(endpointId);
    if (shouldBindLivePageSurface(this.pipActive)) {
      this.tgcallsSession?.setVideoSurface(endpointId, '0');
    }
  }

  private isLocalCameraActive(): boolean {
    return this.localVideoActive;
  }

  private setLocalPreviewSurface(
    surfaceId: string, surfaceWidth: number, surfaceHeight: number
  ): void {
    this.localPreviewSurfaceId = surfaceId;
    this.tgcallsSession?.setLocalVideoSurface(surfaceId, surfaceWidth, surfaceHeight);
  }

  private clearLocalPreviewSurface(surfaceId: string): void {
    if (surfaceId !== this.localPreviewSurfaceId) { return; }
    this.localPreviewSurfaceId = '0';
    this.tgcallsSession?.setLocalVideoSurface('0');
  }

  private bindPipSurface(): void {
    if (!this.pipActive || this.tgcallsSession === null || this.pipSurfaceBinding === null) {
      return;
    }
    const primary = this.videoSources.length > 0 ? this.videoSources[0] : null;
    const nextEndpoint = primary !== null ? primary.endpointId : '';
    if (this.pipPrimaryEndpoint !== '' && this.pipPrimaryEndpoint !== nextEndpoint) {
      this.tgcallsSession.setVideoSurface(this.pipPrimaryEndpoint, '0');
    }
    this.pipPrimaryEndpoint = nextEndpoint;
    if (nextEndpoint !== '') {
      this.tgcallsSession.setVideoSurface(
        nextEndpoint,
        this.pipSurfaceBinding.surfaceId,
        this.pipSurfaceBinding.width,
        this.pipSurfaceBinding.height
      );
    }
  }

  private restoreSurfaceBindings(): void {
    const session = this.tgcallsSession;
    if (session === null) { return; }
    if (!shouldBindLivePageSurface(this.pipActive)) {
      this.boundPageSurfaceKeys.clear();
      this.bindPipSurface();
      return;
    }
    for (const entry of this.surfaceBindings.entries()) {
      const binding = entry[1];
      const key = `${binding.surfaceId}:${binding.width}x${binding.height}`;
      if (this.boundPageSurfaceKeys.get(entry[0]) === key) { continue; }
      this.boundPageSurfaceKeys.set(entry[0], key);
      session.setVideoSurface(entry[0], binding.surfaceId, binding.width, binding.height);
    }
  }

  private async toggleMuted(): Promise<void> {
    this.animateMicrophoneTap();
    if (!this.isMuted) {
      if (this.tgcallsSession?.setMuted(true) ?? false) {
        this.isMuted = true;
        liveStreamBackgroundTask.setRecording(false);
        if (this.selfParticipantId !== null) {
          toggleGroupCallParticipantIsMuted(
            getTdClient(), this.groupCallId, this.selfParticipantId, true
          ).catch((error: Error): void => {
            logE(`toggleGroupCallParticipantIsMuted(true): ${error.message}`);
          });
        }
      }
      this.syncSystemPip();
      return;
    }
    if (!this.selfCanUnmute && !this.canManageLive) {
      showToast(str('lv_cannot_unmute_self'), 1800);
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const manager = abilityAccessCtrl.createAtManager();
      const result = await manager.requestPermissionsFromUser(context, [MICROPHONE_PERMISSION]);
      const granted = result.authResults.length > 0 && result.authResults[0] === 0;
      if (!granted) {
        this.setMediaStatus(str('lv_needs_mic'));
        return;
      }
      if (this.selfParticipantId !== null) {
        await toggleGroupCallParticipantIsMuted(
          getTdClient(), this.groupCallId, this.selfParticipantId, false
        );
      }
      if (this.tgcallsSession?.setMuted(false) ?? false) {
        this.isMuted = false;
        liveStreamBackgroundTask.setRecording(true);
      } else {
        this.setMediaStatus(str('lv_mic_start_failed'));
      }
      this.syncSystemPip();
    } catch (error) {
      this.setMediaStatus(str('lv_mic_unavailable', error));
    }
  }

  private captureSize(mode: number): number[] {
    if (mode !== 3) { return [1280, 720]; }
    try {
      const screen = display.getDefaultDisplaySync();
      const rawWidth = Math.max(2, screen.width);
      const rawHeight = Math.max(2, screen.height);
      const scale = Math.min(1, 1280 / Math.max(rawWidth, rawHeight));
      const width = Math.max(2, Math.round(rawWidth * scale / 2) * 2);
      const height = Math.max(2, Math.round(rawHeight * scale / 2) * 2);
      return [width, height];
    } catch (_) {
      return [720, 1280];
    }
  }

  private async stopCameraVideo(): Promise<void> {
    this.localVideoOperationSequence += 1;
    const session = this.tgcallsSession;
    this.desiredLocalVideoMode = 0;
    this.localVideoMode = 0;
    this.localVideoActive = false;
    this.localVideoBusy = session !== null;
    try {
      const stopped = session !== null && await session.stopCamera();
      if (!stopped) {
        this.setMediaStatus(str('lv_camera_stop_failed'));
        return;
      }
      this.setMediaStatus(this.screenShareActive
        ? str('lv_camera_off_screen_on')
        : str('lv_camera_off'));
    } catch (caught) {
      this.setMediaStatus(str('lv_camera_stop_failed_msg', caught));
    } finally {
      this.localVideoBusy = false;
      this.exitFullscreenIfEmpty();
    }
  }

  private async stopScreenShareVideo(): Promise<void> {
    this.screenShareOperationSequence += 1;
    const session = this.tgcallsSession;
    this.screenShareDesired = false;
    this.screenShareActive = false;
    this.screenShareBusy = session !== null;
    try {
      const stopped = session !== null && await session.stopScreenSharing();
      if (!stopped) {
        this.setMediaStatus(str('lv_screen_stop_failed'));
        return;
      }
      this.setMediaStatus(this.localVideoActive
        ? str('lv_screen_off_camera_on')
        : str('lv_screen_off'));
    } catch (caught) {
      this.setMediaStatus(str('lv_screen_stop_failed_msg', caught));
    } finally {
      this.screenShareBusy = false;
    }
  }

  private async toggleCamera(): Promise<void> {
    if (this.localVideoActive ||
      this.desiredLocalVideoMode === 1 || this.desiredLocalVideoMode === 2) {
      await this.stopCameraVideo();
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const manager = abilityAccessCtrl.createAtManager();
      const result = await manager.requestPermissionsFromUser(
        context, [CAMERA_PERMISSION]
      );
      const granted = result.authResults.length > 0 && result.authResults[0] === 0;
      if (!granted) {
        this.setMediaStatus(str('lv_needs_camera'));
        return;
      }
      await this.startCameraVideo(1);
    } catch (caught) {
      this.setMediaStatus(str('lv_camera_unavailable', caught));
    }
  }

  private async switchCamera(): Promise<void> {
    if (this.desiredLocalVideoMode !== 1 && this.desiredLocalVideoMode !== 2) {
      this.setMediaStatus(str('lv_enable_camera_first'));
      return;
    }
    await this.startCameraVideo(this.desiredLocalVideoMode === 1 ? 2 : 1);
  }

  private async toggleScreenShare(): Promise<void> {
    if (this.screenShareActive || this.screenShareDesired) {
      await this.stopScreenShareVideo();
      return;
    }
    this.openSheet('screenShareWarn');
  }

  private async startCameraVideo(mode: number): Promise<void> {
    const session = this.tgcallsSession;
    if (session === null || !this.hasJoinedOnce || (mode !== 1 && mode !== 2)) {
      this.setMediaStatus(str('lv_wait_for_connection'));
      return;
    }
    const size = this.captureSize(mode);
    const operationSequence = ++this.localVideoOperationSequence;
    this.desiredLocalVideoMode = mode;
    this.localVideoMode = mode;
    this.localVideoActive = false;
    this.localVideoBusy = true;
    this.setMediaStatus(str('lv_starting_camera'));
    setTimeout((): void => {
      if (!this.pageActive || this.tgcallsSession !== session ||
        operationSequence !== this.localVideoOperationSequence ||
        !this.localVideoBusy || this.desiredLocalVideoMode !== mode) {
        return;
      }
      this.localVideoOperationSequence += 1;
      this.desiredLocalVideoMode = 0;
      this.localVideoMode = 0;
      this.localVideoActive = false;
      this.localVideoBusy = false;
      this.setMediaStatus(str('lv_camera_first_frame_timeout'));
      session.stopCamera().catch((caught: Error): void => {
        logE(`[LiveStreamViewer] timed-out camera cleanup failed: ${caught.message}`);
      });
    }, LOCAL_VIDEO_START_TIMEOUT_MS);
    try {
      const started = await session.startCamera(mode, size[0], size[1]);
      if (operationSequence !== this.localVideoOperationSequence) { return; }
      if (started) { return; }
      this.desiredLocalVideoMode = 0;
      this.localVideoMode = 0;
      this.localVideoBusy = false;
      this.setMediaStatus(str('lv_no_local_stream'));
    } catch (caught) {
      if (operationSequence !== this.localVideoOperationSequence) { return; }
      this.desiredLocalVideoMode = 0;
      this.localVideoMode = 0;
      this.localVideoActive = false;
      this.localVideoBusy = false;
      this.setMediaStatus(str('lv_camera_stream_failed', caught));
    }
  }

  private async startScreenShareVideo(): Promise<void> {
    const session = this.tgcallsSession;
    if (session === null || !this.hasJoinedOnce) {
      this.setMediaStatus(str('lv_wait_for_connection'));
      return;
    }
    const size = this.captureSize(3);
    const operationSequence = ++this.screenShareOperationSequence;
    this.screenShareDesired = true;
    this.screenShareActive = false;
    this.screenShareBusy = true;
    this.setMediaStatus(str('lv_requesting_screen'));
    setTimeout((): void => {
      if (!this.pageActive || this.tgcallsSession !== session ||
        operationSequence !== this.screenShareOperationSequence ||
        !this.screenShareBusy || !this.screenShareDesired) {
        return;
      }
      this.screenShareOperationSequence += 1;
      this.screenShareDesired = false;
      this.screenShareActive = false;
      this.screenShareBusy = false;
      this.setMediaStatus(str('lv_screen_timeout'));
      session.stopScreenSharing().catch((caught: Error): void => {
        logE(`[LiveStreamViewer] timed-out screen-share cleanup failed: ${caught.message}`);
      });
    }, LOCAL_VIDEO_START_TIMEOUT_MS);
    try {
      const started = await session.startScreenSharing(size[0], size[1]);
      if (operationSequence !== this.screenShareOperationSequence) { return; }
      if (started) { return; }
      this.screenShareDesired = false;
      this.screenShareActive = false;
      this.screenShareBusy = false;
      this.setMediaStatus(str('lv_no_screen_share'));
    } catch (caught) {
      if (operationSequence !== this.screenShareOperationSequence) { return; }
      this.screenShareDesired = false;
      this.screenShareActive = false;
      this.screenShareBusy = false;
      this.setMediaStatus(str('lv_screen_stream_failed', caught));
    }
  }

  private participantSender(participant: GroupCallParticipantInfo): TdObject | null {
    if (participant.senderId === 0) { return null; }
    if (participant.senderType === 'messageSenderUser') {
      const sender: TdObject = { '@type': 'messageSenderUser' };
      sender['user_id'] = participant.senderId;
      return sender;
    }
    if (participant.senderType === 'messageSenderChat') {
      const sender: TdObject = { '@type': 'messageSenderChat' };
      sender['chat_id'] = participant.senderId;
      return sender;
    }
    return null;
  }

  // 成员变了（TDLib 推新状态、进出）：两处成员列表各自的数据源都同步。
  private syncParticipantsData(): void {
    const ids: string[] = this.participants.map((p: GroupCallParticipantInfo): string => p.key);
    const keys: string[] = this.participants.map((p: GroupCallParticipantInfo): string => participantRowKey(p));
    this.participantsData.update(this.participants, ids, keys);
    this.fullscreenParticipantsData.update(this.participants, ids, keys);
  }

  // 主页面的成员列表嵌在外层 Scroll 里：视频区留在外层、不进 List，免得滑出屏幕时被当成列表项
  // 停用。List 要有确定高度才会按需创建行——内容比视口矮时取内容高度（和原来一样整页一起滚），
  // 比视口高时取视口高度，靠 nestedScroll 先把视频区滚走、再滚列表。
  private participantListHeight(): number {
    const count: number = this.participants.length;
    const content: number = count * PARTICIPANT_ROW_HEIGHT + Math.max(0, count - 1) * PARTICIPANT_ROW_GAP;
    const viewport: number = this.participantViewportHeight > 0
      ? this.participantViewportHeight - PARTICIPANT_LIST_CHROME : PARTICIPANT_LIST_FALLBACK_HEIGHT;
    return Math.max(PARTICIPANT_ROW_HEIGHT, Math.min(content, viewport));
  }

  // 成员行的麦克风键只报 key（复用节点上的回调不能攥行对象），这里找回当下那一位。
  private toggleParticipantMutedByKey(key: string): void {
    const participant = this.participants.find((p: GroupCallParticipantInfo): boolean => p.key === key);
    if (participant !== undefined) {
      this.toggleParticipantMuted(participant);
    }
  }

  private openSheet(kind: string): void {
    this.activeSheetKind = kind;
    this.activeSheetOpen = true;
  }

  private closeSheet(): void {
    this.activeSheetOpen = false;
    this.activeSheetKind = '';
    this.muteTarget = null;
  }

  private toggleParticipantMuted(participant: GroupCallParticipantInfo): void {
    if (!this.canManageLive || participant.isCurrentUser) { return; }
    const sender = this.participantSender(participant);
    if (sender === null) { return; }
    if (!participant.isMuted) {
      // Decision 1A: confirm before muting an active speaker.
      this.muteTarget = participant;
      this.openSheet('muteMember');
      return;
    }
    // Never force-unmute someone else's mic; TDLib toggles permission to unmute self.
    this.executeToggleParticipantMuted(participant, false);
  }

  private executeToggleParticipantMuted(
    participant: GroupCallParticipantInfo, nextMuted: boolean
  ): void {
    const sender = this.participantSender(participant);
    if (sender === null) { return; }
    toggleGroupCallParticipantIsMuted(
      getTdClient(), this.groupCallId, sender, nextMuted
    ).then((): void => {
      this.setMediaStatus(nextMuted
        ? str('lv_muted_participant', participant.name)
        : str('lv_allowed_participant_speak', participant.name));
      showToast(nextMuted
        ? str('lv_muted_participant', participant.name)
        : str('lv_allowed_participant_speak', participant.name), 1500);
    }).catch((error: Error): void => {
      this.setMediaStatus(str('lv_participant_mic_failed', error.message));
    });
  }

  private async saveRoomTitle(title: string): Promise<void> {
    if (this.settingsBusy || this.groupCallId <= 0) { return; }
    this.settingsBusy = true;
    try {
      await setVideoChatTitle(getTdClient(), this.groupCallId, title);
      this.state.title = title;
      liveStreamBackgroundTask.setTitle(title);
      showToast(str('lv_room_title_updated'), 1400);
      this.refreshGroupCall('更新房间标题'); // i18n-exempt: diagnostic trace tag, console only
    } catch (caught) {
      const error = caught as Error;
      showToast(str('lv_action_failed', error.message), 1800);
    } finally {
      this.settingsBusy = false;
    }
  }

  private async handleToggleMessagesAllowed(allowed: boolean): Promise<void> {
    if (this.settingsBusy || this.groupCallId <= 0) { return; }
    this.settingsBusy = true;
    try {
      await toggleGroupCallAreMessagesAllowed(getTdClient(), this.groupCallId, allowed);
      this.state.areMessagesAllowed = allowed;
      showToast(allowed ? str('lv_messages_enabled') : str('lv_messages_disabled'), 1400);
      this.refreshGroupCall('切换直播消息开关'); // i18n-exempt: diagnostic trace tag, console only
    } catch (caught) {
      const error = caught as Error;
      showToast(str('lv_action_failed', error.message), 1800);
    } finally {
      this.settingsBusy = false;
    }
  }

  private async handleToggleMuteNewParticipants(muteNew: boolean): Promise<void> {
    if (this.settingsBusy || this.groupCallId <= 0) { return; }
    this.settingsBusy = true;
    try {
      await toggleVideoChatMuteNewParticipants(getTdClient(), this.groupCallId, muteNew);
      this.state.muteNewParticipants = muteNew;
      showToast(muteNew ? str('lv_mute_new_enabled') : str('lv_mute_new_disabled'), 1400);
      this.refreshGroupCall('切换新成员静音'); // i18n-exempt: diagnostic trace tag, console only
    } catch (caught) {
      const error = caught as Error;
      showToast(str('lv_action_failed', error.message), 1800);
    } finally {
      this.settingsBusy = false;
    }
  }

  private async copyLiveInviteLink(): Promise<void> {
    if (this.groupCallId <= 0) { return; }
    this.settingsBusy = true;
    try {
      const link = await getVideoChatInviteLink(getTdClient(), this.groupCallId, false);
      if (link !== '') {
        copyTextToClipboard(link, str('lv_invite_link_copied'));
      } else {
        showToast(str('lv_invite_link_empty'), 1600);
      }
    } catch (caught) {
      const error = caught as Error;
      showToast(str('lv_action_failed', error.message), 1800);
    } finally {
      this.settingsBusy = false;
    }
  }

  private leave(): void {
    if (this.groupCallId <= 0) {
      this.getUIContext().getRouter().back();
      return;
    }
    if (this.activeSheetOpen || this.minimizeInProgress || this.endingLive) { return; }
    if (this.canManageLive) {
      this.openSheet('manage');
      return;
    }
    this.openSheet('leave');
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
    const session = this.tgcallsSession;
    if (session === null) {
      this.setMediaStatus(str('lv_not_ready'));
      return;
    }
    if (this.minimizeInProgress || this.activeSheetOpen || this.endingLive ||
      this.groupCallId <= 0 || !this.headerPresentation().actionsEnabled) { return; }
    this.minimizeInProgress = true;
    const descriptor: FloatingLiveDescriptor = {
      groupCallId: this.groupCallId,
      chatId: this.chatId,
      isRtmp: false,
      title: this.displayTitle(),
      participantCount: this.displayParticipantCount(),
      primarySource: this.videoSources.length > 0 ? this.videoSources[0] : null
    };
    const handoff: FloatingLiveSessionHandoff = {
      descriptor,
      session,
      liveState: this.state,
      isMuted: this.isMuted,
      mediaConnected: this.mediaConnected,
      hasJoinedOnce: this.hasJoinedOnce,
      visualReady: this.videoSources.length === 0 || this.mediaConnected,
      videoAspectRatio: this.primaryVideoAspectRatio,
      localVideoMode: this.localVideoMode,
      localVideoActive: this.localVideoActive,
      desiredLocalVideoMode: this.desiredLocalVideoMode,
      screenShareActive: this.screenShareActive,
      screenShareDesired: this.screenShareDesired,
      uiSnapshot: {
        participants: this.participants.slice(),
        interactionMessages: this.interactionMessages.slice()
      }
    };
    const abilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    await systemPipManager.unregisterAsync('live_viewer');
    if (!this.pageActive || this.tgcallsSession !== session || this.endingLive) {
      this.minimizeInProgress = false;
      return;
    }
    this.pipActive = false;
    this.pipSurfaceBinding = null;
    this.pipPrimaryEndpoint = '';
    const started = await floatingLiveWindow.startSystemPipSeamless(abilityContext, handoff);
    if (!started) {
      this.minimizeInProgress = false;
      this.restoreSurfaceBindings();
      this.syncSystemPip();
      this.setMediaStatus(str('lv_no_floating_window'));
      return;
    }
    if (this.localVideoActive) { session.setLocalVideoSurface('0'); }
    this.tgcallsSession = null;
    this.pageActive = false;
    this.sessionSequence += 1;
    this.videoSwitchSequence += 1;
    this.clearRecoveryTimer();
    this.clearRecoveryUi();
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
    this.interactionDrawerOpen = false;
    this.leavingForFloating = true;
    this.getUIContext().getRouter().back();
  }

  private toggleFullscreen(): void {
    if (this.fullscreenTransitioning) { return; }
    const next = !this.isFullscreen;
    this.fullscreenPanelOpen = false;
    this.fullscreenControlsVisible = true;
    this.interactionDrawerOpen = false;
    this.fullscreenTransitioning = true;
    this.fullscreenTransitionLabel = next ? str('lv_entering_fullscreen') : str('lv_exiting_fullscreen');
    this.isFullscreen = next;
    setLiveStreamFullscreen(
      this.getUIContext().getHostContext() as common.UIAbilityContext, next,
      next ? this.primaryVideoAspectRatio : 0
    );
    this.syncStatusBar();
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

  private displayTitle(): string {
    if (this.state.title !== '') { return this.state.title; }
    if (this.initialTitle !== '') { return this.initialTitle; }
    return this.groupCallId > 0 ? str('lv_stream') : str('lv_cannot_open');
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
      recovering: this.hasJoinedOnce && (this.recoveryUiVisible || this.recoveryInFlight),
      ending: this.endingLive,
      terminalError: false,
      reconnectAttempt: this.reconnectAttempt,
      retrySeconds: this.retrySeconds,
      canMinimize: this.tgcallsSession !== null,
      participantCount: this.displayParticipantCount(),
      mediaPhase: this.mediaPhase
    });
  }

  private mediaPresentation(): LiveViewerMediaPresentation {
    return liveViewerMediaPresentation({
      mode: 'group',
      valid: this.groupCallId > 0,
      resolved: this.headerStateResolved,
      active: this.state.isActive,
      joined: this.state.isJoined,
      joinedOnce: this.hasJoinedOnce,
      recovering: this.hasJoinedOnce && (this.recoveryUiVisible || this.recoveryInFlight),
      ending: this.endingLive,
      terminalError: false,
      reconnectAttempt: this.reconnectAttempt,
      retrySeconds: this.retrySeconds,
      retryable: !this.recoveryInFlight,
      hasVideo: this.videoSources.length > 0 || this.isLocalCameraActive(),
      visualReady: true,
      participantCount: Math.max(this.participants.length, this.displayParticipantCount()),
      mediaPhase: this.mediaPhase,
      error: this.connectionError !== '' ? this.connectionError : this.state.error
    });
  }

  private activeAudioSpeaker(): GroupCallParticipantInfo | null {
    const speaking = this.participants.find(
      (participant: GroupCallParticipantInfo): boolean => participant.isSpeaking
    );
    return speaking ?? null;
  }

  private audioStageName(): string {
    const speaker = this.activeAudioSpeaker();
    return speaker !== null && speaker.name !== '' ? speaker.name : this.displayTitle();
  }

  private audioStageAvatarPath(): string {
    const speaker = this.activeAudioSpeaker();
    return speaker?.avatarPath ?? '';
  }

  private audioStageColorSeed(): number {
    const speaker = this.activeAudioSpeaker();
    return speaker !== null ? speaker.colorSeed : this.groupCallId;
  }

  private hiddenVideoSourceCount(): number {
    const visibleRemoteCount = this.isLocalCameraActive() ? 6 : 7;
    return Math.max(0, this.videoSources.length - visibleRemoteCount);
  }

  private headerDotColor(): string {
    const kind = this.headerPresentation().kind;
    if (kind === 'error' || kind === 'ending') { return lvRed(this.isDark); }
    if (kind === 'ended' || kind === 'invalid') { return lvTextSecondary(this.isDark); }
    if (kind === 'connecting' || kind === 'joining' || kind === 'recovering') { return lvOrange(this.isDark); }
    if (kind === 'waiting') { return lvOrange(this.isDark); }
    return lvLiveDotRed();
  }

  private retryLiveConnection(): void {
    if (!this.headerPresentation().retryable && !this.mediaPresentation().retryable) { return; }
    const queryOnly = this.headerQueryFailed && this.tgcallsSession !== null &&
      this.connectionError === '' && !this.recoveryUiVisible;
    this.headerQueryFailed = false;
    this.connectionError = '';
    this.refreshGroupCall('顶部状态手动重试'); // i18n-exempt: diagnostic trace tag, console only
    if (queryOnly || this.recoveryInFlight) { return; }
    this.clearRecoveryTimer();
    this.showRecoveryUi(this.hasJoinedOnce ? 0 : 700);
    this.replaceSession('用户手动重试'); // i18n-exempt: diagnostic trace tag, console only
  }

  private syncSystemPip(): void {
    if (
      !this.pageActive ||
      this.tgcallsSession === null ||
      this.groupCallId <= 0 ||
      this.leavingForFloating ||
      this.endingLive ||
      (this.headerStateResolved && !this.state.isActive)
    ) {
      systemPipManager.unregister('live_viewer');
      return;
    }
    const primary = this.videoSources.length > 0 ? this.videoSources[0] : null;
    const hasVideo = primary !== null && this.hasJoinedOnce;
    const ratio = this.primaryVideoAspectRatio > 0 ? this.primaryVideoAspectRatio : (16 / 9);
    systemPipManager.registerOrUpdate({
      ownerId: 'live_viewer',
      kind: hasVideo ? 'live_video' : 'live_audio',
      templateType: PiPWindow.PiPTemplateType.VIDEO_MEETING,
      controlGroups: [
        PiPWindow.VideoMeetingControlGroup.MICROPHONE_SWITCH,
        PiPWindow.VideoMeetingControlGroup.HANG_UP_BUTTON
      ],
      contentWidth: hasVideo ? Math.round(720 * Math.max(0.5, ratio)) : 640,
      contentHeight: hasVideo ? 720 : 360,
      // 未主动点小窗时，上划切后台不自动弹系统小窗，默认暂停并在回前台重连。
      autoStartEnabled: false,
      audioCard: hasVideo ? undefined : {
        title: this.displayTitle(),
        subtitle: this.headerPresentation().statusText,
        badge: 'AUDIO',
        accentColor: '#FF78DFBF'
      },
      initialControlStatuses: [
        {
          controlType: PiPWindow.PiPControlType.MICROPHONE_SWITCH,
          status: this.isMuted ? PiPWindow.PiPControlStatus.CLOSE : PiPWindow.PiPControlStatus.OPEN
        }
      ],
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
        this.pipPrimaryEndpoint = '';
        this.restoreSurfaceBindings();
      },
      onPipActiveChanged: (active: boolean): void => {
        this.pipActive = active;
        if (active) {
          this.bindPipSurface();
        } else {
          this.pipSurfaceBinding = null;
          this.pipPrimaryEndpoint = '';
          this.restoreSurfaceBindings();
        }
      },
      onPipDismissed: (): void => {
        this.leaveNow();
      },
      onControlEvent: (event: PiPWindow.ControlEventParam): void => {
        if (event.controlType === PiPWindow.PiPControlType.MICROPHONE_SWITCH) {
          this.toggleMuted();
        } else if (event.controlType === PiPWindow.PiPControlType.HANG_UP_BUTTON) {
          this.leaveNow();
        }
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
    if (this.interactionDrawerOpen) {
      this.closeInteractionDrawer();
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

  private selectPrimaryVideo(endpointId: string): void {
    const selected = this.videoSources.find(
      (source: GroupCallVideoSource): boolean => source.endpointId === endpointId
    );
    if (selected === undefined || this.videoSources[0]?.endpointId === endpointId) { return; }
    const sequence = ++this.videoSwitchSequence;
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 110), curve: Curve.EaseOut
    }, (): void => {
      this.videoAreaOpacity = 0.64;
    });
    setTimeout((): void => {
      if (!this.pageActive || sequence !== this.videoSwitchSequence) { return; }
      this.primaryVideoPinned = true;
      this.preferredPrimaryEndpointId = endpointId;
      this.videoSources = [selected, ...this.videoSources.filter(
        (source: GroupCallVideoSource): boolean => source.endpointId !== endpointId
      )];
      this.refreshPrimaryVideoAspect();
      this.syncSystemPip();
      if (this.pipActive) {
        this.bindPipSurface();
      }
      this.getUIContext().animateTo({
        duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 210), curve: Curve.FastOutSlowIn
      }, (): void => {
        this.videoAreaOpacity = 1;
      });
    }, 115);
  }

  private animateMicrophoneTap(): void {
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 85), curve: Curve.EaseOut
    }, (): void => {
      this.microphoneScale = 0.91;
    });
    setTimeout((): void => {
      if (!this.pageActive) { return; }
      this.getUIContext().animateTo({
        duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 240), curve: Curve.Friction
      }, (): void => {
        this.microphoneScale = 1;
      });
    }, 90);
  }

  aboutToDisappear(): void {
    this.releaseBannerQuiet?.();
    this.releaseBannerQuiet = null;
    this.detachKeyboardListener();
    syncLiveStatusBar(this.getUIContext().getHostContext() as common.UIAbilityContext | null, this.isDark);
    systemPipManager.unregister('live_viewer');
    this.interactionDrawerOpen = false;
    this.interactionSnapshotReady = false;
    if (!this.leavingForFloating) {
      setLiveStreamKeepScreenOn(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    }
    if (this.isFullscreen) {
      this.isFullscreen = false;
      this.fullscreenPanelOpen = false;
      setLiveStreamFullscreen(this.getUIContext().getHostContext() as common.UIAbilityContext, false);
    }
    if (this.fullscreenTransitionTimer !== -1) {
      clearTimeout(this.fullscreenTransitionTimer);
      this.fullscreenTransitionTimer = -1;
    }
    this.fullscreenTransitioning = false;
    this.pageActive = false;
    this.sessionSequence += 1;
    this.recoveryInFlight = false;
    this.clearRecoveryTimer();
    this.clearRecoveryUi();
    this.clearInteractionScrollTimers();
    if (this.healthTimer !== -1) { clearInterval(this.healthTimer); this.healthTimer = -1; }
    if (!this.leavingForFloating) { liveStreamBackgroundTask.stop(); }
    this.videoSwitchSequence += 1;
    if (this.offInteractionMessages !== null) {
      this.offInteractionMessages();
      this.offInteractionMessages = null;
    }
    if (this.offInteractionError !== null) {
      this.offInteractionError();
      this.offInteractionError = null;
    }
    this.interactionStore?.close();
    this.interactionStore = null;
    this.restoredInteractionMessages = [];
    this.interactionMessages = [];
    if (this.offParticipants !== null) { this.offParticipants(); this.offParticipants = null; }
    if (this.participantStore !== null) { this.participantStore.dispose(); this.participantStore = null; }
    if (this.tgcallsSession !== null) {
      this.tgcallsSession.clearVideo();
      this.tgcallsSession.stop();
      this.tgcallsSession = null;
    }
    this.requestedEndpoints.clear();
    this.surfaceBindings.clear();
    this.localPreviewSurfaceId = '0';
    this.unifiedSource = null;
    this.selfParticipantId = null;
    if (this.off !== null) { this.off(); this.off = null; }
    if (this.store !== null) { this.store.dispose(); this.store = null; }
    if (this.groupCallId > 0 && !this.leavingForFloating) {
      leaveGroupCall(getTdClient(), this.groupCallId).catch((error: Error): void => {
        logE(`LiveStreamViewerPage.leaveGroupCall failed: ${error.message}`);
      });
    }
  }

  @Builder
  header() {
    LiveViewerHeader({
      dark: this.isDark,
      title: this.displayTitle(),
      statusText: this.headerPresentation().statusText,
      dotColor: this.headerDotColor(),
      dotPulsing: this.headerPresentation().pulse,
      badgeText: this.canManageLive ? str('ga_admin') : '',
      showPip: systemPipManager.isSupported(),
      pipEnabled: this.headerPresentation().actionsEnabled && !this.minimizeInProgress && !this.activeSheetOpen,
      retryable: this.headerPresentation().retryable,
      onBack: (): void => { this.leave(); },
      onPip: (): void => { this.minimizeToPip(); },
      onMore: (): void => {
        if (this.groupCallId > 0 && !this.minimizeInProgress) {
          this.openSheet('more');
        }
      },
      onRetryStatus: (): void => { this.retryLiveConnection(); }
    });
  }

  @Builder
  emptyMediaStage() {
    Column() {
      if (this.mediaPresentation().kind === 'audio') {
        LiveAudioStage({
          dark: this.isDark,
          badgeText: str('lv_audio_stage_badge'),
          name: this.audioStageName(),
          statusText: this.activeAudioSpeaker() !== null
            ? str('lv_speaking') : this.mediaPresentation().detail,
          avatarPath: this.audioStageAvatarPath(),
          colorSeed: this.audioStageColorSeed(),
          speaking: this.activeAudioSpeaker() !== null || this.mediaPresentation().pulse,
          stageHeight: 208,
          compact: false
        });
      } else {
        LiveStateOverlay({
          dark: this.isDark,
          overVideo: false,
          loading: this.mediaPresentation().showProgress,
          icon: (this.mediaPresentation().kind === 'error' || this.mediaPresentation().kind === 'invalid')
            ? 'sys.symbol.exclamationmark_circle' : 'sys.symbol.play_fill',
          title: this.mediaPresentation().title,
          detail: this.mediaPresentation().detail,
          actionText: this.mediaPresentation().retryable ? this.mediaPresentation().actionText : '',
          onAction: (): void => { this.retryLiveConnection(); }
        });
      }
    }
    .width('100%').height(208)
    .borderRadius(LV_MEDIA_RADIUS).clip(true)
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 190), curve: Curve.EaseOut
    }));
  }

  @Builder
  mediaStage() {
    Column() {
      if (this.videoSources.length === 0 && !this.isLocalCameraActive()) {
        this.emptyMediaStage();
      } else {
        Stack({ alignContent: Alignment.Top }) {
          this.videoArea();
          if (this.mediaPresentation().kind === 'recovering' ||
            this.mediaPresentation().kind === 'ended') {
            Column() {
              LiveStateOverlay({
                dark: this.isDark,
                overVideo: true,
                loading: this.mediaPresentation().showProgress,
                icon: this.mediaPresentation().kind === 'ended' ? 'sys.symbol.stop_circle' : '',
                title: this.mediaPresentation().title,
                detail: this.mediaPresentation().detail,
                actionText: this.mediaPresentation().retryable ? this.mediaPresentation().actionText : '',
                onAction: (): void => { this.retryLiveConnection(); }
              });
            }
            .width('100%').height(212)
            .borderRadius(LV_MEDIA_RADIUS).clip(true)
            .transition(TransitionEffect.OPACITY.animation({
              duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 170), curve: Curve.EaseOut
            }));
          }
        }
        .width('100%');
      }
    }
    .width('100%')
    .padding({ left: LV_MEDIA_INSET, right: LV_MEDIA_INSET });
  }

  @Builder
  videoArea() {
    if (this.videoSources.length === 0 && !this.isLocalCameraActive()) {
      Column() {
        LiveStateOverlay({
          dark: this.isDark,
          overVideo: false,
          icon: 'sys.symbol.camera',
          title: this.mediaStatus
        });
      }
      .width('100%').height(208)
      .borderRadius(LV_MEDIA_RADIUS).clip(true);
    } else if (this.videoSources.length === 0) {
      LocalVideoPreviewTile({
        mode: this.localVideoMode,
        tileWidth: '100%',
        tileHeight: '212vp',
        tileRadius: LV_MEDIA_RADIUS,
        showFullscreenButton: true,
        fullscreen: false,
        onSurfaceReady: (
          surfaceId: string, surfaceWidth: number, surfaceHeight: number
        ): void => this.setLocalPreviewSurface(surfaceId, surfaceWidth, surfaceHeight),
        onSurfaceGone: (surfaceId: string): void =>
          this.clearLocalPreviewSurface(surfaceId),
        onFullscreenToggle: (): void => this.toggleFullscreen()
      });
    } else if (this.videoSources.length === 1 && this.isLocalCameraActive()) {
      Row({ space: 6 }) {
        Column() {
          LiveVideoTile({
            source: this.videoSources[0],
            tileHeight: 212,
            tileRadius: 20,
            showFullscreenButton: true,
            fullscreen: false,
            onSurfaceReady: (
              endpointId: string, surfaceId: string, surfaceWidth: number, surfaceHeight: number
            ): void => this.setSurface(endpointId, surfaceId, surfaceWidth, surfaceHeight),
            onSurfaceGone: (endpointId: string, surfaceId: string): void =>
              this.clearSurface(endpointId, surfaceId),
            onFullscreenToggle: (): void => this.toggleFullscreen()
          });
        }
        .layoutWeight(1).height(212);
        Column() {
          LocalVideoPreviewTile({
            mode: this.localVideoMode,
            tileWidth: '100%',
            tileHeight: '212vp',
            tileRadius: 20,
            onSurfaceReady: (
              surfaceId: string, surfaceWidth: number, surfaceHeight: number
            ): void => this.setLocalPreviewSurface(surfaceId, surfaceWidth, surfaceHeight),
            onSurfaceGone: (surfaceId: string): void =>
              this.clearLocalPreviewSurface(surfaceId)
          });
        }
        .layoutWeight(1).height(212);
      }
      .width('100%').height(212);
    } else {
      Column({ space: 8 }) {
        LiveVideoTile({
          source: this.videoSources[0],
          tileHeight: 212,
          tileRadius: LV_MEDIA_RADIUS,
          showFullscreenButton: true,
          fullscreen: false,
          onSurfaceReady: (
            endpointId: string, surfaceId: string, surfaceWidth: number, surfaceHeight: number
          ): void => this.setSurface(endpointId, surfaceId, surfaceWidth, surfaceHeight),
          onSurfaceGone: (endpointId: string, surfaceId: string): void =>
            this.clearSurface(endpointId, surfaceId),
          onFullscreenToggle: (): void => this.toggleFullscreen()
        });
        if (this.videoSources.length > 1 || this.isLocalCameraActive()) {
          List({ space: 8 }) {
            ForEach(
              this.videoSources.slice(1, this.isLocalCameraActive() ? 6 : 7),
              (source: GroupCallVideoSource) => {
                ListItem() {
                  Stack() {
                    LiveVideoTile({
                      source,
                      tileHeight: 96,
                      tileRadius: 15,
                      compact: true,
                      onSurfaceReady: (
                        endpointId: string, surfaceId: string,
                        surfaceWidth: number, surfaceHeight: number
                      ): void => this.setSurface(
                        endpointId, surfaceId, surfaceWidth, surfaceHeight
                      ),
                      onSurfaceGone: (endpointId: string, surfaceId: string): void =>
                        this.clearSurface(endpointId, surfaceId)
                    });
                  }
                  .width(124).height(96)
                  .accessibilityText(str('lv_switch_to', source.name !== '' ? source.name : str('lv_this_video')))
                  .onClick((): void => this.selectPrimaryVideo(source.endpointId));
                }
              },
              (source: GroupCallVideoSource): string => source.endpointId
            )
            if (this.isLocalCameraActive()) {
              ListItem() {
                LocalVideoPreviewTile({
                  mode: this.localVideoMode,
                  tileWidth: '124vp',
                  tileHeight: '96vp',
                  tileRadius: 15,
                  compact: true,
                  onSurfaceReady: (
                    surfaceId: string, surfaceWidth: number, surfaceHeight: number
                  ): void => this.setLocalPreviewSurface(
                    surfaceId, surfaceWidth, surfaceHeight
                  ),
                  onSurfaceGone: (surfaceId: string): void =>
                    this.clearLocalPreviewSurface(surfaceId)
                });
              }
            }
            if (this.hiddenVideoSourceCount() > 0) {
              ListItem() {
                Column({ space: 4 }) {
                  Text(`+${this.hiddenVideoSourceCount()}`)
                    .fontSize(20).fontWeight(FontWeight.Bold).fontColor(lvTextPrimary(this.isDark));
                  Text($r('app.string.lv_more_feeds'))
                    .fontSize(11).fontColor(lvTextSecondary(this.isDark));
                }
                .width(104).height(96).justifyContent(FlexAlign.Center)
                .backgroundColor(lvSurfaceBg(this.isDark)).borderRadius(15)
                .accessibilityText(plural('lv_more_sources', this.hiddenVideoSourceCount(), this.hiddenVideoSourceCount()));
              }
            }
          }
          .listDirection(Axis.Horizontal)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .width('100%').height(102);
        }
      }
      .width('100%');
    }
  }

  private interactionPreviewText(): string {
    if (this.interactionUnreadCount > 0) {
      return plural('lv_new_interactions', this.interactionUnreadCount, this.interactionUnreadCount);
    }
    if (this.interactionMessages.length === 0) { return this.callInteractionPresentation().subtitle; }
    const latest = this.interactionMessages[this.interactionMessages.length - 1];
    return str('lv_latest_message', latest.senderName, latest.text !== '' ? latest.text : str('lv_shared_media'));
  }

  @Builder
  interactionDock() {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 34, height: 34 }).fill(lvAccentWash(this.isDark));
        SymbolGlyph($r('sys.symbol.message')).fontSize(17).fontColor([lvAccent(this.isDark)]);
        if (this.interactionUnreadCount > 0) {
          Text(unreadBadgeText(this.interactionUnreadCount))
            .fontSize(9).fontWeight(FontWeight.Bold).fontColor(Color.White)
            .height(16).constraintSize({ minWidth: 16 }).padding({ left: 4, right: 4 })
            .backgroundColor(lvLiveDotRed()).borderRadius(8)
            .position({ x: 22, y: -3 });
        }
      }.width(36).height(36);
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text($r('app.string.lv_interactions'))
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(lvTextPrimary(this.isDark));
          Row({ space: 4 }) {
            Circle({ width: 5, height: 5 }).fill(this.callInteractionStatusColor());
            Text(this.callInteractionPresentation().statusText)
              .fontSize(10.5).fontColor(this.callInteractionStatusColor());
          }
          .height(20).padding({ left: 6, right: 7 })
          .backgroundColor(this.callInteractionStatusBackground()).borderRadius(10);
        }
        Text(this.interactionPreviewText())
          .fontSize(12)
          .fontColor(this.interactionUnreadCount > 0 ? lvAccent(this.isDark) : lvTextSecondary(this.isDark))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(14).fontColor([lvTextSecondary(this.isDark)]);
    }
    .width(`calc(100% - ${LV_MEDIA_INSET * 2}vp)`)
    .height(56)
    .padding({ left: 12, right: 12 })
    .margin({ left: LV_MEDIA_INSET, right: LV_MEDIA_INSET, top: 6, bottom: 6 })
    .backgroundColor(lvSurfaceBg(this.isDark))
    .borderRadius(18)
    .border({ width: 0.5, color: lvHairline(this.isDark) })
    .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 140), curve: Curve.EaseOut
    })
    .accessibilityText(this.interactionUnreadCount > 0
      ? plural('lv_open_chat_unread', this.interactionUnreadCount, this.interactionUnreadCount) : str('lv_open_chat'))
    .onClick((): void => this.openInteractionDrawer());
  }

  private openInteractionLink(url: string): void {
    openWebUrl(this.getUIContext().getHostContext() as common.UIAbilityContext, url);
  }

  @Builder
  interactionMessageList() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.interactionMessages.length === 0) {
        Column({ space: 7 }) {
          if (this.callInteractionPresentation().showProgress) {
            LoadingProgress().width(28).height(28).color(lvAccent(this.isDark));
          } else {
            SymbolGlyph($r('sys.symbol.message')).fontSize(30).fontColor([lvTextSecondary(this.isDark)]);
          }
          Text(this.callInteractionPresentation().emptyTitle)
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.isDark));
          Text(this.callInteractionPresentation().emptyDetail)
            .fontSize(12).fontColor(lvTextSecondary(this.isDark));
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center);
      } else {
        List({ scroller: this.interactionScroller, space: 10 }) {
          LazyForEach(this.interactionData, (message: LiveInteractionEntry) => {
            ListItem() {
              LiveInteractionBubble({
                message: message,
                animateIn: this.interactionData.isFresh(message.key),
                onLinkTap: (url: string): void => this.openInteractionLink(url)
              });
            }
          }, (message: LiveInteractionEntry, index: number): string =>
            guardKey(this.interactionData.keyTableId, index, interactionKey(message)))
        }
        .width('100%').height('100%').cachedCount(4)
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .edgeEffect(EdgeEffect.Spring).scrollBar(BarState.Off)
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
      }
      if (this.interactionUnreadCount > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(13)
            .fontColor([this.isDark ? '#151B19' : '#FFFFFF']);
          Text(plural('lv_new_interactions', this.interactionUnreadCount, this.interactionUnreadCount))
            .fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(this.isDark ? '#151B19' : '#FFFFFF');
        }
        .height(32).padding({ left: 12, right: 12 }).margin({ bottom: 10 })
        .backgroundColor(lvAccent(this.isDark)).borderRadius(16)
        .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
        .onClick((): void => this.scrollToInteractionTail());
      }
    }
    .width('100%').layoutWeight(1).backgroundColor(lvPageBg(this.isDark));
  }

  @Builder
  interactionComposer() {
    if (this.callInteractionPresentation().composerEnabled) {
      Column({ space: 8 }) {
        if (this.keyboardHeight <= 0) {
          Row({ space: 8 }) {
            ForEach(['❤️', '🔥', '👏', '👍'], (emoji: string) => {
              Text(emoji).fontSize(19).textAlign(TextAlign.Center)
                .width(38).height(34).borderRadius(17)
                .backgroundColor(lvSurfaceBg(this.isDark))
                .enabled(!this.interactionSending)
                .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
                .onClick((): void => this.sendInteraction(emoji));
            }, (emoji: string): string => emoji)
          }.width('100%');
        }
        Row({ space: 9 }) {
          TextInput({ text: this.interactionDraft, placeholder: $r('app.string.lv_say_something') })
            .layoutWeight(1).height(42).fontSize(15).fontColor(lvTextPrimary(this.isDark))
            .placeholderColor(lvTextSecondary(this.isDark))
            .backgroundColor(lvSurfaceBg(this.isDark)).borderRadius(21)
            .padding({ left: 15, right: 15 }).enterKeyType(EnterKeyType.Send)
            .onChange((value: string): void => { this.interactionDraft = value; })
            .onSubmit((): void => this.sendInteraction());
          Button({ type: ButtonType.Circle }) {
            if (this.interactionSending) {
              LoadingProgress().width(18).height(18)
                .color(this.isDark ? '#151B19' : '#FFFFFF');
            } else {
              SymbolGlyph($r('sys.symbol.paperplane')).fontSize(18)
                .fontColor([this.isDark ? '#151B19' : '#FFFFFF']);
            }
          }
          .width(42).height(42).padding(0)
          .backgroundColor(this.interactionDraft.trim() === '' || this.interactionSending
            ? lvSurfaceBg(this.isDark) : lvAccent(this.isDark))
          .enabled(this.interactionDraft.trim() !== '' && !this.interactionSending)
          .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
          .onClick((): void => this.sendInteraction());
        }.width('100%');
        if (this.interactionSendError !== '') {
          Row({ space: 6 }) {
            Text(this.interactionSendError).fontSize(12).fontColor(lvRed(this.isDark))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
            Text($r('app.string.settings_retry')).fontSize(12).fontColor(lvAccent(this.isDark))
              .height(26).padding({ left: 6, right: 6 })
              .onClick((): void => this.retryInteractionSend());
          }.width('100%');
        }
      }
      .width('100%')
      // Root Stack already applies bottomSafe; never double-pad here.
      .padding({ left: 14, right: 14, top: 9, bottom: this.keyboardHeight > 0 ? 8 : 12 })
      .border({ width: { top: 0.5 }, color: lvHairline(this.isDark) })
      .backgroundColor(lvPageBg(this.isDark));
    } else {
      Row({ space: 7 }) {
        SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(14).fontColor([lvTextSecondary(this.isDark)]);
        Text(this.callInteractionPresentation().composerHint)
          .fontSize(12.5).fontColor(lvTextSecondary(this.isDark));
      }
      .width('100%').height(48)
      .border({ width: { top: 0.5 }, color: lvHairline(this.isDark) })
      .justifyContent(FlexAlign.Center).backgroundColor(lvPageBg(this.isDark));
    }
  }

  @Builder
  interactionDrawer() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%').height('100%').backgroundColor('#78000000')
        .onClick((): void => this.closeInteractionDrawer());
      Column() {
        Column({ space: 7 }) {
          Rect({ width: 38, height: 4, radius: 2 }).fill(lvHairline(this.isDark));
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text($r('app.string.lv_interactions'))
                .fontSize(18).fontWeight(FontWeight.Bold).fontColor(lvTextPrimary(this.isDark));
              Text(str('lv_count_and_status', this.interactionMessages.length, this.callInteractionPresentation().statusText))
                .fontSize(12).fontColor(lvTextSecondary(this.isDark));
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([lvTextSecondary(this.isDark)]);
            }
            .width(34).height(34).padding(0).backgroundColor(lvSurfaceBg(this.isDark))
            .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
            .onClick((): void => this.closeInteractionDrawer());
          }.width('100%');
        }
        .width('100%').height(66).padding({ left: 16, right: 14, top: 8 })
        .justifyContent(FlexAlign.Center)
        .border({ width: { bottom: 0.5 }, color: lvHairline(this.isDark) })
        .priorityGesture(
          PanGesture({ fingers: 1, direction: PanDirection.Vertical, distance: 8 })
            .onActionEnd((event: GestureEvent): void =>
              this.closeInteractionDrawerOnSwipe(event.offsetY))
        );
        this.interactionMessageList();
        this.interactionComposer();
      }
      .width('100%')
      .height(this.keyboardHeight > 0 ? '82%' : '68%')
      .constraintSize({ minHeight: 340, maxHeight: 680 })
      .backgroundColor(lvPageBg(this.isDark))
      .borderRadius({ topLeft: 26, topRight: 26 })
      .border({ width: { top: 0.5 }, color: lvHairline(this.isDark) })
      .margin({ bottom: this.keyboardHeight > 0 ? Math.max(0, this.keyboardHeight - this.bottomSafe) : 0 })
      .transition(
        TransitionEffect.translate({ y: 80 }).combine(TransitionEffect.OPACITY).animation({
          duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 220), curve: Curve.EaseOut
        })
      );
    }
    .width('100%').height('100%')
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 160), curve: Curve.EaseOut
    }));
  }

  @Builder
  cameraMediaButton() {
    Column({ space: 5 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.camera')).fontSize(21)
          .fontColor([this.localVideoActive
            ? (this.isDark ? '#151B19' : '#FFFFFF') : lvTextPrimary(this.isDark)]);
      }
      .width(LV_CONTROL_SIDE).height(LV_CONTROL_SIDE)
      .backgroundColor(this.localVideoActive ? lvAccent(this.isDark) : lvSurfaceBg(this.isDark))
      .opacity(this.localVideoBusy ? 0.55 : 1)
      .enabled(!this.localVideoBusy)
      .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
      .onClick((): void => { this.toggleCamera(); });
      Text(this.localVideoBusy
        ? $r('app.string.processing_short')
        : (this.localVideoActive ? $r('app.string.lv_camera_off_short') : $r('app.string.lv_camera_on_short')))
        .fontSize(11)
        .fontColor(this.localVideoActive ? lvAccent(this.isDark) : lvTextSecondary(this.isDark))
        .maxLines(1);
    }
    .width(56).alignItems(HorizontalAlign.Center);
  }

  @Builder
  screenShareMediaButton() {
    Column({ space: 5 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.computer')).fontSize(21)
          .fontColor([this.screenShareActive
            ? (this.isDark ? '#151B19' : '#FFFFFF') : lvTextPrimary(this.isDark)]);
      }
      .width(LV_CONTROL_SIDE).height(LV_CONTROL_SIDE)
      .backgroundColor(this.screenShareActive ? lvAccent(this.isDark) : lvSurfaceBg(this.isDark))
      .opacity(this.screenShareBusy ? 0.55 : 1)
      .enabled(!this.screenShareBusy)
      .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
      .onClick((): void => { this.toggleScreenShare(); });
      Text(this.screenShareBusy
        ? $r('app.string.processing_short')
        : (this.screenShareActive ? $r('app.string.lv_stop_share_short') : $r('app.string.lv_share_screen')))
        .fontSize(11)
        .fontColor(this.screenShareActive ? lvAccent(this.isDark) : lvTextSecondary(this.isDark))
        .maxLines(1);
    }
    .width(56).alignItems(HorizontalAlign.Center);
  }

  private isSwitchCameraEnabled(): boolean {
    return !this.localVideoBusy &&
      (this.desiredLocalVideoMode === 1 || this.desiredLocalVideoMode === 2);
  }

  @Builder
  switchCameraButton() {
    Column({ space: 5 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_triangle_2_circlepath_camera')).fontSize(21)
          .fontColor([this.isSwitchCameraEnabled() ? lvTextPrimary(this.isDark) : lvTextSecondary(this.isDark)]);
      }
      .width(LV_CONTROL_SIDE).height(LV_CONTROL_SIDE)
      .backgroundColor(lvSurfaceBg(this.isDark))
      .opacity(this.isSwitchCameraEnabled() ? 1 : 0.48)
      .enabled(this.isSwitchCameraEnabled())
      .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
      .onClick((): void => { this.switchCamera(); });
      Text(this.desiredLocalVideoMode === 2 ? $r('app.string.lv_to_front') : $r('app.string.lv_flip_short'))
        .fontSize(11).fontColor(lvTextSecondary(this.isDark)).maxLines(1);
    }
    .width(56).alignItems(HorizontalAlign.Center);
  }

  @Builder
  leaveOrManageButton() {
    Column({ space: 5 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.phone_fill')).fontSize(21)
          .fontColor([this.canManageLive ? lvRed(this.isDark) : '#FFFFFF']);
      }
      .width(LV_CONTROL_SIDE).height(LV_CONTROL_SIDE)
      .backgroundColor(this.canManageLive ? lvRose(this.isDark) : lvRed(this.isDark))
      .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
      .onClick((): void => { this.leave(); });
      Text(this.canManageLive ? $r('app.string.lv_manage_short') : $r('app.string.lv_leave_short'))
        .fontSize(11).fontColor(lvRed(this.isDark)).maxLines(1);
    }
    .width(56).alignItems(HorizontalAlign.Center);
  }

  @Builder
  controls() {
    Column({ space: 4 }) {
      Row() {
        this.cameraMediaButton();
        this.screenShareMediaButton();
        Column({ space: 4 }) {
          Stack({ alignContent: Alignment.Center }) {
            if (!this.isMuted) {
              Circle({ width: 76, height: 76 }).fill(lvAccentWash(this.isDark));
            }
            Circle({ width: LV_CONTROL_MIC, height: LV_CONTROL_MIC })
              .fill(this.isMuted ? lvSurfaceBg(this.isDark) : lvAccent(this.isDark));
            SymbolGlyph($r(this.isMuted ? 'sys.symbol.mic_slash_fill' : 'sys.symbol.mic_fill'))
              .fontSize(27)
              .fontColor([this.isMuted
                ? lvTextPrimary(this.isDark)
                : (this.isDark ? '#151B19' : '#FFFFFF')]);
          }
          .width(78).height(76)
          .scale({ x: this.microphoneScale, y: this.microphoneScale })
          .accessibilityText(this.isMuted ? $r('app.string.lv_mic_on_action') : $r('app.string.lv_mic_off_action'))
          .onClick((): void => { this.toggleMuted(); });
          Text(this.isMuted ? $r('app.string.lv_mic_unmute_short') : $r('app.string.lv_mic_mute_short'))
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.isMuted ? lvTextSecondary(this.isDark) : lvAccent(this.isDark))
            .maxLines(1);
        }
        .alignItems(HorizontalAlign.Center);
        this.switchCameraButton();
        this.leaveOrManageButton();
      }
      .width('100%').justifyContent(FlexAlign.SpaceAround).alignItems(VerticalAlign.Center);

      Text(this.localVideoBusy && this.screenShareBusy ? $r('app.string.lv_starting_both') :
        (this.localVideoBusy ? $r('app.string.lv_starting_camera') :
          (this.screenShareBusy ? $r('app.string.lv_starting_screen') :
            (this.localVideoActive && this.screenShareActive
              ? $r('app.string.lv_both_live')
              : (this.screenShareActive ? $r('app.string.lv_sharing_screen') :
                (this.localVideoActive ? $r('app.string.lv_camera_live_switchable') :
                  (this.isMuted ? $r('app.string.lv_tap_mic_to_speak') : $r('app.string.lv_mic_on_speaking'))))))))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor((!this.isMuted || this.localVideoActive || this.screenShareActive)
          ? lvAccent(this.isDark) : lvTextSecondary(this.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 8, bottom: 10 })
    .border({ width: { top: 0.5 }, color: lvHairline(this.isDark) })
    .backgroundColor(lvPageBg(this.isDark));
  }

  @Builder
  fullscreenSideMembers() {
    Column() {
      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text($r('app.string.lv_voice_members'))
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(lvTextPrimary(this.isDark));
          Text(str('lv_participants_live', this.participants.length))
            .fontSize(12).fontColor(lvTextSecondary(this.isDark));
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([lvTextSecondary(this.isDark)]);
        }
        .width(34).height(34).backgroundColor(lvSurfaceBg(this.isDark))
        .onClick((): void => { this.fullscreenPanelOpen = false; });
      }
      .width('100%').height(60).padding({ left: 16, right: Math.max(14, this.cutoutRightSafe + 6) })
      .border({ width: { bottom: 0.5 }, color: lvHairline(this.isDark) });
      if (this.participants.length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.person_2')).fontSize(30).fontColor([lvTextSecondary(this.isDark)]);
          Text($r('app.string.lv_no_members'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.isDark));
          Text(this.headerPresentation().statusText)
            .fontSize(12).fontColor(lvTextSecondary(this.isDark)).textAlign(TextAlign.Center);
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
      } else {
        List({ space: PARTICIPANT_ROW_GAP }) {
          LazyForEach(this.fullscreenParticipantsData, (participant: GroupCallParticipantInfo) => {
            ListItem() {
              ParticipantRowView({
                dark: this.isDark,
                participantKey: participant.key,
                displayName: participant.isCurrentUser ? str('lv_participant_you', participant.name) : participant.name,
                initials: participant.initials,
                avatarPath: participant.avatarPath ?? '',
                colorSeed: participant.colorSeed,
                isSpeaking: participant.isSpeaking,
                isMuted: participant.isMuted,
                isCurrentUser: participant.isCurrentUser,
                canManage: this.canManageLive,
                onToggleMuted: (key: string): void => { this.toggleParticipantMutedByKey(key); }
              });
            }
          }, (participant: GroupCallParticipantInfo, index: number): string =>
            guardKey(this.fullscreenParticipantsData.keyTableId, index, participantRowKey(participant)))
        }
        .width('100%').layoutWeight(1).scrollBar(BarState.Off).cachedCount(4);
      }
    }
    .width('41%')
    .constraintSize({ minWidth: 280, maxWidth: 360 })
    .height('100%')
    .backgroundColor(lvPageBg(this.isDark))
    .border({ width: { left: 0.5 }, color: lvHairline(this.isDark) })
    .padding({ top: Math.max(0, this.cutoutTopSafe), bottom: Math.max(0, this.bottomSafe) })
    .transition(TransitionEffect.move(TransitionEdge.END).animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 220), curve: Curve.EaseOut
    }));
  }

  private speakingBannerText(): string {
    const speaker = this.activeAudioSpeaker();
    if (speaker === null) { return ''; }
    const name: string = speaker.name !== '' ? speaker.name : str('ng_members');
    return str('lv_speaking_banner', name);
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
    // Split-shrink fullscreen: video shrinks smoothly alongside side member panel.
    Row() {
      Column() {
        FolderStack({ upperItems: ['live_fullscreen_stage'] }) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.videoSources.length > 0 && this.isLocalCameraActive()) {
            Flex({
              direction: this.primaryVideoAspectRatio > 1.08
                ? FlexDirection.Row : FlexDirection.Column
            }) {
              Column() {
                LiveVideoTile({
                  source: this.videoSources[0],
                  tileRadius: 0,
                  fillParent: true,
                  onSurfaceReady: (
                    endpointId: string, surfaceId: string,
                    surfaceWidth: number, surfaceHeight: number
                  ): void => this.setSurface(endpointId, surfaceId, surfaceWidth, surfaceHeight),
                  onSurfaceGone: (endpointId: string, surfaceId: string): void =>
                    this.clearSurface(endpointId, surfaceId)
                });
              }
              .layoutWeight(1)
              .margin({
                right: this.primaryVideoAspectRatio > 1.08 ? 1.5 : 0,
                bottom: this.primaryVideoAspectRatio > 1.08 ? 0 : 1.5
              });
              Column() {
                LocalVideoPreviewTile({
                  mode: this.localVideoMode,
                  tileWidth: '100%',
                  tileHeight: '100%',
                  tileRadius: 0,
                  onSurfaceReady: (
                    surfaceId: string, surfaceWidth: number, surfaceHeight: number
                  ): void => this.setLocalPreviewSurface(surfaceId, surfaceWidth, surfaceHeight),
                  onSurfaceGone: (surfaceId: string): void =>
                    this.clearLocalPreviewSurface(surfaceId)
                });
              }
              .layoutWeight(1)
              .margin({
                left: this.primaryVideoAspectRatio > 1.08 ? 1.5 : 0,
                top: this.primaryVideoAspectRatio > 1.08 ? 0 : 1.5
              });
            }
            .width('100%').height('100%');
          } else if (this.videoSources.length > 0) {
            LiveVideoTile({
              source: this.videoSources[0],
              tileRadius: 0,
              fillParent: true,
              onSurfaceReady: (
                endpointId: string, surfaceId: string, surfaceWidth: number, surfaceHeight: number
              ): void => this.setSurface(endpointId, surfaceId, surfaceWidth, surfaceHeight),
              onSurfaceGone: (endpointId: string, surfaceId: string): void =>
                this.clearSurface(endpointId, surfaceId)
            });
          } else if (this.isLocalCameraActive()) {
            LocalVideoPreviewTile({
              mode: this.localVideoMode,
              tileWidth: '100%',
              tileHeight: '100%',
              tileRadius: 0,
              onSurfaceReady: (
                surfaceId: string, surfaceWidth: number, surfaceHeight: number
              ): void => this.setLocalPreviewSurface(surfaceId, surfaceWidth, surfaceHeight),
              onSurfaceGone: (surfaceId: string): void =>
                this.clearLocalPreviewSurface(surfaceId)
            });
          } else {
            Column({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.camera')).fontSize(38).fontColor(['#B0BDB8']);
              Text(this.mediaStatus).fontSize(13).fontColor('#B0BDB8');
            }
          }
          }
          .width('100%').height('100%')
          .id('live_fullscreen_stage')
          .onClick((): void => { this.toggleFullscreenControls(); });

        if (this.fullscreenControlsVisible) {
          Column() {
            // Top HWC-safe bar
            Row({ space: 8 }) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
                .fontSize(19).fontColor([Color.White]);
            }
            .width(40).height(40).padding(0)
            .backgroundColor(LV_VIDEO_PILL_BG)
            .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
            .enabled(!this.fullscreenTransitioning)
            .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
            .accessibilityText($r('app.string.lv_exit_fullscreen'))
            .onClick((): void => this.toggleFullscreen());

            Row({ space: 6 }) {
              LivePulseDot({
                dotSize: 6,
                dotColor: this.headerDotColor(),
                pulsing: this.headerPresentation().pulse
              });
              Text(this.headerPresentation().fullscreenText)
                .fontSize(11.5).fontWeight(FontWeight.Bold).fontColor(Color.White);
            }
            .height(34).padding({ left: 10, right: 12 })
            .backgroundColor(LV_VIDEO_PILL_BG)
            .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
            .borderRadius(17);

            Blank();

            if (systemPipManager.isSupported()) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.plus_square_on_square'))
                  .fontSize(18).fontColor([Color.White]);
              }
              .width(40).height(40).padding(0)
              .backgroundColor(LV_VIDEO_PILL_BG)
              .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
              .enabled(this.headerPresentation().actionsEnabled && !this.minimizeInProgress && !this.activeSheetOpen)
              .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
              .accessibilityText($r('app.string.pip_system_window'))
              .onClick((): void => { this.minimizeToPip(); });
            }

            Button() {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.person_2')).fontSize(16).fontColor([Color.White]);
                Text(str('lv_members_n', this.participants.length)).fontSize(12.5).fontColor(Color.White);
              }
            }
            .height(40).padding({ left: 12, right: 12 })
            .backgroundColor(this.fullscreenPanelOpen ? '#CC0C705E' : LV_VIDEO_PILL_BG)
            .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
            .borderRadius(20)
            .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
            .accessibilityText(plural('lv_view_members', this.participants.length, this.participants.length))
            .onClick((): void => { this.fullscreenPanelOpen = !this.fullscreenPanelOpen; });
          }
          .width('100%');

          Blank();

          // Bottom HWC-safe speaking banner + control capsule
          Row({ space: 10 }) {
            if (this.activeAudioSpeaker() !== null) {
              Row({ space: 7 }) {
                LiveSpeakingWave({
                  barColor: '#76D7B8',
                  waveHeight: 13,
                  barWidth: 2,
                  barGap: 1.5,
                  speaking: true
                });
                Text(this.speakingBannerText())
                  .fontSize(12).fontColor(Color.White).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .padding({ left: 11, right: 12, top: 7, bottom: 7 })
              .backgroundColor(LV_VIDEO_HUD_BG)
              .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
              .borderRadius(16);
            }
            Blank();
            Row({ space: 8 }) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r(this.isMuted ? 'sys.symbol.mic_slash_fill' : 'sys.symbol.mic_fill'))
                  .fontSize(19).fontColor([this.isMuted ? Color.White : '#0D1C18']);
              }
              .width(42).height(42)
              .backgroundColor(this.isMuted ? LV_VIDEO_PILL_BG : '#76D7B8')
              .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
              .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
              .accessibilityText(this.isMuted ? $r('app.string.lv_mic_on_action') : $r('app.string.lv_mic_off_action'))
              .onClick((): void => { this.toggleMuted(); });

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.camera'))
                  .fontSize(19).fontColor([this.localVideoActive ? '#0D1C18' : Color.White]);
              }
              .width(42).height(42)
              .backgroundColor(this.localVideoActive ? '#76D7B8' : LV_VIDEO_PILL_BG)
              .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
              .enabled(!this.localVideoBusy)
              .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
              .accessibilityText(this.localVideoActive ? $r('app.string.lv_camera_off_action') : $r('app.string.lv_camera_on_action'))
              .onClick((): void => { this.toggleCamera(); });

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.computer'))
                  .fontSize(19).fontColor([this.screenShareActive ? '#0D1C18' : Color.White]);
              }
              .width(42).height(42)
              .backgroundColor(this.screenShareActive ? '#76D7B8' : LV_VIDEO_PILL_BG)
              .border({ width: 0.5, color: LV_VIDEO_PILL_BORDER })
              .enabled(!this.screenShareBusy)
              .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
              .accessibilityText(this.screenShareActive ? $r('app.string.lv_stop_screen') : $r('app.string.lv_start_screen'))
              .onClick((): void => { this.toggleScreenShare(); });

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.phone_fill')).fontSize(19).fontColor([Color.White]);
              }
              .width(42).height(42).backgroundColor('#E04A51')
              .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
              .accessibilityText(this.canManageLive ? $r('app.string.lv_manage_or_leave') : $r('app.string.lv_leave'))
              .onClick((): void => { this.leave(); });
            }
          }
          .width('100%').alignItems(VerticalAlign.Bottom);
          }
          .width('100%').height('100%')
          .padding({
            left: Math.max(14, this.cutoutLeftSafe + 8),
            right: this.fullscreenPanelOpen ? 12 : Math.max(14, this.cutoutRightSafe + 8),
            // 全屏态系统状态栏已隐藏，只避让实际挖孔（cutoutTopSafe），不再叠加残留的竖屏 topSafeHeight。
            top: Math.max(12, this.cutoutTopSafe + 10),
            bottom: Math.max(12, this.cutoutTopSafe > 0 ? this.bottomSafe + 8 : 12)
          })
          .hitTestBehavior(HitTestMode.Transparent)
          .transition(TransitionEffect.OPACITY.animation({
            duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
          }));
        }

        if (this.fullscreenTransitioning) {
          Column({ space: 10 }) {
            LoadingProgress().width(30).height(30).color(Color.White);
            Text(this.fullscreenTransitionLabel)
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White);
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor('#A6000000')
          .transition(TransitionEffect.OPACITY.animation({
            duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
          }));
        }
        }
        .alignContent(Alignment.Center)
        .enableAnimation(true)
        .autoHalfFold(true)
        .onHoverStatusChange((param: HoverEventParam): void => {
          this.fullscreenHoverMode = param.isHoverMode;
        })
        .width('100%').height('100%');
      }
      .layoutWeight(1).height('100%').backgroundColor(Color.Black);

      if (this.fullscreenPanelOpen) {
        this.fullscreenSideMembers();
      }
    }
    .width('100%').height('100%').backgroundColor(Color.Black);
  }

  @Builder
  sheetActionRow(icon: string, label: string, subtitle: string, danger: boolean, onTap: () => void) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r(icon))
          .fontSize(19)
          .fontColor([danger ? lvRed(this.isDark) : lvAccent(this.isDark)]);
      }
      .width(38).height(38).borderRadius(12)
      .backgroundColor(danger ? lvRose(this.isDark) : lvAccentWash(this.isDark));
      Column({ space: 2 }) {
        Text(label)
          .fontSize(15.5).fontWeight(FontWeight.Medium)
          .fontColor(danger ? lvRed(this.isDark) : lvTextPrimary(this.isDark));
        if (subtitle !== '') {
          Text(subtitle)
            .fontSize(12.5).fontColor(lvTextSecondary(this.isDark));
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
    }
    .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor(lvSurfaceBg(this.isDark))
    .stateStyles({ normal: this.topActionNormalStyle, pressed: this.topActionPressedStyle })
    .onClick((): void => { onTap(); });
  }

  @Builder
  activeSheetBuilder() {
    Column() {
      if (this.activeSheetKind === 'screenShareWarn') {
        LiveConfirmSheetBody({
          dark: this.isDark,
          title: str('lv_screen_share_warn_title'),
          noticeText: str('lv_screen_share_warn_body'),
          noticeTone: 'warn',
          cancelText: str('cancel'),
          confirmText: str('lv_screen_share_warn_confirm'),
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => {
            this.closeSheet();
            this.startScreenShareVideo();
          }
        });
      } else if (this.activeSheetKind === 'muteMember' && this.muteTarget !== null) {
        LiveConfirmSheetBody({
          dark: this.isDark,
          title: str('lv_mute_member_title'),
          targetName: this.muteTarget.name,
          targetSubtitle: str('lv_mute_member_sub'),
          targetAvatar: this.muteTarget.avatarPath ?? '',
          targetSeed: this.muteTarget.colorSeed,
          noticeText: str('lv_mute_member_note'),
          noticeTone: 'info',
          cancelText: str('cancel'),
          confirmText: str('lv_mute_member_confirm'),
          danger: true,
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => {
            const target = this.muteTarget;
            this.closeSheet();
            if (target !== null) {
              this.executeToggleParticipantMuted(target, true);
            }
          }
        });
      } else if (this.activeSheetKind === 'roomSettings') {
        LiveRoomSettingsSheetBody({
          dark: this.isDark,
          isRtmp: false,
          initialTitle: this.state.title,
          canToggleMessages: this.state.canToggleAreMessagesAllowed ?? false,
          areMessagesAllowed: this.state.areMessagesAllowed,
          canToggleMuteNew: this.state.canToggleMuteNewParticipants ?? false,
          muteNewParticipants: this.state.muteNewParticipants ?? false,
          busy: this.settingsBusy,
          onClose: (): void => { this.closeSheet(); },
          onSaveTitle: (title: string): void => { this.saveRoomTitle(title); },
          onToggleMessages: (allowed: boolean): void => { this.handleToggleMessagesAllowed(allowed); },
          onToggleMuteNew: (muteNew: boolean): void => { this.handleToggleMuteNewParticipants(muteNew); },
          onCopyInviteLink: (): void => { this.copyLiveInviteLink(); }
        });
      } else if (this.activeSheetKind === 'confirmEnd') {
        LiveConfirmSheetBody({
          dark: this.isDark,
          title: str('lv_confirm_end_title'),
          noticeText: str('lv_confirm_end_body'),
          noticeTone: 'danger',
          cancelText: str('cancel'),
          confirmText: str('lv_confirm_end_button'),
          danger: true,
          busy: this.endingLive,
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => {
            this.closeSheet();
            this.endLiveForEveryone();
          }
        });
      } else if (this.activeSheetKind === 'leave') {
        LiveConfirmSheetBody({
          dark: this.isDark,
          title: str('lv_leave_title'),
          noticeText: str('lv_leave_body'),
          noticeTone: 'info',
          cancelText: str('cancel'),
          confirmText: str('lv_leave_short'),
          danger: true,
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => {
            this.closeSheet();
            this.leaveNow();
          }
        });
      } else {
        // 'more' | 'manage'
        Column({ space: 10 }) {
          LiveSheetHeader({
            dark: this.isDark,
            title: this.activeSheetKind === 'manage'
              ? str('lv_manage_sheet_title') : str('lv_more_actions'),
            onClose: (): void => { this.closeSheet(); }
          });
          if (this.canManageLive) {
            this.sheetActionRow(
              'sys.symbol.slider_horizontal_2',
              str('lv_room_settings_title'),
              str('lv_room_settings_sub'),
              false,
              (): void => { this.activeSheetKind = 'roomSettings'; }
            );
          }
          this.sheetActionRow(
            'sys.symbol.link',
            str('lv_copy_invite_link'),
            '',
            false,
            (): void => {
              this.closeSheet();
              this.copyLiveInviteLink();
            }
          );
          if (systemPipManager.isSupported() && this.activeSheetKind === 'more') {
            this.sheetActionRow(
              'sys.symbol.plus_square_on_square',
              str('pip_system_window'),
              '',
              false,
              (): void => {
                this.closeSheet();
                this.minimizeToPip();
              }
            );
          }
          this.sheetActionRow(
            'sys.symbol.arrow_right',
            str('lv_leave_only'),
            str('lv_leave_only_sub'),
            false,
            (): void => {
              this.closeSheet();
              this.leaveNow();
            }
          );
          if (this.canManageLive) {
            this.sheetActionRow(
              'sys.symbol.stop_circle',
              str('lv_end_for_everyone'),
              str('lv_end_for_everyone_sub'),
              true,
              (): void => { this.activeSheetKind = 'confirmEnd'; }
            );
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 8, bottom: 26 });
      }
    }
    .width('100%')
    .backgroundColor(lvSheetBg(this.isDark));
  }

  build() {
    Stack() {
      if (this.isFullscreen) {
        this.fullscreenVideo();
      } else {
        Column() {
          this.header();
          Scroll() {
            Column({ space: 8 }) {
              Column() {
                this.mediaStage();
              }
              .width('100%')
              .opacity(this.videoAreaOpacity);
              if (this.participants.length > 0) {
                Row() {
                  Text(str('lv_participants_live', this.participants.length))
                    .fontSize(12.5).fontWeight(FontWeight.Medium)
                    .fontColor(lvTextSecondary(this.isDark));
                }
                .width('100%')
                .padding({ left: 18, right: 18, top: 6, bottom: 2 });

                List({ space: PARTICIPANT_ROW_GAP }) {
                  LazyForEach(this.participantsData, (participant: GroupCallParticipantInfo) => {
                    ListItem() {
                      ParticipantRowView({
                        dark: this.isDark,
                        participantKey: participant.key,
                        displayName: participant.isCurrentUser ? str('lv_participant_you', participant.name) : participant.name,
                        initials: participant.initials,
                        avatarPath: participant.avatarPath ?? '',
                        colorSeed: participant.colorSeed,
                        isSpeaking: participant.isSpeaking,
                        isMuted: participant.isMuted,
                        isCurrentUser: participant.isCurrentUser,
                        canManage: this.canManageLive,
                        onToggleMuted: (key: string): void => { this.toggleParticipantMutedByKey(key); }
                      });
                    }
                  }, (participant: GroupCallParticipantInfo, index: number): string =>
                    guardKey(this.participantsData.keyTableId, index, participantRowKey(participant)))
                }
                .width('100%').height(this.participantListHeight())
                .cachedCount(4).scrollBar(BarState.Off).edgeEffect(EdgeEffect.None)
                .nestedScroll({
                  scrollForward: NestedScrollMode.PARENT_FIRST,
                  scrollBackward: NestedScrollMode.SELF_FIRST
                });
              }
            }
            .width('100%').padding({ top: 4, bottom: 8 });
          }
          .align(Alignment.Top)
          .width('100%').layoutWeight(1).scrollBar(BarState.Off)
          .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
            const height: number = Number(size.height);
            if (height > 0 && Math.abs(height - this.participantViewportHeight) >= 1) {
              this.participantViewportHeight = height;
            }
          });
          if (this.shouldShowInteractionSection()) {
            this.interactionDock();
          }
          this.controls();
        }
        .width('100%').height('100%');
      }
      if (this.interactionDrawerOpen && !this.isFullscreen) {
        this.interactionDrawer();
      }
      if (this.fullscreenTransitioning && !this.isFullscreen) {
        Column({ space: 10 }) {
          LoadingProgress().width(30).height(30).color(Color.White);
          Text(this.fullscreenTransitionLabel)
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White);
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center)
        .backgroundColor('#B8000000')
        .transition(TransitionEffect.OPACITY.animation({
          duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
        }));
      }
    }
    .width('100%').height('100%')
    .backgroundColor(this.isFullscreen ? Color.Black : lvPageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .padding({
      top: this.isFullscreen ? 0 : this.topSafe,
      bottom: this.isFullscreen ? 0 : this.bottomSafe
    })
    .bindSheet($$this.activeSheetOpen, this.activeSheetBuilder(), {
      detents: [SheetSize.FIT_CONTENT, SheetSize.MEDIUM],
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      backgroundColor: lvSheetBg(this.isDark),
      dragBar: true,
      showClose: false,
      onDisappear: (): void => {
        this.activeSheetKind = '';
        this.muteTarget = null;
      }
    });
  }
}

@Reusable
@Component
struct ParticipantRowView {
  @Prop dark: boolean = false;
  @Prop participantKey: string = '';
  @Prop displayName: string = '';
  @Prop initials: string = '';
  @Prop avatarPath: string = '';
  @Prop colorSeed: number = 0;
  @Prop isSpeaking: boolean = false;
  @Prop isMuted: boolean = false;
  @Prop isCurrentUser: boolean = false;
  @Prop canManage: boolean = false;
  onToggleMuted: (key: string) => void = (_key: string): void => {};

  build() {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        AvatarView({
          avatarPath: this.avatarPath,
          animPath: '',
          animationPaused: true,
          initials: this.initials !== '' ? this.initials : avatarInitialOf(this.displayName || '?'),
          colorSeed: this.colorSeed,
          avatarSize: 38
        });
      }
      .padding(2)
      .borderRadius(14)
      .border({
        width: this.isSpeaking ? 2 : 0,
        color: this.isSpeaking ? lvAccent(this.dark) : Color.Transparent
      });

      Column({ space: 2 }) {
        Text(this.displayName)
          .fontSize(15).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.dark))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.isSpeaking ? $r('app.string.lv_speaking') :
          (this.isMuted
            ? (this.canManage && !this.isCurrentUser
              ? $r('app.string.lv_mic_off_tap_allow') : $r('app.string.lfw_mic_off'))
            : (this.canManage && !this.isCurrentUser
              ? $r('app.string.lv_can_speak_tap_mute') : $r('app.string.lv_listening'))))
          .fontSize(12)
          .fontColor(this.isSpeaking ? lvAccent(this.dark) : lvTextSecondary(this.dark))
          .maxLines(1);
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start);

      Stack({ alignContent: Alignment.Center }) {
        if (this.isSpeaking) {
          LiveSpeakingWave({
            barColor: lvAccent(this.isDarkSafe()),
            waveHeight: 16,
            barWidth: 2.5,
            barGap: 2,
            speaking: true
          });
        } else if (this.isMuted) {
          SymbolGlyph($r('sys.symbol.mic_slash_fill'))
            .fontSize(18)
            .fontColor([lvTextSecondary(this.dark)]);
        } else {
          SymbolGlyph($r('sys.symbol.mic_fill'))
            .fontSize(18)
            .fontColor([lvAccent(this.dark)]);
        }
      }
      .width(36).height(36)
      .backgroundColor(this.canManage && !this.isCurrentUser ? lvSurfaceBg(this.dark) : Color.Transparent)
      .borderRadius(18)
      .onClick((): void => { this.onToggleMuted(this.participantKey); });
    }
    .width('100%').height(PARTICIPANT_ROW_HEIGHT)
    .padding({ left: 16, right: 16 })
    .border({ width: { bottom: 0.5 }, color: lvHairline(this.dark) })
    .backgroundColor(this.isSpeaking ? lvAccentWash(this.dark) : lvPageBg(this.dark));
  }

  private isDarkSafe(): boolean {
    return this.dark;
  }
}
