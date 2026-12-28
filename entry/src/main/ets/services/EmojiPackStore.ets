import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image, sendableImage } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { taskpool } from '@kit.ArkTS';
import {
  APPLE_SHEET_CELL_STRIDE, APPLE_SHEET_COLUMNS, APPLE_SHEET_ROWS, APPLE_SHEET_TILE_CELLS,
  APPLE_SHEET_TILE_COUNT, APPLE_SHEET_TILES_PER_ROW, CompactGlyphBuildResult,
  EMOJI_APPLE_SOURCE_VERSION, EMOJI_PACK_APPLE, EMOJI_PACK_SYSTEM, EmojiPackManifest,
  EmojiSpriteTable, EmojiTextSegment, EmojiTileCoord, buildCompactGlyphIndex,
  createDefaultAppleManifest, emojiTileCoord, normalizeEmojiPackId, parseEmojiPackManifest
} from '../util/emojiSpriteIndex';
import { decodeEmojiTileSendable, sliceEmojiSheetBatch } from '../util/emojiTileDecodeTask';
import { bumpEmojiPackEpoch, KEY_EMOJI_PACK, setString } from '../store/AppSettings';
import { bumpAppearanceEpoch } from '../util/appearance';
import { invalidateTextMeasurements } from '../util/textMeasureCache';
import { logE, logI, logW } from '../util/log';

const PACK_ROOT_SUBDIR: string = 'emoji_packs';
const APPLE_DIR_NAME: string = 'apple';
const APPLE_TMP_DIR_NAME: string = 'apple_tmp';
const MANIFEST_FILE: string = 'manifest.json';
const GLYPHS_FILE: string = 'glyphs.txt';
const SHEET_TMP_FILE: string = 'sheet64.png';

const MIRROR_BASES: string[] = [
  `https://cdn.jsdelivr.net/npm/emoji-datasource-apple@${EMOJI_APPLE_SOURCE_VERSION}`,
  `https://fastly.jsdelivr.net/npm/emoji-datasource-apple@${EMOJI_APPLE_SOURCE_VERSION}`,
  `https://unpkg.com/emoji-datasource-apple@${EMOJI_APPLE_SOURCE_VERSION}`
];

const CONNECT_TIMEOUT_MS: number = 15000;
const READ_TIMEOUT_MS: number = 60000;
const MAX_CACHED_TILES: number = 12;
const MAX_CONCURRENT_DECODES: number = 2;
const DEFERRED_RELEASE_MS: number = 1200;
const SLICE_BATCH_SIZE: number = 8;
const PREWARM_EMOJIS: string[] = ['😀', '😂', '❤️', '👍'];

export type EmojiPackDownloadPhase = 'idle' | 'downloading' | 'processing' | 'failed';

export interface EmojiPackStatusSnapshot {
  initialized: boolean;
  installed: boolean;
  activePack: string;
  phase: EmojiPackDownloadPhase;
  progress: number;
  receivedBytes: number;
  totalBytes: number;
  diskBytes: number;
  glyphCount: number;
  sourceVersion: string;
  errorText: string;
}

class TileCacheEntry {
  readonly tileId: number;
  readonly pixelMap: image.PixelMap;
  constructor(tileId: number, pixelMap: image.PixelMap) {
    this.tileId = tileId;
    this.pixelMap = pixelMap;
  }
}

function fileExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (_e) {
    return false;
  }
}

function ensureDir(dir: string): void {
  if (!fileExists(dir)) {
    fileIo.mkdirSync(dir, true);
  }
}

function removeTree(path: string): void {
  if (!fileExists(path)) { return; }
  try {
    const st: fileIo.Stat = fileIo.statSync(path);
    if (st.isDirectory()) {
      const names: string[] = fileIo.listFileSync(path);
      for (let i: number = 0; i < names.length; i++) {
        removeTree(`${path}/${names[i]}`);
      }
      fileIo.rmdirSync(path);
    } else {
      fileIo.unlinkSync(path);
    }
  } catch (e) {
    logW(`EmojiPackStore.removeTree(${path}): ${e}`);
  }
}

function writeUtf8File(path: string, content: string): number {
  const file: fileIo.File = fileIo.openSync(
    path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
  );
  try {
    fileIo.writeSync(file.fd, content);
  } finally {
    fileIo.closeSync(file);
  }
  return fileIo.statSync(path).size;
}

function hasValidPngSignature(path: string): boolean {
  try {
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(8);
      const readLen: number = fileIo.readSync(file.fd, buf);
      if (readLen < 8) { return false; }
      const bytes: Uint8Array = new Uint8Array(buf);
      return bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47 &&
        bytes[4] === 0x0D && bytes[5] === 0x0A && bytes[6] === 0x1A && bytes[7] === 0x0A;
    } finally {
      fileIo.closeSync(file);
    }
  } catch (_e) {
    return false;
  }
}

export class EmojiPackStore {
  private filesDir: string = '';
  private initialized: boolean = false;
  private manifest: EmojiPackManifest | null = null;
  private table: EmojiSpriteTable = new EmojiSpriteTable();
  private activePack: string = EMOJI_PACK_SYSTEM;
  private packRevision: number = 0;
  private cachedEnvKey: string = 'sys';

  // Download / install state
  private phase: EmojiPackDownloadPhase = 'idle';
  private progress: number = 0;
  private receivedBytes: number = 0;
  private totalBytes: number = 0;
  private errorText: string = '';
  private cancelRequested: boolean = false;
  private activeHttp: http.HttpRequest | null = null;
  private downloadTaskId: number = 0;

  // Bounded LRU cache of decoded WebP tiles (528x528 RGBA ~= 1.1 MB each).
  private tileCache: Map<number, TileCacheEntry> = new Map<number, TileCacheEntry>();
  private loadingTiles: Set<number> = new Set<number>();
  private decodeQueue: number[] = [];
  private activeDecodes: number = 0;
  private pendingTileCallbacks: Map<number, Set<() => void>> = new Map<number, Set<() => void>>();

  // UI listeners (AppearanceEmojiPage status & progress).
  private statusListeners: Set<() => void> = new Set<() => void>();

  init(context: common.Context): void {
    const dir: string = context.filesDir;
    if (dir === '' || (this.initialized && this.filesDir === dir)) { return; }
    this.filesDir = dir;
    this.initialized = true;
    // Clean up any half-finished temp staging from an earlier interrupted install.
    removeTree(this.appleTmpDir());
    this.reloadInstalledPack();
    const saved: string = normalizeEmojiPackId(AppStorage.get<string>(KEY_EMOJI_PACK));
    if (saved === EMOJI_PACK_APPLE && this.isInstalled()) {
      this.activePack = EMOJI_PACK_APPLE;
      this.refreshEnvKey();
      this.prewarmCommonTiles();
      this.notifyGlobalRenderers();
    } else {
      this.activePack = EMOJI_PACK_SYSTEM;
      this.refreshEnvKey();
      if (saved === EMOJI_PACK_APPLE) {
        // Installed files were removed externally; fall back cleanly to system.
        setString(KEY_EMOJI_PACK, EMOJI_PACK_SYSTEM);
      }
    }
    this.emitStatus();
  }

  private packRootDir(): string {
    return `${this.filesDir}/${PACK_ROOT_SUBDIR}`;
  }

  private appleDir(): string {
    return `${this.packRootDir()}/${APPLE_DIR_NAME}`;
  }

  private appleTmpDir(): string {
    return `${this.packRootDir()}/${APPLE_TMP_DIR_NAME}`;
  }

  private tilePathOf(tileId: number): string {
    return `${this.appleDir()}/tile_${tileId}.webp`;
  }

  private refreshEnvKey(): void {
    this.cachedEnvKey = this.isActive() ? `apple:${this.packRevision}` : 'sys';
  }

  private reloadInstalledPack(): void {
    const dir: string = this.appleDir();
    const manifestPath: string = `${dir}/${MANIFEST_FILE}`;
    const glyphsPath: string = `${dir}/${GLYPHS_FILE}`;
    if (!fileExists(manifestPath) || !fileExists(glyphsPath)) {
      this.manifest = null;
      this.table = new EmojiSpriteTable();
      return;
    }
    try {
      const rawManifest: string = fileIo.readTextSync(manifestPath);
      const parsed: EmojiPackManifest | null = parseEmojiPackManifest(rawManifest);
      if (parsed === null || !fileExists(this.tilePathOf(0))) {
        logW('EmojiPackStore: invalid manifest or missing tile_0, ignoring pack');
        this.manifest = null;
        this.table = new EmojiSpriteTable();
        return;
      }
      const compactGlyphs: string = fileIo.readTextSync(glyphsPath);
      const table: EmojiSpriteTable = EmojiSpriteTable.fromCompactText(compactGlyphs);
      if (table.size === 0) {
        this.manifest = null;
        this.table = new EmojiSpriteTable();
        return;
      }
      this.manifest = parsed;
      this.table = table;
      logI(`EmojiPackStore: loaded Apple ${parsed.sourceVersion} (${parsed.glyphCount} glyphs, ${parsed.tileCount} tiles)`);
    } catch (e) {
      logE(`EmojiPackStore.reloadInstalledPack failed: ${e}`);
      this.manifest = null;
      this.table = new EmojiSpriteTable();
    }
  }

  isInstalled(): boolean {
    return this.manifest !== null && this.table.size > 0;
  }

  isActive(): boolean {
    return this.activePack === EMOJI_PACK_APPLE && this.manifest !== null && this.table.size > 0;
  }

  environmentKey(): string {
    return this.cachedEnvKey;
  }

  getManifest(): EmojiPackManifest | null {
    return this.manifest;
  }

  getStatus(): EmojiPackStatusSnapshot {
    const m: EmojiPackManifest | null = this.manifest;
    return {
      initialized: this.initialized,
      installed: this.isInstalled(),
      activePack: this.isActive() ? EMOJI_PACK_APPLE : EMOJI_PACK_SYSTEM,
      phase: this.phase,
      progress: this.progress,
      receivedBytes: this.receivedBytes,
      totalBytes: this.totalBytes,
      diskBytes: m !== null ? m.totalBytes : 0,
      glyphCount: m !== null ? m.glyphCount : 0,
      sourceVersion: m !== null ? m.sourceVersion : EMOJI_APPLE_SOURCE_VERSION,
      errorText: this.errorText
    };
  }

  subscribeStatus(listener: () => void): () => void {
    this.statusListeners.add(listener);
    return (): void => {
      this.statusListeners.delete(listener);
    };
  }

  private emitStatus(): void {
    this.statusListeners.forEach((cb: () => void): void => {
      try {
        cb();
      } catch (_e) {}
    });
  }

  containsEmoji(text: string): boolean {
    if (!this.isActive()) { return false; }
    return this.table.containsEmoji(text);
  }

  scan(text: string): EmojiTextSegment[] | null {
    if (!this.isActive()) { return null; }
    return this.table.scan(text);
  }

  lookupCoord(emoji: string): EmojiTileCoord | null {
    const m: EmojiPackManifest | null = this.manifest;
    if (!this.isActive() || m === null) { return null; }
    const idx: number = this.table.lookupExact(emoji);
    if (idx < 0) { return null; }
    return emojiTileCoord(idx, m);
  }

  coordForSheetIndex(sheetIndex: number): EmojiTileCoord | null {
    const m: EmojiPackManifest | null = this.manifest;
    if (m === null || sheetIndex < 0) { return null; }
    return emojiTileCoord(sheetIndex, m);
  }

  // O(1) hit + LRU touch. Returns null when tile is not yet decoded in RAM.
  getTileSync(tileId: number): image.PixelMap | null {
    const hit: TileCacheEntry | undefined = this.tileCache.get(tileId);
    if (hit === undefined) { return null; }
    // Touch LRU: move entry to tail of Map.
    this.tileCache.delete(tileId);
    this.tileCache.set(tileId, hit);
    return hit.pixelMap;
  }

  // Schedules an off-UI-thread decode if needed and registers a one-shot repaint
  // callback that is cleared as soon as the tile arrives (zero listener leaks).
  ensureTileLoaded(tileId: number, onReady?: () => void): void {
    const m: EmojiPackManifest | null = this.manifest;
    if (m === null || tileId < 0 || tileId >= m.tileCount || this.filesDir === '') { return; }
    if (this.tileCache.has(tileId)) {
      if (onReady !== undefined) { onReady(); }
      return;
    }
    if (onReady !== undefined) {
      let cbs: Set<() => void> | undefined = this.pendingTileCallbacks.get(tileId);
      if (cbs === undefined) {
        cbs = new Set<() => void>();
        this.pendingTileCallbacks.set(tileId, cbs);
      }
      cbs.add(onReady);
    }
    if (this.loadingTiles.has(tileId)) { return; }
    this.loadingTiles.add(tileId);
    this.decodeQueue.push(tileId);
    this.drainDecodeQueue();
  }

  private drainDecodeQueue(): void {
    while (this.activeDecodes < MAX_CONCURRENT_DECODES && this.decodeQueue.length > 0) {
      const nextTile: number | undefined = this.decodeQueue.shift();
      if (nextTile === undefined) { break; }
      this.activeDecodes++;
      this.decodeOneTile(nextTile);
    }
  }

  private decodeOneTile(tileId: number): void {
    const path: string = this.tilePathOf(tileId);
    const generation: number = this.packRevision;
    taskpool.execute(decodeEmojiTileSendable, path).then((res: Object): void => {
      const sendablePm: sendableImage.PixelMap | undefined = res as sendableImage.PixelMap | undefined;
      if (sendablePm === undefined) { return; }
      let pm: image.PixelMap | null = null;
      try {
        pm = sendableImage.convertToPixelMap(sendablePm);
      } catch (e) {
        logE(`EmojiPackStore convertToPixelMap(tile_${tileId}) failed: ${e}`);
      } finally {
        try {
          sendablePm.release();
        } catch (_e) {}
      }
      if (pm === null) { return; }
      if (!this.isActive() || this.packRevision !== generation) {
        this.deferRelease(pm);
        return;
      }
      this.insertTile(tileId, pm);
    }).catch((e: Error): void => {
      logE(`EmojiPackStore taskpool decode(tile_${tileId}) failed: ${e?.message ?? String(e)}`);
    }).finally((): void => {
      this.loadingTiles.delete(tileId);
      this.activeDecodes = Math.max(0, this.activeDecodes - 1);
      const callbacks: Set<() => void> | undefined = this.pendingTileCallbacks.get(tileId);
      this.pendingTileCallbacks.delete(tileId);
      if (callbacks !== undefined) {
        callbacks.forEach((cb: () => void): void => {
          try {
            cb();
          } catch (_e) {}
        });
      }
      this.drainDecodeQueue();
    });
  }

  private insertTile(tileId: number, pm: image.PixelMap): void {
    const existing: TileCacheEntry | undefined = this.tileCache.get(tileId);
    if (existing !== undefined) {
      this.tileCache.delete(tileId);
      this.deferRelease(existing.pixelMap);
    }
    this.tileCache.set(tileId, new TileCacheEntry(tileId, pm));
    while (this.tileCache.size > MAX_CACHED_TILES) {
      const oldestKey: number | undefined = this.tileCache.keys().next().value;
      if (oldestKey === undefined) { break; }
      const evicted: TileCacheEntry | undefined = this.tileCache.get(oldestKey);
      this.tileCache.delete(oldestKey);
      if (evicted !== undefined) {
        this.deferRelease(evicted.pixelMap);
      }
    }
  }

  private deferRelease(pm: image.PixelMap): void {
    setTimeout((): void => {
      try {
        pm.release();
      } catch (_e) {}
    }, DEFERRED_RELEASE_MS);
  }

  private prewarmCommonTiles(): void {
    if (!this.isActive()) { return; }
    const seen: Set<number> = new Set<number>();
    for (let i: number = 0; i < PREWARM_EMOJIS.length; i++) {
      const coord: EmojiTileCoord | null = this.lookupCoord(PREWARM_EMOJIS[i]);
      if (coord !== null && !seen.has(coord.tileId)) {
        seen.add(coord.tileId);
        this.ensureTileLoaded(coord.tileId);
      }
    }
  }

  // Release decoded PixelMaps (e.g. on app background or pack switch to system).
  trimMemory(): void {
    this.decodeQueue = [];
    this.pendingTileCallbacks.clear();
    this.tileCache.forEach((entry: TileCacheEntry): void => {
      this.deferRelease(entry.pixelMap);
    });
    this.tileCache.clear();
  }

  setActivePack(packId: string): boolean {
    const normalized: string = normalizeEmojiPackId(packId);
    if (normalized === EMOJI_PACK_APPLE && !this.isInstalled()) {
      return false;
    }
    if (this.activePack === normalized) { return true; }
    this.activePack = normalized;
    this.packRevision++;
    this.refreshEnvKey();
    setString(KEY_EMOJI_PACK, normalized);
    if (normalized === EMOJI_PACK_APPLE) {
      this.prewarmCommonTiles();
    } else {
      this.trimMemory();
    }
    this.notifyGlobalRenderers();
    this.emitStatus();
    return true;
  }

  private notifyGlobalRenderers(): void {
    bumpEmojiPackEpoch();
    invalidateTextMeasurements();
    bumpAppearanceEpoch();
  }

  cancelDownload(): void {
    if (this.phase !== 'downloading' && this.phase !== 'processing') { return; }
    this.cancelRequested = true;
    const req: http.HttpRequest | null = this.activeHttp;
    this.activeHttp = null;
    if (req !== null) {
      try {
        req.destroy();
      } catch (_e) {}
    }
  }

  deleteApplePack(): void {
    this.cancelDownload();
    const wasActive: boolean = this.isActive();
    this.activePack = EMOJI_PACK_SYSTEM;
    this.packRevision++;
    this.manifest = null;
    this.table = new EmojiSpriteTable();
    this.phase = 'idle';
    this.progress = 0;
    this.receivedBytes = 0;
    this.totalBytes = 0;
    this.errorText = '';
    this.refreshEnvKey();
    this.trimMemory();
    setString(KEY_EMOJI_PACK, EMOJI_PACK_SYSTEM);
    if (this.filesDir !== '') {
      removeTree(this.appleDir());
      removeTree(this.appleTmpDir());
    }
    if (wasActive) {
      this.notifyGlobalRenderers();
    } else {
      bumpEmojiPackEpoch();
    }
    this.emitStatus();
  }

  async downloadAndInstallApplePack(): Promise<boolean> {
    if (this.filesDir === '') {
      this.phase = 'failed';
      this.errorText = 'Storage directory unavailable';
      this.emitStatus();
      return false;
    }
    if (this.phase === 'downloading' || this.phase === 'processing') {
      return false;
    }
    const taskId: number = ++this.downloadTaskId;
    this.cancelRequested = false;
    this.phase = 'downloading';
    this.progress = 1;
    this.receivedBytes = 0;
    this.totalBytes = 0;
    this.errorText = '';
    this.emitStatus();

    const tmpDir: string = this.appleTmpDir();
    try {
      ensureDir(this.packRootDir());
      removeTree(tmpDir);
      ensureDir(tmpDir);

      // Step 1: Download emoji.json from the first healthy mirror (progress 1% -> 10%).
      const jsonPath: string = `${tmpDir}/emoji.json`;
      const mirrorBase: string = await this.downloadWithMirrors(
        'emoji.json',
        jsonPath,
        taskId,
        (recv: number, total: number): void => {
          this.receivedBytes = recv;
          this.totalBytes = total;
          const pct: number = total > 0 ? Math.min(1, recv / total) : 0.5;
          this.progress = Math.max(1, Math.min(10, Math.round(1 + pct * 9)));
          this.emitStatus();
        }
      );
      if (this.isTaskAborted(taskId)) {
        this.finishCancelled(tmpDir, taskId);
        return false;
      }

      // Step 2: Stream-download 64.png sprite sheet (progress 10% -> 70%).
      const pngPath: string = `${tmpDir}/${SHEET_TMP_FILE}`;
      await this.downloadFromOrderedMirrors(
        mirrorBase,
        'img/apple/sheets-256/64.png',
        pngPath,
        taskId,
        (recv: number, total: number): void => {
          this.receivedBytes = recv;
          this.totalBytes = total;
          const pct: number = total > 0 ? Math.min(1, recv / total) : 0;
          this.progress = Math.max(10, Math.min(70, Math.round(10 + pct * 60)));
          this.emitStatus();
        }
      );
      if (this.isTaskAborted(taskId)) {
        this.finishCancelled(tmpDir, taskId);
        return false;
      }

      if (!hasValidPngSignature(pngPath)) {
        throw new Error('Downloaded sprite sheet is not a valid PNG file');
      }

      // Step 3: Build compact glyphs.txt + slice PNG into 64 WebP tiles on TaskPool (70% -> 98%).
      this.phase = 'processing';
      this.progress = 72;
      this.emitStatus();

      const rawJson: string = fileIo.readTextSync(jsonPath);
      const built: CompactGlyphBuildResult = buildCompactGlyphIndex(rawJson, APPLE_SHEET_COLUMNS);
      if (built.glyphCount < 1000) {
        throw new Error(`Unexpected glyph count: ${built.glyphCount}`);
      }
      const glyphsBytes: number = writeUtf8File(`${tmpDir}/${GLYPHS_FILE}`, built.compactText);
      removeTree(jsonPath);

      let tileDiskBytes: number = 0;
      for (let startTile: number = 0; startTile < APPLE_SHEET_TILE_COUNT; startTile += SLICE_BATCH_SIZE) {
        if (this.isTaskAborted(taskId)) {
          this.finishCancelled(tmpDir, taskId);
          return false;
        }
        const endTile: number = Math.min(APPLE_SHEET_TILE_COUNT, startTile + SLICE_BATCH_SIZE);
        const batchRes: Object = await taskpool.execute(
          sliceEmojiSheetBatch,
          pngPath,
          tmpDir,
          startTile,
          endTile,
          APPLE_SHEET_COLUMNS,
          APPLE_SHEET_ROWS,
          APPLE_SHEET_CELL_STRIDE,
          APPLE_SHEET_TILE_CELLS,
          APPLE_SHEET_TILES_PER_ROW
        );
        const batchBytes: number = batchRes as number;
        if (batchBytes < 0) {
          throw new Error(`Failed slicing tiles ${startTile}-${endTile - 1}`);
        }
        tileDiskBytes += batchBytes;
        const doneRatio: number = endTile / APPLE_SHEET_TILE_COUNT;
        this.progress = Math.min(98, Math.round(72 + doneRatio * 26));
        this.emitStatus();
      }

      if (this.isTaskAborted(taskId)) {
        this.finishCancelled(tmpDir, taskId);
        return false;
      }

      // Delete the temporary 4.5 MB PNG immediately after slicing.
      removeTree(pngPath);

      // Step 4: Write manifest.json LAST and atomically swap into filesDir/emoji_packs/apple/.
      const manifestDraft: EmojiPackManifest = createDefaultAppleManifest(
        built.glyphCount,
        glyphsBytes + tileDiskBytes,
        Date.now()
      );
      const manifestBytes: number = writeUtf8File(
        `${tmpDir}/${MANIFEST_FILE}`,
        JSON.stringify(manifestDraft)
      );
      manifestDraft.totalBytes = glyphsBytes + tileDiskBytes + manifestBytes;
      writeUtf8File(`${tmpDir}/${MANIFEST_FILE}`, JSON.stringify(manifestDraft));

      const finalDir: string = this.appleDir();
      this.trimMemory();
      removeTree(finalDir);
      fileIo.renameSync(tmpDir, finalDir);

      // Load and activate immediately.
      this.reloadInstalledPack();
      this.packRevision++;
      this.activePack = EMOJI_PACK_APPLE;
      this.phase = 'idle';
      this.progress = 100;
      this.errorText = '';
      this.refreshEnvKey();
      setString(KEY_EMOJI_PACK, EMOJI_PACK_APPLE);
      this.prewarmCommonTiles();
      this.notifyGlobalRenderers();
      this.emitStatus();
      logI(`EmojiPackStore: installed Apple Emoji ${manifestDraft.sourceVersion}, ${manifestDraft.totalBytes} bytes`);
      return true;
    } catch (e) {
      removeTree(tmpDir);
      if (this.isTaskAborted(taskId)) {
        this.finishCancelled(tmpDir, taskId);
        return false;
      }
      const msg: string = (e as Error)?.message ?? String(e);
      logE(`EmojiPackStore.downloadAndInstallApplePack failed: ${msg}`);
      this.phase = 'failed';
      this.errorText = msg;
      this.emitStatus();
      return false;
    }
  }

  private isTaskAborted(taskId: number): boolean {
    return this.cancelRequested || taskId !== this.downloadTaskId;
  }

  private finishCancelled(tmpDir: string, taskId: number): void {
    removeTree(tmpDir);
    if (taskId === this.downloadTaskId) {
      this.phase = 'idle';
      this.progress = 0;
      this.receivedBytes = 0;
      this.totalBytes = 0;
      this.errorText = '';
      this.cancelRequested = false;
      this.emitStatus();
    }
  }

  private async downloadWithMirrors(
    relativePath: string,
    destPath: string,
    taskId: number,
    onProgress: (recv: number, total: number) => void
  ): Promise<string> {
    let lastError: string = 'Network error';
    for (let i: number = 0; i < MIRROR_BASES.length; i++) {
      if (this.isTaskAborted(taskId)) { throw new Error('Cancelled'); }
      const base: string = MIRROR_BASES[i];
      try {
        await this.streamUrlToFile(`${base}/${relativePath}`, destPath, taskId, onProgress);
        return base;
      } catch (e) {
        lastError = (e as Error)?.message ?? String(e);
        logW(`EmojiPackStore mirror ${base}/${relativePath} failed: ${lastError}`);
      }
    }
    throw new Error(lastError);
  }

  private async downloadFromOrderedMirrors(
    preferredBase: string,
    relativePath: string,
    destPath: string,
    taskId: number,
    onProgress: (recv: number, total: number) => void
  ): Promise<void> {
    const ordered: string[] = [preferredBase];
    for (let i: number = 0; i < MIRROR_BASES.length; i++) {
      if (MIRROR_BASES[i] !== preferredBase) {
        ordered.push(MIRROR_BASES[i]);
      }
    }
    let lastError: string = 'Network error';
    for (let i: number = 0; i < ordered.length; i++) {
      if (this.isTaskAborted(taskId)) { throw new Error('Cancelled'); }
      const base: string = ordered[i];
      try {
        await this.streamUrlToFile(`${base}/${relativePath}`, destPath, taskId, onProgress);
        return;
      } catch (e) {
        lastError = (e as Error)?.message ?? String(e);
        logW(`EmojiPackStore mirror ${base}/${relativePath} failed: ${lastError}`);
      }
    }
    throw new Error(lastError);
  }

  private async streamUrlToFile(
    url: string,
    destPath: string,
    taskId: number,
    onProgress: (recv: number, total: number) => void
  ): Promise<void> {
    const req: http.HttpRequest = http.createHttp();
    this.activeHttp = req;
    const fdFile: fileIo.File = fileIo.openSync(
      destPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
    );
    let writeErrMsg: string = '';
    let received: number = 0;
    let lastEmitAt: number = 0;
    try {
      req.on('dataReceive', (chunk: ArrayBuffer): void => {
        if (writeErrMsg !== '' || this.isTaskAborted(taskId)) { return; }
        try {
          if (chunk.byteLength > 0) {
            fileIo.writeSync(fdFile.fd, chunk);
            received += chunk.byteLength;
          }
        } catch (err) {
          const msg: string = (err as Error)?.message ?? String(err);
          writeErrMsg = msg !== '' ? msg : 'File write failed';
        }
      });
      req.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo): void => {
        if (this.isTaskAborted(taskId)) { return; }
        const now: number = Date.now();
        if (now - lastEmitAt < 80 && info.receiveSize < info.totalSize) { return; }
        lastEmitAt = now;
        onProgress(info.receiveSize, info.totalSize);
      });
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const code: number = await req.requestInStream(url, options);
      if (this.isTaskAborted(taskId)) {
        throw new Error('Cancelled');
      }
      if (writeErrMsg !== '') {
        throw new Error(writeErrMsg);
      }
      if (code !== 200) {
        throw new Error(`HTTP ${code}`);
      }
      if (received <= 0) {
        throw new Error('Empty response body');
      }
    } finally {
      if (this.activeHttp === req) {
        this.activeHttp = null;
      }
      try {
        req.off('dataReceive');
        req.off('dataReceiveProgress');
        req.destroy();
      } catch (_e) {}
      try {
        fileIo.closeSync(fdFile);
      } catch (_e) {}
    }
  }
}

export const emojiPackStore: EmojiPackStore = new EmojiPackStore();
