import { display, PiPWindow, router } from '@kit.ArkUI';
import { FOLD_STATUS_UNKNOWN, shouldReopenCameraOnFoldStatus } from '../../util/foldHover';
import { readFoldStatusSafe } from '../../util/foldHoverRuntime';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { getCallSession } from '../../tdkit/Globals';
import { CallSession, CallSnapshot } from '../../services/CallSession';
import { systemPipManager } from '../../services/SystemPipManager';
import { AvatarView } from '../chatlist/AvatarView';
import {
  callPhaseLabel, callDurationLabel, callEndLabel
} from '../../util/callPresentation';
import { CALL_VIDEO_OFF, CALL_VIDEO_FRONT } from '../../services/CallMediaBridge';
import { str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { acquireBannerQuietReason } from '../../services/InAppBannerContext';
import { logE, logI } from '../../util/log';

const BG_COLOR: string = '#FF17212B';
const CONTROL_BG: string = '#33FFFFFF';
const DANGER: string = '#FFE5484D';
const ACCEPT: string = '#FF31C48D';

// 1对1 通话页：单页覆盖 拨出/来电/通话中/已结束 四态，状态由 CallSession 驱动。
@Entry
@Component
struct CallPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State snap: CallSnapshot | null = null;
  @State nowMs: number = 0;
  @State pipActive: boolean = false;
  @State hoverMode: boolean = false;
  private unsub: (() => void) | null = null;
  private tickTimer: number = -1;
  private closeTimer: number = -1;
  private remoteController: XComponentController = new XComponentController();
  private localController: XComponentController = new XComponentController();
  // 记录当前绑定的 surfaceId：重挂时旧组件的 onDestroy 可能晚于新组件的
  // onLoad 触发，无条件清零会抹掉新绑定（帧照刷、屏幕不显示）。
  private boundRemoteSurface: string = '0';
  private boundLocalSurface: string = '0';
  private releaseBannerQuiet: (() => void) | null = null;
  private foldModeCallback: ((mode: display.FoldDisplayMode) => void) | null = null;
  private foldStatusCallback: ((status: display.FoldStatus) => void) | null = null;
  private lastFoldStatus: number = FOLD_STATUS_UNKNOWN;
  private foldCameraTimer: number = -1;

  private clearFoldCameraTimer(): void {
    if (this.foldCameraTimer !== -1) {
      clearTimeout(this.foldCameraTimer);
      this.foldCameraTimer = -1;
    }
  }

  private scheduleFoldCameraRefresh(): void {
    const s: CallSnapshot | null = this.snap;
    if (s === null || s.phase !== 'active' || s.localVideoMode === CALL_VIDEO_OFF) {
      return;
    }
    this.clearFoldCameraTimer();
    this.foldCameraTimer = setTimeout((): void => {
      this.foldCameraTimer = -1;
      getCallSession().refreshLocalCameraOnFold();
    }, 260);
  }

  aboutToAppear(): void {
    this.lastFoldStatus = readFoldStatusSafe();
    try {
      if (display.isFoldable()) {
        const onMode = (_mode: display.FoldDisplayMode): void => {
          this.scheduleFoldCameraRefresh();
        };
        this.foldModeCallback = onMode;
        display.on('foldDisplayModeChange', onMode);

        const onStatus = (status: display.FoldStatus): void => {
          const nextStatus: number = Number(status);
          const prevStatus: number = this.lastFoldStatus;
          this.lastFoldStatus = nextStatus;
          if (shouldReopenCameraOnFoldStatus(prevStatus, nextStatus)) {
            this.scheduleFoldCameraRefresh();
          }
        };
        this.foldStatusCallback = onStatus;
        display.on('foldStatusChange', onStatus);
      }
    } catch (e) {
      logE(`CallPage fold listeners subscribe failed: ${(e as Error).message}`);
    }
    this.releaseBannerQuiet = acquireBannerQuietReason('call');
    const session: CallSession = getCallSession();
    this.unsub = session.subscribe((s: CallSnapshot): void => {
      this.snap = s;
      this.syncSystemPip();
      if (s.phase === 'ended' && this.closeTimer === -1) {
        systemPipManager.stopOwner('call_page');
        this.closeTimer = setTimeout((): void => {
          this.getUIContext().getRouter().back();
        }, 1500);
      }
    });
    this.tickTimer = setInterval((): void => {
      this.nowMs = Date.now();
      this.syncSystemPip();
    }, 1000);
    this.requestCallPermissions();
  }

  // 首次通话前申请麦克风（视频通话再加摄像头）。拒绝不阻断页面 ——
  // 无权限时对端听不到本端，由用户自行退出；后续可加显式提示。
  private requestCallPermissions(): void {
    const permissions: Permissions[] = ['ohos.permission.MICROPHONE'];
    if (this.snap !== null && this.snap.isVideo) {
      permissions.push('ohos.permission.CAMERA');
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      abilityAccessCtrl.createAtManager()
        .requestPermissionsFromUser(context, permissions)
        .catch((error: Error): void => {
          logE(`CallPage permission request failed: ${error.message}`);
        });
    } catch (e) {
      logE(`CallPage permission request threw: ${(e as Error).message}`);
    }
  }

  aboutToDisappear(): void {
    this.clearFoldCameraTimer();
    const onMode: ((mode: display.FoldDisplayMode) => void) | null = this.foldModeCallback;
    this.foldModeCallback = null;
    if (onMode !== null) {
      try {
        display.off('foldDisplayModeChange', onMode);
      } catch (e) {
        logE(`CallPage foldDisplayModeChange unsubscribe failed: ${(e as Error).message}`);
      }
    }
    const onStatus: ((status: display.FoldStatus) => void) | null = this.foldStatusCallback;
    this.foldStatusCallback = null;
    if (onStatus !== null) {
      try {
        display.off('foldStatusChange', onStatus);
      } catch (e) {
        logE(`CallPage foldStatusChange unsubscribe failed: ${(e as Error).message}`);
      }
    }
    this.releaseBannerQuiet?.();
    this.releaseBannerQuiet = null;
    systemPipManager.unregister('call_page');
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    if (this.tickTimer !== -1) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
    if (this.closeTimer !== -1) {
      clearTimeout(this.closeTimer);
      this.closeTimer = -1;
    }
  }

  // 尚无悬浮窗/最小化形态：返回即结束通话，避免离开页面后通话变成
  // 无法找回的"孤儿"。响铃中返回视为拒接。
  onBackPress(): boolean {
    const s = this.snap;
    if (s === null || s.phase === 'ended' || s.phase === 'idle') {
      return false;
    }
    if (s.phase === 'ringing') {
      getCallSession().decline();
    } else {
      getCallSession().hangup();
    }
    return false; // 挂断后仍允许返回
  }

  private statusLine(): string {
    const s = this.snap;
    if (s === null) {
      return '';
    }
    if (s.phase === 'ended') {
      return callEndLabel(s.endReason, s.errorText);
    }
    if (s.phase === 'active') {
      return callDurationLabel(s.startedAtMs, this.nowMs === 0 ? Date.now() : this.nowMs);
    }
    return callPhaseLabel(s.phase, s.isVideo, s.peerRinging);
  }

  private videoActive(): boolean {
    const s = this.snap;
    return s !== null && s.phase === 'active' &&
      (s.remoteVideoActive || s.localVideoMode !== CALL_VIDEO_OFF);
  }

  private syncSystemPip(): void {
    const s = this.snap;
    if (s === null || s.phase === 'ended' || s.phase === 'idle' || s.callId === 0) {
      systemPipManager.unregister('call_page');
      return;
    }
    const isVideoSurface = this.videoActive();
    systemPipManager.registerOrUpdate({
      ownerId: 'call_page',
      kind: isVideoSurface ? 'call_video' : 'call_voice',
      templateType: PiPWindow.PiPTemplateType.VIDEO_CALL,
      controlGroups: [
        PiPWindow.VideoCallControlGroup.MICROPHONE_SWITCH,
        PiPWindow.VideoCallControlGroup.CAMERA_SWITCH,
        PiPWindow.VideoCallControlGroup.HANG_UP_BUTTON
      ],
      contentWidth: isVideoSurface ? 720 : 640,
      contentHeight: isVideoSurface ? 1280 : 360,
      autoStartEnabled: true,
      audioCard: isVideoSurface ? undefined : {
        title: s.peerName !== '' ? s.peerName : str('pp_call'),
        subtitle: this.statusLine(),
        badge: str('pp_call'),
        accentColor: '#FF31C48D'
      },
      initialControlStatuses: [
        {
          controlType: PiPWindow.PiPControlType.MICROPHONE_SWITCH,
          status: s.muted ? PiPWindow.PiPControlStatus.CLOSE : PiPWindow.PiPControlStatus.OPEN
        },
        {
          controlType: PiPWindow.PiPControlType.CAMERA_SWITCH,
          status: s.localVideoMode !== CALL_VIDEO_OFF
            ? PiPWindow.PiPControlStatus.OPEN : PiPWindow.PiPControlStatus.CLOSE
        }
      ],
      onAttachPipSurface: (surfaceId: string): void => {
        if (this.videoActive()) {
          getCallSession().setRemoteSurface(surfaceId);
        }
      },
      onDetachPipSurface: (): void => {
        if (this.boundRemoteSurface !== '0') {
          getCallSession().setRemoteSurface(this.boundRemoteSurface);
        }
      },
      onPipActiveChanged: (active: boolean): void => {
        this.pipActive = active;
      },
      onControlEvent: (event: PiPWindow.ControlEventParam): void => {
        const cur = this.snap;
        if (event.controlType === PiPWindow.PiPControlType.MICROPHONE_SWITCH) {
          getCallSession().toggleMute();
        } else if (event.controlType === PiPWindow.PiPControlType.CAMERA_SWITCH && cur !== null) {
          getCallSession().setVideoMode(
            cur.localVideoMode === CALL_VIDEO_OFF ? CALL_VIDEO_FRONT : CALL_VIDEO_OFF
          );
        } else if (event.controlType === PiPWindow.PiPControlType.HANG_UP_BUTTON) {
          getCallSession().hangup();
        }
      }
    });
  }

  // 图标一律用仓库其它页面验证过的符号名（无效符号名会静默画成空白）。
  @Builder
  roundControl(symbol: string, label: string, bg: string, rotateDeg: number, onTap: () => void) {
    Column({ space: 6 }) {
      Column() {
        SymbolGlyph($r(symbol)).fontSize(24).fontColor([Color.White])
          .rotate({ angle: rotateDeg });
      }
      .width(52).height(52).borderRadius(26)
      .backgroundColor(bg)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => { onTap(); });
      if (label !== '') {
        Text(label).fontSize(11).fontColor('#B8C4CF');
      }
    }
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  identityHeader() {
    Column({ space: 12 }) {
      AvatarView({
        avatarPath: '', initials: this.snap !== null && this.snap.peerName !== ''
          ? this.snap.peerName.substring(0, 1).toUpperCase() : '?',
        colorSeed: this.snap !== null ? this.snap.peerUserId : 0,
        avatarSize: 96
      });
      Text(this.snap !== null && this.snap.peerName !== '' ? this.snap.peerName : $r('app.string.pp_call'))
        .fontSize(24).fontWeight(FontWeight.Bold).fontColor(Color.White)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '86%' });
      Text(this.statusLine())
        .fontSize(15).fontColor('#B8C4CF');
      if (this.snap !== null && this.snap.phase === 'active' && this.snap.emojis.length > 0) {
        // 端到端加密校验 emoji：双方一致即链路未被中间人替换。
        Text(this.snap.emojis.join(' ')).fontSize(18).margin({ top: 2 });
      }
    }
    .alignItems(HorizontalAlign.Center);
  }

  // 有状态的按钮必须是无参 builder 直接读 this.snap：@Builder 的值参数
  // 不随 @State 变化重新求值（见 ChatProfilePage.muteButton 的同款注释）。
  @Builder
  muteControl() {
    Column({ space: 6 }) {
      Column() {
        SymbolGlyph($r('sys.symbol.mic')).fontSize(24)
          .fontColor([this.snap !== null && this.snap.muted ? Color.Black : Color.White]);
      }
      .width(52).height(52).borderRadius(26)
      .backgroundColor(this.snap !== null && this.snap.muted ? '#E6FFFFFF' : CONTROL_BG)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => { getCallSession().toggleMute(); });
      Text(this.snap !== null && this.snap.muted ? $r('app.string.cp_unmute') : $r('app.string.cp_mute'))
        .fontSize(11).fontColor('#B8C4CF');
    }
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  speakerControl() {
    Column({ space: 6 }) {
      Column() {
        SymbolGlyph($r('sys.symbol.speaker')).fontSize(24)
          .fontColor([this.snap !== null && this.snap.speakerOn ? Color.Black : Color.White]);
      }
      .width(52).height(52).borderRadius(26)
      .backgroundColor(this.snap !== null && this.snap.speakerOn ? '#E6FFFFFF' : CONTROL_BG)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => { getCallSession().toggleSpeaker(); });
      Text($r('app.string.call_speaker')).fontSize(11).fontColor('#B8C4CF');
    }
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  videoToggleControl() {
    Column({ space: 6 }) {
      Column() {
        SymbolGlyph($r('sys.symbol.video')).fontSize(24)
          .fontColor([this.snap !== null && this.snap.localVideoMode !== CALL_VIDEO_OFF
            ? Color.Black : Color.White]);
      }
      .width(52).height(52).borderRadius(26)
      .backgroundColor(this.snap !== null && this.snap.localVideoMode !== CALL_VIDEO_OFF
        ? '#E6FFFFFF' : CONTROL_BG)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        const s = this.snap;
        if (s !== null) {
          getCallSession().setVideoMode(
            s.localVideoMode === CALL_VIDEO_OFF ? CALL_VIDEO_FRONT : CALL_VIDEO_OFF);
        }
      });
      Text(this.snap !== null && this.snap.localVideoMode !== CALL_VIDEO_OFF ? $r('app.string.call_video_off') : $r('app.string.storage_video'))
        .fontSize(11).fontColor('#B8C4CF');
    }
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  activeControls() {
    Row({ space: 14 }) {
      this.muteControl();
      this.speakerControl();
      this.videoToggleControl();
      if (this.snap !== null && this.snap.localVideoMode !== CALL_VIDEO_OFF) {
        this.roundControl('sys.symbol.arrow_clockwise', str('call_switch'), CONTROL_BG, 0,
          (): void => { getCallSession().switchCamera(); });
      }
      // phone_fill 旋转 135° 作挂断（repo 无验证过的 phone_down 符号）。
      this.roundControl('sys.symbol.phone_fill', str('call_hang_up'), DANGER, 135,
        (): void => { getCallSession().hangup(); });
    }
    .justifyContent(FlexAlign.Center);
  }

  @Builder
  ringingControls() {
    Row() {
      this.roundControl('sys.symbol.phone_fill', str('ga_decline'), DANGER, 135,
        (): void => { getCallSession().decline(); });
      Blank().layoutWeight(1);
      this.roundControl(
        this.snap !== null && this.snap.isVideo ? 'sys.symbol.video' : 'sys.symbol.phone_fill',
        str('call_answer'), ACCEPT, 0,
        (): void => { getCallSession().accept(); });
    }
    .width('62%');
  }

  @Builder
  dialingControls() {
    this.roundControl('sys.symbol.phone_fill', str('call_hang_up'), DANGER, 135,
      (): void => { getCallSession().hangup(); });
  }

  build() {
    Column() {
      FolderStack({ upperItems: ['call_upper_stage'] }) {
        // 悬停态自动移至上半屏：远端视频 + 本地画中画 + 通话对象信息 + 系统小窗入口。
        Stack({ alignContent: Alignment.TopStart }) {
          // 远端视频全屏（TEXTURE 参与 ArkUI 合成，覆盖层才能正常显示）。
          if (this.videoActive()) {
            XComponent({
              id: 'call_remote_video',
              type: XComponentType.TEXTURE,
              controller: this.remoteController
            })
              .onLoad((): void => {
                const surfaceId: string = this.remoteController.getXComponentSurfaceId();
                this.boundRemoteSurface = surfaceId;
                logI(`CallPage remote surface bind ${surfaceId}`);
                if (!this.pipActive) {
                  getCallSession().setRemoteSurface(surfaceId);
                }
              })
              .onDestroy((): void => {
                // 仅当仍绑定着本组件的 surface 时才清除，避免抹掉重挂后的新绑定。
                const surfaceId: string = this.remoteController.getXComponentSurfaceId();
                if (this.boundRemoteSurface === surfaceId) {
                  this.boundRemoteSurface = '0';
                  logI(`CallPage remote surface clear ${surfaceId}`);
                  getCallSession().setRemoteSurface('0');
                }
              })
              .width('100%').height('100%');
          }
          Column() {
            this.identityHeader();
          }
          .width('100%').height('100%')
          .padding({ top: this.hoverMode ? 12 : this.topSafe + 46 })
          .justifyContent(this.hoverMode ? FlexAlign.Center : FlexAlign.Start)
          .alignItems(HorizontalAlign.Center);
          // 本地预览小窗（右上角）。
          if (this.snap !== null && this.snap.localVideoMode !== CALL_VIDEO_OFF &&
            this.snap.phase === 'active') {
            XComponent({
              id: 'call_local_preview',
              type: XComponentType.TEXTURE,
              controller: this.localController
            })
              .onLoad((): void => {
                const surfaceId: string = this.localController.getXComponentSurfaceId();
                this.boundLocalSurface = surfaceId;
                logI(`CallPage local surface bind ${surfaceId}`);
                getCallSession().setLocalSurface(surfaceId);
              })
              .onDestroy((): void => {
                const surfaceId: string = this.localController.getXComponentSurfaceId();
                if (this.boundLocalSurface === surfaceId) {
                  this.boundLocalSurface = '0';
                  logI(`CallPage local surface clear ${surfaceId}`);
                  getCallSession().setLocalSurface('0');
                }
              })
              .width(104).height(150)
              .borderRadius(10)
              .clip(true)
              .position({ x: '68%', y: this.hoverMode ? 12 : this.topSafe + 12 });
          }
          if (systemPipManager.isSupported() && this.snap !== null &&
            this.snap.phase !== 'ended' && this.snap.phase !== 'idle') {
            Button() {
              SymbolGlyph($r('sys.symbol.plus_square_on_square'))
                .fontSize(20).fontColor([Color.White]);
            }
            .width(40).height(40).borderRadius(20)
            .backgroundColor(CONTROL_BG)
            .position({ x: 16, y: this.hoverMode ? 12 : this.topSafe + 12 })
            .onClick((): void => {
              this.syncSystemPip();
              systemPipManager.startManual('call_page');
            });
          }
        }
        .width('100%').height('100%')
        .id('call_upper_stage');

        // 悬停态自动落入下半屏操作区：接听/挂断/静音/免提/切换摄像头按钮。
        Column() {
          if (this.snap !== null && this.snap.phase === 'ringing') {
            this.ringingControls();
          } else if (this.snap !== null &&
            (this.snap.phase === 'dialing' || this.snap.phase === 'connecting')) {
            this.dialingControls();
          } else if (this.snap !== null && this.snap.phase === 'active') {
            this.activeControls();
          }
        }
        .width('100%').height('100%')
        .justifyContent(this.hoverMode ? FlexAlign.Center : FlexAlign.End)
        .padding({ bottom: this.hoverMode ? this.bottomSafe + 16 : this.bottomSafe + 42 })
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent);
      }
      .alignContent(Alignment.TopStart)
      .enableAnimation(true)
      .autoHalfFold(true)
      .onHoverStatusChange((param: HoverEventParam): void => {
        this.hoverMode = param.isHoverMode;
      })
      .width('100%').height('100%');
    }
    .width('100%').height('100%')
    .backgroundColor(BG_COLOR)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
