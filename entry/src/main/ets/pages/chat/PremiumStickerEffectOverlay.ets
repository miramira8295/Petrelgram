import { componentUtils, UIContext } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { getTdClient } from '../../tdkit/Globals';
import { ChatEnvMirror } from '../../util/chatEnvMirror';
import {
  computePremiumEffectRect, invalidatePremiumEffectPath, PremiumEffectPlacement,
  resolvePremiumStickerEffectPath, StickerAnchorRect
} from '../../util/premiumStickerEffect';
import { tgsPowerSuspended } from '../../util/tgsPowerGate';
import { logW } from '../../util/log';
import { TgsNativeStickerView } from './TgsNativeStickerView';

interface MeasuredAnchor {
  anchor: StickerAnchorRect;
  hostW: number;
  hostH: number;
}

function localFileExists(path: string): boolean {
  if (path === '') {
    return false;
  }
  try {
    return fileIo.accessSync(path);
  } catch (_e) {
    return false;
  }
}

const PREMIUM_EFFECT_MAX_DURATION_MS: number = 4500;
let nextHostNodeSeq: number = 0;

@ObservedV2
export class PremiumStickerEffectController {
  readonly hostNodeId: string = `premium_effect_host_${++nextHostNodeSeq}`;
  @Trace active: boolean = false;
  @Trace playToken: number = 0;
  @Trace tgsPath: string = '';
  @Trace xVp: number = 0;
  @Trace yVp: number = 0;
  @Trace scrollDeltaY: number = 0;
  @Trace sizeVp: number = 0;
  @Trace mirror: boolean = false;

  private currentFileId: number = 0;
  private anchorNodeId: string = '';
  private initialAnchorY: number = 0;
  private requestSeq: number = 0;
  private safetyTimer: number = -1;

  private clearSafetyTimer(): void {
    if (this.safetyTimer !== -1) {
      clearTimeout(this.safetyTimer);
      this.safetyTimer = -1;
    }
  }

  private measureAnchorRect(
    uiContext: UIContext,
    anchorNodeId: string,
    allowOffscreen: boolean
  ): MeasuredAnchor | null {
    try {
      const utils = uiContext.getComponentUtils();
      const hostInfo: componentUtils.ComponentInfo = utils.getRectangleById(this.hostNodeId);
      const anchorInfo: componentUtils.ComponentInfo = utils.getRectangleById(anchorNodeId);
      const hostW: number = uiContext.px2vp(hostInfo.size.width);
      const hostH: number = uiContext.px2vp(hostInfo.size.height);
      const anchorW: number = uiContext.px2vp(anchorInfo.size.width);
      const anchorH: number = uiContext.px2vp(anchorInfo.size.height);
      if (hostW <= 0 || hostH <= 0 || anchorW <= 0 || anchorH <= 0) {
        return null;
      }
      const anchorX: number = uiContext.px2vp(anchorInfo.windowOffset.x - hostInfo.windowOffset.x);
      const anchorY: number = uiContext.px2vp(anchorInfo.windowOffset.y - hostInfo.windowOffset.y);
      if (!allowOffscreen && (anchorY + anchorH < 0 || anchorY > hostH)) {
        return null;
      }
      return {
        anchor: {
          x: anchorX,
          y: anchorY,
          width: anchorW,
          height: anchorH
        },
        hostW: hostW,
        hostH: hostH
      };
    } catch (_e) {
      return null;
    }
  }

  play(
    uiContext: UIContext,
    anchorNodeId: string,
    fileId: number,
    knownPath: string,
    isOutgoing: boolean,
    env: ChatEnvMirror
  ): void {
    if (fileId <= 0 || tgsPowerSuspended(env, 'sticker')) {
      return;
    }
    const seq: number = ++this.requestSeq;
    const initialAnchor: MeasuredAnchor | null =
      this.measureAnchorRect(uiContext, anchorNodeId, false);
    if (initialAnchor === null) {
      return;
    }
    const startWithPath = (path: string): void => {
      if (seq !== this.requestSeq || path === '' || tgsPowerSuspended(env, 'sticker')) {
        return;
      }
      const measured: MeasuredAnchor | null =
        this.measureAnchorRect(uiContext, anchorNodeId, false);
      if (measured === null) {
        return;
      }
      const placement: PremiumEffectPlacement =
        computePremiumEffectRect(measured.anchor, measured.hostW, measured.hostH, isOutgoing);
      this.clearSafetyTimer();
      this.currentFileId = fileId;
      this.anchorNodeId = anchorNodeId;
      this.initialAnchorY = measured.anchor.y;
      this.scrollDeltaY = 0;
      this.xVp = placement.x;
      this.yVp = placement.y;
      this.sizeVp = placement.size;
      this.mirror = placement.mirror;
      this.tgsPath = path;
      this.playToken++;
      this.active = true;
      this.safetyTimer = setTimeout((): void => {
        if (seq === this.requestSeq) {
          logW(`[PremiumEffect] timeout fileId=${fileId} size=${this.sizeVp} mirror=${this.mirror}`);
          this.stop();
        }
      }, PREMIUM_EFFECT_MAX_DURATION_MS);
    };

    if (knownPath !== '' && localFileExists(knownPath)) {
      startWithPath(knownPath);
      return;
    }
    resolvePremiumStickerEffectPath(getTdClient(), fileId, knownPath, localFileExists).then((path: string): void => {
      startWithPath(path);
    });
  }

  onTimelineScroll(uiContext: UIContext, offset: number): void {
    if (!this.active) {
      return;
    }
    if (this.anchorNodeId !== '') {
      const measured: MeasuredAnchor | null = this.measureAnchorRect(uiContext, this.anchorNodeId, true);
      if (measured !== null) {
        const nextDelta: number = measured.anchor.y - this.initialAnchorY;
        if (Math.abs(nextDelta - this.scrollDeltaY) > 0.25) {
          this.scrollDeltaY = nextDelta;
        }
        return;
      }
    }
    if (offset !== 0 && Number.isFinite(offset)) {
      this.scrollDeltaY -= offset;
    }
  }

  handleRenderFailed(): void {
    const failedFileId: number = this.currentFileId;
    const failedPath: string = this.tgsPath;
    if (failedFileId > 0) {
      invalidatePremiumEffectPath(failedFileId);
    }
    logW(`[PremiumEffect] render failed fileId=${failedFileId} path=${failedPath}`);
    this.stop();
  }

  stop(): void {
    this.requestSeq++;
    this.clearSafetyTimer();
    this.active = false;
    this.tgsPath = '';
    this.currentFileId = 0;
    this.anchorNodeId = '';
    this.initialAnchorY = 0;
    this.scrollDeltaY = 0;
  }

  reset(): void {
    this.stop();
    this.xVp = 0;
    this.yVp = 0;
    this.sizeVp = 0;
    this.mirror = false;
  }
}

@ComponentV2
export struct PremiumStickerEffectOverlay {
  @Require @Param controller: PremiumStickerEffectController;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.controller.active && this.controller.tgsPath !== '') {
        TgsNativeStickerView({
          tgsPath: this.controller.tgsPath,
          replayToken: this.controller.playToken,
          boxWidth: this.controller.sizeVp,
          boxHeight: this.controller.sizeVp,
          powerCategory: 'sticker',
          chatTimeline: false,
          bypassChatGate: true,
          mirrorX: this.controller.mirror,
          passthroughTouch: true,
          playOnce: false,
          loop: false,
          onFinished: (): void => { this.controller.stop(); },
          onFailed: (): void => {
            this.controller.handleRenderFailed();
          }
        })
          .position({ x: this.controller.xVp, y: this.controller.yVp })
          .translate({ y: this.controller.scrollDeltaY })
          .enabled(false)
          .hitTestBehavior(HitTestMode.None);
      }
    }
    .id(this.controller.hostNodeId)
    .width('100%')
    .height('100%')
    .clip(true)
    .enabled(false)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no');
  }
}
