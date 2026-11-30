import { showToast } from '../../util/toast';
import { SaveableEntry } from '../../util/selectionSave';
// 显式远端保存由下载服务跟踪 TDLib 文件，页面保留取消相册保存意图的句柄。
// 自动保存队列和文档的下载后打开仍跟随聊天页面的消息快照。
import { common } from '@kit.AbilityKit';
import { MessageStore } from '../../store/MessageStore';
import { MessageEntry } from '../../store/MessageEntry';
import { mediaEntryIsVideo } from '../../util/mediaEntryKind';
import { FileSaveProgress, saveMediaToGallery } from '../../util/mediaSaver';
import {
  DownloadSaveNotification, downloadSaveService
} from '../../services/DownloadSaveNotification';
import { openLocalFile } from '../../util/openLocalFile';
import { fileOpenMimeType } from '../../util/fileMessage';
import { autosaveEnabled } from '../../store/AppSettings';
import { str } from '../../util/strings';
import { logE } from '../../util/log';

// 宿主（ChatPage）暴露给控制器的那一小片接口，全是箭头函数字段——取值器读
// 页面当下的真值，本类不缓存。仿 AttachActions 的 AttachActionsHost。
export interface MediaSaveStateHost {
  // 页面绑定时取得当前 UIAbilityContext。
  context: () => common.UIAbilityContext;
  // 当前 MessageStore；路由切换途中可能为 null。
  store: () => MessageStore | null;
  // 当前会话 id。saveViewerMedia/onFileSave 里 `downloadSaveService.
  // saveRemoteFile(ctx, fileId, this.chatId, ...)` 用它。
  chatId: () => number;
  // 对应原 `this.messages.find((x) => x.id === messageId)`——按 id 在页面
  // 当前消息列表里查一条，找不到回 undefined（与数组 `.find` 原生返回类型
  // 一致，不改成 null）。onFileTap/onFileSave 使用。
  findMsg: (messageId: number) => MessageEntry | undefined;
  // 对应原 `this.messages`——页面当下最新的消息列表（不是调用时传入的
  // `list` 参数）。仅 processAutomaticGallerySave 的两处递归续体使用，每次
  // 现取，不缓存、不把 `list` 闭包捕获后继续往下传。
  latestMessages: () => MessageEntry[];
}

export class MediaSaveState {
  // ——— 内部机件：普通类，字段都不加装饰器 ———

  private cancelViewerGallerySave: (() => void) | null = null;
  // 新消息自动保存到相册的队列 + in-flight 闸门。
  private autoSavePendingIds: number[] = [];
  // 多选保存（issue #199）手动排进相册队列的 id：这些不受「只存收到的」限制。
  private manualGalleryIds: Set<number> = new Set<number>();
  private autoSaveInFlight: boolean = false;
  // 文档下载后自动打开的等待句柄 + in-flight 闸门。
  private pendingFileOpenId: number = 0;
  private fileOpenInFlightId: number = 0;
  private fileOpenGeneration: number = 0;

  // 未 bind 时的空宿主：字段类型非空，且控制器在 aboutToAppear 之前就已经被
  // 构造出来（页面的字段初始化器 new）。取值器返回的都是「什么都还没有」的
  // 值；`context` 用一个空对象强转占位——真实调用发生在消息快照到达/用户
  // 点开查看器之后，严格晚于页面 bind() 完成，这个占位值永远不会被真正
  // 用到。
  private host: MediaSaveStateHost = {
    context: (): common.UIAbilityContext => ({} as common.UIAbilityContext),
    store: (): MessageStore | null => null,
    chatId: (): number => 0,
    findMsg: (_messageId: number): MessageEntry | undefined => undefined,
    latestMessages: (): MessageEntry[] => []
  };

  // ChatPage.aboutToAppear 里调一次。
  bind(host: MediaSaveStateHost): void {
    this.host = host;
  }

  private saveMediaTo(ctx: common.UIAbilityContext, path: string, isVideo: boolean,
    fileName: string, toFiles: boolean, progress?: FileSaveProgress): void {
    if (toFiles) {
      const name: string = fileName.trim() !== ''
        ? fileName : path.substring(path.lastIndexOf('/') + 1);
      downloadSaveService.saveDownloadedFile(ctx, path, name);
      return;
    }
    saveMediaToGallery(ctx, path, isVideo, progress);
  }

  saveMediaEntry(e: MessageEntry, toFiles: boolean): void {
    const ctx = this.host.context();
    const video: boolean = mediaEntryIsVideo(e);
    const fileId: number = video ? e.videoFileId : e.photoFullFileId;
    const fileName: string = video ? e.videoFileName : '';
    const displayName: string = fileName.trim() || str(video ? 'storage_video' : 'storage_photo');
    // Prefer the original image. Use the preview only when there is no original file to fetch.
    const path: string = video ? e.videoPath : (e.photoFullPath || (fileId === 0 ? e.photoPath : ''));
    if (path !== '') {
      this.saveMediaTo(ctx, path, video, fileName, toFiles,
        toFiles ? undefined : new DownloadSaveNotification(displayName));
      return;
    }
    if (fileId <= 0) {
      showToast(video ? $r('app.string.cp_file_unavailable') : $r('app.string.cp_photo_not_available'), 1800);
      return;
    }
    if (toFiles) {
      downloadSaveService.saveRemoteFile(ctx, fileId, this.host.chatId(), e.id, displayName);
    } else {
      this.cancelViewerGallerySave?.();
      this.cancelViewerGallerySave = downloadSaveService.saveRemoteToGallery(
        ctx, fileId, this.host.chatId(), e.id, displayName, video);
    }
    showToast(video ? $r('app.string.cp_video_downloading_save') : $r('app.string.cp_photo_downloading_save'),
      video ? 2500 : 2200);
  }

  private processAutomaticGallerySave(list: MessageEntry[]): void {
    if (this.autoSaveInFlight || this.autoSavePendingIds.length === 0) { return; }
    let target: MessageEntry | undefined = undefined;
    let path: string = '';
    let video: boolean = false;
    for (const messageId of this.autoSavePendingIds) {
      const entry = list.find((item: MessageEntry): boolean => item.id === messageId);
      if (entry === undefined || (entry.isOutgoing && !this.manualGalleryIds.has(messageId)) ||
        (entry.contentType !== 'photo' && entry.contentType !== 'video' &&
          entry.contentType !== 'videoNote')) {
        this.autoSavePendingIds = this.autoSavePendingIds.filter((id: number): boolean => id !== messageId);
        continue;
      }
      if (entry.contentType === 'video' || entry.contentType === 'videoNote') {
        if (entry.videoFailed) {
          this.autoSavePendingIds = this.autoSavePendingIds.filter((id: number): boolean => id !== messageId);
          continue;
        }
        if (entry.videoPath !== '') { target = entry; path = entry.videoPath; video = true; break; }
      } else {
        if (entry.photoFullFailed) {
          this.autoSavePendingIds = this.autoSavePendingIds.filter((id: number): boolean => id !== messageId);
          continue;
        }
        if (entry.photoFullPath !== '') { target = entry; path = entry.photoFullPath; break; }
        if (entry.photoFullFileId === 0 && entry.photoPath !== '') {
          target = entry; path = entry.photoPath; break;
        }
      }
    }
    if (target === undefined || path === '') { return; }
    const id = target.id;
    this.autoSavePendingIds = this.autoSavePendingIds.filter((value: number): boolean => value !== id);
    this.manualGalleryIds.delete(id);
    this.autoSaveInFlight = true;
    saveMediaToGallery(this.host.context(), path, video).then((): void => {
      this.autoSaveInFlight = false;
      this.processAutomaticGallerySave(this.host.latestMessages());
    }).catch((): void => {
      this.autoSaveInFlight = false;
      this.processAutomaticGallerySave(this.host.latestMessages());
    });
  }

  private openDownloadedFile(message: MessageEntry): void {
    if (message.videoPath === '') {
      return;
    }
    if (this.fileOpenInFlightId !== 0) {
      showToast($r('app.string.opening'), 1200);
      return;
    }
    const messageId: number = message.id;
    const generation: number = ++this.fileOpenGeneration;
    this.fileOpenInFlightId = messageId;
    openLocalFile(
      this.host.context(),
      message.videoPath,
      fileOpenMimeType(message.videoFileName, message.videoMimeType)
    ).then((opened: boolean): void => {
      if (generation !== this.fileOpenGeneration) { return; }
      this.fileOpenInFlightId = 0;
      if (!opened) {
        showToast($r('app.string.cp_no_app_for_file'), 2200);
      }
    }).catch((caught: Object): void => {
      if (generation !== this.fileOpenGeneration) { return; }
      this.fileOpenInFlightId = 0;
      logE(`MediaSaveState.openDownloadedFile failed: ${JSON.stringify(caught)}`);
      showToast($r('app.string.cp_file_open_failed'), 1800);
    });
  }

  // Document card tap: an on-demand download retains the open intent, so the
  // file launches immediately when TDLib reports completion.
  onFileTap(messageId: number): void {
    const m = this.host.findMsg(messageId);
    const store = this.host.store();
    if (m === undefined || m.contentType !== 'file' || store === null) {
      return;
    }
    // Opening is page-scoped. Explicit saves are owned by downloadSaveService
    // and can continue independently if the page disappears.
    if (m.videoPath !== '') {
      this.pendingFileOpenId = 0;
      this.openDownloadedFile(m);
      return;
    }
    if (m.videoFileId === 0) {
      this.pendingFileOpenId = 0;
      showToast($r('app.string.cp_file_unavailable'), 1600);
      return;
    }
    if (m.mediaDownloadActive) {
      // 下载中再点一下 = 暂停（issue #45 子项：下载开始后没法暂停取消）。
      // 已下的部分留着，下次点从断点继续。
      this.pendingFileOpenId = 0;
      store.pauseFileDownload(messageId);
      showToast($r('app.string.cp_file_paused'), 1500);
      return;
    }
    this.pendingFileOpenId = messageId;
    store.requestManualDownload(messageId, m.videoFailed);
    showToast(m.videoFailed ? $r('app.string.cp_redownloading_file')
        : $r('app.string.cp_file_download_started'), 1700);
  }

  // Document card save arrow: first asks for a public directory grant, then
  // exports into its Petrelgram child folder. Download and copy share one
  // progress notification so the hand-off is visible rather than a silent gap.
  // 多选保存（issue #199）：照片/视频/视频消息排进相册保存队列——缺文件的先请求
  // 下载，落地后由 onSnapshot 驱动的队列逐个保存；文件/音乐走 onFileSave 的下载
  // 目录路径。quiet：批量时不弹每条的"正在下载"提示，调用方给一条汇总。
  saveEntries(entries: SaveableEntry[]): void {
    const store = this.host.store();
    for (const item of entries) {
      const m = this.host.findMsg(item.id);
      if (m === undefined) {
        continue;
      }
      if (item.toFiles) {
        this.onFileSave(item.id, true);
        continue;
      }
      this.manualGalleryIds.add(item.id);
      if (this.autoSavePendingIds.indexOf(item.id) < 0) {
        this.autoSavePendingIds.push(item.id);
      }
      if (store === null) {
        continue;
      }
      if (m.contentType === 'video' || m.contentType === 'videoNote') {
        if (m.videoPath === '') {
          store.requestVideoDownload(item.id, true, m.videoFailed);
        }
      } else if (m.photoFullFileId !== 0 && m.photoFullPath === '') {
        store.requestFullPhoto(item.id, m.photoFullFailed);
      }
    }
    this.processAutomaticGallerySave(this.host.latestMessages());
  }

  onFileSave(messageId: number, quiet: boolean = false): void {
    const m = this.host.findMsg(messageId);
    const store = this.host.store();
    if (m === undefined || (m.contentType !== 'file' && m.contentType !== 'audio') || store === null) {
      return;
    }
    this.pendingFileOpenId = 0;
    if (m.videoPath !== '') {
      downloadSaveService.saveDownloadedFile(
        this.host.context(), m.videoPath, m.videoFileName);
      return;
    }
    if (m.videoFileId === 0) {
      showToast($r('app.string.cp_file_unavailable'), 1600);
      return;
    }
    downloadSaveService.saveRemoteFile(
      this.host.context(),
      m.videoFileId, this.host.chatId(), messageId, m.videoFileName);
    if (quiet) {
      return;
    }
    showToast(m.videoFailed ? $r('app.string.cp_redownload_then_save')
        : $r('app.string.cp_downloading_then_save'), 2200);
  }

  onSnapshot(list: MessageEntry[], store: MessageStore, autoScope: string): void {
    // 原 consumeLiveIncomingMediaAndCommands（原 2928-2952 行）里与 command
    // 面板加载判断混在一起的入队那六行，抽出搬进本类；command 面板探测
    // （this.command.commandLoadState/ensureCommandsLoaded()）继续留在页面。
    const liveMediaIds: number[] = store.consumeLiveIncomingMediaIds();
    if (autosaveEnabled(autoScope)) {
      for (const mediaId of liveMediaIds) {
        if (this.autoSavePendingIds.indexOf(mediaId) < 0) {
          this.autoSavePendingIds.push(mediaId);
        }
      }
    }
    this.processAutomaticGallerySave(list);
    // landPendingFileOpen(list) 原文（B4 拆出，原 3135-3151 行）。
    // A document queued for "save as" finished downloading — open the picker.
    if (this.pendingFileOpenId !== 0) {
      const openEntry: MessageEntry | undefined =
        list.find((m: MessageEntry): boolean => m.id === this.pendingFileOpenId);
      if (openEntry === undefined || openEntry.contentType !== 'file') {
        this.pendingFileOpenId = 0;
      } else if (openEntry.videoFailed) {
        this.pendingFileOpenId = 0;
        showToast($r('app.string.cp_file_download_failed'), 1800);
      } else if (openEntry.videoPath !== '') {
        this.pendingFileOpenId = 0;
        this.openDownloadedFile(openEntry);
      }
    }
  }

  dispose(): void {
    this.fileOpenGeneration++;
    this.cancelViewerGallerySave?.();
    this.cancelViewerGallerySave = null;
    this.pendingFileOpenId = 0;
    this.fileOpenInFlightId = 0;
    this.autoSavePendingIds = [];
    this.manualGalleryIds.clear();
    this.autoSaveInFlight = false;
  }

  // Message IDs are chat-scoped, so a deferred open cannot cross a conversation switch.
  resetFileOpenIntent(): void {
    this.fileOpenGeneration++;
    this.pendingFileOpenId = 0;
    this.fileOpenInFlightId = 0;
  }

  leavePendingFileInDownloads(): void {
    this.pendingFileOpenId = 0;
  }
}
