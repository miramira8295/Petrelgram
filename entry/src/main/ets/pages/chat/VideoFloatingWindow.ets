import { ComponentContent, OverlayManager, UIContext } from '@kit.ArkUI';
import { VideoPlayerHost } from './VideoPlayerHost';
import { MessageEntry } from '../../store/MessageEntry';
import {
  closeFloatingVideo, registerFloatingVideo, handoffVideoPlayback,
  VideoPlaybackControls, VideoPlaybackSnapshot
} from '../../util/floatingVideoRuntime';
import { logE } from '../../util/log';
import { systemPipManager } from '../../services/SystemPipManager';

export interface FloatingVideoSource {
  fileId: number;
  fileSize: number;
  mimeType: string;
  videoWidth: number;
  videoHeight: number;
  localPath: string;
  posterPath: string;
  title: string;
  restoreEntry?: MessageEntry | null;
  chatId?: number;
  chatTitle?: string;
  messageId?: number;
  threadRootId?: number;
  videoQuality?: number;
  videoQualityManual?: boolean;
  onRestore?: (snapshot: VideoPlaybackSnapshot) => boolean;
}

export type PipFallbackViewerOpener = (
  context: UIContext,
  source: FloatingVideoSource,
  snapshot: VideoPlaybackSnapshot
) => boolean;

let fallbackViewerOpener: PipFallbackViewerOpener | null = null;

export function registerPipFallbackViewer(opener: PipFallbackViewerOpener): void {
  fallbackViewerOpener = opener;
}

class FloatingVideoArgs {
  controller: VideoFloatingWindowController;
  source: FloatingVideoSource;
  snapshot: VideoPlaybackSnapshot;
  owner: number;
  constructor(controller: VideoFloatingWindowController, source: FloatingVideoSource, snapshot: VideoPlaybackSnapshot, owner: number) {
    this.controller = controller;
    this.source = source;
    this.snapshot = snapshot;
    this.owner = owner;
  }
}

export class VideoFloatingWindowController {
  private manager: OverlayManager | null = null;
  private generation: number = 0;
  private context: UIContext | null = null;
  private content: ComponentContent<FloatingVideoArgs> | null = null;
  private unregister: (() => void) | null = null;
  private controls: VideoPlaybackControls | null = null;
  private collapse: () => boolean = (): boolean => false;
  private activated: boolean = false;
  private onActivate: (() => void) | null = null;

  show(context: UIContext, source: FloatingVideoSource, playback: VideoPlaybackControls): boolean {
    if (!systemPipManager.isSupported()) {
      return false;
    }
    try {
      return handoffVideoPlayback(playback, (snapshot: VideoPlaybackSnapshot): boolean => {
        closeFloatingVideo();
        this.context = context;
        this.manager = context.getOverlayManager();
        this.content = new ComponentContent<FloatingVideoArgs>(context, wrapBuilder(buildFloatingVideo),
          new FloatingVideoArgs(this, source, snapshot, ++this.generation));
        this.manager.addComponentContent(this.content);
        return true;
      }, (): void => {
        this.activated = true;
        this.onActivate?.();
        this.unregister = registerFloatingVideo((): void => { this.close(); }, (): boolean => this.collapse());
      });
    } catch (error) {
      logE(`VideoFloating.show failed: ${error}`);
      this.close();
      return false;
    }
  }

  isCurrent(owner: number): boolean { return owner === this.generation; }

  bindActivation(owner: number, callback: () => void): void {
    if (!this.isCurrent(owner)) { return; }
    this.onActivate = callback;
    if (this.activated) { callback(); }
  }

  bindControls(owner: number, controls: VideoPlaybackControls | null): void {
    if (this.isCurrent(owner)) { this.controls = controls; }
  }
  bindCollapse(owner: number, collapse: () => boolean): void {
    if (this.isCurrent(owner)) { this.collapse = collapse; }
  }

  close(): void {
    this.activated = false;
    this.onActivate = null;
    this.unregister?.();
    this.unregister = null;
    this.controls?.stop();
    this.controls = null;
    this.generation++;
    this.context = null;
    this.collapse = (): boolean => false;
    const content = this.content;
    this.content = null;
    if (content !== null) {
      try { this.manager?.removeComponentContent(content); }
      catch (error) { logE(`VideoFloating.remove failed: ${error}`); }
      content.dispose();
    }
    this.manager = null;
  }
}

export const floatingVideoWindow: VideoFloatingWindowController = new VideoFloatingWindowController();

@Component
struct FloatingVideoOverlay {
  controller: VideoFloatingWindowController = floatingVideoWindow;
  source: FloatingVideoSource = {
    fileId: 0, fileSize: 0, mimeType: '', videoWidth: 0, videoHeight: 0,
    localPath: '', posterPath: '', title: ''
  };
  snapshot: VideoPlaybackSnapshot = { positionMs: 0, speedIndex: 1, playing: false };
  owner: number = 0;
  @State ready: boolean = false;
  private controls: VideoPlaybackControls | null = null;

  aboutToAppear(): void {
    this.controller.bindActivation(this.owner, (): void => { this.ready = true; });
    this.controller.bindCollapse(this.owner, (): boolean => false);
  }

  aboutToDisappear(): void {
    this.controller.bindCollapse(this.owner, (): boolean => false);
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Stack() {
          if (this.ready) {
            VideoPlayerHost({
              fileId: this.source.fileId, fileSize: this.source.fileSize, mimeType: this.source.mimeType,
              videoWidth: this.source.videoWidth, videoHeight: this.source.videoHeight,
              localPath: this.source.localPath, posterPath: this.source.posterPath,
              startPositionMs: this.snapshot.positionMs, startSpeedIndex: this.snapshot.speedIndex,
              startPaused: !this.snapshot.playing, appOnly: false,
              showControls: false, compactMode: false, landscape: false,
              autoEnterPipOnPrepared: true,
              onPlaybackControls: (controls: VideoPlaybackControls | null): void => {
                this.controls = controls;
                this.controller.bindControls(this.owner, controls);
              },
              onPipStateChanged: (active: boolean, restored: boolean): void => {
                if (!active && restored) {
                  const snap: VideoPlaybackSnapshot = this.controls?.snapshot() ?? this.snapshot;
                  const ui: UIContext = this.getUIContext();
                  const src: FloatingVideoSource = this.source;
                  this.controller.close();
                  if (src.onRestore?.(snap) === true) {
                    return;
                  }
                  fallbackViewerOpener?.(ui, src, snap);
                }
              },
              onPipDismissed: (): void => { this.controller.close(); },
              onAutoPipFailed: (): void => { this.controller.close(); }
            });
          }
        }
        .width(240)
        .height(135);
      }
      .width(240)
      .height(135)
      .backgroundColor(Color.Transparent)
      .opacity(0)
      .hitTestBehavior(HitTestMode.None);
    }
    .width('100%').height('100%')
    .backgroundColor(Color.Transparent)
    .hitTestBehavior(HitTestMode.None);
  }
}

@Builder
function buildFloatingVideo(args: FloatingVideoArgs) {
  Stack() {
    FloatingVideoOverlay({ controller: args.controller, source: args.source, snapshot: args.snapshot, owner: args.owner });
  }.width('100%').height('100%').hitTestBehavior(HitTestMode.Transparent);
}
