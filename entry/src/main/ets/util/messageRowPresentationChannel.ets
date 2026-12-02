import { drawnStageMetrics, DrawnRowChangeSource } from './drawnStageMetrics';
import { thumbPathFor } from './mediaThumbChannel';
import { AlbumGroup } from './collapseAlbums';
import { MessageEntry } from '../store/MessageEntry';

// Message rows have two kinds of change:
//
// 1. Structural/content changes (message text, entity tree, media kind, poll
//    options, reactions...) still change AlbumGroup.key and go through the
//    LazyForEach data source.
// 2. Presentation-only async state (download completion/failure/active state,
//    translation landing, thumbnail paths) must not rename the LazyForEach
//    item. Renaming it destroys and rebuilds the whole ListItem even though one
//    small child is all that changed.
//
// This channel carries the second class directly to the mounted row wrapper.
// The latest snapshot is retained so an off-screen cached row receives current
// data when it materializes later. Its owning page supplies one channel through
// the stable bubble actions, isolating simultaneous chats, topics and accounts.
const ROW_PRESENTATION_CACHE_LIMIT: number = 2048;

function sameStrings(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

function sameBooleans(a: boolean[], b: boolean[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

// Deliberately excludes byte progress. Progress is much hotter than every
// other field here and already has mediaProgressChannel; waking the whole
// bubble for it would merely move the per-tick rebuild one level down.
function sameHeadPresentation(x: MessageEntry, y: MessageEntry, thumbDelivered: boolean = false): boolean {
  return (thumbDelivered || x.photoPath === y.photoPath) && x.photoFailed === y.photoFailed &&
    x.linkPhotoPath === y.linkPhotoPath && x.linkPhotoFailed === y.linkPhotoFailed &&
    x.linkPhotoDownloadActive === y.linkPhotoDownloadActive &&
    x.videoPath === y.videoPath && x.videoFailed === y.videoFailed &&
    x.mediaDownloadActive === y.mediaDownloadActive &&
    x.stickerPath === y.stickerPath && x.stickerUniqueId === y.stickerUniqueId && x.stickerFailed === y.stickerFailed &&
    x.stickerDownloadActive === y.stickerDownloadActive &&
    x.translatedText === y.translatedText && x.translatedLang === y.translatedLang &&
    x.translationHidden === y.translationHidden;
}

function samePresentation(a: AlbumGroup, b: AlbumGroup): boolean {
  // head 是不可变的：MessageStore.patch 只给变了的那一条造新对象，其余原样
  // 传递（collapseAlbums 非相册那支就是 `head: m`）。所以**引用相同 ⇒ 上面
  // 那十几个字段一个都没变**，整段比较可以跳过。稳态下绝大多数行走这条路。
  // 相册的 head 是 albumHead() 克隆出来的，每次发布都是新对象，走不到这条
  // 捷径——但相册是少数。
  if (a.head !== b.head && !sameHeadPresentation(a.head, b.head)) {
    return false;
  }
  return sameStrings(a.photoPaths, b.photoPaths) && sameBooleans(a.photoFailed, b.photoFailed);
}

// An album thumbnail already delivered to LiveThumbImage/ThumbReadyGate
// must not additionally wake every tile, its caption and the shared shell.
// Never suppress removals, local-only sources, file replacements or a path
// that the file channel has not actually received. Video islands subscribe to
// that same channel for their player posters; taps resolve the current message
// by ID. Failed cells still need row notifications for retry state. Keep the latest full group
// in the channel cache so a recycled/new subscriber still seeds fresh inputs.
function albumThumbsAlreadyDelivered(a: AlbumGroup, b: AlbumGroup): boolean {
  if (a.photoPaths.length <= 1 || a.photoPaths.length !== b.photoPaths.length ||
    a.memberIds.length !== b.memberIds.length || a.photoFileIds.length !== b.photoFileIds.length ||
    a.head.photoFileId !== b.head.photoFileId || !sameHeadPresentation(a.head, b.head, true) ||
    !sameBooleans(a.photoFailed, b.photoFailed)) {
    return false;
  }
  let changed: boolean = a.head.photoPath !== b.head.photoPath;
  if (changed && (b.head.photoFileId <= 0 || b.head.photoPath === '' ||
    thumbPathFor(b.head.photoFileId) !== b.head.photoPath)) { return false; }
  for (let i = 0; i < b.memberIds.length; i++) {
    if (a.memberIds[i] !== b.memberIds[i]) { return false; }
  }
  for (let i = 0; i < b.photoPaths.length; i++) {
    if (a.photoFileIds[i] !== b.photoFileIds[i]) { return false; }
    if (a.photoPaths[i] === b.photoPaths[i]) { continue; }
    if (a.photoIsVideo[i] !== b.photoIsVideo[i] || b.photoFailed[i]) { return false; }
    const fileId: number = b.photoFileIds[i] ?? 0;
    if (fileId <= 0 || b.photoPaths[i] === '' || thumbPathFor(fileId) !== b.photoPaths[i]) {
      return false;
    }
    changed = true;
  }
  return changed;
}

// 快照描述的是不是同一条消息的同一种内容。展示字段相同不代表是同一条：发送成功时 MessageStore 把临时 id
// 换成真实 id、rowId 继承，路径 / 失败 / 译文一个都不变；替换媒体则在同一 id 上换了内容类型。
function sameContentIdentity(x: MessageEntry, y: MessageEntry): boolean {
  return x.id === y.id && x.contentType === y.contentType && x.stickerFormat === y.stickerFormat;
}

export class MessageRowPresentations {
  private rows: Map<number, AlbumGroup> = new Map();
  private subs: Map<number, Set<(group: AlbumGroup) => void>> = new Map();
  private closed: boolean = false;

  private remember(rowId: number, group: AlbumGroup): void {
    if (this.rows.has(rowId)) {
      this.rows.delete(rowId); // refresh insertion order for bounded LRU eviction
    }
    this.rows.set(rowId, group);
    if (this.rows.size > ROW_PRESENTATION_CACHE_LIMIT) {
      const oldest: number | undefined = this.rows.keys().next().value as number | undefined;
      if (oldest !== undefined) {
        this.rows.delete(oldest);
      }
    }
  }

  publish(groups: AlbumGroup[]): void {
    if (this.closed) { return; }
    for (const group of groups) {
      const rowId: number = group.head.rowId;
      const previous: AlbumGroup | undefined = this.rows.get(rowId);
      if (previous === undefined) {
        this.remember(rowId, group);
        continue;
      }
      // 最便宜的一刀：整个行对象就是上次那个（reuseUnchangedRows 之外也可能
      // 发生），什么都不用比。
      if (previous === group) {
        continue;
      }
      // 同一行换了消息身份：必须换掉快照并通知挂着的气泡，否则 ReusableMessageBubble.shownGroup 会一直优先画
      // 旧快照（2026-09-15：刚发出去的贴纸不会动；[RowGuard] param=真实 id rendered=临时 id）。
      const sameIdentity: boolean = sameContentIdentity(previous.head, group.head);
      if (sameIdentity && previous.key !== group.key) {
        this.remember(rowId, group);
        continue;
      }
      if (sameIdentity && samePresentation(previous, group)) {
        // The usual download tick lands here: no map churn and, crucially, no
        // whole-bubble wake-up. The tiny progress view owns that update.
        continue;
      }
      if (sameIdentity && previous.key === group.key && albumThumbsAlreadyDelivered(previous, group)) {
        this.remember(rowId, group);
        continue;
      }
      this.remember(rowId, group);
      const listeners: Set<(group: AlbumGroup) => void> | undefined = this.subs.get(rowId);
      if (listeners !== undefined) {
        drawnStageMetrics.rowChanged(DrawnRowChangeSource.Presentation, previous, group);
        listeners.forEach((cb: (group: AlbumGroup) => void): void => cb(group));
      }
    }
    // Publications contain the complete window. Release rows left behind by a
    // jump or trim, including their message text, media and reaction arrays.
    if (this.rows.size > groups.length + this.subs.size) {
      const visibleIds: Set<number> = new Set(groups.map((g: AlbumGroup): number => g.head.rowId));
      this.rows.forEach((_g: AlbumGroup, id: number): void => {
        if (!visibleIds.has(id) && !this.subs.has(id)) { this.rows.delete(id); }
      });
    }
  }

  snapshot(rowId: number): AlbumGroup | null {
    return this.rows.get(rowId) ?? null;
  }

  subscribe(rowId: number, cb: (group: AlbumGroup) => void): () => void {
    if (this.closed) { return (): void => {}; }
    let listeners: Set<(group: AlbumGroup) => void> | undefined = this.subs.get(rowId);
    if (listeners === undefined) {
      listeners = new Set<(group: AlbumGroup) => void>();
      this.subs.set(rowId, listeners);
    }
    listeners.add(cb);
    return (): void => {
      const current: Set<(group: AlbumGroup) => void> | undefined = this.subs.get(rowId);
      if (current !== undefined) {
        current.delete(cb);
        if (current.size === 0) {
          this.subs.delete(rowId);
        }
      }
    };
  }

  isClosed(): boolean {
    return this.closed;
  }

  close(): void {
    this.closed = true;
    this.rows.clear();
    this.subs.clear();
  }
}
