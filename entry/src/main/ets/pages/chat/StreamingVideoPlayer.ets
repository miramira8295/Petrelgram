import { VideoPlaybackControls, VideoPlaybackSnapshot } from '../../util/floatingVideoRuntime';
import { setScreenAwakeFor } from './LiveViewerUi';
import { videoAwakeOwner } from '../../util/screenAwake';
import { PiPWindow } from '@kit.ArkUI';
import { systemPipManager, VideoSurfaceNodeController } from '../../services/SystemPipManager';
import { shouldKeepVideoPlayingInBackground } from '../../util/systemPipPolicy';
import {
  IjkMediaPlayer,
  OnBufferingUpdateListener,
  OnCompletionListener,
  OnErrorListener,
  OnInfoListener,
  OnPreparedListener,
  OnSeekCompleteListener,
  OnVideoSizeChangedListener,
  VideoCodecMode
} from '@ohos/ijkplayer';
import {
  MATERIAL_EPOCH, overlayBackdropBlur, overlayGlassFill
} from '../../util/overlayMaterial';
import { shouldShowPlayerStatus } from '../../util/playerStatusGate';
import {
  AUTO_RETRY_DELAYS_MS, CONTROL_ACCENT, CONTROL_BAR_BG, CONTROL_TEXT_SOFT,
  CONTROL_TRACK, CONTROL_TRACK_SOFT, CONTROL_TRACK_SOFT_FILL, DEFAULT_SPEED_IDX,
  HEADSET_DEVICE_TYPES, HOLD_SPEED_TICK_MS, LONG_PRESS_SEEK_MS, SEEK_BAR_HEIGHT_VP, SEEK_THUMB_DIAMETER_VP,
  SEEK_THUMB_RADIUS_VP, SEEK_TRACK_HEIGHT_VP, holdSpeedAt, holdSpeedCap, holdSpeedMuted,
  QUICK_SEEK_MS, SPEEDS,
  SPEED_LABELS, STATUS_DELAY_MS,
  formatMs, formatSpeed, nextSeekFeedbackMs, playerControlBarBottomMarginVp, playerControlBarHorizontalMarginVp,
  seekBarInsetVp, seekProgressRatio, seekThumbLeftVp
} from '../../util/playerChrome';
import { HoldRewindState } from '../../util/holdRewind';
import { chatAnimationSuspended, subscribeChatAnimationGate } from '../../util/chatAnimationGate';
import { VideoProgressClock } from '../../util/videoProgressClock';
import { materialModifier } from '../../util/materialModifier';
import {
  FOCUS_PAUSE, FOCUS_RESUME, FOCUS_STOP, acquireAudioFocus
} from '../../services/audioFocus';
import { audio } from '@kit.AudioKit';
import { getTdClient, getUiAbilityContext } from '../../tdkit/Globals';
import { mediaPlaybackKeepAlive } from '../../services/MediaPlaybackKeepAlive';
import { KEY_HOLD_SPEED_LIMIT, KEY_BG_PLAY_VIDEO, KEY_CURRENT_NETWORK_TYPE } from '../../store/AppSettings';
import { VideoRangeServer } from '../../services/VideoRangeServer';
import { VideoTdSource } from '../../services/VideoTdSource';
import { VideoStreamSession } from '../../services/VideoStreamSession';
import { beginVideoStreaming, endVideoStreaming } from '../../services/BackgroundCache';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logE, logI, logW } from '../../util/log';
import { VideoGestureLayer } from './VideoGestureLayer';
import { VideoStatsSnapshot, emptyVideoStats } from '../../util/videoStats';
import { streamReadAheadBytes } from '../../util/streamReadAhead';
import { networkIsMetered } from '../../util/videoVariants';
import { enqueueNativeReleaseSync } from '../../util/videoRelease';



// ijk 的 info 码：视频旋转角已知/改变，extra 就是角度。
const MEDIA_INFO_VIDEO_ROTATION_CHANGED: number = 10001;


let nextPlayerInstanceId: number = 1;

// 边下边播的数据通路（2026-10-10）。true = 播放器原生层直读 TDLib 的文件（VideoTdSource，
// 需要自编的 ijkplayer 2.0.13-pg.1+）；false = 原来的本机 HTTP（VideoRangeServer）。一键回退开关。
const STREAM_VIA_TD_SOURCE: boolean = true;
// 全屏播放器的 ijk 数据包队列上限（max-buffer-size）。
const FULLSCREEN_PACKET_QUEUE_BYTES: number = 64 * 1024 * 1024;
// ijk 的 FFP_PROPV_DECODER_AVCODEC / FFP_PROPV_DECODER_MEDIACODEC（ff_ffmsg.h）。
const VIDEO_DECODER_SOFTWARE: number = 1;
const VIDEO_DECODER_HARDWARE: number = 2;
// ijk 在这个倍速及以上只解关键帧（与 fork 的 KEY_ONLY_PLAYBACK_RATE 对应，那边取 3.9）。
const HOLD_KEY_ONLY_SPEED: number = 4;
// 华为视频风格：全屏播放且无交互时，控制栏自动隐藏的等待时长。
const CONTROLS_AUTO_HIDE_MS: number = 3500;

@Component
export struct StreamingVideoPlayer {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @Prop fileId: number;
  @Prop fileSize: number;
  @Prop mimeType: string = '';
  @Prop videoWidth: number = 0;
  @Prop videoHeight: number = 0;
  @Prop localPath: string = '';
  @Prop posterPath: string = '';
  @Prop @Watch('onControlsChanged') showControls: boolean = true;
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @Prop @Watch('onLandscapeChanged') landscape: boolean = false;
  // Embed mode: mounted directly in a chat bubble instead of the fullscreen
  // viewer. No control bar / gestures / speed / rotate — just poster +
  // surface + buffering hint. See build() and onPlayingChanged() below.
  @Prop embedded: boolean = false;
  @Prop loopPlayback: boolean = false;
  @StorageProp('appIsForeground') @Watch('onAppForegroundChanged')
  private appIsForeground: boolean = true;
  // 音频焦点：拿着的时候别的应用/来电开始发声，系统会通知我们让位。
  // 释放函数在停止播放时调用（幂等）。
  private releaseAudioFocus: (() => void) | null = null;
  // 是**被系统打断**才暂停的。打断结束时只恢复这一种暂停——用户自己按的
  // 暂停不能因为别人打完电话就自己动起来。
  private pausedByFocusLoss: boolean = false;
  // 滚动闸（util/chatAnimationGate）：内嵌播放位在滑动期间暂停，停稳再接着放。
  // 和贴纸/GIF 同一道闸，所以"滚动就停、稳定就恢复"的时机天然一致。
  private gateSuspended: boolean = false;
  // 是「因为闸关着才没在播」——开闸后只恢复这一类，用户自己按的暂停不动。
  private resumeAfterGate: boolean = false;
  private unsubGate: (() => void) | null = null;
  @Watch('onMutedChanged') @Prop muted: boolean = false;
  @Prop startPositionMs: number = 0;
  @Prop startSpeedIndex: number = DEFAULT_SPEED_IDX;
  @Prop startPaused: boolean = false;
  @Prop compactMode: boolean = false;
  @Prop appOnly: boolean = false;
  @Prop autoEnterPipOnPrepared: boolean = false;
  onPlaybackControls: (controls: VideoPlaybackControls | null) => void = (): void => {};
  onPipStateChanged: (active: boolean, restored: boolean) => void =
    (_active: boolean, _restored: boolean): void => {};
  onPipDismissed: () => void = (): void => {};
  onAutoPipFailed: () => void = (): void => {};
  // ── 实况照片模式 ──────────────────────────────────────────────────────
  // 查看器把 PG 发的实况（见 util/livePhoto）渲染成 iOS 那样：进来自动播一遍，
  // 左下角一枚「实况」胶囊可以随时暂停/重播。标准控制栏那时是关掉的，所以需要
  // 这条外部通道。
  //
  // 用**计数**而不是布尔：「想暂停」这个意图和播放器的实际状态会因为音频焦点
  // 被抢、切后台自动暂停而不同步，布尔会两边打架（外部还写着 false，内部其实
  // 已经停了，再拨就没反应）。计数是命令语义——值一变就切换一次，不关心当前状态。
  @Prop @Watch('onLiveToggleRequested') liveToggleSeq: number = 0;
  // 实况的三处差别（不自动播、不弹中央重播胶囊、不吃双击快进）由这**一个**开关
  // 统一表达。原来它们全靠 showControls=false 间接兜着，副作用会外溢——中央那枚
  // 重播胶囊和双击 ±15s 就是这么漏出来的，见 build() 与 tapZone()。
  @Prop liveMode: boolean = false;
  // 正在「静音预热出真首帧」。
  //
  // 【为什么不能简单地不 start】不 start，ijk 就不解码，也就不会报 what===3，
  // videoVisible 永远为 false——屏幕上停着的是 TDLib 那张几百像素宽的缩略图
  // （poster），全屏下又糊又发暗，那不叫「静态照片」。所以照常起播，只是先把
  // 音量压到 0，等第一帧真的进了 Surface 再就地暂停。首帧直接来自解码器，
  // 原分辨率、零异步、不落任何临时文件。
  private primingFirstFrame: boolean = false;
  // 用户在「还没就绪 / 正在预热」期间点过播放键。那两段窗口里 togglePlay 不能
  // 直接动播放器（会和 onPrepared / finishPriming 抢），只记意图、到点补执行。
  // 不记的话点了毫无反应——旧行为下不明显（反正会自动播），新行为下会被当成 bug。
  private pendingPlayRequest: boolean = false;
  // 播放状态回报，让胶囊的图标跟真实状态一致。播完时 onCompletion 会把
  // isPlaying 置 false，因此"播完自动翻回可重播"也走这一条，不用另接。
  onPlayStateChanged: (playing: boolean) => void = (): void => {};
  // 起播后报一次实际用的视频解码器：true = 系统硬解（*_ohcodec），false = FFmpeg 软解。
  // 查看器顶栏的「硬解 / 软解」标签用它（需要自编 ijkplayer 2.0.13-pg.2+ 才有值）。
  onDecoderKnown: (hardware: boolean) => void = (_hardware: boolean): void => {};
  // 「详细统计信息」面板的数据来源：起播后交出一个随取随算的函数，释放时交 null。
  onStatsSource: (source: (() => VideoStatsSnapshot) | null) => void =
    (_source: (() => VideoStatsSnapshot) | null): void => {};

  private onLiveToggleRequested(): void {
    // 初值 0 不算一次请求：@Watch 不在初始赋值时触发，但组件复用/重建时可能
    // 带着非 0 的初值进来，这里挡一道。
    if (this.liveToggleSeq > 0) {
      this.togglePlay();
    }
  }
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('cutoutLeftSafeWidth') private cutoutLeftSafe: number = 0;
  @StorageProp('cutoutRightSafeWidth') private cutoutRightSafe: number = 0;
  onBackgroundTap: () => void = (): void => {};
  onSwipeNext: () => void = (): void => {};
  onSwipePrev: () => void = (): void => {};
  onOrientationChange: (landscape: boolean) => void =
    (_landscape: boolean): void => {};
  onPositionChanged: (positionMs: number) => void =
    (_positionMs: number): void => {};
  onEnded: () => void = (): void => {};
  // 内嵌模式专用：播放失败。内嵌模式没有重试按钮（见 build()），失败的那一条
  // 必须把播放位让出去，否则它会一直占着位子谁也播不了。
  onFailed: () => void = (): void => {};
  private player: IjkMediaPlayer | null = null;
  private session: VideoStreamSession | null = null;
  private streamingFileId: number = 0;
  private rangeServer: VideoRangeServer | null = null;
  private tdSource: VideoTdSource | null = null;
  private pendingRelease: Promise<void> = Promise.resolve();
  private playbackGeneration: number = 0;
  private progressUnsub: (() => void) | null = null;
  private routingManager: audio.AudioRoutingManager | null = null;
  private deviceChangeCb: ((change: audio.DeviceChangeAction) => void) | null = null;
  private progressClock: VideoProgressClock = new VideoProgressClock((): void => { this.refreshProgress(); });
  private progressSeekUntil: number = 0;
  private seekFeedbackTimer: number = -1;
  private speedFeedbackTimer: number = -1;
  private autoHideTimer: number = -1;
  private retryTimer: number = -1;
  // 出错后已自动重试的次数。进会话第一次点播放大概率失败、手动"刷新"就好
  // （issue #127）——多半是文件刚开始下载 ijk 就去开的竞态。这种一次性的失败
  // 不该让用户去点刷新：按递增退避自动重来几次，都不行再报错。
  private autoRetries: number = 0;
  private firstFrameTimer: number = -1;
  private surfaceContext: object | null = null;
  private boundSurfaceId: string = '';
  private surfaceNodeController: VideoSurfaceNodeController | null = null;
  @State pipActive: boolean = false;
  private autoPipTriggered: boolean = false;
  private active: boolean = true;
  private readonly playerInstanceId: number = nextPlayerInstanceId++;
  @State status: string = str('player_buffering_dots');
  // status 有内容 ≠ 立刻显示：起播前要先过 STATUS_DELAY_MS 那道门。
  @State statusVisible: boolean = false;
  private statusDelayTimer: number = -1;
  @State hasError: boolean = false;
  @State errorDetail: string = '';
  @State isPrepared: boolean = false;
  @State videoVisible: boolean = false;
  @State bufferedPercent: number = 0;
  // Live download throughput (bytes/sec) shown in the control bar; 0 hides it
  // (fully downloaded or stalled). Sampled from the buffered-byte deltas.
  @State downloadSpeed: number = 0;
  private lastBufferedBytes: number = 0;
  private lastSpeedSampleMs: number = 0;
  @State @Watch('onPlayingChanged') isPlaying: boolean = false;
  // 本实例在 util/screenAwake 里的名字。按实例取：全屏查看器从气泡接管播放的
  // 那一瞬间两个播放器同时活着，共用一个名字会让先退场的把后接手的一起放掉。
  private awakeOwner: string = videoAwakeOwner();
  @State currentTimeMs: number = 0;
  @State durationMs: number = 0;
  @State dragging: boolean = false;
  @State dragValueMs: number = 0;
  @State private seekBarWidth: number = 0;
  @State speedIdx: number = DEFAULT_SPEED_IDX;
  @State isCompleted: boolean = false;
  @State decodedAspectRatio: number = 0;
  // 容器里的旋转角（0/90/180/270）。竖着拍的视频在文件里是横的 1920x1440，
  // 真正的显示方向写在 display matrix 里；ijk 通过 info 10001 把它报上来。
  // 不读它就会按 1920x1440 排版，画面横躺（用户实测「播放还是横向的」）。
  @State videoRotationDeg: number = 0;
  @State viewportWidth: number = 1;
  @State viewportHeight: number = 1;
  @State seekFeedbackSide: number = 0; // -1 = rewind, 1 = forward
  // 角标上显示的量（毫秒，正数）。同一侧连着跳会累加，见 nextSeekFeedbackMs。
  @State seekFeedbackMs: number = 0;
  @State seekFeedbackVisible: boolean = false;
  @State speedFeedbackVisible: boolean = false;
  @State speedFeedbackText: string = '';
  private gestureSeekActive: boolean = false;
  private gestureSeekStartMs: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.autoPipTriggered = false;
    this.speedIdx = this.startSpeedIndex >= 0 && this.startSpeedIndex < SPEEDS.length
      ? this.startSpeedIndex : DEFAULT_SPEED_IDX;
    this.onPlaybackControls({
      snapshot: (): VideoPlaybackSnapshot | null => {
        if (!this.active || !this.isPrepared || this.player === null || this.hasError) { return null; }
        return { positionMs: Math.max(0, this.progressSeekUntil > Date.now()
          ? this.currentTimeMs : this.player.getCurrentPosition()),
          speedIndex: this.speedIdx, playing: this.isPlaying };
      },
      stop: (): void => { this.deactivate(); },
      toggle: (): void => { this.togglePlay(); },
      enterSystemPip: (): Promise<boolean> => this.enterSystemPip()
    });
    if (!this.embedded) {
      this.surfaceNodeController = new VideoSurfaceNodeController(
        this.componentId(),
        (sid: string): void => {
          this.onSurfaceNodeReady(sid);
        },
        (w: number, h: number): void => {
          this.player?.setSurfaceSize(w, h);
        }
      );
    }
    this.armStatusDelay();
    if (this.embedded) {
      // 订阅时立刻回调一次当前值：滑动中途挂载的行不能默认"门是开的"。
      this.unsubGate = subscribeChatAnimationGate((suspended: boolean): void => {
        this.onGateChanged(suspended);
      }, (): boolean => this.active);
    }
    if (this.embedded && this.surfaceContext !== null && this.player === null) {
      this.retryTimer = setTimeout((): void => {
        this.retryTimer = -1;
        if (this.active && this.surfaceContext !== null) {
          this.initPlayer(this.surfaceContext);
        }
      }, 0);
    }
  }

  aboutToDisappear(): void {
    this.deactivate();
    this.surfaceNodeController?.dispose();
    this.surfaceNodeController = null;
    this.boundSurfaceId = '';
  }

  aboutToRecycle(): void {
    this.deactivate();
  }

  aboutToReuse(_params: Record<string, Object>): void {
    this.release();
    this.autoRetries = 0;
    this.autoPipTriggered = false;
    this.resetReusedUi();
    this.active = true;
    if (this.embedded && this.surfaceContext !== null) {
      this.retryTimer = setTimeout((): void => {
        this.retryTimer = -1;
        if (this.active && this.surfaceContext !== null) {
          this.initPlayer(this.surfaceContext);
        }
      }, 0);
    } else if (!this.embedded && this.boundSurfaceId !== '') {
      this.retryTimer = setTimeout((): void => {
        this.retryTimer = -1;
        if (this.active && this.boundSurfaceId !== '') {
          this.initPlayer(null, this.boundSurfaceId);
        }
      }, 0);
    }
  }

  // 屏幕别熄：跟着**播放状态**走（用户 2026-09-22：「播放视频的时候能不能暂时
  // 不熄屏，不播放视频的时候正常熄屏」）。
  //
  // 三个条件缺一不可：
  //   · isPlaying —— 暂停 / 播完 / 出错都要放掉，这就是"跟着播放状态"的意思；
  //   · !embedded —— 列表里的播放位是静音预览，划过一条视频气泡不该把屏幕钉亮；
  //   · appIsForeground —— 后台播放（KEY_BG_PLAY_VIDEO）本来就是关着屏幕听声音，
  //     那时钉亮屏幕和它的目的正好相反。
  //
  // 真正推给窗口的值由 util/screenAwake 仲裁：直播观看页/悬浮窗可能同时持有
  // 同一个窗口开关，各调各的会互相掐。
  private syncScreenAwake(): void {
    this.syncSystemPip();
    const context = getUiAbilityContext();
    if (context === null) {
      return;
    }
    setScreenAwakeFor(context, this.awakeOwner,
      this.isPlaying && !this.embedded && this.appIsForeground);
  }

  private pipOwnerId(): string {
    return `video_${this.playerInstanceId}`;
  }

  private onSurfaceNodeReady(surfaceId: string): void {
    if (surfaceId === '') {
      return;
    }
    this.boundSurfaceId = surfaceId;
    if (this.player !== null) {
      this.player.setSurfaceId(this.componentId(), surfaceId);
      return;
    }
    if (this.active) {
      logW(`[VideoSurface] created engine=ijk-surfaceId sid=${surfaceId} viewport=${Math.round(this.viewportWidth)}x` +
        `${Math.round(this.viewportHeight)} embedded=${this.embedded}`);
      this.initPlayer(null, surfaceId);
    }
  }

  private maybeAutoEnterSystemPip(): void {
    if (!this.autoEnterPipOnPrepared || this.autoPipTriggered || this.embedded) {
      return;
    }
    this.autoPipTriggered = true;
    this.enterSystemPip().then((started: boolean): void => {
      if (!started && this.active) {
        this.onAutoPipFailed();
      }
    }).catch((): void => {
      if (this.active) {
        this.onAutoPipFailed();
      }
    });
  }

  private async enterSystemPip(): Promise<boolean> {
    if (this.embedded || this.surfaceNodeController === null) {
      return false;
    }
    this.syncSystemPip();
    return systemPipManager.startManual(this.pipOwnerId());
  }

  private syncSystemPip(): void {
    const ownerId: string = this.pipOwnerId();
    if (this.embedded || !this.active || this.player === null || !this.isPrepared ||
      this.hasError || this.surfaceNodeController === null) {
      systemPipManager.unregister(ownerId);
      return;
    }
    const aspect: number = this.displayAspectRatio();
    const contentWidth: number = aspect >= 1 ? 1280 : Math.max(360, Math.round(720 * aspect));
    const contentHeight: number = aspect >= 1 ? Math.max(360, Math.round(1280 / aspect)) : 720;
    systemPipManager.registerOrUpdate({
      ownerId,
      kind: 'video',
      templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
      controlGroups: [PiPWindow.VideoPlayControlGroup.FAST_FORWARD_BACKWARD],
      contentWidth,
      contentHeight,
      sharedNodeController: this.surfaceNodeController,
      autoStartEnabled: this.isPlaying && !this.liveMode,
      initialControlStatuses: [
        {
          controlType: PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
          status: this.isPlaying ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE
        }
      ],
      onPipActiveChanged: (active: boolean, restored: boolean): void => {
        this.pipActive = active;
        if (active && this.isPlaying && !this.embedded && this.keepAliveToken === null) {
          const ctx = getUiAbilityContext();
          if (ctx !== null) {
            this.keepAliveToken = mediaPlaybackKeepAlive.acquire(ctx, 'video');
          }
        } else if (!active && !this.isPlaying) {
          this.releaseKeepAlive();
        }
        this.onPipStateChanged(active, restored);
      },
      onPipSizeChanged: (w: number, h: number): void => {
        this.player?.setSurfaceSize(w, h);
      },
      onPipDismissed: (): void => {
        if (this.isPlaying && this.player !== null) {
          this.player.pause();
          this.isPlaying = false;
        }
        this.onPipDismissed();
      },
      onControlEvent: (event: PiPWindow.ControlEventParam): void => {
        if (event.controlType === PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE) {
          this.togglePlay();
        } else if (event.controlType === PiPWindow.PiPControlType.FAST_FORWARD) {
          this.seekBy(QUICK_SEEK_MS);
        } else if (event.controlType === PiPWindow.PiPControlType.FAST_BACKWARD) {
          this.seekBy(-QUICK_SEEK_MS);
        }
      }
    });
  }

  // 自己持有的后台播放保活令牌：内嵌实例从不申请，退出时也就不会误撤别人的。
  private keepAliveToken: string | null = null;

  private releaseKeepAlive(): void {
    if (this.keepAliveToken === null) {
      return;
    }
    mediaPlaybackKeepAlive.release(this.keepAliveToken);
    this.keepAliveToken = null;
  }

  private deactivate(): void {
    if (!this.active) { return; }
    if (this.unsubGate !== null) {
      this.unsubGate();
      this.unsubGate = null;
    }
    this.onPlaybackControls(null);
    this.stopHold(false);
    this.active = false;
    this.isPlaying = false;
    this.syncScreenAwake();
    this.syncAudioFocus();
    this.releaseKeepAlive();
    this.release();
  }

  // 重新上膛「延迟出现」的门：先藏起来，STATUS_DELAY_MS 之后仍未就绪才显示。
  // 每次起播/换届都要调一次——不调的话上一条视频留下的 statusVisible=true 会
  // 让下一条开局就把卡片画出来，正是这次要消掉的那一闪。
  private armStatusDelay(): void {
    this.statusVisible = false;
    if (this.statusDelayTimer !== -1) {
      clearTimeout(this.statusDelayTimer);
    }
    this.statusDelayTimer = setTimeout((): void => {
      this.statusDelayTimer = -1;
      // 这期间已经就绪 / 出错 / 状态被清掉 / 组件没了，就不必再冒出来。
      if (!this.active || this.status === '' || this.hasError || this.isPrepared) {
        return;
      }
      this.statusVisible = true;
    }, STATUS_DELAY_MS);
  }

  private speedIdleTimer: number = -1;

  private syncViewerDownloadSpeed(speed: number): void {
    if (this.speedIdleTimer !== -1) {
      clearTimeout(this.speedIdleTimer);
      this.speedIdleTimer = -1;
    }
    this.downloadSpeed = speed;
    if (!this.embedded) {
      AppStorage.setOrCreate<number>('viewerVideoDownloadSpeed', speed);
    }
    if (speed > 0 && this.active) {
      this.speedIdleTimer = setTimeout((): void => {
        this.speedIdleTimer = -1;
        this.syncViewerDownloadSpeed(0);
      }, 1500);
    }
  }

  private resetReusedUi(): void {
    this.status = str('player_buffering_dots');
    this.armStatusDelay();
    this.hasError = false;
    this.errorDetail = '';
    this.isPrepared = false;
    this.videoVisible = false;
    this.bufferedPercent = 0;
    this.syncViewerDownloadSpeed(0);
    this.lastBufferedBytes = 0;
    this.lastSpeedSampleMs = 0;
    this.currentTimeMs = 0;
    this.durationMs = 0;
    this.dragging = false;
    this.dragValueMs = 0;
    this.isCompleted = false;
    this.decodedAspectRatio = 0;
    this.videoRotationDeg = 0;
    this.seekFeedbackVisible = false;
    this.speedFeedbackVisible = false;
    this.gestureSeekActive = false;
  }

  // 播放状态变化时同步"视频后台播放"保活。开关关闭时不挂任务，**并且**由
  // onAppForegroundChanged 主动暂停——原来这里只写了不挂任务，指望系统把进程
  // 挂起，但 backgroundGraceTask 会让进程多活几分钟，那几分钟里声音照放。
  // 内嵌模式（列表内播放位）从不申请保活——划走气泡就该正常息屏/挂起，
  // 不能被一段列表预览挡住。
  onPlayingChanged(): void {
    this.syncProgressPolling();
    this.refreshProgress();
    this.onPlayStateChanged(this.isPlaying);
    this.syncScreenAwake();
    this.syncAudioFocus();
    this.syncAutoHideControls();
    if (this.embedded) {
      this.releaseKeepAlive();
      return;
    }
    if (this.isPlaying && (this.pipActive === true || (!this.appOnly && (AppStorage.get<boolean>(KEY_BG_PLAY_VIDEO) ?? false)))) {
      const context = getUiAbilityContext();
      if (context !== null && this.keepAliveToken === null) {
        this.keepAliveToken = mediaPlaybackKeepAlive.acquire(context, 'video');
      }
      return;
    }
    this.releaseKeepAlive();
  }

  private clearAutoHideControls(): void {
    if (this.autoHideTimer !== -1) {
      clearTimeout(this.autoHideTimer);
      this.autoHideTimer = -1;
    }
  }

  private syncAutoHideControls(): void {
    this.clearAutoHideControls();
    if (!this.active || this.embedded || this.liveMode || !this.showControls ||
        !this.isPlaying || this.dragging || this.hasError || this.isCompleted) {
      return;
    }
    this.autoHideTimer = setTimeout((): void => {
      this.autoHideTimer = -1;
      if (this.active && !this.embedded && !this.liveMode && this.showControls &&
          this.isPlaying && !this.dragging && !this.hasError && !this.isCompleted) {
        this.onBackgroundTap();
      }
    }, CONTROLS_AUTO_HIDE_MS);
  }

  // Pause when a headset (wired or Bluetooth) disconnects, per platform convention.
  private setupAudioDeviceListener(): void {
    try {
      const routingManager = audio.getAudioManager().getRoutingManager();
      this.routingManager = routingManager;
      this.deviceChangeCb = (change: audio.DeviceChangeAction): void => {
        if (change.type !== audio.DeviceChangeType.DISCONNECT) {
          return;
        }
        const unpluggedHeadset = change.deviceDescriptors.some(
          (d: audio.AudioDeviceDescriptor) => HEADSET_DEVICE_TYPES.includes(d.deviceType));
        if (unpluggedHeadset && this.isPlaying && this.player !== null) {
          this.stopHold(false);
          this.player.pause();
          this.isPlaying = false;
        }
      };
      routingManager.on('deviceChange', audio.DeviceFlag.OUTPUT_DEVICES_FLAG, this.deviceChangeCb);
    } catch (e) {
      logE(`StreamingVideoPlayer.setupAudioDeviceListener failed: ${e}`);
    }
  }

  private cleanupAudioDeviceListener(): void {
    if (this.routingManager !== null && this.deviceChangeCb !== null) {
      try {
        this.routingManager.off('deviceChange', this.deviceChangeCb);
      } catch (e) {
        logE(`StreamingVideoPlayer.cleanupAudioDeviceListener failed: ${e}`);
      }
    }
    this.routingManager = null;
    this.deviceChangeCb = null;
  }

  private release(): void {
    systemPipManager.unregister(this.pipOwnerId());
    this.pipActive = false;
    this.playbackGeneration++;
    this.stopHold(false);
    this.holdRewind.reset();
    this.clearAutoHideControls();
    this.cleanupAudioDeviceListener();
    this.stopProgressPolling();
    this.progressSeekUntil = 0;
    // 换届/销毁时归零：留着会让下一个实例开局就以为自己在预热窗口里。
    this.primingFirstFrame = false;
    this.pendingPlayRequest = false;
    if (this.seekFeedbackTimer !== -1) {
      clearTimeout(this.seekFeedbackTimer);
      this.seekFeedbackTimer = -1;
    }
    if (this.speedFeedbackTimer !== -1) {
      clearTimeout(this.speedFeedbackTimer);
      this.speedFeedbackTimer = -1;
    }
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    if (this.firstFrameTimer !== -1) {
      clearTimeout(this.firstFrameTimer);
      this.firstFrameTimer = -1;
    }
    if (this.statusDelayTimer !== -1) {
      clearTimeout(this.statusDelayTimer);
      this.statusDelayTimer = -1;
    }
    if (this.progressUnsub !== null) {
      this.progressUnsub();
      this.progressUnsub = null;
    }
    this.syncViewerDownloadSpeed(0);
    const player = this.player;
    const rangeServer = this.rangeServer;
    const tdSource = this.tdSource;
    const session = this.session;
    const streamFileId: number = this.streamingFileId;
    this.player = null;
    this.rangeServer = null;
    this.tdSource = null;
    this.session = null;
    this.streamingFileId = 0;
    if (player !== null) {
      this.onStatsSource(null);
    }
    if (player !== null || rangeServer !== null || tdSource !== null || session !== null) {
      // 必须在 player.release() 之前关闭 tdSource：
      // 1. IjkMediaPlayer.release() 会把 this.ijkplayer_napi 清成 null，若排在 release 之后，
      //    tdStreamClose() 因判空永远不会真正调到 native ijk_td_stream_close，导致 64 个原生流槽位
      //    永久泄漏，第 65 个视频起全部报「视频加载失败，请检查网络后重试」；
      // 2. 原生 TdStream 带独立引用计数（登记表 1 份 + TdAvio 1 份），先 close 只释放槽位并唤醒
      //    正在阻塞等数据的 td_read_packet（立即返回 AVERROR_EXIT），不会悬空解码器引用。
      if (tdSource !== null) {
        try {
          tdSource.close();
        } catch (e) {
          logE(`StreamingVideoPlayer.tdSource.close failed: ${e}`);
        }
      }
      const closeSources: (() => void)[] = [];
      if (rangeServer !== null) { closeSources.push((): void => { rangeServer.close(); }); }
      if (tdSource !== null) { closeSources.push((): void => { tdSource.close(); }); }
      if (session !== null) { closeSources.push((): void => { session.close(); }); }
      if (streamFileId > 0) { closeSources.push((): void => { endVideoStreaming(streamFileId); }); }
      // 2026-11-09：改用**同步** release（插件 releaseAsync 的线程池回调会在实例
      // 销毁之后才执行，IjkMediaPlayer_release() 里对 id_ 的 std::string 拷贝读到
      // 已释放内存 —— 真机栈：memcpy ← IjkMediaPlayer_release+148 ← AsyncWorkCallback）。
      this.pendingRelease = enqueueNativeReleaseSync(
        player === null ? null : (): void => { player.release(); }, closeSources)
        .catch((error: Error): void => {
          logE(`StreamingVideoPlayer.release failed: ${error}`);
        });
    } else if (streamFileId > 0) {
      endVideoStreaming(streamFileId);
    }
    this.isPlaying = false;
  }

  // 应用当前 muted 状态到原生播放器音量。onPrepared（起播）和 onMutedChanged
  // （@Watch，静音开关中途拨动）两处共用，避免两份重复的音量字符串字面量。
  private applyMutedVolume(): void {
    if (this.player === null || !this.isPrepared) {
      return;
    }
    // 按住加速到 16× 以上也静音（holdSpeedMuted），松手恢复。
    const volume: string = this.muted || this.holdMuted ? '0.0' : '1.0';
    this.player.setVolume(volume, volume);
  }

  // muted 中途变化（缓存设置里的「静音播放」开关）时对已挂载的播放器实例
  // 重设音量，不等下一次换届/重新 prepare。播放器可能还没建好（isPrepared
  // 为 false）或者已经 release（this.player 为 null）——两种情况都在
  // applyMutedVolume() 里判空短路，不会在原生层触碰一个未就绪/已释放的实例。
  // 全屏查看器路径 muted 恒为字面量 false，构造后不会再变，这里不会为它
  // 产生任何额外的 setVolume 调用；@Watch 本身也不在初始赋值时触发。
  private onMutedChanged(): void {
    this.applyMutedVolume();
    // 静音的播放不该占着音频焦点（会把别人的音乐掐掉），取消静音时又该重新
    // 拿回来——判据在 syncAudioFocus 里，这里只负责在 muted 变化时过一遍。
    this.syncAudioFocus();
  }

  private async initPlayer(context: object | null, surfaceId: string = ''): Promise<void> {
    const generation: number = this.playbackGeneration;
    await this.pendingRelease;
    if (generation !== this.playbackGeneration) {
      return;
    }
    if (this.embedded ? this.surfaceContext !== context : this.boundSurfaceId !== surfaceId) {
      return;
    }
    if (!this.active || this.player !== null || this.session !== null) {
      return;
    }
    if (this.localPath === '' && this.fileId === 0) {
      this.showError(str('player_video_unavailable'));
      return;
    }
    if (this.localPath === '' && this.fileSize <= 0) {
      this.showError(str('player_no_size'));
      return;
    }
    this.surfaceContext = context;
    this.hasError = false;
    this.errorDetail = '';
    this.isPrepared = false;
    this.videoVisible = false;
    this.status = str('player_preparing');
    this.armStatusDelay();
    this.bufferedPercent = this.localPath !== '' ? 100 : 0;
    this.syncViewerDownloadSpeed(0);
    this.lastBufferedBytes = 0;
    this.lastSpeedSampleMs = 0;
    this.setupAudioDeviceListener();
    let sourceUrl: string = this.localPath;
    let session: VideoStreamSession | null = null;
    try {
      if (sourceUrl === '') {
        session = new VideoStreamSession(getTdClient(), this.fileId, this.fileSize);
        this.session = session;
        this.streamingFileId = this.fileId;
        beginVideoStreaming(this.fileId);
        this.progressUnsub = session.subscribeProgress((_buffered: number, total: number): void => {
          const ranges = session !== null ? session.bufferedRangesFlat() : [];
          let totalDownloaded = 0;
          for (let i = 0; i + 1 < ranges.length; i += 2) {
            totalDownloaded += ranges[i + 1] - ranges[i];
          }
          this.bufferedPercent = total > 0 ? Math.min(100, Math.floor((totalDownloaded / total) * 100)) : 0;
          // Throughput from the total downloaded-byte delta across all ranges (>=400ms
          // apart to smooth out bursty TDLib updates). Fully-downloaded → 0 (hidden).
          const now = Date.now();
          if (total > 0 && totalDownloaded >= total) {
            this.syncViewerDownloadSpeed(0);
          } else if (this.lastSpeedSampleMs === 0) {
            this.lastSpeedSampleMs = now;
            this.lastBufferedBytes = totalDownloaded;
          } else {
            const dtMs = now - this.lastSpeedSampleMs;
            const dBytes = totalDownloaded - this.lastBufferedBytes;
            if (dBytes > 0 && dtMs >= 400) {
              const effectiveDtMs = Math.min(dtMs, 1200);
              this.syncViewerDownloadSpeed((dBytes / effectiveDtMs) * 1000);
              this.lastSpeedSampleMs = now;
              this.lastBufferedBytes = totalDownloaded;
            }
          }
        });
        session.start();
        if (!STREAM_VIA_TD_SOURCE) {
          const rangeServer = new VideoRangeServer(session, this.fileId, this.fileSize, this.mimeType);
          this.rangeServer = rangeServer;
          sourceUrl = await rangeServer.start();
          if (!this.active || this.session !== session) {
            rangeServer.close();
            return;
          }
        }
      }
      const componentId = this.componentId();
      const player = new IjkMediaPlayer(componentId);
      this.player = player;
      if (this.embedded && context !== null) {
        player.setContext(context, componentId);
      } else if (surfaceId !== '') {
        const bound: boolean = player.setSurfaceId(componentId, surfaceId);
        if (!bound) {
          logW(`StreamingVideoPlayer.setSurfaceId returned false sid=${surfaceId}`);
        }
        try {
          const rect = this.surfaceNodeController?.xComponentController.getXComponentSurfaceRect();
          if (rect !== undefined && rect.surfaceWidth > 0 && rect.surfaceHeight > 0) {
            player.setSurfaceSize(Math.round(rect.surfaceWidth), Math.round(rect.surfaceHeight));
          }
        } catch (_) {}
      } else if (context !== null) {
        player.setContext(context, componentId);
      }
      if (session !== null && sourceUrl === '') {
        // 直读：播放器在原生层读 TDLib 的文件，不再经本机 HTTP（见 services/VideoTdSource）。
        // 若原生 tdStream 不可用，自动回退本机 HTTP（VideoRangeServer），避免直接报加载失败。
        const tdSource = new VideoTdSource(player, session, this.fileSize);
        sourceUrl = tdSource.start();
        if (sourceUrl === '') {
          logW('StreamingVideoPlayer: tdfile unavailable, falling back to VideoRangeServer');
          const rangeServer = new VideoRangeServer(session, this.fileId, this.fileSize, this.mimeType);
          this.rangeServer = rangeServer;
          sourceUrl = await rangeServer.start();
          if (!this.active || this.session !== session || generation !== this.playbackGeneration) {
            rangeServer.close();
            return;
          }
        } else {
          this.tdSource = tdSource;
        }
      }
      // SURFACE：把窗口同时交给硬解码器（2026-10-10）。不传时默认 BUFFER，系统硬解只能把帧
      // 拷回 CPU 再由 EGL 画（真机日志：Configure pixel_format=2、没有 SetSurface），零拷贝和
      // HDR 直出都不生效。软解照样经 EGL 画到同一个窗口。代价是 ijk 的录屏/截帧不可用（没用到）。
      player.native_setup(VideoCodecMode.SURFACE);
      player.setRefreshRateAdaptation(!this.embedded);
      player.setVideoVisible(this.active && this.appIsForeground);
      const preparedListener: OnPreparedListener = {
        onPrepared: (): void => {
          if (this.player !== player) {
            return;
          }
          this.autoRetries = 0;
          this.reportDecoder(player);
          this.logStartup('prepared');
          this.applyReadAhead(player);
          this.onStatsSource((): VideoStatsSnapshot => this.collectStats(player));
          this.status = '';
          this.hasError = false;
          this.isPrepared = true;
          // 第二个岔口（#201）：ijk 走到哪一步就不动了。prepared 之后紧接着 start()。
          logW(`[VideoState] prepared engine=ijk embedded=${this.embedded}` +
            ` viewport=${Math.round(this.viewportWidth)}x${Math.round(this.viewportHeight)}`);
          this.durationMs = Math.max(0, player.getDuration());
          this.updateVideoAspect(player.getVideoWidth(), player.getVideoHeight(),
            player.getVideoSarNum(), player.getVideoSarDen());
          player.setSpeed(SPEEDS[this.speedIdx]);
          this.applyMutedVolume();
          if (this.startPositionMs > 0) {
            this.seekPlayerTo(this.startPositionMs);
            this.currentTimeMs = this.startPositionMs;
          }
          this.isCompleted = false;
          if (this.appOnly && !this.appIsForeground) {
            this.pendingPlayRequest = false;
            return;
          }
          // 实况：预热到首帧就停住（见 primingFirstFrame）。用户在 prepare
          // 之前就点过播放键的话不预热，直接照常播。
          if ((this.liveMode || this.startPaused) && !this.pendingPlayRequest) {
            this.primingFirstFrame = true;
            player.setVolume('0.0', '0.0');
            player.start();
            // isPlaying 故意**不**置真：胶囊图标跟着它走，预热期间画面是静止的。
            if (!this.liveMode) {
              this.syncSystemPip();
              this.maybeAutoEnterSystemPip();
            }
            return;
          }
          this.pendingPlayRequest = false;
          if (this.embedded && (this.gateSuspended || chatAnimationSuspended())) {
            // 滑动中：停在首帧，等闸开再放（见 onGateChanged）。
            this.resumeAfterGate = true;
            return;
          }
          player.start();
          this.isPlaying = true;
          this.syncProgressPolling();
          this.syncSystemPip();
          this.maybeAutoEnterSystemPip();
        }
      };
      const completionListener: OnCompletionListener = {
        onCompletion: (): void => {
          if (this.player !== player || this.holdRewind.active) {
            return;
          }
          this.stopHold(false);
          this.isPlaying = false;
          this.currentTimeMs = this.durationMs;
          this.onPositionChanged(this.currentTimeMs);
          if (this.embedded) {
            // No replay affordance in embed mode — the mount point (chat
            // bubble) decides what happens next (fall back to poster, etc).
            this.onEnded();
            return;
          }
          this.isCompleted = true;
          if (this.liveMode && this.player !== null) {
            // 播完回到静态首帧（iOS 的手感）。**暂停态下 seek 会不会立刻把那一帧
            // 刷上屏，文档没写、未上机验证**——不刷的话画面停在最后一帧，与改动前
            // 一致，不是回退。isCompleted 仍然置真：胶囊那一下要走 replay()。
            this.seekPlayerTo(0);
            this.currentTimeMs = 0;
          }
        }
      };
      // bufferedPercent tracks the actual TDLib download (subscribeProgress
      // above), not ijk's playback buffer — ijk reports 100% long before the
      // file is local, which used to make the indicator lie and finish early.
      const bufferingListener: OnBufferingUpdateListener = {
        onBufferingUpdate: (): void => {}
      };
      const infoListener: OnInfoListener = {
        onInfo: (what: number, extra: number): void => {
          if (this.player !== player) { return; }
          if (what === MEDIA_INFO_VIDEO_ROTATION_CHANGED) {
            const deg: number = ((extra % 360) + 360) % 360;
            logI(`[VideoRot] rotation=${deg} decoded=${this.decodedAspectRatio.toFixed(3)}` +
              ` declared=${this.videoWidth}x${this.videoHeight}`);
            if (this.videoRotationDeg !== deg) {
              this.videoRotationDeg = deg;
            }
            return;
          }
          if (what === 701) {
            this.status = str('player_buffering');
            if (!this.embedded) {
              logW('[VideoState] buffering engine=ijk embedded=false');
            }
          } else if (what === 702 || what === 3) {
            this.status = '';
            if (what === 3) {
              if (this.durationMs <= 0) { this.durationMs = Math.max(0, player.getDuration()); }
              // SAR can be delivered after the initial size notification.
              this.updateVideoAspect(player.getVideoWidth(), player.getVideoHeight(),
                player.getVideoSarNum(), player.getVideoSarDen());
              // 渲染开始：之后 80ms 才把 XComponent 显出来。黑屏时有没有这一条是分水岭——
              // 有：画面解出来了、是 surface 没显示；没有：卡在解码/数据之前。
              logW(`[VideoState] rendering-start engine=ijk embedded=${this.embedded}`);
              this.logStartup('first-frame');
            } else if (!this.embedded) {
              logW('[VideoState] buffering-end engine=ijk embedded=false');
            }
            if (what === 3 && this.firstFrameTimer === -1) {
              // IJK's rendering-start event can arrive one compositor frame
              // before the Surface contains the decoded image. Leave the
              // poster in place through that gap.
              this.firstFrameTimer = setTimeout((): void => {
                this.firstFrameTimer = -1;
                if (this.player !== player) {
                  return;
                }
                this.videoVisible = true;
                // 这里是唯一能确认「Surface 里已经有解码图」的时刻——那 80ms
                // 本来就是为躲开这一帧空窗加的。实况就停在这一帧上。
                this.finishPriming();
              }, 80);
            }
          }
        }
      };
      const errorListener: OnErrorListener = {
        onError: (what: number, extra: number): void => {
          if (this.player !== player) {
            return;
          }
          this.stopHold(false);
          this.isPlaying = false;
          logE(`StreamingVideoPlayer error: what=${what}, extra=${extra}` +
            ` autoRetries=${this.autoRetries}`);
          if (this.autoRetries < AUTO_RETRY_DELAYS_MS.length && this.active) {
            // 见 autoRetries 的说明。retry() 自己还有 100ms，这里的间隔是在那之上。
            const delay: number = AUTO_RETRY_DELAYS_MS[this.autoRetries];
            this.autoRetries++;
            this.status = str('player_reconnecting');
            if (this.retryTimer !== -1) {
              clearTimeout(this.retryTimer);
            }
            this.retryTimer = setTimeout((): void => {
              this.retryTimer = -1;
              this.retry();
            }, delay);
            return;
          }
          this.showError(str('player_play_failed'));
        }
      };
      const sizeListener: OnVideoSizeChangedListener = {
        onVideoSizeChanged: (width: number, height: number, sarNum: number, sarDen: number): void => {
          if (this.player !== player) { return; }
          this.updateVideoAspect(width, height, sarNum, sarDen);
        }
      };
      const seekListener: OnSeekCompleteListener = {
        onSeekComplete: (): void => {
          if (this.player === player) {
            this.progressSeekUntil = 0;
            this.holdRewind.seekCompleted();
            this.refreshProgress();
          }
        }
      };
      player.setOnSeekCompleteListener(seekListener);
      player.setOnPreparedListener(preparedListener);
      player.setOnCompletionListener(completionListener);
      player.setOnBufferingUpdateListener(bufferingListener);
      player.setOnInfoListener(infoListener);
      player.setOnErrorListener(errorListener);
      player.setOnVideoSizeChangedListener(sizeListener);
      player.setMessageListener();
      player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'start-on-prepared', '0');
      player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'enable-accurate-seek', '1');
      player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'soundtouch', '1');
      // 硬解交给 auto-mediacodec（ijkplayer 2.0.11 起；现用自编的 2.0.13-pg，见 libs/）：按片源的
      // profile/level 问系统硬解码器支不支持（含 HEVC Main10），支持才走硬解、直接
      // 输出到窗口，否则一开始就走软解。原来的 mediacodec-all-videos 是不问能力一律硬解。
      player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'auto-mediacodec', '1');
      // 不开 mediacodec-auto-rotate：这套移植版上它**不生效**（实测 info 10001
      // 报了 rotation=90，出画仍是 1920x1440 横的），而万一哪天生效了，就会和
      // 下面 ArkTS 侧的旋转叠成两次。旋转只在一个地方做。
      player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'timeout', '60000000');
      // 数据包队列（压缩数据，在内存里）：全屏 64MB（默认 15MB，2026-10-10 用户定），
      // 会话小窗保持默认——小窗同时可能有好几个，内存是实打实的。
      if (!this.embedded) {
        player.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'max-buffer-size', `${FULLSCREEN_PACKET_QUEUE_BYTES}`);
      }
      this.startupAt = Date.now();
      if (this.embedded && this.loopPlayback) { player.setLoopCount(true); }
      player.setDataSource(sourceUrl);
      player.prepareAsync();
    } catch (e) {
      if (generation !== this.playbackGeneration) {
        return;
      }
      logE(`StreamingVideoPlayer.init failed: ${e}`);
      this.release();
      this.showError(str('player_load_failed'));
    }
  }

  // 下载提前量按码率与网络定（util/streamReadAhead）。码率 = 文件大小 / 时长，时长要等 prepared。
  private applyReadAhead(player: IjkMediaPlayer): void {
    if (this.session === null) {
      return;
    }
    const metered: boolean = networkIsMetered(AppStorage.get<string>(KEY_CURRENT_NETWORK_TYPE) ?? '');
    const bytes: number = streamReadAheadBytes(this.fileSize, player.getDuration(), metered);
    const effective: number = this.session.setReadAheadBytes(bytes);
    logW(`[VideoStart] read-ahead=${Math.round(effective / 1024 / 1024)}MB req=${Math.round(bytes / 1024 / 1024)}MB metered=${metered}`);
  }

  // 起播耗时（缓冲参数调优的基线，2026-10-10）：从 setDataSource 到 prepared / 首帧。
  private startupAt: number = 0;

  private logStartup(stage: string): void {
    if (this.startupAt <= 0) {
      return;
    }
    const src: string = this.localPath !== '' ? 'local' : (this.tdSource !== null ? 'tdfile' : 'http');
    logW(`[VideoStart] ${stage} ms=${Date.now() - this.startupAt} src=${src} size=${this.fileSize}` +
      ` embedded=${this.embedded}`);
    if (stage === 'first-frame') {
      this.startupAt = 0;
    }
  }

  // 面板每秒取一次。player 换了（重建 / 释放）就只给空壳，免得读到已释放的实例。
  private collectStats(player: IjkMediaPlayer): VideoStatsSnapshot {
    const s: VideoStatsSnapshot = emptyVideoStats();
    s.fileId = this.fileId;
    s.fileSize = this.fileSize;
    s.bufferedPercent = this.bufferedPercent;
    s.downloadBytesPerSec = this.downloadSpeed;
    s.viewportWidth = this.viewportWidth;
    s.viewportHeight = this.viewportHeight;
    s.durationMs = this.durationMs;
    s.positionMs = this.currentTimeMs;
    s.speed = Number(SPEEDS[this.speedIdx]);
    s.source = this.localPath !== '' ? 'local' : (this.tdSource !== null ? 'tdfile' : 'http');
    s.network = AppStorage.get<string>(KEY_CURRENT_NETWORK_TYPE) ?? '';
    if (this.player !== player) {
      return s;
    }
    try {
      s.statsJson = player.getPlaybackStats();
      s.decoderKind = player.getVideoDecoder();
      s.outputFps = player.getVideoOutputFramesPerSecond();
      s.decodeFps = player.getVideoDecodeFramesPerSecond();
      s.dropFrameRate = player.getDropFrameRate();
      s.videoCachedMs = player.getVideoCachedDuration();
      s.audioCachedMs = player.getAudioCachedDuration();
      s.videoCachedBytes = player.getVideoCachedBytes();
      s.audioCachedBytes = player.getAudioCachedBytes();
    } catch (e) {
      logW(`StreamingVideoPlayer.collectStats failed: ${e}`);
    }
    return s;
  }

  // ijk 的 FFP_PROP_INT64_VIDEO_DECODER：1 = FFmpeg 软解，2 = 系统硬解，0 = 不知道（不报）。
  private reportDecoder(player: IjkMediaPlayer): void {
    try {
      const decoder: number = player.getVideoDecoder();
      if (decoder === VIDEO_DECODER_SOFTWARE || decoder === VIDEO_DECODER_HARDWARE) {
        this.onDecoderKnown(decoder === VIDEO_DECODER_HARDWARE);
      }
    } catch (e) {
      logW(`StreamingVideoPlayer.getVideoDecoder failed: ${e}`);
    }
  }

  private showError(detail: string): void {
    this.stopHold(false);
    this.status = '';
    this.hasError = true;
    this.errorDetail = detail;
    this.isPrepared = false;
    this.videoVisible = false;
    this.isPlaying = false;
    if (this.embedded) {
      // 内嵌模式（气泡播放位）：不展示重试 UI，直接把播放位让出去，回落到
      // 封面 + 播放按钮。点开全屏才是这里的重试入口。
      this.onFailed();
    } else if (this.autoEnterPipOnPrepared && !this.autoPipTriggered) {
      this.autoPipTriggered = true;
      this.onAutoPipFailed();
    }
  }

  private retry(): void {
    if (!this.active) {
      return;
    }
    if (this.embedded) {
      if (this.surfaceContext === null) {
        return;
      }
      const context = this.surfaceContext;
      this.release();
      this.hasError = false;
      this.errorDetail = '';
      this.status = str('player_reconnecting');
      this.isCompleted = false;
      this.currentTimeMs = 0;
      this.retryTimer = setTimeout((): void => {
        this.retryTimer = -1;
        if (this.active) {
          this.initPlayer(context);
        }
      }, 100);
      return;
    }
    const sid = this.boundSurfaceId !== '' ? this.boundSurfaceId : (this.surfaceNodeController?.surfaceId() ?? '');
    if (sid === '') {
      return;
    }
    this.boundSurfaceId = sid;
    this.release();
    this.hasError = false;
    this.errorDetail = '';
    this.status = str('player_reconnecting');
    this.isCompleted = false;
    this.currentTimeMs = 0;
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      if (this.active) {
        this.initPlayer(null, sid);
      }
    }, 100);
  }

  // 切后台时按「后台播放视频」这个设置决定停不停。语音/音乐那边早就有对应的
  // pauseForBackground（ChatPage.onAppForegroundChanged 调），视频这边只做了
  // 保活任务那一半：开关开着就挂任务，关着**什么都不做**，注释里的假设是
  // "由系统正常挂起"。
  //
  // 那个假设不成立。EntryAbility.onBackground 会 backgroundGraceTask.begin()
  // 申请 requestSuspendDelay，为了继续收消息让进程多活几分钟——这几分钟里
  // 进程没被挂起，开关关着的视频照样带着声音在放。
  //
  // 回前台不自动续播：和语音那边一致（pauseForBackground 也不自动恢复），
  // 而且用户离开时未必想让它接着放。
  private onAppForegroundChanged(): void {
    this.player?.setVideoVisible(this.active && this.appIsForeground);
    this.syncProgressPolling();
    if (this.appIsForeground) { this.refreshProgress(); }
    if (!this.appIsForeground) {
      if (this.appOnly) { this.pendingPlayRequest = false; this.pausedByFocusLoss = false; }
      const keepPlaying: boolean = shouldKeepVideoPlayingInBackground(
        this.embedded,
        this.appOnly,
        AppStorage.get<boolean>(KEY_BG_PLAY_VIDEO) ?? false,
        this.pipActive
      );
      this.stopHold(keepPlaying);
    }
    this.syncScreenAwake();
    if (this.appIsForeground || !this.isPlaying || this.player === null) {
      return;
    }
    // 内嵌播放位是列表里的静音预览，切后台没有任何理由继续解码；系统画中画期间保持解码。
    if (shouldKeepVideoPlayingInBackground(
      this.embedded,
      this.appOnly,
      AppStorage.get<boolean>(KEY_BG_PLAY_VIDEO) ?? false,
      this.pipActive
    )) {
      return;
    }
    // 不标记 pausedByFocusLoss：这不是音频打断，别让打断恢复的逻辑接管它。
    this.player.pause();
    this.isPlaying = false;
  }

  // 播放期间持有音频焦点，停下就交还。
  //
  // 内嵌模式（列表里的播放位）不申请：那是静音预览，抢焦点会把用户正在听的
  // 音乐掐掉——划过一条视频气泡就静音了别人的播放器，是最难查的那种投诉。
  private syncAudioFocus(): void {
    const wants: boolean = this.isPlaying && !this.embedded && !this.muted;
    if (wants && this.releaseAudioFocus === null) {
      this.releaseAudioFocus = acquireAudioFocus((action: string): void => {
        this.onAudioFocusChanged(action);
      });
      return;
    }
    if (!wants && this.releaseAudioFocus !== null) {
      const release = this.releaseAudioFocus;
      this.releaseAudioFocus = null;
      release();
    }
  }

  private onAudioFocusChanged(action: string): void {
    if (!this.active || this.player === null) {
      return;
    }
    if (action === FOCUS_PAUSE || action === FOCUS_STOP) {
      this.stopHold(false);
      if (this.isPlaying) {
        this.player.pause();
        this.isPlaying = false;
        // STOP 是永久失去焦点，不会再有 resume；标成"被打断"只会让它以后
        // 莫名其妙自己响起来。
        this.pausedByFocusLoss = action === FOCUS_PAUSE;
      }
      return;
    }
    if (action === FOCUS_RESUME && this.pausedByFocusLoss) {
      this.pausedByFocusLoss = false;
      if (!this.isPlaying && this.isPrepared && !this.hasError && !this.isCompleted &&
        (!this.appOnly || this.appIsForeground)) {
        this.player.start();
        this.isPlaying = true;
      }
    }
  }

  // 滚动闸变化。只管内嵌播放位（全屏查看器不受列表滚动影响）。
  private onGateChanged(suspended: boolean): void {
    this.gateSuspended = suspended;
    if (!this.embedded || this.player === null) { return; }
    if (this.isPlaying || suspended) {
      logI(`[VideoGate] suspended=${suspended} playing=${this.isPlaying} prepared=${this.isPrepared}`);
    }
    if (suspended) {
      if (this.isPlaying) {
        this.resumeAfterGate = true;
        this.player.pause();
        this.isPlaying = false;
      }
      return;
    }
    if (!this.resumeAfterGate) { return; }
    this.resumeAfterGate = false;
    if (!this.isPlaying && this.isPrepared && !this.hasError && !this.isCompleted && this.active) {
      this.player.start();
      this.isPlaying = true;
      this.syncProgressPolling();
    }
  }

  // 预热结束：第一帧已经在 Surface 里了，就地停住并把音量还回去。
  private finishPriming(): void {
    if (!this.primingFirstFrame || this.player === null) {
      return;
    }
    this.primingFirstFrame = false;
    if (this.pendingPlayRequest) {
      // 预热期间用户已经点过播放键：别停，接着播就是了。
      this.pendingPlayRequest = false;
      this.applyMutedVolume();
      this.isPlaying = true;
      return;
    }
    this.player.pause();
    this.isPlaying = false;
    // 音量在预热前被压到 0，这里还回去。**不 seek 回 0**：此刻位置本来就在
    // 几十毫秒内，而暂停态下 seek 会不会刷新 Surface 没有文档、也没验过，
    // 平白引入一个不确定的动作不划算。
    this.applyMutedVolume();
  }

  private togglePlay(): void {
    this.stopHold();
    if (this.player === null || this.hasError) {
      return;
    }
    if (!this.isPrepared || this.primingFirstFrame) {
      // 还没就绪、或正在预热。**画面上此刻已经有图**，用户看不出播放器还没准备好，
      // 原来这里直接 return 等于点了没反应。记下意图，到点补执行。
      //
      // **是置位，不是取反。** 取反读起来更像「切换」，但这段窗口里没有任何东西
      // 会因为这一下而变化——胶囊图标跟着 isPlaying 走，而这里不碰它。于是"取消"
      // 这个动作对用户完全不可见：流式的实况 prepareAsync 可以卡上一两秒，
      // 不耐烦连点两下的人得到的是"一下都没算"，还得再点第三下。置位则最坏是
      // 多记一次同样的意图，播起来之后再按停就是了——那一下有反馈。
      this.pendingPlayRequest = true;
      return;
    }
    if (this.isCompleted) {
      this.replay();
      return;
    }
    // 用户自己动过手就不再算"被系统打断"：打断结束时不该覆盖他的选择。
    this.pausedByFocusLoss = false;
    if (this.isPlaying) {
      this.player.pause();
      this.isPlaying = false;
    } else {
      this.player.start();
      this.isPlaying = true;
    }
  }

  private replay(): void {
    if (this.player === null) {
      return;
    }
    this.isCompleted = false;
    this.currentTimeMs = 0;
    this.seekPlayerTo(0);
    this.player.start();
    this.isPlaying = true;
  }

  // Common media-viewer convention: double tap either half to jump exactly
  // 15 seconds. Clamp at the media boundaries and keep the existing
  // play/pause state, so an inspection seek never unexpectedly starts audio.
  private seekBy(deltaMs: number): void {
    this.stopHold();
    this.syncAutoHideControls();
    if (this.player === null || !this.isPrepared || this.durationMs <= 0 || this.hasError) {
      return;
    }
    this.refreshProgress();
    const base = this.dragging ? this.dragValueMs : this.currentTimeMs;
    const target = Math.max(0, Math.min(this.durationMs, base + deltaMs));
    this.dragging = false;
    this.currentTimeMs = target;
    this.seekPlayerTo(target);
    if (target < this.durationMs) {
      this.isCompleted = false;
    }
    this.showSeekFeedback(deltaMs);
  }

  // 角标文案。秒数走 unit_seconds 的复数，外层用带占位符的整句包起来——
  // 拼接式句子过不了 i18n 门禁，也翻不对（同 sessionWaitText 的做法）。
  private seekFeedbackText(side: number): string {
    const seconds: number = Math.max(1, Math.round(this.seekFeedbackMs / 1000));
    const amount: string = plural('unit_seconds', seconds, seconds);
    return side < 0 ? str('player_seek_back', amount) : str('player_seek_forward', amount);
  }

  private showSeekFeedback(deltaMs: number): void {
    const side: number = deltaMs < 0 ? -1 : 1;
    // 累加要在清掉淡出计时器**之前**判：计时器还在 = 角标还亮着。
    this.seekFeedbackMs = nextSeekFeedbackMs(
      this.seekFeedbackVisible, this.seekFeedbackSide, this.seekFeedbackMs, deltaMs);
    if (this.seekFeedbackTimer !== -1) {
      clearTimeout(this.seekFeedbackTimer);
      this.seekFeedbackTimer = -1;
    }
    this.seekFeedbackSide = side;
    this.seekFeedbackVisible = false;
    this.getUIContext().animateTo({ duration: 120, curve: Curve.EaseOut }, () => {
      this.seekFeedbackVisible = true;
    });
    if (!this.holdRewind.active) {
      this.fadeSeekFeedback();
    }
  }

  private fadeSeekFeedback(): void {
    if (this.seekFeedbackTimer !== -1) {
      clearTimeout(this.seekFeedbackTimer);
    }
    this.seekFeedbackTimer = setTimeout((): void => {
      this.seekFeedbackTimer = -1;
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.seekFeedbackVisible = false;
      });
    }, 520);
  }

  private displayedSeekMs(): number {
    if (this.durationMs <= 0) {
      return 0;
    }
    return Math.max(0, Math.min(this.durationMs, this.dragging ? this.dragValueMs : this.currentTimeMs));
  }

  private displayedSeekRatio(): number {
    return seekProgressRatio(this.displayedSeekMs(), this.durationMs);
  }

  private currentSeekInsetVp(): number {
    return seekBarInsetVp(this.seekBarWidth, SEEK_THUMB_RADIUS_VP);
  }

  // Drag the seek bar: track the dragged position live (without fighting the
  // player's own timeUpdate events); commit the seek only once the user
  // releases (End) or taps a new spot (Click).
  private onSeekChange(value: number, mode: SliderChangeMode): void {
    this.stopHold();
    if (this.durationMs <= 0) {
      return;
    }
    const clamped: number = Math.max(0, Math.min(this.durationMs, value));
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.dragging = true;
      this.dragValueMs = clamped;
      this.clearAutoHideControls();
      return;
    }
    this.dragging = false;
    this.currentTimeMs = clamped;
    if (clamped < this.durationMs) {
      this.isCompleted = false;
    }
    if (this.player !== null) {
      this.seekPlayerTo(clamped);
    }
    this.syncAutoHideControls();
  }

  private cycleSpeed(): void {
    this.syncAutoHideControls();
    const nextIdx: number = (this.speedIdx + 1) % SPEEDS.length;
    let applied: boolean = true;
    if (this.player !== null && this.isPrepared) {
      try {
        this.player.setSpeed(SPEEDS[nextIdx]);
        const nativeSpeed: number = this.player.getSpeed();
        logI(`StreamingVideoPlayer speed requested=${SPEEDS[nextIdx]}, native=${nativeSpeed}`);
        applied = nativeSpeed <= 0 || Math.abs(nativeSpeed - Number(SPEEDS[nextIdx])) < 0.08;
      } catch (caught) {
        applied = false;
        logE(`StreamingVideoPlayer.setSpeed failed: ${caught}`);
      }
    }
    // Keep the chosen value even while preparing. onPrepared applies the
    // latest selection, so tapping during an initial buffer is never lost.
    this.speedIdx = nextIdx;
    this.showSpeedFeedback(applied
      ? str('player_speed', SPEED_LABELS[nextIdx])
      : str('player_speed_failed'));
  }

  // 左侧连续快退，右侧逐级加速；双击仍为 ±15 秒。
  private startHold(forward: boolean): void {
    if (this.holdRewind.active || this.holdSpeedActive || this.player === null ||
      !this.active || !this.appIsForeground || !this.isPrepared || this.hasError || this.dragging) {
      return;
    }
    this.clearAutoHideControls();
    if (forward) {
      this.startHoldSpeed();
    } else if (this.durationMs > 0) {
      this.startHoldRewind();
    }
  }

  private stopHold(allowResume: boolean = true): void {
    this.stopHoldRewind(allowResume);
    this.stopHoldSpeed(allowResume);
    this.syncAutoHideControls();
  }

  private holdRewind: HoldRewindState = new HoldRewindState();
  private holdRewindTimer: number = -1;

  // 所有跳转都登记：长按开始前的双击/进度条跳转也需要等完成，避免挤掉原生 seek。
  private seekPlayerTo(positionMs: number): void {
    if (this.player === null) {
      return;
    }
    const now = Date.now();
    if (this.lastSpeedSampleMs > 0 && now - this.lastSpeedSampleMs > 1200) {
      this.lastSpeedSampleMs = now;
    }
    this.holdRewind.seekStarted(now);
    // Don't overwrite an optimistic seek/resume position with the old native
    // position when playback or control visibility changes before completion.
    this.progressSeekUntil = now + 5000;
    this.player.seekTo(`${Math.max(0, Math.floor(positionMs))}`);
    this.onPositionChanged(Math.max(0, Math.floor(positionMs)));
  }

  private startHoldRewind(): void {
    if (this.player === null) {
      return;
    }
    this.refreshProgress();
    this.holdRewind.start(Math.min(this.durationMs, this.currentTimeMs), this.isPlaying);
    // isPlaying 保留用户的播放意图（音频焦点/屏幕常亮也沿用它），原生暂时暂停。
    // ijk 在暂停态 seek 会单步解码画面；松手才恢复向前播放，不冒出零碎声音。
    this.player.pause();
    this.seekFeedbackVisible = false;
    this.holdRewindTimer = setInterval((): void => { this.tickHoldRewind(); }, 100);
    this.tickHoldRewind();
  }

  private tickHoldRewind(): void {
    if (!this.holdRewind.active) {
      return;
    }
    if (this.player === null || !this.active || !this.isPrepared || this.hasError) {
      this.stopHoldRewind(false);
      return;
    }
    const now: number = Date.now();
    if (this.holdRewind.timedOut(now)) {
      logW('StreamingVideoPlayer rewind stopped: seek timeout');
      this.stopHoldRewind(true);
      return;
    }
    const previous: number = this.holdRewind.targetMs;
    const target: number = this.holdRewind.nextTarget(now);
    if (target < 0) {
      return;
    }
    this.currentTimeMs = target;
    this.isCompleted = false;
    this.seekPlayerTo(target);
    this.showSeekFeedback(target - previous);
  }

  private stopHoldRewind(allowResume: boolean): void {
    if (this.holdRewindTimer !== -1) {
      clearInterval(this.holdRewindTimer);
      this.holdRewindTimer = -1;
    }
    const wasActive: boolean = this.holdRewind.active;
    const resume: boolean = this.holdRewind.stop(allowResume);
    if (resume && this.player !== null && this.active && this.isPrepared && !this.hasError) {
      this.player.start();
    }
    if (wasActive) {
      this.fadeSeekFeedback();
    }
  }

  // 只临时改播放器速度，不动 speedIdx——松手回到用户选的那一档。
  // 越按越快（util/playerChrome.holdSpeedAt：2→3→4→6→8）。换档时更新倍速和上方的提示胶囊
  // （速度在变，不提示就不知道现在多快），松手恢复用户选的倍速、胶囊淡出。
  private holdSpeedActive: boolean = false;
  private holdSpeedTimer: number = -1;
  private holdStartedAt: number = 0;
  private holdCurrentSpeed: number = 0;
  private holdMuted: boolean = false;

  private startHoldSpeed(): void {
    if (this.holdSpeedActive || this.player === null || !this.isPrepared) {
      return;
    }
    this.holdSpeedActive = true;
    this.holdStartedAt = Date.now();
    this.holdCurrentSpeed = 0;
    this.tickHoldSpeed();
    this.holdSpeedTimer = setInterval((): void => {
      this.tickHoldSpeed();
    }, HOLD_SPEED_TICK_MS);
  }

  private tickHoldSpeed(): void {
    if (!this.holdSpeedActive) {
      return;
    }
    // 整份在本地（或已全部缓冲）才放开到 32×；边下边播封顶 8×（网络跟不上）。
    const fullyLocal: boolean = this.localPath !== '' || this.bufferedPercent >= 100;
    const speed: number = holdSpeedAt(Date.now() - this.holdStartedAt, holdSpeedCap(fullyLocal,
      AppStorage.get<number>(KEY_HOLD_SPEED_LIMIT) ?? 32));
    if (speed === this.holdCurrentSpeed) {
      return;
    }
    this.holdCurrentSpeed = speed;
    this.applyRawSpeed(speed.toFixed(1));
    if (holdSpeedMuted(speed) !== this.holdMuted) {
      this.holdMuted = holdSpeedMuted(speed);
      this.applyMutedVolume();
    }
    if (this.speedFeedbackTimer !== -1) {
      clearTimeout(this.speedFeedbackTimer);
      this.speedFeedbackTimer = -1;
    }
    this.speedFeedbackText = str('player_speed', `${speed}x`);
    this.getUIContext().animateTo({ duration: 120, curve: Curve.EaseOut }, () => {
      this.speedFeedbackVisible = true;
    });
  }

  private stopHoldSpeed(restoreFrame: boolean): void {
    if (this.holdSpeedTimer !== -1) {
      clearInterval(this.holdSpeedTimer);
      this.holdSpeedTimer = -1;
    }
    if (!this.holdSpeedActive) {
      return;
    }
    this.holdSpeedActive = false;
    this.applyRawSpeed(SPEEDS[this.speedIdx]);
    if (this.holdMuted) {
      this.holdMuted = false;
      this.applyMutedVolume();
    }
    // 到过 4× 的话 ijk 一直只解关键帧（自编 ijkplayer pg.6+，ff_ffplay.c video_skip_for_speed）。
    // 降回来要等下一个关键帧才接得上，长 GOP 的视频会定住好几秒；原地精确跳一次，
    // flush 之后从干净状态重来，代价是一次很短的缓冲。
    if (restoreFrame && this.holdCurrentSpeed >= HOLD_KEY_ONLY_SPEED && this.player !== null) {
      try {
        this.seekPlayerTo(this.player.getCurrentPosition());
      } catch (e) {
        logW(`StreamingVideoPlayer.seek after key-only failed: ${e}`);
      }
    }
    this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
      this.speedFeedbackVisible = false;
    });
  }

  private applyRawSpeed(speed: string): void {
    if (this.player === null || !this.isPrepared) {
      return;
    }
    try {
      this.player.setSpeed(speed);
    } catch (e) {
      logW(`StreamingVideoPlayer.applyRawSpeed failed: ${e}`);
    }
  }

  private showSpeedFeedback(text: string): void {
    if (this.speedFeedbackTimer !== -1) {
      clearTimeout(this.speedFeedbackTimer);
      this.speedFeedbackTimer = -1;
    }
    this.speedFeedbackText = text;
    this.speedFeedbackVisible = false;
    this.getUIContext().animateTo({ duration: 120, curve: Curve.EaseOut }, () => {
      this.speedFeedbackVisible = true;
    });
    this.speedFeedbackTimer = setTimeout((): void => {
      this.speedFeedbackTimer = -1;
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.speedFeedbackVisible = false;
      });
    }, 850);
  }

  private onSwipeSwitch(offsetX: number): void {
    if (Math.abs(offsetX) < 50) {
      return;
    }
    if (offsetX < 0) {
      this.onSwipeNext();
    } else {
      this.onSwipePrev();
    }
  }

  private componentId(): string {
    return `stream_video_${this.fileId}_${this.playerInstanceId}`;
  }

  private onControlsChanged(): void {
    this.syncProgressPolling();
    if (this.showControls) { this.refreshProgress(); }
    this.syncAutoHideControls();
  }

  private syncProgressPolling(): void {
    this.progressClock.sync(this.active && this.player !== null && this.isPrepared &&
      this.isPlaying && !this.primingFirstFrame && !this.hasError,
      this.showControls && !this.embedded && this.appIsForeground);
  }

  private refreshProgress(): void {
    if (!this.active || this.player === null || !this.isPrepared || this.primingFirstFrame || this.hasError) {
      return;
    }
    if (!this.dragging && !this.holdRewind.active && Date.now() >= this.progressSeekUntil) {
      const pos: number = Math.max(0, this.player.getCurrentPosition());
      this.currentTimeMs = this.durationMs > 0 ? Math.min(this.durationMs, pos) : pos;
      this.onPositionChanged(this.currentTimeMs);
    }
    // Metadata comes from prepared/size events. Playback state comes from
    // start/pause/completion/error paths; neither needs repeated native reads.
    if (this.downloadSpeed > 0 && this.lastSpeedSampleMs > 0 && Date.now() - this.lastSpeedSampleMs > 1200) {
      this.syncViewerDownloadSpeed(0);
    }
  }

  private stopProgressPolling(): void {
    this.progressClock.stop();
  }

  private updateVideoAspect(width: number, height: number, sarNum: number, sarDen: number): void {
    if (width <= 0 || height <= 0) {
      return;
    }
    const pixelAspect = sarNum > 0 && sarDen > 0 ? sarNum / sarDen : 1;
    const aspect = (width * pixelAspect) / height;
    if (Number.isFinite(aspect) && aspect > 0 && Math.abs(aspect - this.decodedAspectRatio) > 0.001) {
      logI(`[VideoRot] decoded=${width}x${height} sar=${sarNum}/${sarDen}` +
        ` rot=${this.videoRotationDeg} declared=${this.videoWidth}x${this.videoHeight}`);
      this.decodedAspectRatio = aspect;
      this.syncSystemPip();
    }
  }

  // 旋转 90/270 时，解码出来的宽高是**转置**的，直接拿来排版就会横躺。
  private quarterTurned(): boolean {
    return this.videoRotationDeg === 90 || this.videoRotationDeg === 270;
  }

  private displayAspectRatio(): number {
    if (this.decodedAspectRatio > 0) {
      return this.quarterTurned() ? 1 / this.decodedAspectRatio : this.decodedAspectRatio;
    }
    // 服务端带来的 width/height 已经是**显示**尺寸（发送侧按静图的真实宽高填的，
    // 见 MessageStore.mediaInputContent），所以这一支不需要再转置。
    if (this.videoWidth > 0 && this.videoHeight > 0) {
      return this.videoWidth / this.videoHeight;
    }
    return 16 / 9;
  }

  // 内嵌播放位（气泡里）**填满并裁掉溢出**，全屏**塞进去并留黑边**。
  //
  // 【为什么分两档】气泡里的媒体框宽度钉死气泡宽，超高的部分由缩略图的
  // ImageFit.Cover 裁掉（见 util/mediaBox）。播放面若还按 Contain 塞进去，
  // 一点播放画面就缩小、两侧冒黑边，尺寸当场跳一下——静态和播放必须同一种
  // 取景。外层已经有 .clip(true)（相册格与单媒体两处都有），所以溢出裁得掉。
  //
  // 全屏那一侧绝不能裁：用户点开就是要看完整画面，黑边是对的。
  private surfaceFillsViewport(): boolean {
    return this.embedded;
  }

  private surfaceWidth(): number {
    const aspect = this.displayAspectRatio();
    const viewportAspect = this.viewportWidth / this.viewportHeight;
    const heightBound: boolean = this.surfaceFillsViewport()
      ? viewportAspect <= aspect : viewportAspect > aspect;
    return heightBound ? this.viewportHeight * aspect : this.viewportWidth;
  }

  private surfaceHeight(): number {
    const aspect = this.displayAspectRatio();
    const viewportAspect = this.viewportWidth / this.viewportHeight;
    const heightBound: boolean = this.surfaceFillsViewport()
      ? viewportAspect <= aspect : viewportAspect > aspect;
    return heightBound ? this.viewportHeight : this.viewportWidth / aspect;
  }

  // 渲染面**自己**的尺寸。解码器交出来的画面是未旋转的（横躺的 1920x1440），
  // 所以节点要按那个方向给尺寸，再整体转 90°——转完正好落回 surfaceWidth ×
  // surfaceHeight 那个竖着的框。只改 aspect 不转节点的话，横画面会被拉进竖框里
  // （用户实测「还是横着的，但是拉伸了」）。
  private surfaceNodeWidth(): number {
    return this.quarterTurned() ? this.surfaceHeight() : this.surfaceWidth();
  }

  private surfaceNodeHeight(): number {
    return this.quarterTurned() ? this.surfaceWidth() : this.surfaceHeight();
  }

  private posterSrc(): string {
    return this.posterPath.startsWith('/') ? `file://${this.posterPath}` : this.posterPath;
  }

  onLandscapeChanged(): void {
    if (!this.landscape && this.gestureSeekActive) {
      this.gestureSeekActive = false;
      this.dragging = false;
    }
  }

  private onVideoSurfacePanStart(): void {
    if (!this.landscape || this.embedded || this.liveMode) {
      return;
    }
    this.stopHold();
    this.clearAutoHideControls();
    if (this.player === null || !this.isPrepared || this.durationMs <= 0 || this.hasError) {
      this.gestureSeekActive = false;
      return;
    }
    this.refreshProgress();
    this.gestureSeekActive = true;
    this.gestureSeekStartMs = this.dragging ? this.dragValueMs : this.currentTimeMs;
    this.dragging = true;
    this.dragValueMs = this.gestureSeekStartMs;
  }

  private onVideoSurfacePanUpdate(event: GestureEvent): void {
    if (!this.landscape || this.embedded || this.liveMode) {
      return;
    }
    if (!this.gestureSeekActive || this.durationMs <= 0) {
      return;
    }
    const spanMs: number = Math.min(this.durationMs, Math.max(30000, Math.min(90000, this.durationMs)));
    const deltaMs: number = (event.offsetX / Math.max(1, this.viewportWidth)) * spanMs;
    this.dragValueMs = Math.max(0, Math.min(this.durationMs, Math.round(this.gestureSeekStartMs + deltaMs)));
  }

  private onVideoSurfacePanEnd(): void {
    if (!this.landscape || this.embedded || this.liveMode) {
      return;
    }
    if (this.gestureSeekActive) {
      this.gestureSeekActive = false;
      const target: number = this.dragValueMs;
      this.dragging = false;
      this.currentTimeMs = target;
      if (this.player !== null && this.isPrepared && !this.hasError) {
        this.seekPlayerTo(target);
        if (target < this.durationMs) {
          this.isCompleted = false;
        }
      }
    }
    this.syncAutoHideControls();
  }

  @Styles
  controlNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  controlPressedStyle() {
    .opacity(0.68)
    .scale({ x: 0.9, y: 0.9 })
  }

  @Builder
  tapZone(forward: boolean) {
    if (this.liveMode) {
      // 实况只有一两秒，双击 ±15s 只会瞬间跳到 0 或结尾（seekBy 有 clamp），
      // 是纯粹的误触。但**单击唤起 chrome 必须留着**——整个 Row 不挂的话那一下
      // 也一起丢了。改用 onClick 而不是单击 TapGesture：没有双击要区分，就不必
      // 付那段等待双击的延迟。
      Column()
        .width('50%')
        .height('100%')
        .backgroundColor(Color.Transparent)
        .onClick((): void => { this.onBackgroundTap(); });
    } else if (this.landscape) {
      // 全屏（横屏）下 Swiper 翻页已禁用，画面单指左右横滑直接拖动播放进度。
      Column()
        .width('50%')
        .height('100%')
        .backgroundColor(Color.Transparent)
        .accessibilityText(forward
          ? $r('app.string.player_hold_forward') : $r('app.string.player_hold_back'))
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            LongPressGesture({ fingers: 1, repeat: false, duration: LONG_PRESS_SEEK_MS })
              .onAction((): void => { this.startHold(forward); })
              .onActionEnd((): void => { this.stopHold(); })
              .onActionCancel((): void => { this.stopHold(); }),
            TapGesture({ count: 2, fingers: 1 })
              .onAction((): void => { this.seekBy(forward ? QUICK_SEEK_MS : -QUICK_SEEK_MS); }),
            TapGesture({ count: 1, fingers: 1 })
              .onAction((): void => { this.onBackgroundTap(); })
          )
        )
        .priorityGesture(
          PanGesture({
            fingers: 1,
            distance: 10,
            direction: PanDirection.Horizontal
          })
            .onActionStart((): void => { this.onVideoSurfacePanStart(); })
            .onActionUpdate((event: GestureEvent): void => { this.onVideoSurfacePanUpdate(event); })
            .onActionEnd((): void => { this.onVideoSurfacePanEnd(); })
            .onActionCancel((): void => { this.onVideoSurfacePanEnd(); })
        );
    } else {
      // 竖屏下不挂横向 PanGesture，左右滑动留给外层 Swiper 切换上下一条媒体。
      Column()
        .width('50%')
        .height('100%')
        .backgroundColor(Color.Transparent)
        .accessibilityText(forward
          ? $r('app.string.player_hold_forward') : $r('app.string.player_hold_back'))
        .gesture(
          // 互斥组：先被识别的那个赢。快按抬手 → 单击/双击；按住不放 →
          // 到 LONG_PRESS_SEEK_MS 时长按胜出：左侧连续快退、右侧逐级加速，
          // 抬手或手势取消时停止。
          GestureGroup(GestureMode.Exclusive,
            LongPressGesture({ fingers: 1, repeat: false, duration: LONG_PRESS_SEEK_MS })
              .onAction((): void => { this.startHold(forward); })
              .onActionEnd((): void => { this.stopHold(); })
              .onActionCancel((): void => { this.stopHold(); }),
            TapGesture({ count: 2, fingers: 1 })
              .onAction((): void => { this.seekBy(forward ? QUICK_SEEK_MS : -QUICK_SEEK_MS); }),
            TapGesture({ count: 1, fingers: 1 })
              .onAction((): void => { this.onBackgroundTap(); })
          )
        );
    }
  }

  @Builder
  seekFeedback() {
    Row() {
      Row({ space: 6 }) {
        if (this.seekFeedbackSide < 0) {
          SymbolGlyph($r('sys.symbol.gobackward_15'))
            .fontSize(18).fontColor([Color.White]);
        } else {
          SymbolGlyph($r('sys.symbol.goforward_15'))
            .fontSize(18).fontColor([Color.White]);
        }
        Text(this.seekFeedbackText(this.seekFeedbackSide))
          .fontSize(13)
          .fontColor(Color.White)
          .fontWeight(FontWeight.Medium);
      }
      .height(38)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor('#78000000')
      .borderRadius(19)
      .opacity(this.seekFeedbackVisible && this.seekFeedbackSide < 0 ? 1 : 0)
      .scale({
        x: this.seekFeedbackVisible && this.seekFeedbackSide < 0 ? 1 : 0.88,
        y: this.seekFeedbackVisible && this.seekFeedbackSide < 0 ? 1 : 0.88
      })
      .hitTestBehavior(HitTestMode.None);
      Blank().layoutWeight(1);
      Row({ space: 6 }) {
        if (this.seekFeedbackSide < 0) {
          SymbolGlyph($r('sys.symbol.gobackward_15'))
            .fontSize(18).fontColor([Color.White]);
        } else {
          SymbolGlyph($r('sys.symbol.goforward_15'))
            .fontSize(18).fontColor([Color.White]);
        }
        Text(this.seekFeedbackText(this.seekFeedbackSide))
          .fontSize(13)
          .fontColor(Color.White)
          .fontWeight(FontWeight.Medium);
      }
      .height(38)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor('#78000000')
      .borderRadius(19)
      .opacity(this.seekFeedbackVisible && this.seekFeedbackSide > 0 ? 1 : 0)
      .scale({
        x: this.seekFeedbackVisible && this.seekFeedbackSide > 0 ? 1 : 0.88,
        y: this.seekFeedbackVisible && this.seekFeedbackSide > 0 ? 1 : 0.88
      })
      .hitTestBehavior(HitTestMode.None);
    }
    .width('100%')
    .padding({ left: 24, right: 24 })
    .hitTestBehavior(HitTestMode.None);
  }

  @Builder
  symbolControl(symbol: string, width: number, symbolSize: number, onTap: () => void) {
    Row() {
      SymbolGlyph($r(symbol))
        .fontSize(symbolSize)
        .fontColor([CONTROL_ACCENT]);
    }
    .width(width)
    .height(32)
    .justifyContent(FlexAlign.Center)
    .borderRadius(16)
    .stateStyles({
      normal: this.controlNormalStyle,
      pressed: this.controlPressedStyle
    })
    .animation({ duration: 120, curve: Curve.EaseOut })
    .onClick(onTap);
  }

  @Builder
  speedControl() {
    Row() {
      Text(SPEED_LABELS[this.speedIdx])
        .fontSize(12)
        .fontColor(CONTROL_ACCENT)
        .fontWeight(FontWeight.Medium);
    }
    .constraintSize({ minWidth: 36 })
    .height(28)
    .padding({ left: 7, right: 7 })
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.speedIdx === DEFAULT_SPEED_IDX ? Color.Transparent : $r('app.color.selected_pill'))
    .borderRadius(14)
    .stateStyles({
      normal: this.controlNormalStyle,
      pressed: this.controlPressedStyle
    })
    .animation({ duration: 120, curve: Curve.EaseOut })
    .accessibilityText(str('player_speed_a11y', SPEED_LABELS[this.speedIdx]))
    .onClick((): void => { this.cycleSpeed(); });
  }

  @Builder
  playControl() {
    Stack() {
      Circle({ width: 34, height: 34 }).fill('#00000000');
      if (this.isPlaying) {
        Row({ space: 4 }) {
          Column().width(3.5).height(14).borderRadius(1.75).backgroundColor(CONTROL_ACCENT);
          Column().width(3.5).height(14).borderRadius(1.75).backgroundColor(CONTROL_ACCENT);
        }
        .width(16).height(16)
        .justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center);
      } else {
        SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([CONTROL_ACCENT]).margin({ left: 1.5 });
      }
    }
    .width(34).height(34)
    .borderRadius(17)
    .stateStyles({
      normal: this.controlNormalStyle,
      pressed: this.controlPressedStyle
    })
    .animation({ duration: 120, curve: Curve.EaseOut })
    .onClick(() => { this.togglePlay(); });
  }

  build() {
    Stack() {
      if (this.posterPath !== '') {
        Image(this.posterSrc()).draggable(false)
          .width(this.surfaceWidth())
          .height(this.surfaceHeight())
          .objectFit(ImageFit.Contain)
          // 实况这一层是「首帧到位之前用户看到的东西」，压暗到 0.88 会让随后
          // 淡入的真首帧显得跳一下；普通视频保持原样（它本来就要被播放盖住）。
          .opacity(this.hasError ? 0.54 : (this.liveMode ? 1 : 0.88));
      }
      if (this.embedded) {
        XComponent({ id: this.componentId(), type: XComponentType.SURFACE, libraryname: 'ijkplayer_napi' })
          .opacity(this.videoVisible ? 1 : 0)
          .animation({ duration: 180, curve: Curve.EaseOut })
          // ── 下面这三样**故意写在 .animation() 之后**，不进动画 ──────────────
          //
          // .animation() 的作用域是它**上面**的属性。旋转角是首帧解出来之后
          // （ijk 的 info 10001）才知道的，是一次 0 → 90 的跳变；写在动画上面
          // 这一跳就被动画成 180ms 的转场，而那时画面还没解出来——屏幕上就是
          // 一块黑色的面在转（用户实测「实况照片打开有个旋转的黑块」）。
          // 尺寸同理：转 90° 时宽高要互换，跟着动画就是一块黑面边转边变形。
          //
          // 绕自身中心转（ArkUI 默认轴心就是中心），父级 Stack 居中，转完与框重合。
          .width(this.surfaceNodeWidth()).height(this.surfaceNodeHeight())
          .rotate({ angle: this.videoRotationDeg })
          .onLoad((context: object) => {
            // 平板分栏黑屏（#201）的第一个岔口，与 AvVideoPlayer 同名同格式：surface 建没建、视口多大。
            // 那两条探针原来只在 AVPlayer 那一路，09-14 的平板日志走的是 ijk，一条都没打到。
            logW(`[VideoSurface] created engine=ijk viewport=${Math.round(this.viewportWidth)}x` +
              `${Math.round(this.viewportHeight)} embedded=${this.embedded}`);
            this.surfaceContext = context;
            this.initPlayer(context);
          })
          .onDestroy(() => {
            this.release();
            this.surfaceContext = null;
          });
      } else if (this.surfaceNodeController !== null) {
        NodeContainer(this.surfaceNodeController)
          .opacity(this.videoVisible ? 1 : 0)
          .animation({ duration: 180, curve: Curve.EaseOut })
          .width(this.surfaceNodeWidth()).height(this.surfaceNodeHeight())
          .rotate({ angle: this.videoRotationDeg });
      }
      // 纯装饰的 seek 反馈必须位于 tapZone 之下：它用 opacity 隐藏（始终在树上），
      // 而 HitTestMode.None 只让自身不响应、子节点仍参与命中测试，叠在上面时
      // 会永久吞掉左右两块圆形区域的点击（表现为"单击唤起控制器没反应"）。
      this.seekFeedback();
      // Controls hidden → both halves remain interactive. Exclusive recognition
      // delays the single tap just enough to distinguish the double-tap seek.
      // Embedded (chat-bubble) mode never renders the gesture layer at all.
      if (!this.embedded && !this.compactMode && !this.showControls) {
        Row() {
          this.tapZone(false);
          this.tapZone(true);
        }
        .width('100%')
        .height('100%');
      }
      // Actual prepare/stall state: centered and explicit, while the poster
      // remains visible underneath instead of flashing a featureless black frame.
      if (shouldShowPlayerStatus(this.status, this.hasError, this.statusVisible, this.isPrepared)) {
        if (this.embedded) {
          // Embedded (chat-bubble) buffering indicator: a plain ring centered
          // over the video — no percentage text, no dark card behind it, just
          // the ring riding on top of the poster/surface.
          //
          // bufferedPercent stays 0 until the first real progress sample
          // arrives; a fully-empty ring there reads as "nothing is happening"
          // rather than "buffering", so it floors at a small fixed sliver
          // instead.
          Progress({
            value: this.bufferedPercent > 0 ? this.bufferedPercent : 8,
            total: 100,
            type: ProgressType.Ring
          })
            .width(32)
            .height(32)
            .color(Color.White)
            .backgroundColor('#33FFFFFF')
            .align(Alignment.Center)
            // Purely decorative — must not steal the tap that opens/toggles
            // controls on the video underneath.
            .hitTestBehavior(HitTestMode.Transparent);
        } else {
          Column({ space: 8 }) {
            if (this.bufferedPercent > 0 && this.bufferedPercent < 100) {
              Stack() {
                Progress({ value: this.bufferedPercent, total: 100, type: ProgressType.Ring })
                  .width(44).height(44).color(Color.White);
                Text(`${this.bufferedPercent}%`).fontSize(10).fontColor(Color.White);
              }
            } else {
              LoadingProgress().width(38).height(38).color(Color.White);
            }
            Text(this.status)
              .fontSize(13)
              .fontColor(Color.White)
              .fontWeight(FontWeight.Medium);
          }
          .alignItems(HorizontalAlign.Center)
          .padding({ left: 18, right: 18, top: 15, bottom: 15 })
          .backgroundColor('#70000000')
          .borderRadius(16)
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.9, y: 0.9 }))
            .animation({ duration: 180, curve: Curve.EaseOut }));
        }
      }
      // 内嵌模式不画错误 UI：那颗"重试"按钮会吃掉气泡"点开全屏"的点击，而
      // 失败的这一条本来就已经通过 onFailed() 让出播放位、即将卸载回封面。
      if (this.hasError && !this.embedded) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(30)
            .fontColor([Color.White]);
          Text($r('app.string.player_playback_failed'))
            .fontSize(14)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Medium);
          Text(this.errorDetail)
            .fontSize(11)
            .fontColor(CONTROL_TEXT_SOFT)
            .maxLines(2)
            .textAlign(TextAlign.Center);
          Row({ space: 5 }) {
            SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(13).fontColor([Color.White]);
            Text($r('app.string.settings_retry')).fontSize(13).fontColor(Color.White).fontWeight(FontWeight.Medium);
          }
          .height(34)
          .padding({ left: 15, right: 15 })
          .backgroundColor('#29FFFFFF')
          .borderRadius(17)
          .stateStyles({
            normal: this.controlNormalStyle,
            pressed: this.controlPressedStyle
          })
          .animation({ duration: 120, curve: Curve.EaseOut })
          .onClick((): void => { this.retry(); });
        }
        .constraintSize({ minWidth: 180, maxWidth: 248 })
        .padding({ left: 20, right: 20, top: 17, bottom: 16 })
        .backgroundColor('#78000000')
        .borderRadius(18)
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.9, y: 0.9 }))
          .animation({ duration: 180, curve: Curve.EaseOut }));
      }
      if (this.speedFeedbackVisible) {
        Row() {
          Text(this.speedFeedbackText)
            .fontSize(14)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Medium);
        }
        .height(38)
        .padding({ left: 16, right: 16 })
        .backgroundColor('#78000000')
        .borderRadius(19)
        .opacity(this.speedFeedbackVisible ? 1 : 0)
        .scale({
          x: this.speedFeedbackVisible ? 1 : 0.88,
          y: this.speedFeedbackVisible ? 1 : 0.88
        })
        .hitTestBehavior(HitTestMode.None);
      }
      if (this.dragging && !this.embedded) {
        Row({ space: 4 }) {
          Text(formatMs(this.dragValueMs))
            .fontSize(15)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Bold);
          Text('/')
            .fontSize(13)
            .fontColor(CONTROL_TEXT_SOFT);
          Text(formatMs(this.durationMs))
            .fontSize(15)
            .fontColor(CONTROL_TEXT_SOFT)
            .fontWeight(FontWeight.Medium);
        }
        .height(38)
        .padding({ left: 16, right: 16 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor('#78000000')
        .borderRadius(19)
        .hitTestBehavior(HitTestMode.None);
      }
      // `!this.liveMode`：这一块既没有 !embedded 也没有 showControls 守卫（对比
      // 下面的控制栏），而实况正是靠关掉 showControls 给左下角那枚胶囊让位的。
      // 不挡的话播完那一刻中央一个「重播」、左下角一个播放键，两个入口同时在场。
      if (!this.embedded && this.showControls && !this.hasError) {
        Column() {
          Row() {
            this.tapZone(false);
            this.tapZone(true);
          }
          .width('100%')
          .layoutWeight(1);
          Column({ space: 6 }) {
            Row({ space: 5 }) {
              this.playControl();
              Text(formatMs(this.dragging ? this.dragValueMs : this.currentTimeMs))
                .fontSize(11).fontColor(CONTROL_TEXT_SOFT).fontWeight(FontWeight.Medium);
              // Alignment.Start = left edge, vertically centered. Both the painted tracks
              // and the Slider(NONE) share the same explicit horizontal thumb-radius inset
              // so 0%..100% track geometry matches thumb center & touch coordinates 1:1.
              Stack() {
                Stack() {
                  Row()
                    .width('100%').height(SEEK_TRACK_HEIGHT_VP).borderRadius(SEEK_TRACK_HEIGHT_VP / 2)
                    .backgroundColor(CONTROL_TRACK_SOFT);
                  // Downloaded/buffered span — grey, behind the played fill.
                  Row()
                    .width(`${Math.max(0, Math.min(100, this.bufferedPercent))}%`)
                    .height(SEEK_TRACK_HEIGHT_VP).borderRadius(SEEK_TRACK_HEIGHT_VP / 2)
                    .backgroundColor(CONTROL_TRACK_SOFT_FILL);
                  Row()
                    .width(`${this.displayedSeekRatio() * 100}%`)
                    .height(SEEK_TRACK_HEIGHT_VP).borderRadius(SEEK_TRACK_HEIGHT_VP / 2)
                    .backgroundColor(CONTROL_TRACK);
                }
                .width('100%')
                .height(SEEK_BAR_HEIGHT_VP)
                .padding({ left: this.currentSeekInsetVp(), right: this.currentSeekInsetVp() })
                .align(Alignment.Start)
                .hitTestBehavior(HitTestMode.None);

                if (this.seekBarWidth > 0) {
                  Row()
                    .width(SEEK_THUMB_DIAMETER_VP)
                    .height(SEEK_THUMB_DIAMETER_VP)
                    .borderRadius(SEEK_THUMB_RADIUS_VP)
                    .backgroundColor(CONTROL_ACCENT)
                    .position({
                      x: seekThumbLeftVp(this.seekBarWidth, this.displayedSeekRatio(), SEEK_THUMB_RADIUS_VP),
                      y: (SEEK_BAR_HEIGHT_VP - SEEK_THUMB_DIAMETER_VP) / 2
                    })
                    .hitTestBehavior(HitTestMode.None);
                }

                Slider({
                  value: this.displayedSeekMs(),
                  min: 0, max: this.durationMs > 0 ? this.durationMs : 1, step: 1,
                  style: SliderStyle.NONE
                })
                  .width('100%')
                  .height(SEEK_BAR_HEIGHT_VP)
                  .padding({ left: this.currentSeekInsetVp(), right: this.currentSeekInsetVp() })
                  .trackColor('#00000000').selectedColor('#00000000')
                  .trackThickness(SEEK_TRACK_HEIGHT_VP)
                  .onChange((value: number, mode: SliderChangeMode) => { this.onSeekChange(value, mode); });
              }
              .layoutWeight(1)
              .height(SEEK_BAR_HEIGHT_VP)
              .align(Alignment.Start)
              .onAreaChange((_old: Area, area: Area): void => {
                const w: number = Number(area.width);
                if (Number.isFinite(w) && w > 0 && Math.abs(w - this.seekBarWidth) > 0.5) {
                  this.seekBarWidth = w;
                }
              });
              Text(formatMs(this.durationMs))
                .fontSize(11).fontColor(CONTROL_TEXT_SOFT).fontWeight(FontWeight.Medium);
              this.speedControl();
              this.symbolControl(
                this.landscape
                  ? 'sys.symbol.rectangle_portrait_rotate'
                  : 'sys.symbol.rectangle_rotate',
                30,
                18,
                () => {
                  this.syncAutoHideControls();
                  this.onOrientationChange(!this.landscape);
                }
              );
            }
            .width('100%')
            .height(44)
            .padding({ left: 8, right: 8 })
            .alignItems(VerticalAlign.Center)
            // 控制条和查看器顶栏是同一层东西，走同一档材质（见 overlayMaterial
            // 的 'viewer'：底永远是黑的，不跟随主题）。
            .backgroundColor(overlayGlassFill('viewer', CONTROL_BAR_BG))
            .backdropBlur(overlayBackdropBlur('viewer'))
            .attributeModifier(materialModifier('viewer'))
            .borderRadius(22);
          }
          .margin({
            left: playerControlBarHorizontalMarginVp(this.landscape, this.cutoutLeftSafe),
            right: playerControlBarHorizontalMarginVp(this.landscape, this.cutoutRightSafe),
            bottom: playerControlBarBottomMarginVp(this.landscape, this.bottomSafe)
          })
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 10 }))
            .animation({ duration: 180, curve: Curve.EaseOut }));
          // NOTE: no hitTestBehavior on this wrapper or the bar. Block suppresses
          // hit-testing of CHILDREN (killed every button), and Transparent leaks
          // gesture events through to the XComponent (buttons lose to its onClick).
        }
        .width('100%')
        .height('100%')
        .transition(TransitionEffect.OPACITY
          .animation({ duration: 160, curve: Curve.EaseOut }));
      }
      // **重播按钮必须排在控制条后面**（Stack 里后面的是上层）。
      // 控制条的根 Column 是 width/height 100%，里面那两个 tapZone 用
      // layoutWeight(1) 铺满上半屏、各自挂着点击手势——排在前面就整片盖住
      // 重播按钮，把点击吃掉（用户 2026-09-09："控制器显示的时候重播按钮
      // 点击不到"）。命中测试按兄弟顺序走，所以顺序就是修法。
      if (this.isCompleted && !this.liveMode) {
        Stack() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(25).fontColor([Color.White]);
            Text($r('app.string.player_replay')).fontSize(18).fontColor(Color.White).fontWeight(FontWeight.Medium);
          }
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor(CONTROL_BAR_BG)
          .borderRadius(20);
        }
        .constraintSize({ minWidth: 140, minHeight: 64 })
        .stateStyles({
          normal: this.controlNormalStyle,
          pressed: this.controlPressedStyle
        })
        .animation({ duration: 120, curve: Curve.EaseOut })
        .onClick(() => { this.replay(); });
      }
      // 竖拖手势层：左半屏亮度、右半屏音量。**排在最后 = 最上层**，否则控制条
      // 可见时手势被它整片吃掉（重播按钮就栽过这个，见上面那段注释）。
      // 它是 HitTestMode.Transparent，不阻塞下面的单击/双击。
      // 实况不挂：那一路的界面是另一套胶囊，没有可调的东西。
      if (!this.embedded && !this.compactMode && !this.liveMode) {
        VideoGestureLayer({
          viewportW: this.viewportWidth,
          viewportH: this.viewportHeight,
          controlsVisible: this.showControls && !this.hasError
        });
      }
    }
    .width('100%').height('100%').backgroundColor(Color.Black)
    .onAreaChange((_old: Area, area: Area): void => {
      const width = area.width as number;
      const height = area.height as number;
      if (!this.embedded && (Math.abs(width - this.viewportWidth) >= 1 || Math.abs(height - this.viewportHeight) >= 1)) {
        // 全屏播放器的视口（#201）：全模态里如果量出 0 或者一直是初值 1x1，黑屏就在布局上。
        logW(`[VideoSurface] viewport engine=ijk ${Math.round(width)}x${Math.round(height)} embedded=false`);
      }
      if (width > 0 && height > 0) {
        this.viewportWidth = width;
        this.viewportHeight = height;
      }
    });
  }
}
