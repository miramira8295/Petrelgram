import { DrawnSlotActivation } from './DrawnSlotActivation';
import { DrawnSlotContent } from './DrawnSlotContent';
import { DrawnStage, drawnStageMetrics } from '../../util/drawnStageMetrics';
import { DrawnImageRevision } from '../../util/drawnImageRevision';
import { DrawnFrameBatch } from '../../util/drawnFrameBatch';
import { OneShotFrameCallback } from '../../util/oneShotFrameCallback';
import { image } from '@kit.ImageKit';
import { UIContext } from '@kit.ArkUI';
import { CachedImageSession } from '../../util/CachedImageSession';
import { CachedImageSpec } from '../../util/cachedImageSpec';
import { subscribeThumbPath, thumbPathFor } from '../../util/mediaThumbChannel';
import { senderAvatarFor, senderChannelKey, subscribeSenderAvatar } from '../../util/senderAvatarChannel';
import { liveThumbPath } from '../../util/liveThumbPath';
import { miniPlaceholderOf } from '../../util/miniThumbPlaceholder';
import { DrawnImageReceiver } from '../common/DrawnImageReceiver';
import { DrawnBubblePlan, DrawnBubbleTile } from './DrawnBubblePlan';
import { AlbumCellRenderData } from '../../util/albumCellRenderData';
import { AlbumGroup } from '../../util/collapseAlbums';

// No observed fields and no component lifecycle per image. A bitmap-only update
// invalidates its drawing receiver; only placeholder/native-fallback changes
// notify the host. The existing session owns references, cancellation and retry.
export class DrawnImageSlot {
  readonly state: DrawnImageRevision = new DrawnImageRevision();
  readonly receiver: DrawnImageReceiver = new DrawnImageReceiver();
  pixels: image.PixelMap | undefined = undefined;
  avatarCircleFallback: boolean = false;
  path: string = '';
  mini: string = '';
  miniShown: boolean = false;
  private fileId: number = -1;
  private initialPath: string = '';
  private unsubscribe: (() => void) | null = null;
  private width: number = 0;
  private height: number = 0;
  private active: boolean = false;
  private recycled: boolean = false;
  private generation: number = 0;
  private notify: () => void;
  private session: CachedImageSession;
  private boundCell: AlbumCellRenderData | null = null;
  private boundDensity: number = 0;
  private opaque: boolean = true;
  private thumbFailed: boolean = false;
  private activation: DrawnSlotActivation = new DrawnSlotActivation((): void => { this.state.publish(); });
  readonly content: DrawnSlotContent = new DrawnSlotContent(this.activation);
  get activated(): boolean { return this.activation.ready; }
  setVisible(visible: boolean): void { this.activation.setVisible(visible); }

  constructor(notify: () => void, pixelsChanged: () => void = (): void => {}) {
    this.notify = notify;
    this.session = new CachedImageSession((pixels: image.PixelMap | undefined, _ready: boolean,
      width?: number, height?: number, circleFallback?: boolean): void => {
      const previous = this.pixels;
      const wasReady = previous !== undefined;
      const wasNative = !this.receiver.canDraw(this.pixels, ImageFit.Cover);
      this.pixels = pixels;
      this.avatarCircleFallback = pixels !== undefined && circleFallback === true;
      this.receiver.setPixels(pixels, width, height);
      pixelsChanged();
      if (this.active && (wasReady !== (pixels !== undefined) ||
        wasNative !== !this.receiver.canDraw(pixels, ImageFit.Cover) ||
        (wasNative && previous !== pixels))) { this.notify(); }
    }, (start: () => void): (() => void) => this.activation.scheduleDecode(start));
  }

  bind(ui: UIContext, tile: DrawnBubbleTile, density: number = ui.vp2px(1), staged: boolean = false): void {
    const input = tile.cell, previous = this.boundCell;
    const wasReady = this.activation.ready;
    const resetActivation = !this.active || this.activation.staged !== staged ||
      previous?.chatId !== input.chatId || previous?.messageId !== input.messageId;
    this.activation.bind(ui, staged, resetActivation);
    this.content.bind(input, staged);
    this.content.setGeometry(tile.width, tile.height);
    this.thumbFailed = input.failed;
    if (!resetActivation && this.active && previous !== null && this.boundDensity === density && this.opaque === (tile.opaque ?? true) &&
      this.width === tile.width && this.height === tile.height && previous.thumbFileId === input.thumbFileId &&
      previous.thumbPath === input.thumbPath && previous.mini === input.mini &&
      (input.thumbFileId !== 0 || (previous.chatId === input.chatId && previous.messageId === input.messageId))) {
      this.syncThumbReady();
      return;
    }
    this.boundCell = input; this.boundDensity = density; this.opaque = tile.opaque ?? true;
    const hadPath = this.path !== '';
    const previousMini = this.mini;
    const cell = tile.cell;
    const same = this.fileId === cell.thumbFileId &&
      (cell.thumbFileId !== 0 || (this.initialPath === cell.thumbPath &&
        previous?.chatId === cell.chatId && previous?.messageId === cell.messageId));
    if (!same) {
      this.detach(); this.path = ''; this.miniShown = false;
      this.fileId = cell.thumbFileId;
      const fileId = this.fileId;
      const generation = this.generation;
      if (fileId > 0) {
        this.unsubscribe = subscribeThumbPath(fileId, (path: string): void => {
          if (!this.active || this.fileId !== fileId || this.generation !== generation) { return; }
          const hadPath = this.path !== '';
          this.path = path;
          this.syncThumbReady();
          this.session.update(this.spec());
          if (hadPath !== (path !== '')) { this.notify(); }
        });
      }
    }
    this.initialPath = cell.thumbPath;
    this.path = same && cell.thumbFileId === 0 && this.path !== '' ? this.path
      : liveThumbPath(cell.thumbFileId, thumbPathFor(cell.thumbFileId), this.path, cell.thumbPath, same);
    this.syncThumbReady();
    const mini = miniPlaceholderOf(cell.mini);
    if (this.mini !== mini) { this.miniShown = false; }
    this.mini = mini;
    this.width = tile.width; this.height = tile.height;
    this.receiver.bind(ui, tile.width, tile.height, ImageFit.Cover, true, density);
    if (resetActivation) {
      this.active = true;
      this.session.activate(this.spec());
    } else { this.session.update(this.spec()); }
    // An already drawable static picture has no subtree left to activate.
    // Do not queue six no-op jobs for an entirely cached album.
    if (!cell.isVideo && !cell.isLive && this.pixels !== undefined &&
      this.receiver.canDraw(this.pixels, ImageFit.Cover)) { this.activation.finishCached(); }
    this.activation.request();
    if (wasReady !== this.activation.ready || hadPath !== (this.path !== '') || previousMini !== this.mini) { this.notify(); }
  }

  // Local video poster for messages without a thumbnail file/channel. The
  // caller guards its attachment generation; this only updates the bitmap.
  updateLocalPath(path: string): void {
    if (!this.active || path === '' || this.path === path) { return; }
    const hadPath = this.path !== '';
    this.path = path; this.syncThumbReady(); this.session.update(this.spec());
    if (!hadPath) { this.notify(); }
  }


  private syncThumbReady(): void {
    this.content.setThumbReady(this.path !== '' || this.fileId === 0 || this.thumbFailed);
  }

  private spec(): CachedImageSpec {
    return { path: this.path, boxWidth: this.width, boxHeight: this.height, opaque: this.opaque,
      radius: 6, fit: ImageFit.Cover, sourceKey: this.fileId > 0 ? `f${this.fileId}` : '',
      drawOnCanvas: true };
  }

  showMini(scrolling: boolean): boolean {
    if (this.path === '' || this.pixels !== undefined || this.mini === '') { return false; }
    if (this.miniShown) { return true; }
    if (scrolling) { return false; }
    this.miniShown = true;
    return true;
  }

  private detach(): void {
    this.generation++;
    if (this.unsubscribe !== null) { this.unsubscribe(); this.unsubscribe = null; }
  }
  recycle(): void { this.active = false; this.activation.cancel(); this.content.recycle(); this.detach(); this.fileId = -1; this.session.recycle(); }
  dispose(): void {
    this.recycle(); this.session.dispose(); this.pixels = undefined; this.receiver.setPixels(undefined);
  }
}

export class DrawnMediaController {
  readonly slots: DrawnImageSlot[] = [];
  avatarPixels: image.PixelMap | undefined = undefined;
  avatarCircleFallback: boolean = false;
  readonly avatar: DrawnImageReceiver = new DrawnImageReceiver();
  private avatarSession: CachedImageSession;
  private avatarKey: string = '';
  private avatarPath: string = '';
  private avatarUnsub: (() => void) | null = null;
  private active: boolean = false;
  private recycled: boolean = false;
  private notify: () => void;
  private changed: () => void;
  private pixelsChanged: () => void;
  private batching: boolean = false;
  private dirty: boolean = false;
  private dirtySlots: Set<DrawnImageSlot> = new Set();
  private frame: DrawnFrameBatch = new DrawnFrameBatch();
  private ui: UIContext | null = null;
  private schedule = (task: () => void): void => { this.ui?.postFrameCallback(new OneShotFrameCallback(task)); };
  private publish = (): void => {
    if (!this.active) { return; }
    // O(K) for K changed slots, no scan of the other N-K images.
    for (const slot of this.dirtySlots) { slot.state.publish(); }
    this.dirtySlots.clear();
    if (this.dirty) { this.dirty = false; this.notify(); }
  };
  private avatarGeneration: number = 0;
  private boundTiles: DrawnBubbleTile[] | null = null;
  private preparedPlan: DrawnBubblePlan | null = null;
  private preparedGroup: AlbumGroup | null = null;
  private boundDensity: number = 0;
  private staged: boolean = false;
  private visible: boolean | null = null;

  constructor(notify: () => void, changed: () => void, pixelsChanged: () => void = (): void => {}) {
    this.notify = notify; this.changed = changed; this.pixelsChanged = pixelsChanged;
    this.avatarSession = new CachedImageSession((pixels: image.PixelMap | undefined, _ready: boolean,
      width?: number, height?: number, circleFallback?: boolean): void => {
      const previous = this.avatarPixels;
      const wasNative = !this.avatar.canDraw(previous, ImageFit.Cover);
      this.avatarPixels = pixels;
      this.avatarCircleFallback = pixels !== undefined && circleFallback === true;
      this.avatar.setPixels(pixels, width, height);
      if (wasNative !== !this.avatar.canDraw(pixels, ImageFit.Cover) ||
        (wasNative && previous !== pixels)) { this.markDirty(); }
      if (this.active) { this.changed(); }
    });
  }

  prepare(ui: UIContext, plan: DrawnBubblePlan, group: AlbumGroup, staged: boolean = false): void {
    // Lifecycle + input + plan monitors can converge on the same snapshots.
    // Image/avatar channels remain live, so this never suppresses late delivery.
    if (this.active && this.ui === ui && this.preparedPlan === plan && this.preparedGroup === group && this.staged === staged) {
      drawnStageMetrics.skip(DrawnStage.Media); return;
    }
    this.preparedPlan = null; this.preparedGroup = null;
    const traced = drawnStageMetrics.begin(DrawnStage.Media);
    const contextChanged = this.ui !== ui;
    this.ui = ui; this.active = true; this.recycled = false; this.batching = true;
    try {
      if (contextChanged || this.boundTiles !== plan.tiles || this.boundDensity !== plan.density || this.staged !== staged) {
        const count = plan.tiles.length;
        const stableBinding = !contextChanged && this.boundDensity === plan.density && this.staged === staged;

        while (this.slots.length > count) {
          const removed = this.slots.pop();
          if (removed !== undefined) { this.dirtySlots.delete(removed); removed.dispose(); }
        }
        for (let i = 0; i < count; i++) {
          if (i === this.slots.length) {
            const slot = new DrawnImageSlot((): void => {
              this.markSlotDirty(slot); this.pixelsChanged();
            }, this.pixelsChanged);
            this.slots.push(slot);
          }
          // Immutable tile identity is retained through grid and placement.
          // A play target change rebinds only the old/new slot, not every image.
          if (stableBinding && this.boundTiles?.[i] === plan.tiles[i]) { continue; }
          this.slots[i].bind(ui, plan.tiles[i], plan.density, staged && !plan.tiles[i].cell.isPlaySlot && !plan.tiles[i].cell.uploading);
          if (staged && this.visible !== null) { this.slots[i].setVisible(this.visible); }
        }
        this.boundTiles = plan.tiles; this.boundDensity = plan.density; this.staged = staged;
      }
      const m = group.head;
      const key = plan.avatar.width > 0 ? senderChannelKey(m.senderId, m.senderIsUser) : '';
      if (key !== this.avatarKey || (key !== '' && this.avatarUnsub === null)) {
        this.detachAvatar(); this.avatarKey = key;
        this.avatarPath = key !== '' ? senderAvatarFor(key) || m.senderAvatarPath : '';
        const generation = this.avatarGeneration;
        if (key !== '') {
          this.avatarUnsub = subscribeSenderAvatar(key, (path: string): void => {
            if (!this.active || this.avatarKey !== key || this.avatarGeneration !== generation) { return; }
            this.avatarPath = path; this.changed();
            this.avatarSession.update(this.avatarSpec());
          });
        }
        this.avatarSession.activate(this.avatarSpec());
      } else if (key !== '') {
        const path = senderAvatarFor(key) || m.senderAvatarPath;
        if (this.avatarPath !== path) {
          this.avatarPath = path; this.avatarSession.update(this.avatarSpec());
        }
      }
      this.avatar.bind(ui, 38, 38, ImageFit.Cover, key !== '', plan.density);
      this.preparedPlan = plan; this.preparedGroup = group;
    } finally {
      this.batching = false;
      try {
        if (this.dirty || this.dirtySlots.size > 0) { this.frame.cancel(); this.publish(); }
      } finally { drawnStageMetrics.end(traced); }
    }
  }

  setVisible(visible: boolean): void {
    if (!this.active || this.visible === visible) { return; }
    this.visible = visible;
    // O(N) only at visibility transitions; frame draining never scans rows.
    for (const slot of this.slots) { slot.setVisible(visible); }
  }

  private markSlotDirty(slot: DrawnImageSlot): void {
    if (!this.active) { return; }
    this.dirtySlots.add(slot);
    if (!this.batching) { this.frame.request(this.schedule, this.publish); }
  }

  private markDirty(): void {
    if (!this.active) { return; }
    this.dirty = true;
    if (!this.batching) { this.frame.request(this.schedule, this.publish); }
  }

  get avatarHasPath(): boolean { return this.avatarPath !== ''; }

  private avatarSpec(): CachedImageSpec {
    return { path: this.avatarPath, boxWidth: 38, boxHeight: 38, radius: 38 / 3,
      fit: ImageFit.Cover, sourceKey: this.avatarKey, pinBounded: true, drawOnCanvas: true,
      avatarAdapt: true };
  }
  private detachAvatar(): void {
    this.avatarGeneration++;
    if (this.avatarUnsub !== null) { this.avatarUnsub(); this.avatarUnsub = null; }
  }
  recycle(): void {
    if (this.recycled) { return; }
    this.recycled = true;
    this.preparedPlan = null; this.preparedGroup = null;
    this.active = false; this.visible = null; this.boundTiles = null; this.frame.cancel(); this.ui = null;
    this.dirtySlots.clear(); this.dirty = false;
    for (const slot of this.slots) { slot.recycle(); }
    this.detachAvatar(); this.avatarSession.recycle();
  }
  dispose(): void {
    this.recycle();
    for (const slot of this.slots) { slot.dispose(); }
    this.slots.length = 0;
    this.avatarSession.dispose(); this.avatarPixels = undefined; this.avatar.setPixels(undefined);
  }
}
