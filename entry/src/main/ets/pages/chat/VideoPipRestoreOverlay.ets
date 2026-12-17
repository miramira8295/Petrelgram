import { common } from '@kit.AbilityKit';
import { ComponentContent, OverlayManager, UIContext } from '@kit.ArkUI';
import { MediaViewerOverlay, VIEWER_CHROME_ON_OPEN } from './MediaViewerOverlay';
import { FloatingVideoSource, registerPipFallbackViewer } from './VideoFloatingWindow';
import { ViewerForwardSource } from './ViewerForwardSession';
import { MessageEntry } from '../../store/MessageEntry';
import { AlbumGroup, collapseAlbums } from '../../util/collapseAlbums';
import { closeFloatingVideo, registerFloatingVideo, VideoPlaybackSnapshot } from '../../util/floatingVideoRuntime';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { restoreViewerSystemBars } from '../../util/systemBarsWindow';
import { QUALITY_AUTO } from '../../util/videoVariants';
import { logE } from '../../util/log';

class PipRestoreViewerArgs {
  controller: PipFallbackViewerController;
  entry: MessageEntry;
  groups: AlbumGroup[];
  source: FloatingVideoSource;
  snapshot: VideoPlaybackSnapshot;

  constructor(
    controller: PipFallbackViewerController,
    entry: MessageEntry,
    groups: AlbumGroup[],
    source: FloatingVideoSource,
    snapshot: VideoPlaybackSnapshot
  ) {
    this.controller = controller;
    this.entry = entry;
    this.groups = groups;
    this.source = source;
    this.snapshot = snapshot;
  }
}

class PipFallbackViewerController {
  private manager: OverlayManager | null = null;
  private context: UIContext | null = null;
  private content: ComponentContent<PipRestoreViewerArgs> | null = null;
  private unregister: (() => void) | null = null;

  open(context: UIContext, source: FloatingVideoSource, snapshot: VideoPlaybackSnapshot): boolean {
    const entry: MessageEntry | null | undefined = source.restoreEntry;
    if (entry === null || entry === undefined) {
      return false;
    }
    try {
      closeFloatingVideo();
      const messages: MessageEntry[] = [entry];
      const groups: AlbumGroup[] = collapseAlbums(messages);
      this.context = context;
      this.manager = context.getOverlayManager();
      this.content = new ComponentContent<PipRestoreViewerArgs>(
        context,
        wrapBuilder(buildPipRestoreViewer),
        new PipRestoreViewerArgs(this, entry, groups, source, snapshot)
      );
      this.manager.addComponentContent(this.content);
      this.unregister = registerFloatingVideo(
        (): void => { this.close(); },
        (): boolean => {
          this.close();
          return true;
        }
      );
      return true;
    } catch (error) {
      logE(`PipFallbackViewer.open failed: ${error}`);
      this.close();
      return false;
    }
  }

  close(): void {
    this.unregister?.();
    this.unregister = null;
    if (this.context !== null) {
      try {
        restoreViewerSystemBars(this.context.getHostContext() as common.UIAbilityContext);
      } catch (_) {}
      this.context = null;
    }
    const content = this.content;
    this.content = null;
    if (content !== null) {
      try {
        this.manager?.removeComponentContent(content);
      } catch (error) {
        logE(`PipFallbackViewer.remove failed: ${error}`);
      }
      content.dispose();
    }
    this.manager = null;
  }
}

const pipFallbackViewer: PipFallbackViewerController = new PipFallbackViewerController();

@ComponentV2
struct PipFallbackViewerHost {
  @Param controller: PipFallbackViewerController = pipFallbackViewer;
  @Param entry: MessageEntry | null = null;
  @Param groups: AlbumGroup[] = [];
  @Param source: FloatingVideoSource = {
    fileId: 0, fileSize: 0, mimeType: '', videoWidth: 0, videoHeight: 0,
    localPath: '', posterPath: '', title: ''
  };
  @Param snapshot: VideoPlaybackSnapshot = { positionMs: 0, speedIndex: 1, playing: false };
  @Local chromeVisible: boolean = VIEWER_CHROME_ON_OPEN;
  @Local videoLandscape: boolean = false;
  @Local topSafe: number = AppStorage.get<number>('topSafeHeight') ?? 0;

  private forwardSource(): ViewerForwardSource | null {
    const cid: number = this.source.chatId ?? 0;
    const mid: number = this.source.messageId ?? 0;
    if (cid === 0 || mid === 0) {
      return null;
    }
    return {
      chatId: cid,
      messageId: mid,
      threadRootId: this.source.threadRootId ?? 0,
      canRemoveCaption: true
    };
  }

  private showInChat(): void {
    const cid: number = this.source.chatId ?? 0;
    const mid: number = this.source.messageId ?? 0;
    this.controller.close();
    if (cid !== 0 && mid !== 0) {
      const params: Record<string, Object> = { 'chatId': cid, 'jumpTo': mid };
      navigateToChat(params).catch(logChatNavFailure);
    }
  }

  build() {
    Stack() {
      if (this.entry !== null) {
        MediaViewerOverlay({
          topSafe: this.topSafe,
          viewerMsgId: this.entry.id,
          onViewerMsgIdChange: (): void => {},
          chromeVisible: this.chromeVisible,
          onChromeVisibleChange: (visible: boolean): void => { this.chromeVisible = visible; },
          videoLandscape: this.videoLandscape,
          onVideoLandscapeChange: (landscape: boolean): void => { this.videoLandscape = landscape; },
          messages: [this.entry],
          groups: this.groups,
          initIdx: 0,
          initStartPositionMs: this.snapshot.positionMs,
          initStartSpeedIndex: this.snapshot.speedIndex,
          initStartPaused: !this.snapshot.playing,
          initHasVideoQuality: this.source.videoQuality !== undefined,
          initVideoQuality: this.source.videoQuality ?? QUALITY_AUTO,
          initVideoQualityManual: this.source.videoQualityManual ?? false,
          skipCloseFloatingOnAppear: true,
          store: null,
          chatId: this.source.chatId ?? 0,
          chatTitle: this.source.chatTitle ?? '',
          threadRootId: this.source.threadRootId ?? 0,
          nowSec: Math.floor(Date.now() / 1000),
          downloadsMode: true,
          canShowInChat: (this.source.chatId ?? 0) !== 0 && (this.source.messageId ?? 0) !== 0,
          resolveForwardSource: (): ViewerForwardSource | null => this.forwardSource(),
          onRequestClose: (): void => { this.controller.close(); },
          onShowInChat: (): void => { this.showInChat(); }
        });
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black);
  }
}

@Builder
function buildPipRestoreViewer(args: PipRestoreViewerArgs) {
  PipFallbackViewerHost({
    controller: args.controller,
    entry: args.entry,
    groups: args.groups,
    source: args.source,
    snapshot: args.snapshot
  });
}

export function installPipFallbackViewer(): void {
  registerPipFallbackViewer((context: UIContext, source: FloatingVideoSource, snapshot: VideoPlaybackSnapshot): boolean =>
    pipFallbackViewer.open(context, source, snapshot));
}
