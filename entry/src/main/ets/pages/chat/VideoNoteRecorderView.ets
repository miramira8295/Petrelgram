import { showToast } from '../../util/toast';
import { common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import {
  VideoNoteRecorder, VideoNoteOpenResult, VIDEO_NOTE_MAX_SECONDS
} from '../../services/VideoNoteRecorder';
import { str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logE } from '../../util/log';
import {
  VideoNoteRecorderMetrics, computeVideoNoteRecorderMetrics
} from '../../util/wideFoldableAdapt';
import { FOLD_STATUS_UNKNOWN, shouldReopenCameraOnFoldStatus } from '../../util/foldHover';
import { readFoldStatusSafe } from '../../util/foldHoverRuntime';

type VideoNotePhase = 'opening' | 'ready' | 'recording' | 'sending' | 'error';

const TICK_MS: number = 200;
// 短于这个时长的多半是误触，直接当取消处理（与 Telegram 的手感一致）。
const MIN_RECORD_MS: number = 800;
const FOLD_REOPEN_DEBOUNCE_MS: number = 220;

// 圆形视频消息的录制浮层：圆形取景 + 按住录制 / 松手发送 / 上滑取消。
// 只负责采集，产出的文件路径交给调用方去发消息。
@Component
export struct VideoNoteRecorderView {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  onCaptured: (path: string, durationSec: number, length: number) => void =
    (): void => {};
  onClose: () => void = (): void => {};
  // 全屏浮层要自己避让状态栏：不加这个 padding，顶部那行会被压在状态栏
  // 底下，点击落到系统层而不是应用。
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') @Watch('onViewportChanged') screenW: number = 390;
  @StorageProp('screenHeightVp') @Watch('onViewportChanged') screenH: number = 844;
  // 前后摄像头。圆形视频默认自拍，所以起手是前置。
  @State private useFront: boolean = true;
  @State private canSwitchCamera: boolean = false;
  @State private previewRotation: number = 0;

  @State phase: VideoNotePhase = 'opening';
  @State errorText: string = '';
  @State elapsedMs: number = 0;
  @State willCancel: boolean = false;
  @State hoverMode: boolean = false;

  private controller: XComponentController = new XComponentController();
  private recorder: VideoNoteRecorder | null = null;
  private tickTimer: number = -1;
  private foldReopenTimer: number = -1;
  private foldCallback: ((mode: display.FoldDisplayMode) => void) | null = null;
  private foldStatusCallback: ((status: display.FoldStatus) => void) | null = null;
  private lastFoldStatus: number = FOLD_STATUS_UNKNOWN;
  private pendingFoldReopenAfterRecord: boolean = false;
  private surfaceReady: boolean = false;
  private pressed: boolean = false;
  private touchStartY: number = 0;
  // 文件已经交给调用方发送后，浮层退场时不能再去删它。
  private consumed: boolean = false;
  private opening: boolean = false;

  aboutToAppear(): void {
    this.lastFoldStatus = readFoldStatusSafe();
    try {
      if (display.isFoldable()) {
        const onFold = (_mode: display.FoldDisplayMode): void => {
          this.scheduleFoldReopen();
        };
        this.foldCallback = onFold;
        display.on('foldDisplayModeChange', onFold);

        const onFoldStatus = (status: display.FoldStatus): void => {
          const nextStatus: number = Number(status);
          const prevStatus: number = this.lastFoldStatus;
          this.lastFoldStatus = nextStatus;
          if (shouldReopenCameraOnFoldStatus(prevStatus, nextStatus)) {
            this.scheduleFoldReopen();
          }
        };
        this.foldStatusCallback = onFoldStatus;
        display.on('foldStatusChange', onFoldStatus);
      }
    } catch (e) {
      logE(`VideoNoteRecorderView fold listeners subscribe failed: ${(e as Error).message}`);
    }
  }

  aboutToDisappear(): void {
    this.clearFoldReopenTimer();
    const onFold: ((mode: display.FoldDisplayMode) => void) | null = this.foldCallback;
    this.foldCallback = null;
    if (onFold !== null) {
      try {
        display.off('foldDisplayModeChange', onFold);
      } catch (e) {
        logE(`VideoNoteRecorderView foldDisplayModeChange unsubscribe failed: ${(e as Error).message}`);
      }
    }
    const onFoldStatus: ((status: display.FoldStatus) => void) | null = this.foldStatusCallback;
    this.foldStatusCallback = null;
    if (onFoldStatus !== null) {
      try {
        display.off('foldStatusChange', onFoldStatus);
      } catch (e) {
        logE(`VideoNoteRecorderView foldStatusChange unsubscribe failed: ${(e as Error).message}`);
      }
    }
    this.stopTick();
    const recorder: VideoNoteRecorder | null = this.recorder;
    this.recorder = null;
    if (recorder !== null && !this.consumed) {
      recorder.cancel();
    }
  }

  private clearFoldReopenTimer(): void {
    if (this.foldReopenTimer !== -1) {
      clearTimeout(this.foldReopenTimer);
      this.foldReopenTimer = -1;
    }
  }

  // 折叠态变化（双折叠/阔折叠内外屏切换、三折叠 M↔G 态切换导致镜头组合与安装角变更）：
  // 待机态防抖重开会话；录制中不中断当前录制，记脏待收尾/放弃时再重开。
  private scheduleFoldReopen(): void {
    if (this.phase === 'recording') {
      this.pendingFoldReopenAfterRecord = true;
      return;
    }
    if (!this.surfaceReady || this.phase === 'sending') {
      return;
    }
    this.clearFoldReopenTimer();
    this.foldReopenTimer = setTimeout((): void => {
      this.foldReopenTimer = -1;
      if (!this.surfaceReady || this.phase === 'recording' || this.phase === 'sending') {
        return;
      }
      this.pendingFoldReopenAfterRecord = false;
      const recorder: VideoNoteRecorder | null = this.recorder;
      this.recorder = null;
      this.opening = false;
      if (recorder !== null) {
        recorder.cancel();
      }
      this.phase = 'opening';
      this.openCamera();
    }, FOLD_REOPEN_DEBOUNCE_MS);
  }

  private onViewportChanged(): void {
    const recorder: VideoNoteRecorder | null = this.recorder;
    if (recorder !== null && this.phase === 'ready') {
      this.previewRotation = recorder.refreshOrientation();
    }
  }

  private layoutMetrics(): VideoNoteRecorderMetrics {
    const effectiveH: number = this.hoverMode ? Math.max(260, Math.floor(this.screenH * 0.48)) : this.screenH;
    return computeVideoNoteRecorderMetrics(
      this.screenW, effectiveH, this.hoverMode ? 8 : this.topSafe, this.bottomSafe);
  }

  private openCamera(): void {
    if (this.opening || this.recorder !== null) {
      return;
    }
    const surfaceId: string = this.controller.getXComponentSurfaceId();
    if (surfaceId === '') {
      this.phase = 'error';
      this.errorText = str('vn_preview_failed');
      return;
    }
    this.opening = true;
    const recorder: VideoNoteRecorder = new VideoNoteRecorder();
    this.recorder = recorder;
    recorder.open(this.getUIContext().getHostContext() as common.UIAbilityContext, surfaceId, this.useFront)
      .then((result: VideoNoteOpenResult): void => {
        this.opening = false;
        if (this.recorder !== recorder) {
          // 浮层已经退场，回调迟到了。
          recorder.cancel();
          return;
        }
        if (result === 'ok') {
          this.phase = 'ready';
          this.useFront = recorder.actualFront;
          this.canSwitchCamera = recorder.bothCameras;
          this.previewRotation = recorder.previewRotationDeg;
          return;
        }
        this.phase = 'error';
        this.errorText = result === 'denied'
          ? str('vn_needs_permission')
          : str('vn_camera_failed');
      })
      .catch((e: Object): void => {
        this.opening = false;
        logE(`VideoNoteRecorderView.openCamera failed: ${JSON.stringify(e)}`);
        this.phase = 'error';
        this.errorText = str('vn_camera_failed');
      });
  }

  private startTick(): void {
    this.stopTick();
    this.tickTimer = setInterval((): void => {
      this.elapsedMs += TICK_MS;
      if (this.elapsedMs >= VIDEO_NOTE_MAX_SECONDS * 1000) {
        // 到达 60 秒上限自动收尾，超时的圆形视频服务端会拒绝。
        this.finish();
      }
    }, TICK_MS);
  }

  private stopTick(): void {
    if (this.tickTimer !== -1) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  // 切换前后摄像头：录制中不允许切（会打断这一条），只在待机时生效。
  private switchCamera(): void {
    if (this.phase !== 'ready' || this.opening) {
      return;
    }
    const recorder: VideoNoteRecorder | null = this.recorder;
    this.recorder = null;
    if (recorder !== null) {
      recorder.cancel();
    }
    this.useFront = !this.useFront;
    this.phase = 'opening';
    this.openCamera();
  }

  private beginRecord(): void {
    const recorder: VideoNoteRecorder | null = this.recorder;
    if (this.phase !== 'ready' || recorder === null) {
      return;
    }
    recorder.beginRecord().then((ok: boolean): void => {
      if (this.recorder !== recorder) {
        return;
      }
      if (!ok) {
        this.phase = 'error';
        this.errorText = str('vn_record_failed');
        return;
      }
      this.phase = 'recording';
      this.elapsedMs = 0;
      this.startTick();
      if (!this.pressed) {
        // 起录比手指松开还慢，补一次收尾，否则会一直录下去。
        if (this.willCancel) {
          this.cancelRecord();
        } else {
          this.finish();
        }
      }
    }).catch((e: Object): void => {
      logE(`VideoNoteRecorderView.beginRecord failed: ${JSON.stringify(e)}`);
      this.phase = 'error';
      this.errorText = str('vn_record_failed');
    });
  }

  private finish(): void {
    const recorder: VideoNoteRecorder | null = this.recorder;
    if (this.phase !== 'recording' || recorder === null) {
      return;
    }
    if (this.elapsedMs < MIN_RECORD_MS) {
      // 按太短只是这一条不算，不该把整个录制界面关掉——用户多半是想重录。
      showToast($r('app.string.vn_hold_to_record'), 1600);
      this.discardTake();
      return;
    }
    this.stopTick();
    this.phase = 'sending';
    recorder.stop().then((durationSec: number): void => {
      if (durationSec > 0 && recorder.path !== '') {
        this.consumed = true;
        this.onCaptured(recorder.path, durationSec, recorder.length);
      }
      this.onClose();
    }).catch((e: Object): void => {
      logE(`VideoNoteRecorderView.finish failed: ${JSON.stringify(e)}`);
      this.onClose();
    });
  }

  // 放弃当前这条录制，但保持摄像头开着、界面不退。和 cancelRecord 的区别
  // 就在于后者会 onClose()。
  private discardTake(): void {
    this.stopTick();
    const recorder: VideoNoteRecorder | null = this.recorder;
    if (recorder !== null) {
      recorder.cancel();
    }
    this.recorder = null;
    this.phase = 'opening';
    this.elapsedMs = 0;
    this.willCancel = false;
    this.pendingFoldReopenAfterRecord = false;
    this.openCamera();
  }

  private cancelRecord(): void {
    this.stopTick();
    const recorder: VideoNoteRecorder | null = this.recorder;
    this.recorder = null;
    if (recorder !== null) {
      recorder.cancel();
    }
    this.onClose();
  }

  private onRecordTouch(event: TouchEvent): void {
    if (event.touches.length === 0) {
      return;
    }
    const y: number = event.touches[0].windowY;
    if (event.type === TouchType.Down) {
      this.pressed = true;
      this.willCancel = false;
      this.touchStartY = y;
      this.beginRecord();
      return;
    }
    if (event.type === TouchType.Move) {
      this.willCancel = this.touchStartY - y > this.layoutMetrics().cancelDistanceVp;
      return;
    }
    // Up / Cancel
    this.pressed = false;
    if (this.phase !== 'recording') {
      return;
    }
    if (this.willCancel) {
      this.discardTake();
    } else {
      this.finish();
    }
  }

  private secondsLabel(): string {
    const total: number = Math.floor(this.elapsedMs / 1000);
    const m: number = Math.floor(total / 60);
    const s: number = total % 60;
    return `${m}:${`${s}`.padStart(2, '0')}`;
  }

  private hintText(): string {
    if (this.phase === 'error') {
      return this.errorText;
    }
    if (this.phase === 'opening') {
      return str('vn_opening_camera');
    }
    if (this.phase === 'sending') {
      return str('vn_sending');
    }
    if (this.phase === 'recording') {
      return this.willCancel ? str('vn_release_to_cancel') : str('vn_swipe_cancel');
    }
    return str('vn_hold_hint');
  }

  @Builder
  private topControlsBar() {
    Row() {
      Blank();
      if (this.canSwitchCamera) {
        Row() {
          SymbolGlyph($r('sys.symbol.arrow_triangle_2_circlepath_camera'))
            .fontSize(this.layoutMetrics().compact ? 18 : 21).fontColor([Color.White]);
        }
        .width(this.layoutMetrics().topButtonSize)
        .height(this.layoutMetrics().topButtonSize)
        .borderRadius(this.layoutMetrics().topButtonSize / 2)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#33FFFFFF')
        .margin({ right: 10 })
        .enabled(this.phase === 'ready')
        .accessibilityText(this.useFront ? $r('app.string.vn_switch_rear') : $r('app.string.vn_switch_front'))
        .onClick((): void => { this.switchCamera(); });
      }
      // 点击热区交给容器：裸图标只有 22vp，在屏幕角落几乎点不中。
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(this.layoutMetrics().topIconSize).fontColor([Color.White]);
      }
      .width(this.layoutMetrics().topButtonSize)
      .height(this.layoutMetrics().topButtonSize)
      .borderRadius(this.layoutMetrics().topButtonSize / 2)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('#33FFFFFF')
      .accessibilityText($r('app.string.vn_close'))
      .onClick((): void => { this.cancelRecord(); });
    }
    .width('100%')
    .height(this.layoutMetrics().topBarHeight + (this.hoverMode ? 0 : this.topSafe))
    .padding({ left: 16, right: 12, top: this.hoverMode ? 8 : this.topSafe })
    .alignItems(VerticalAlign.Center);
  }

  build() {
    Stack() {
      // 悬停态折叠避让：圆形取景与进度环自动移至上半屏，控制按钮、计时与录制键留驻下半屏。
      FolderStack({ upperItems: ['video_note_upper_stage'] }) {
        Column() {
          Stack({ alignContent: Alignment.Center }) {
            // 60 秒进度环包在取景圆外面，录制时才可见。
            Progress({
              value: Math.min(this.elapsedMs / 1000, VIDEO_NOTE_MAX_SECONDS),
              total: VIDEO_NOTE_MAX_SECONDS,
              type: ProgressType.Ring
            })
              .width(this.layoutMetrics().ringSide).height(this.layoutMetrics().ringSide)
              .color(this.willCancel ? '#FF3B30' : '#3390EC')
              .backgroundColor('#33FFFFFF')
              .style({ strokeWidth: this.layoutMetrics().compact ? 3 : 4 })
              .visibility(this.phase === 'recording' || this.phase === 'sending'
                ? Visibility.Visible : Visibility.Hidden);
            Stack() {
              // TEXTURE 参与 ArkUI 合成，圆形裁剪才会生效；SURFACE 是独立图层，
              // 叠加裁剪/浮层后画面会变黑（参考 LiveStreamViewerPage 的同款说明）。
              XComponent({
                id: 'video_note_preview',
                type: XComponentType.TEXTURE,
                controller: this.controller
              })
                .width(this.layoutMetrics().previewSide).height(this.layoutMetrics().previewSide)
                // 取景框是正方形，旋转不影响构图。
                .rotate({ angle: this.previewRotation })
                .onLoad((): void => {
                  this.surfaceReady = true;
                  this.openCamera();
                })
                .onDestroy((): void => {
                  this.surfaceReady = false;
                });
            }
            .width(this.layoutMetrics().previewSide).height(this.layoutMetrics().previewSide)
            .borderRadius(this.layoutMetrics().previewSide / 2)
            .clip(true)
            .backgroundColor('#1C1C1E');
          }
          .width(this.layoutMetrics().ringSide).height(this.layoutMetrics().ringSide);
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding({
          top: this.hoverMode ? 12 : this.topSafe + this.layoutMetrics().topBarHeight,
          bottom: this.hoverMode ? 12 : this.layoutMetrics().recordOuterSize + this.layoutMetrics().bottomMargin + 64
        })
        .id('video_note_upper_stage');

        Column() {
          this.topControlsBar();

          Blank();

          Text(this.secondsLabel())
            .fontSize(this.layoutMetrics().compact ? 14 : 17).fontColor(Color.White)
            .margin({ top: this.layoutMetrics().timerTopMargin })
            .visibility(this.phase === 'recording' || this.phase === 'sending'
              ? Visibility.Visible : Visibility.Hidden);

          Text(this.hintText())
            .fontSize(this.layoutMetrics().compact ? 12 : 14)
            .fontColor(this.phase === 'error' ? '#FF3B30' : '#B0B3B8')
            .maxLines(this.layoutMetrics().compact ? 1 : 2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: this.layoutMetrics().hintTopMargin })
            .textAlign(TextAlign.Center)
            .padding({ left: this.layoutMetrics().compact ? 16 : 32, right: this.layoutMetrics().compact ? 16 : 32 });

          Stack({ alignContent: Alignment.Center }) {
            Circle({
              width: this.layoutMetrics().recordCircleSize,
              height: this.layoutMetrics().recordCircleSize
            })
              .fill(this.willCancel ? '#FF3B30' : '#3390EC')
              .opacity(this.phase === 'recording' ? 1 : 0.85);
            if (this.phase === 'sending') {
              LoadingProgress()
                .width(this.layoutMetrics().compact ? 22 : 28)
                .height(this.layoutMetrics().compact ? 22 : 28)
                .color(Color.White);
            } else {
              SymbolGlyph($r('sys.symbol.video_fill'))
                .fontSize(this.layoutMetrics().recordIconSize).fontColor([Color.White]);
            }
          }
          .width(this.layoutMetrics().recordOuterSize).height(this.layoutMetrics().recordOuterSize)
          .scale({
            x: this.phase === 'recording' ? 1.12 : 1,
            y: this.phase === 'recording' ? 1.12 : 1
          })
          .animation({ duration: 140, curve: Curve.EaseOut })
          .enabled(this.phase === 'ready' || this.phase === 'recording')
          .accessibilityText($r('app.string.vn_hold_to_record'))
          .onTouch((event: TouchEvent): void => { this.onRecordTouch(event); })
          .margin({ top: this.hoverMode ? 12 : 20, bottom: this.layoutMetrics().bottomMargin });
        }
        .width('100%').height('100%')
        .alignItems(HorizontalAlign.Center);
      }
      .enableAnimation(true)
      .autoHalfFold(true)
      .onHoverStatusChange((param: HoverEventParam): void => {
        this.hoverMode = param.isHoverMode;
      })
      .width('100%').height('100%');
    }
    .width('100%').height('100%')
    .backgroundColor('#F2000000');
  }
}
