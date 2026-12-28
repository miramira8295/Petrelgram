import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { WallpaperEditorSession, WallpaperEditorSource } from '../../services/WallpaperEditorSession';
import {
  BG_PATTERN_DEFAULT, BG_PATTERN_MIN, CHAT_DIM_MAX,
  KEY_BUBBLE_RADIUS, KEY_LOCAL_BG_DARK, KEY_LOCAL_BG_LIGHT,
  KEY_POWER_ACTIVE, KEY_TEXT_SIZE,
  bumpLocalWallpaperEpoch, setBoolean, setNumber, setString
} from '../../store/AppSettings';
import {
  applyRemoteBackground, applySolidDefaultBackground, downloadFileToPath,
  listBackgrounds, resetDefaultBackground
} from '../../store/BackgroundApi';
import {
  BackgroundStateResult, ChatBackgroundState, ChatBackgroundStore,
  backgroundStateOf, defaultChatBackgroundSnapshot, emptyChatBackground,
  invalidateDefaultSnapshot, localWallpaperState, parseSnapshot,
  referencedWallpaperPaths, serialiseSnapshot
} from '../../store/ChatBackgroundStore';
import { getChatStore, getChatThemeStore, getTdClient } from '../../tdkit/Globals';
import { TdClient } from '../../tdkit/TdClient';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import {
  APPEARANCE_EPOCH, KEY_BUBBLE_IN_HEX, KEY_BUBBLE_IN_HEX_DARK,
  KEY_BUBBLE_OUT_HEX, KEY_BUBBLE_OUT_HEX_DARK, defaultHexFor, hexOrDefault
} from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { backgroundPreviewOf, backgroundThumbnailFile } from '../../util/backgroundPresentation';
import { GalleryRow } from '../../util/backgroundRow';
import {
  patternTileGrid, patternTileGridLayer, wallpaperTakesUserDim
} from '../../util/chatBackgroundRaster';
import { inflateTgvIfNeeded } from '../../util/gunzipTgs';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import {
  appWallpaperFileName, isUploadedWallpaperFile, localWallpaperFileName,
  uploadedThumbPath, wallpaperFileStillUsed
} from '../../util/localWallpaper';
import { logE } from '../../util/log';
import {
  hexColorToInt, isSolidBackgroundOf, isSystemBackground,
  solidBackgroundState, solidPaletteFor, systemSlotColor
} from '../../util/solidBackground';
import { str } from '../../util/strings';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { navigateToSetting } from '../../util/settingsNav';
import {
  BUBBLE_GLASS_ON_DEFAULT, KEY_BUBBLE_GLASS_LEVEL, KEY_BUBBLE_GLASS_ON,
  KEY_SURFACE_GLASS_LEVEL, KEY_SURFACE_GLASS_ON, SURFACE_GLASS_LEVEL_DEFAULT,
  SURFACE_GLASS_ON_DEFAULT, bubbleTintFillHex, bumpSurfaceGlassEpoch
} from '../../util/surfaceGlass';
import {
  KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_DEFAULT, systemMaterialOff
} from '../../util/systemMaterialSetting';
import {
  COLOR_ICON_SECONDARY, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { ThumbLoadRun } from '../../util/thumbBatch';
import { showToast } from '../../util/toast';
import {
  SLOT_APP_DARK, SLOT_APP_LIGHT, SLOT_CHAT_DARK, SLOT_CHAT_LIGHT,
  WallpaperSlotKeys, slotHasDim, wallpaperSlotKeys
} from '../../util/wallpaperSlot';
import { writeUploadedThumb } from '../../util/wallpaperThumb';
import { HdsSubDestination } from '../common/HdsSubDestination';
import {
  AP_CARD_RADIUS, AppearanceChatPreview, AppearanceConfirmSheet, AppearanceDivider,
  AppearanceNavRow, AppearanceOpacitySheet, AppearanceSectionHeader, AppearanceSegmentBar,
  opacityLabel, useStickyAppearancePreview, wallpaperSlotSourceLabel
} from './AppearanceShared';
import { WallpaperPreview } from './WallpaperPreview';

const TILE_HEIGHT: number = 114;
const PREVIEW_HEIGHT: number = 206;
const SOLID_SWATCH: number = 38;
const THUMB_CONCURRENCY: number = 3;

@ComponentV2
struct AppearanceGalleryTile {
  @Require @Param row: GalleryRow;
  @Param cellW: number = 0;
  @Event onTap: () => void = () => {};

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (this.row.preview.kind === 'wallpaper') {
        if (this.row.thumb !== '') {
          Image(`file://${this.row.thumb}`)
            .draggable(false)
            .autoResize(true)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover);
        } else {
          Column() {
            LoadingProgress().width(22).height(22).color(COLOR_ICON_SECONDARY);
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(COLOR_SURFACE);
        }
      } else if (this.row.preview.colors.length === 1) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.row.preview.colors[0]);
      } else {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: this.row.preview.angle,
            colors: this.row.preview.colors.map((color: string, index: number): [string, number] =>
              [color, this.row.preview.colors.length > 1 ? index / (this.row.preview.colors.length - 1) : 0])
          });
      }
      if (this.row.preview.kind === 'pattern' && this.row.thumb !== '') {
        if (this.cellW > 0) {
          patternTileGridLayer(this.row.thumb, 1, patternTileGrid(this.cellW, TILE_HEIGHT));
        } else {
          Image(`file://${this.row.thumb}`)
            .draggable(false)
            .autoResize(true)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover);
        }
      }
      if (this.row.preview.kind === 'pattern') {
        Text($r('app.string.cb_pattern'))
          .fontSize(10)
          .fontColor('#D9FFFFFF')
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .borderRadius(9)
          .backgroundColor('#59000000')
          .margin(7);
      }
      if (this.row.applying) {
        Column() {
          LoadingProgress().width(26).height(26).color(Color.White);
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#40000000');
      }
    }
    .width('100%')
    .height(TILE_HEIGHT)
    .borderRadius(12)
    .clip(true)
    .renderGroup(true)
    .onClick((): void => { this.onTap(); });
  }
}

@Builder
export function AppearanceAppBgPageBuilder(): void {
  AppearanceBackgroundPage({ isAppBg: true });
}

@Builder
export function AppearanceChatBgPageBuilder(): void {
  AppearanceBackgroundPage({ isAppBg: false });
}

@Component
export struct AppearanceBackgroundPage {
  @Prop isAppBg: boolean = true;

  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;
  @StorageProp('tdSessionEpoch') @Watch('onSessionChanged') private sessionEpoch: number = 0;
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_SURFACE_GLASS_LEVEL) private surfaceGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_BUBBLE_GLASS_ON) private bubbleGlassOn: boolean = BUBBLE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_BUBBLE_GLASS_LEVEL) private bubbleGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_SYSTEM_MATERIAL) private systemMaterialLevel: number = SYSTEM_MATERIAL_DEFAULT;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;
  @StorageProp(KEY_TEXT_SIZE) private textSize: number = 16;
  @StorageProp(KEY_BUBBLE_RADIUS) private bubbleRadius: number = 17;
  @StorageProp(KEY_BUBBLE_OUT_HEX) private outLight: string = '';
  @StorageProp(KEY_BUBBLE_OUT_HEX_DARK) private outDark: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX) private inLight: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX_DARK) private inDark: string = '';

  @State private forDark: boolean = false;
  @State private previewRaw: boolean = false;
  @State private fullscreenOpen: boolean = false;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = '';
  @State private confirmResetMode: boolean = false;
  @State private confirmTitle: ResourceStr = '';
  @State private confirmBody: ResourceStr = '';
  @State private confirmCta: ResourceStr = '';

  @State private loadState: string = 'loading';
  @State private rows: GalleryRow[] = [];
  @State private patternPct: number = BG_PATTERN_DEFAULT;
  @State private chatDim: number = 0;
  @State private currentBackground: ChatBackgroundState = emptyChatBackground();
  @State private applyingId: string = '';
  @State private gridWidth: number = 0;
  @State private localPath: string = '';
  @State private uploaded: string[] = [];

  private pendingAction: string = '';
  private pendingRow: GalleryRow | null = null;
  private pendingSolid: string = '';

  private applyingRow: GalleryRow | null = null;
  private pickingLocal: boolean = false;
  private thumbRun: ThumbLoadRun<GalleryRow> | null = null;
  private uploadedThumbs: Map<string, string> = new Map();
  private active: boolean = false;
  private previewSession: WallpaperEditorSession = new WallpaperEditorSession();
  private pageClient: TdClient | null = null;
  private editSequence: number = 0;
  private sequence: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.pageClient = getTdClient();
    this.forDark = this.appDark;
    this.loadSlotValues();
    this.loadLocal();
    this.observeCurrentBackground();
    this.loadUploaded();
    this.loadGallery();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.editSequence++;
    this.sequence++;
    this.previewSession.close();
    this.cancelThumbRun();
    this.clearPendingAction();
    this.applyingRow = null;
  }

  private cancelThumbRun(): void {
    if (this.thumbRun !== null) {
      this.thumbRun.cancel();
      this.thumbRun = null;
    }
  }

  private clearPendingAction(): void {
    this.pendingAction = '';
    this.pendingRow = null;
    this.pendingSolid = '';
  }

  private openSheet(kind: string): void {
    this.sheetKind = kind;
    this.sheetOpen = true;
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.sheetKind = '';
    this.clearPendingAction();
  }

  private onSessionChanged(): void {
    if (!this.active) { return; }
    this.editSequence++;
    this.sequence++;
    this.previewSession.close();
    this.cancelThumbRun();
    this.clearPendingAction();
    this.currentBackground = emptyChatBackground();
    this.rows = [];
    this.uploaded = [];
    this.applyingRow = null;
    this.loadUploaded();
    this.loadGallery();
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private modeText(): string {
    return str(this.forDark ? 'ap_mode_dark_short' : 'ap_mode_light_short');
  }

  private effectiveSlot(): string {
    if (this.isAppBg) {
      return this.forDark ? SLOT_APP_DARK : SLOT_APP_LIGHT;
    }
    return this.forDark ? SLOT_CHAT_DARK : SLOT_CHAT_LIGHT;
  }

  private slotKeys(): WallpaperSlotKeys {
    return wallpaperSlotKeys(this.effectiveSlot());
  }

  private localKey(): string {
    return this.forDark ? KEY_LOCAL_BG_DARK : KEY_LOCAL_BG_LIGHT;
  }

  private bubbleHexFor(outgoing: boolean): string {
    if (outgoing) {
      const key: string = this.forDark ? KEY_BUBBLE_OUT_HEX_DARK : KEY_BUBBLE_OUT_HEX;
      return hexOrDefault(this.forDark ? this.outDark : this.outLight, defaultHexFor(key));
    }
    const key: string = this.forDark ? KEY_BUBBLE_IN_HEX_DARK : KEY_BUBBLE_IN_HEX;
    return hexOrDefault(this.forDark ? this.inDark : this.inLight, defaultHexFor(key));
  }

  private loadSlotValues(): void {
    const keys = this.slotKeys();
    this.patternPct = AppStorage.get<number>(keys.pattern) ?? BG_PATTERN_DEFAULT;
    this.chatDim = AppStorage.get<number>(keys.dim) ?? 0;
  }

  private loadLocal(): void {
    if (this.isAppBg) {
      const state = parseSnapshot(AppStorage.get<string>(this.slotKeys().state) ?? '');
      this.currentBackground = state ?? emptyChatBackground();
      if (state === null || state.path === '') {
        this.localPath = '';
        return;
      }
      const slash: number = Math.max(state.path.lastIndexOf('/'), state.path.lastIndexOf('\\'));
      const name: string = state.path.substring(slash + 1);
      this.localPath = isUploadedWallpaperFile(name) ? state.path : '';
      return;
    }
    this.localPath = AppStorage.get<string>(this.localKey()) ?? '';
    this.currentBackground = this.localPath !== ''
      ? localWallpaperState(this.localPath)
      : defaultChatBackgroundSnapshot(this.forDark);
  }

  private observeCurrentBackground(known?: TdObject | null): void {
    this.previewSession.close();
    if (!this.active || this.isAppBg || this.localPath !== '') {
      return;
    }
    const client = this.pageClient;
    if (client === null || client !== getTdClient()) {
      return;
    }
    const slot: string = this.effectiveSlot();
    const dark: boolean = this.forDark;
    const store = new ChatBackgroundStore(client, getChatStore(), getChatThemeStore(), (): boolean => dark);
    const source: WallpaperEditorSource = {
      seedFromDefault: (): void => store.seedFromDefault(),
      subscribe: (listener: (state: ChatBackgroundState) => void): (() => void) => store.subscribe(listener),
      open: (chatId: number): void => store.open(chatId),
      close: (): void => store.close()
    };
    this.previewSession.open(
      source,
      0,
      (): boolean => this.active && client === getTdClient() && slot === this.effectiveSlot(),
      (state: ChatBackgroundState): void => { this.currentBackground = state; }
    );
    if (known !== undefined) {
      store.applyKnownBackground(known);
    }
  }

  private beginEdit(): number {
    this.previewSession.close();
    return ++this.editSequence;
  }

  private editIsCurrent(sequence: number): boolean {
    return this.active && sequence === this.editSequence && this.pageClient === getTdClient();
  }

  private loadGallery(): void {
    this.cancelThumbRun();
    const sequence = ++this.sequence;
    this.loadState = 'loading';
    listBackgrounds(this.forDark).then((backgrounds: TdObject[]): void => {
      if (!this.active || sequence !== this.sequence) { return; }
      const rows: GalleryRow[] = [];
      const seen: Map<string, number> = new Map();
      for (const raw of backgrounds) {
        const preview = backgroundPreviewOf(raw);
        if (preview !== null && (preview.colors.length > 0 || preview.kind === 'wallpaper')) {
          const base: string = `bg_${preview.backgroundId}_${preview.kind}_${preview.isDark ? 'd' : 'l'}`;
          const hit: number = seen.get(base) ?? 0;
          seen.set(base, hit + 1);
          rows.push(new GalleryRow(preview, raw, hit === 0 ? base : `${base}#${hit}`));
        }
      }
      this.rows = rows;
      this.loadState = 'ready';
      this.loadThumbnails(rows, sequence);
    }).catch((error: TdError): void => {
      if (!this.active || sequence !== this.sequence) { return; }
      logE(`AppearanceBackgroundPage.loadGallery failed: ${error.message}`);
      this.loadState = 'error';
    });
  }

  private loadThumbnails(rows: GalleryRow[], sequence: number): void {
    this.cancelThumbRun();
    const run = new ThumbLoadRun<GalleryRow>(sequence);
    for (const row of rows) {
      if (row.preview.kind !== 'wallpaper' && row.preview.kind !== 'pattern') { continue; }
      const file = backgroundThumbnailFile(row.raw);
      const fileId = file !== null ? ((file['id'] as number | undefined) ?? 0) : 0;
      if (fileId > 0) { run.queue.push(row); }
    }
    this.thumbRun = run;
    this.pumpThumbnails(run);
  }

  private pumpThumbnails(run: ThumbLoadRun<GalleryRow>): void {
    while (!run.cancelled && this.active && this.thumbRun === run &&
      run.inFlight < THUMB_CONCURRENCY && run.queue.length > 0) {
      const row: GalleryRow = run.queue.shift() as GalleryRow;
      const file = backgroundThumbnailFile(row.raw);
      const fileId: number = file !== null ? ((file['id'] as number | undefined) ?? 0) : 0;
      if (fileId <= 0) { continue; }
      run.inFlight++;
      downloadFileToPath(fileId).then((path: string): void => {
        run.inFlight--;
        if (run.cancelled || !this.active || this.thumbRun !== run || run.seq !== this.sequence) { return; }
        if (path !== '' && run.batch.add(row.key, path)) {
          this.scheduleThumbFlush(run);
        }
        this.pumpThumbnails(run);
      }).catch((error: TdError): void => {
        run.inFlight--;
        logE(`AppearanceBackgroundPage.thumb ${fileId} failed: ${error.message}`);
        if (!run.cancelled && this.active && this.thumbRun === run && run.seq === this.sequence) {
          this.pumpThumbnails(run);
        }
      });
    }
  }

  private scheduleThumbFlush(run: ThumbLoadRun<GalleryRow>): void {
    if (run.timer !== -1 || run.cancelled) { return; }
    run.timer = setTimeout((): void => {
      run.timer = -1;
      if (run.cancelled || !this.active || this.thumbRun !== run || run.seq !== this.sequence) {
        run.batch.clear();
        return;
      }
      const pending: Map<string, string> = run.batch.drain();
      if (pending.size === 0) { return; }
      for (const row of this.rows) {
        const path: string | undefined = pending.get(row.key);
        if (path !== undefined) {
          row.thumb = path;
        }
      }
    }, 180);
  }

  private loadUploaded(): void {
    try {
      const dir: string = (this.getUIContext().getHostContext() as common.UIAbilityContext).filesDir;
      const names: string[] = fs.listFileSync(dir);
      const out: string[] = [];
      const thumbs: Map<string, string> = new Map();
      for (const name of names) {
        if (isUploadedWallpaperFile(name)) {
          const full: string = `${dir}/${name}`;
          out.push(full);
          const thumbName: string = uploadedThumbPath(name);
          if (names.indexOf(thumbName) >= 0) {
            thumbs.set(full, `${dir}/${thumbName}`);
          }
        }
      }
      this.uploadedThumbs = thumbs;
      this.uploaded = out.sort().reverse();
    } catch (error) {
      logE(`AppearanceBackgroundPage.loadUploaded failed: ${error}`);
      this.uploaded = [];
    }
  }

  private setForDark(value: boolean): void {
    if (this.forDark === value || this.applyingId !== '' || this.pickingLocal) { return; }
    this.beginEdit();
    this.forDark = value;
    this.loadSlotValues();
    this.loadLocal();
    this.observeCurrentBackground();
    this.loadUploaded();
    this.cancelThumbRun();
    this.loadGallery();
  }

  private sliderSettled(mode: SliderChangeMode): boolean {
    return mode === SliderChangeMode.End || mode === SliderChangeMode.Click;
  }

  private onPatternSlider(value: number, mode: SliderChangeMode): void {
    this.patternPct = Math.round(value) / 100;
    if (this.sliderSettled(mode)) {
      setNumber(this.slotKeys().pattern, this.patternPct);
    }
  }

  private onDimSlider(value: number, mode: SliderChangeMode): void {
    this.chatDim = Math.round(value) / 100;
    if (this.sliderSettled(mode)) {
      setNumber(this.slotKeys().dim, this.chatDim);
    }
  }

  private afterLocalChange(): void {
    if (this.isAppBg) {
      return;
    }
    bumpLocalWallpaperEpoch();
    invalidateDefaultSnapshot(this.forDark);
  }

  private removeQuietly(path: string): void {
    if (path === '' || wallpaperFileStillUsed(path, referencedWallpaperPaths())) {
      return;
    }
    try {
      fs.unlinkSync(path);
    } catch (error) {
      logE(`AppearanceBackgroundPage.removeQuietly failed: ${error}`);
    }
    try {
      fs.unlinkSync(uploadedThumbPath(path));
    } catch (_error) {
      // Missing thumbnail is normal for legacy files.
    }
  }

  private dropLocalForChatSlot(): void {
    if (this.isAppBg || this.localPath === '') {
      return;
    }
    const previous: string = this.localPath;
    setString(this.localKey(), '');
    this.localPath = '';
    this.removeQuietly(previous);
    this.loadUploaded();
    this.afterLocalChange();
  }

  private cleanupDetachedLocalOverride(
    targetClient: TdClient | null,
    targetDark: boolean,
    targetLocalKey: string,
    prevLocal: string
  ): void {
    if (targetClient === null || targetClient !== getTdClient() || prevLocal === '') {
      return;
    }
    if ((AppStorage.get<string>(targetLocalKey) ?? '') !== prevLocal) {
      return;
    }
    setString(targetLocalKey, '');
    this.removeQuietly(prevLocal);
    bumpLocalWallpaperEpoch();
    invalidateDefaultSnapshot(targetDark);
  }

  private endApply(): void {
    this.applyingId = '';
    if (this.applyingRow !== null) {
      this.applyingRow.applying = false;
      this.applyingRow = null;
    }
  }

  private requestGalleryApply(row: GalleryRow): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    if (this.isAppBg) {
      this.executeGalleryApply(row);
      return;
    }
    const modeLabel: string = this.modeText();
    this.pendingAction = 'gallery';
    this.pendingRow = row;
    this.pendingSolid = '';
    this.confirmResetMode = false;
    this.confirmTitle = $r('app.string.ap_bg_confirm_apply_title');
    this.confirmBody = this.localPath !== ''
      ? str('ap_bg_confirm_apply_mode_replaces_local', modeLabel)
      : str('ap_bg_confirm_apply_mode_body', modeLabel);
    this.confirmCta = $r('app.string.ap_bg_confirm_apply_cta');
    this.openSheet('confirm');
  }

  private requestSolidApply(color: string): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    if (this.isAppBg) {
      this.executeSolidApply(color);
      return;
    }
    const modeLabel: string = this.modeText();
    this.pendingAction = 'solid';
    this.pendingRow = null;
    this.pendingSolid = color;
    this.confirmResetMode = false;
    this.confirmTitle = $r('app.string.ap_bg_confirm_apply_title');
    this.confirmBody = this.localPath !== ''
      ? str('ap_bg_confirm_apply_mode_replaces_local', modeLabel)
      : str('ap_bg_confirm_apply_mode_body', modeLabel);
    this.confirmCta = $r('app.string.ap_bg_confirm_apply_cta');
    this.openSheet('confirm');
  }

  private requestAccountReset(followSys: boolean): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    if (this.isAppBg) {
      this.executeReset(false);
      return;
    }
    const modeLabel: string = this.modeText();
    this.pendingRow = null;
    this.pendingSolid = '';
    this.confirmResetMode = true;
    if (followSys && this.localPath !== '') {
      this.pendingAction = 'followSystem';
      this.confirmTitle = $r('app.string.ap_bg_confirm_follow_both_title');
      this.confirmBody = str('ap_bg_confirm_follow_both_body', modeLabel);
    } else {
      this.pendingAction = 'resetAccount';
      this.confirmTitle = $r('app.string.ap_bg_confirm_reset_title');
      this.confirmBody = this.localPath !== ''
        ? str('ap_bg_confirm_reset_keeps_local', modeLabel)
        : str('ap_bg_confirm_reset_mode_body', modeLabel);
    }
    this.confirmCta = $r('app.string.ap_bg_confirm_reset_cta');
    this.openSheet('confirm');
  }

  private executeConfirmedAction(): void {
    if (this.pendingAction === '' || this.applyingId !== '') {
      return;
    }
    const action: string = this.pendingAction;
    const row: GalleryRow | null = this.pendingRow;
    const color: string = this.pendingSolid;
    this.clearPendingAction();
    this.closeSheet();
    if (action === 'gallery' && row !== null) {
      this.executeGalleryApply(row);
    } else if (action === 'solid' && color !== '') {
      this.executeSolidApply(color);
    } else if (action === 'resetAccount') {
      this.executeReset(false);
    } else if (action === 'followSystem') {
      this.executeReset(true);
    }
  }

  private executeGalleryApply(row: GalleryRow): void {
    const edit: number = this.beginEdit();
    this.applyingRow = row;
    row.applying = true;
    this.applyingId = row.key;
    if (this.isAppBg) {
      this.applyToAppSlot(row, edit);
      return;
    }
    const targetClient: TdClient | null = this.pageClient;
    const targetDark: boolean = this.forDark;
    const targetLocalKey: string = this.localKey();
    const prevLocal: string = this.localPath;
    invalidateDefaultSnapshot(targetDark);
    applyRemoteBackground(row.raw, targetDark).then((): void => {
      if (!this.editIsCurrent(edit)) {
        if (!this.active) {
          this.cleanupDetachedLocalOverride(targetClient, targetDark, targetLocalKey, prevLocal);
        }
        return;
      }
      this.dropLocalForChatSlot();
      const parsed: BackgroundStateResult = backgroundStateOf(row.raw);
      if (parsed.state !== null) {
        this.currentBackground = parsed.state;
      }
      this.endApply();
      this.observeCurrentBackground(row.raw);
      showToast(targetDark ? $r('app.string.cb_dark_set') : $r('app.string.cb_light_set'), 1600);
    }).catch((error: TdError): void => {
      if (!this.editIsCurrent(edit)) { return; }
      this.endApply();
      this.observeCurrentBackground();
      logE(`AppearanceBackgroundPage.executeGalleryApply failed: ${error.message}`);
      showToast($r('app.string.cb_set_failed'), 2000);
    });
  }

  private async applyToAppSlot(row: GalleryRow, edit: number): Promise<void> {
    try {
      const previous: string = this.localPath;
      const parsed: BackgroundStateResult = backgroundStateOf(row.raw);
      if (parsed.state === null) {
        throw new Error(`unpaintable background ${parsed.typeName}`);
      }
      const state: ChatBackgroundState = parsed.state;
      if (parsed.fileId > 0) {
        const downloaded: string = await downloadFileToPath(parsed.fileId);
        if (downloaded === '') {
          throw new Error(`download returned empty path for file ${parsed.fileId}`);
        }
        const usable: string = await inflateTgvIfNeeded(downloaded);
        if (usable === '' || !fs.accessSync(usable)) {
          throw new Error(`wallpaper file missing for file ${parsed.fileId}`);
        }
        state.path = usable;
      }
      if (!this.editIsCurrent(edit)) { return; }
      setString(this.slotKeys().state, serialiseSnapshot(state));
      this.currentBackground = state;
      this.localPath = '';
      this.removeQuietly(previous);
      this.loadUploaded();
      this.endApply();
      showToast($r('app.string.cb_local_applied'), 1500);
    } catch (error) {
      if (!this.editIsCurrent(edit)) { return; }
      this.endApply();
      logE(`AppearanceBackgroundPage.applyToAppSlot failed: ${error}`);
      showToast($r('app.string.cb_set_failed'), 1800);
    }
  }

  private executeSolidApply(color: string): void {
    const value: number = hexColorToInt(color);
    if (value < 0) { return; }
    const edit: number = this.beginEdit();
    const state: ChatBackgroundState = solidBackgroundState(color);
    if (this.isAppBg) {
      const previous: string = this.localPath;
      setString(this.slotKeys().state, serialiseSnapshot(state));
      this.currentBackground = state;
      this.localPath = '';
      this.removeQuietly(previous);
      this.loadUploaded();
      showToast($r('app.string.cb_local_applied'), 1500);
      return;
    }
    this.applyingId = `solid_${color}`;
    const targetClient: TdClient | null = this.pageClient;
    const targetDark: boolean = this.forDark;
    const targetLocalKey: string = this.localKey();
    const prevLocal: string = this.localPath;
    invalidateDefaultSnapshot(targetDark);
    applySolidDefaultBackground(value, targetDark).then((): void => {
      if (!this.editIsCurrent(edit)) {
        if (!this.active) {
          this.cleanupDetachedLocalOverride(targetClient, targetDark, targetLocalKey, prevLocal);
        }
        return;
      }
      // Risk #1: Only drop local override AFTER remote account-default write succeeds.
      this.dropLocalForChatSlot();
      this.currentBackground = state;
      this.endApply();
      const fill: TdObject = { '@type': 'backgroundFillSolid', 'color': value };
      const type: TdObject = { '@type': 'backgroundTypeFill', 'fill': fill };
      this.observeCurrentBackground({ '@type': 'background', 'type': type });
      showToast(targetDark ? $r('app.string.cb_dark_set') : $r('app.string.cb_light_set'), 1600);
    }).catch((error: TdError): void => {
      if (!this.editIsCurrent(edit)) { return; }
      this.endApply();
      this.observeCurrentBackground();
      logE(`AppearanceBackgroundPage.executeSolidApply failed: ${error.message}`);
      showToast($r('app.string.cb_set_failed'), 2000);
    });
  }

  private executeReset(dropLocalOnSuccess: boolean): void {
    const edit: number = this.beginEdit();
    this.applyingId = 'reset';
    if (this.isAppBg) {
      const previous: string = this.localPath;
      setString(this.slotKeys().state, '');
      this.localPath = '';
      this.currentBackground = emptyChatBackground();
      this.removeQuietly(previous);
      this.loadUploaded();
      this.endApply();
      showToast($r('app.string.cb_reset_done'), 1500);
      return;
    }
    const targetClient: TdClient | null = this.pageClient;
    const targetDark: boolean = this.forDark;
    const targetLocalKey: string = this.localKey();
    const prevLocal: string = this.localPath;
    invalidateDefaultSnapshot(targetDark);
    resetDefaultBackground(targetDark).then((): void => {
      if (!this.editIsCurrent(edit)) {
        if (!this.active && dropLocalOnSuccess) {
          this.cleanupDetachedLocalOverride(targetClient, targetDark, targetLocalKey, prevLocal);
        }
        return;
      }
      if (dropLocalOnSuccess) {
        this.dropLocalForChatSlot();
      }
      this.currentBackground = (!dropLocalOnSuccess && this.localPath !== '')
        ? localWallpaperState(this.localPath)
        : emptyChatBackground();
      this.endApply();
      this.observeCurrentBackground();
      showToast($r('app.string.cb_reset_done'), 1500);
    }).catch((error: TdError): void => {
      if (!this.editIsCurrent(edit)) { return; }
      this.endApply();
      this.observeCurrentBackground();
      logE(`AppearanceBackgroundPage.executeReset failed: ${error.message}`);
      showToast($r('app.string.cb_reset_failed'), 1800);
    });
  }

  private pickLocal(): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    this.pickingLocal = true;
    const edit: number = this.editSequence;
    const picker = new photoAccessHelper.PhotoViewPicker();
    const opts = new photoAccessHelper.PhotoSelectOptions();
    opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opts.maxSelectNumber = 1;
    picker.select(opts).then((res: photoAccessHelper.PhotoSelectResult): void => {
      this.pickingLocal = false;
      if (!this.editIsCurrent(edit) || res.photoUris.length === 0) {
        return;
      }
      this.installLocal(res.photoUris[0]);
      this.closeSheet();
    }).catch((): void => { this.pickingLocal = false; });
  }

  private installLocal(uri: string): void {
    this.beginEdit();
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const name: string = this.isAppBg
        ? appWallpaperFileName(this.forDark, Date.now())
        : localWallpaperFileName(this.forDark, Date.now());
      const dest: string = `${ctx.filesDir}/${name}`;
      const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      fs.copyFileSync(src.fd, dest);
      fs.closeSync(src);
      const previous: string = this.localPath;
      if (this.isAppBg) {
        const state: ChatBackgroundState = emptyChatBackground();
        state.custom = true;
        state.path = dest;
        setString(this.slotKeys().state, serialiseSnapshot(state));
        this.currentBackground = state;
      } else {
        setString(this.localKey(), dest);
        this.currentBackground = localWallpaperState(dest);
      }
      this.localPath = dest;
      this.removeQuietly(previous);
      this.loadUploaded();
      writeUploadedThumb(dest).then((thumb: string): void => {
        if (thumb !== '' && this.active) { this.loadUploaded(); }
      });
      this.afterLocalChange();
      showToast($r('app.string.cb_local_applied'), 1500);
    } catch (error) {
      this.observeCurrentBackground();
      logE(`AppearanceBackgroundPage.installLocal failed: ${error}`);
      showToast($r('app.string.cb_local_failed'), 1800);
    }
  }

  private useUploaded(path: string): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    this.beginEdit();
    const previous: string = this.localPath;
    const state: ChatBackgroundState = localWallpaperState(path);
    if (this.isAppBg) {
      setString(this.slotKeys().state, serialiseSnapshot(state));
    } else {
      setString(this.localKey(), path);
    }
    this.localPath = path;
    this.currentBackground = state;
    this.removeQuietly(previous);
    this.loadUploaded();
    this.afterLocalChange();
    this.closeSheet();
    showToast($r('app.string.cb_local_applied'), 1500);
  }

  private clearLocal(): void {
    if (!this.active || this.applyingId !== '' || this.pickingLocal) { return; }
    this.beginEdit();
    const previous: string = this.localPath;
    if (this.isAppBg) {
      setString(this.slotKeys().state, '');
      this.currentBackground = emptyChatBackground();
    } else {
      setString(this.localKey(), '');
      this.currentBackground = defaultChatBackgroundSnapshot(this.forDark);
    }
    this.localPath = '';
    this.removeQuietly(previous);
    this.loadUploaded();
    this.afterLocalChange();
    this.observeCurrentBackground();
    this.closeSheet();
  }

  private currentIsPattern(): boolean {
    return this.currentBackground.isPattern;
  }

  private showsDim(): boolean {
    return slotHasDim(this.effectiveSlot()) &&
      wallpaperTakesUserDim(this.currentBackground.colors, this.currentBackground.path);
  }

  private cellWidth(): number {
    if (this.gridWidth <= 0) { return 0; }
    return Math.max(0, (this.gridWidth - 20) / 3);
  }

  private previewWidth(): number {
    return Math.max(1, this.screenW - 52);
  }

  private sourceLabel(): string {
    return wallpaperSlotSourceLabel(
      this.effectiveSlot(),
      (this.currentBackground.colors.length > 0 || this.currentBackground.path !== '')
        ? this.currentBackground : null
    );
  }

  private appPreviewPanelFill(): string {
    if (!systemMaterialOff(this.systemMaterialLevel) && this.surfaceGlassOn) {
      return bubbleTintFillHex(this.forDark, this.surfaceGlassLevel);
    }
    return this.forDark ? '#232E3C' : '#FFFFFF';
  }

  private appPreviewTitleInk(): string {
    return this.forDark ? '#EAF2F9' : '#111820';
  }

  private appPreviewSubInk(): string {
    return this.forDark ? '#8FA3B8' : '#6A7885';
  }

  private appPreviewDivider(): string {
    return this.forDark ? '#1AFFFFFF' : '#14000000';
  }

  private hasAppBackgroundSet(): boolean {
    return this.isAppBg && (this.currentBackground.colors.length > 0 || this.currentBackground.path !== '');
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  opacitySheetBuilder() {
    AppearanceOpacitySheet({
      title: $r('app.string.ap_material_opacity_list'),
      enabledValue: this.surfaceGlassOn,
      levelValue: this.surfaceGlassLevel,
      accentColor: this.accent(),
      onSelectSolid: (): void => {
        setBoolean(KEY_SURFACE_GLASS_ON, false);
        bumpSurfaceGlassEpoch();
      },
      onSelectLevel: (level: number): void => {
        setNumber(KEY_SURFACE_GLASS_LEVEL, level);
        setBoolean(KEY_SURFACE_GLASS_ON, true);
        bumpSurfaceGlassEpoch();
      },
      onClose: (): void => { this.closeSheet(); }
    });
  }

  @Builder
  appHomePanelOverlay() {
    Column({ space: 0 }) {
      Row({ space: 12 }) {
        Column() {
          Text('P')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White);
        }
        .width(44)
        .height(44)
        .borderRadius(15)
        .backgroundColor(this.accent())
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center);

        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.ap_chat_list_preview_name'))
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.appPreviewTitleInk())
              .layoutWeight(1)
              .maxLines(1);
            Text($r('app.string.ap_chat_list_preview_time'))
              .fontSize(11.5)
              .fontColor(this.appPreviewSubInk());
          }
          .width('100%');
          Row().width('80%').height(6).borderRadius(3).backgroundColor(this.appPreviewSubInk()).opacity(0.5);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 12 });

      Divider().color(this.appPreviewDivider()).strokeWidth(0.5).margin({ left: 72, right: 16 });

      Row({ space: 12 }) {
        Column() {
          Text('U')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White);
        }
        .width(44)
        .height(44)
        .borderRadius(15)
        .backgroundColor('#4CAF50')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center);

        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.ap_chat_list_preview_name_2'))
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.appPreviewTitleInk())
              .layoutWeight(1)
              .maxLines(1);
            Text($r('app.string.ap_chat_list_preview_time_2'))
              .fontSize(11.5)
              .fontColor(this.appPreviewSubInk());
          }
          .width('100%');
          Row().width('64%').height(6).borderRadius(3).backgroundColor(this.appPreviewSubInk()).opacity(0.5);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 });
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.appPreviewPanelFill())
    .hitTestBehavior(HitTestMode.None);
  }

  @Builder
  previewCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.sourceLabel())
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_SECONDARY)
          .layoutWeight(1);
        if (this.applyingId !== '') {
          LoadingProgress().width(18).height(18).color(this.accent());
        }
        Text($r('app.string.ap_bg_preview_fullscreen'))
          .fontSize(13)
          .fontColor(this.accent())
          .onClick((): void => { this.fullscreenOpen = true; });
      }
      .width('100%');

      AppearanceSegmentBar({
        labels: [str('ap_mode_light_short'), str('ap_mode_dark_short')],
        selectedIndex: this.forDark ? 1 : 0,
        accentColor: this.accent(),
        onSelect: (idx: number): void => { this.setForDark(idx === 1); }
      });

      if (this.isAppBg) {
        Stack({ alignContent: Alignment.Center }) {
          WallpaperPreview({
            wallpaper: this.currentBackground,
            patternStrength: this.patternPct,
            dimAmount: this.chatDim,
            dark: this.forDark,
            previewW: this.previewWidth(),
            previewH: PREVIEW_HEIGHT,
            baseColor: systemSlotColor(this.forDark, true)
          });
          if (!this.previewRaw) {
            this.appHomePanelOverlay();
          }
        }
        .width('100%')
        .height(PREVIEW_HEIGHT)
        .borderRadius(14)
        .clip(true)
        .onClick((): void => { this.fullscreenOpen = true; });
      } else if (this.previewRaw) {
        Stack({ alignContent: Alignment.Center }) {
          WallpaperPreview({
            wallpaper: this.currentBackground,
            patternStrength: this.patternPct,
            dimAmount: this.chatDim,
            dark: this.forDark,
            previewW: this.previewWidth(),
            previewH: PREVIEW_HEIGHT,
            baseColor: systemSlotColor(this.forDark, false)
          });
        }
        .width('100%')
        .height(PREVIEW_HEIGHT)
        .borderRadius(14)
        .clip(true)
        .onClick((): void => { this.fullscreenOpen = true; });
      } else {
        Column() {
          AppearanceChatPreview({
            wallpaper: this.currentBackground,
            patternStrength: this.patternPct,
            dimAmount: this.chatDim,
            dark: this.forDark,
            textSize: this.textSize,
            bubbleRadius: this.bubbleRadius,
            widthBp: this.widthBp,
            outHex: this.bubbleHexFor(true),
            inHex: this.bubbleHexFor(false),
            bubbleGlassOn: this.bubbleGlassOn,
            bubbleGlassLevel: this.bubbleGlassLevel,
            solidOnly: systemMaterialOff(this.systemMaterialLevel),
            powerActive: this.powerActive,
            previewW: this.previewWidth(),
            previewH: PREVIEW_HEIGHT
          });
        }
        .width('100%')
        .onClick((): void => { this.fullscreenOpen = true; });
      }

      AppearanceSegmentBar({
        labels: [
          str(this.isAppBg ? 'ap_bg_preview_home' : 'ap_bg_preview_chat'),
          str('ap_bg_preview_raw')
        ],
        selectedIndex: this.previewRaw ? 1 : 0,
        accentColor: this.accent(),
        onSelect: (idx: number): void => { this.previewRaw = idx === 1; }
      });
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(AP_CARD_RADIUS);
  }

  @Builder
  fullscreenModal() {
    Stack({ alignContent: Alignment.TopEnd }) {
      if (this.isAppBg) {
        WallpaperPreview({
          wallpaper: this.currentBackground,
          patternStrength: this.patternPct,
          dimAmount: this.chatDim,
          dark: this.forDark,
          previewW: Math.max(1, this.screenW),
          previewH: Math.max(1, this.screenH),
          baseColor: systemSlotColor(this.forDark, true)
        });
        if (!this.previewRaw) {
          this.appHomePanelOverlay();
        }
      } else if (this.previewRaw) {
        WallpaperPreview({
          wallpaper: this.currentBackground,
          patternStrength: this.patternPct,
          dimAmount: this.chatDim,
          dark: this.forDark,
          previewW: Math.max(1, this.screenW),
          previewH: Math.max(1, this.screenH),
          baseColor: systemSlotColor(this.forDark, false)
        });
      } else {
        AppearanceChatPreview({
          wallpaper: this.currentBackground,
          patternStrength: this.patternPct,
          dimAmount: this.chatDim,
          dark: this.forDark,
          textSize: this.textSize,
          bubbleRadius: this.bubbleRadius,
          widthBp: this.widthBp,
          outHex: this.bubbleHexFor(true),
          inHex: this.bubbleHexFor(false),
          bubbleGlassOn: this.bubbleGlassOn,
          bubbleGlassLevel: this.bubbleGlassLevel,
          solidOnly: systemMaterialOff(this.systemMaterialLevel),
          powerActive: this.powerActive,
          previewW: Math.max(1, this.screenW),
          previewH: Math.max(1, this.screenH)
        });
      }
      Button($r('app.string.ap_bg_fullscreen_close'), { type: ButtonType.Capsule })
        .fontSize(14)
        .fontColor(Color.White)
        .backgroundColor('#80000000')
        .margin({ top: this.topSafe + 16, right: 16 })
        .onClick((): void => { this.fullscreenOpen = false; });
    }
    .width('100%')
    .height('100%')
    .onClick((): void => { this.fullscreenOpen = false; });
  }

  @Builder
  localSheetBuilder() {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text($r('app.string.ap_bg_local_sheet_title'))
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');
        Text($r('app.string.ap_bg_local_sheet_sub'))
          .fontSize(12.5)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');
      }
      .width('100%');

      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.picture')).fontSize(18).fontColor([this.accent()]);
        Text($r('app.string.cb_pick_local'))
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.accent())
          .layoutWeight(1);
      }
      .width('100%')
      .height(50)
      .padding({ left: 16, right: 16 })
      .borderRadius(14)
      .backgroundColor($r('app.color.page_bg'))
      .onClick((): void => { this.pickLocal(); });

      if (this.uploaded.length > 0) {
        Column({ space: 8 }) {
          Text($r('app.string.cb_uploaded'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_SECONDARY)
            .width('100%');
          Scroll() {
            Row({ space: 10 }) {
              ForEach(this.uploaded, (path: string) => {
                Image(`file://${this.uploadedThumbs.get(path) ?? path}`)
                  .draggable(false)
                  .sourceSize({ width: 156, height: 156 })
                  .autoResize(true)
                  .width(64)
                  .height(64)
                  .borderRadius(10)
                  .clip(true)
                  .objectFit(ImageFit.Cover)
                  .border({
                    width: path === this.localPath ? 2 : 0.7,
                    color: path === this.localPath ? this.accent() : $r('app.color.divider')
                  })
                  .onClick((): void => { this.useUploaded(path); });
              }, (path: string): string => path);
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%');
        }
        .width('100%');
      } else {
        Text($r('app.string.ap_bg_empty_uploaded'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%')
          .padding({ top: 4, bottom: 4 });
      }

      if (this.localPath !== '') {
        Column({ space: 2 }) {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor(['#D93025']);
            Text(this.isAppBg
              ? str('ap_bg_reset_app_mode', this.modeText())
              : str('ap_bg_reset_chat_local_mode', this.modeText()))
              .fontSize(15.5)
              .fontColor('#D93025')
              .layoutWeight(1);
          }
          .width('100%')
          .height(48)
          .padding({ left: 16, right: 16 })
          .borderRadius(14)
          .backgroundColor($r('app.color.page_bg'))
          .onClick((): void => { this.clearLocal(); });
          if (!this.isAppBg) {
            Text($r('app.string.ap_bg_local_clear_sub'))
              .fontSize(11.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .width('100%')
              .padding({ left: 4, right: 4 });
          }
        }
        .width('100%');
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 14, bottom: 28 })
    .backgroundColor(COLOR_SURFACE);
  }

  @Builder
  confirmSheetBuilder() {
    AppearanceConfirmSheet({
      title: this.confirmTitle,
      body: this.confirmBody,
      confirmText: this.confirmCta,
      cancelText: $r('app.string.ap_bg_confirm_cancel'),
      destructive: this.confirmResetMode,
      accentColor: this.accent(),
      onConfirm: (): void => { this.executeConfirmedAction(); },
      onCancel: (): void => { this.closeSheet(); }
    });
  }

  @Builder
  activeSheetBuilder() {
    if (this.sheetKind === 'local') {
      this.localSheetBuilder();
    } else if (this.sheetKind === 'listOpacity') {
      this.opacitySheetBuilder();
    } else {
      this.confirmSheetBuilder();
    }
  }

  @Builder
  slidersCard() {
    Column({ space: 4 }) {
      if (this.currentIsPattern()) {
        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.ap_bg_pattern_strength'))
              .fontSize(15)
              .fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
            Text(`${Math.round(this.patternPct * 100)}%`)
              .fontSize(14)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%');
          Slider({
            value: Math.round(this.patternPct * 100),
            min: Math.round(BG_PATTERN_MIN * 100),
            max: 100,
            step: 5,
            style: SliderStyle.OutSet
          })
            .width('100%')
            .selectedColor(this.accent())
            .blockColor(this.accent())
            .onChange((value: number, mode: SliderChangeMode): void => {
              this.onPatternSlider(value, mode);
            });
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 8 });
      }
      if (this.currentIsPattern() && this.showsDim()) {
        AppearanceDivider();
      }
      if (this.showsDim()) {
        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.ap_bg_dim_amount'))
              .fontSize(15)
              .fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
            Text(`${Math.round(this.chatDim * 100)}%`)
              .fontSize(14)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%');
          Slider({
            value: Math.round(this.chatDim * 100),
            min: 0,
            max: Math.round(CHAT_DIM_MAX * 100),
            step: 5,
            style: SliderStyle.OutSet
          })
            .width('100%')
            .selectedColor(this.accent())
            .blockColor(this.accent())
            .onChange((value: number, mode: SliderChangeMode): void => {
              this.onDimSlider(value, mode);
            });
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 8 });
      }
    }
    .width('100%')
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(AP_CARD_RADIUS);
  }

  @Builder
  solidPaletteCard() {
    Column({ space: 10 }) {
      Text($r('app.string.cb_solid_title'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .width('100%');
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(10) } }) {
        Column({ space: 4 }) {
          Stack() {
            if (this.applyingId === 'reset') {
              LoadingProgress().width(18).height(18).color(this.accent());
            } else if (isSystemBackground(this.currentBackground)) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([this.accent()]);
            }
          }
          .width(SOLID_SWATCH)
          .height(SOLID_SWATCH)
          .borderRadius(SOLID_SWATCH / 2)
          .backgroundColor(systemSlotColor(this.forDark, this.isAppBg))
          .border({
            width: isSystemBackground(this.currentBackground) ? 2 : 0.7,
            color: isSystemBackground(this.currentBackground) ? this.accent() : $r('app.color.divider')
          });
          Text($r('app.string.cb_follow_system'))
            .fontSize(10)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .width(52)
        .onClick((): void => { this.requestAccountReset(true); });

        ForEach(solidPaletteFor(this.forDark), (color: string) => {
          Column() {
            Stack() {
              if (this.applyingId === `solid_${color}`) {
                LoadingProgress().width(18).height(18).color(this.accent());
              } else if (isSolidBackgroundOf(this.currentBackground, color)) {
                SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([this.accent()]);
              }
            }
            .width(SOLID_SWATCH)
            .height(SOLID_SWATCH)
            .borderRadius(SOLID_SWATCH / 2)
            .backgroundColor(color)
            .border({
              width: isSolidBackgroundOf(this.currentBackground, color) ? 2 : 0.7,
              color: isSolidBackgroundOf(this.currentBackground, color)
                ? this.accent() : $r('app.color.divider')
            });
          }
          .width(52)
          .height(SOLID_SWATCH)
          .onClick((): void => { this.requestSolidApply(color); });
        }, (color: string): string => `solid_${color}`);
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(AP_CARD_RADIUS);
  }

  @Builder
  settingsBody() {
    Column({ space: 12 }) {
      if (!this.isStickyPreview()) {
        this.previewCard();
      }

      if (this.hasAppBackgroundSet() && systemMaterialOff(this.systemMaterialLevel)) {
        Column() {
          AppearanceNavRow({
            title: $r('app.string.ap_power_material_link'),
            subtitle: $r('app.string.ap_bg_solid_mode_hint'),
            valueText: str('material_mode_solid'),
            iconSymbol: $r('sys.symbol.square_on_square_fill'),
            iconTint: this.accent(),
            onTap: (): void => { navigateToSetting('AppearanceMaterialPage', undefined, 'content'); }
          });
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);
      } else if (this.hasAppBackgroundSet() && !this.surfaceGlassOn) {
        Column() {
          AppearanceNavRow({
            title: $r('app.string.ap_bg_adjust_list_opacity'),
            subtitle: $r('app.string.ap_bg_opaque_panel_hint'),
            valueText: opacityLabel(this.surfaceGlassOn, this.surfaceGlassLevel),
            iconSymbol: $r('sys.symbol.square_on_square_fill'),
            iconTint: this.accent(),
            onTap: (): void => { this.openSheet('listOpacity'); }
          });
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);
      }

      if (this.currentIsPattern() || this.showsDim()) {
        this.slidersCard();
      }

      Column() {
        AppearanceNavRow({
          title: $r('app.string.ap_bg_local_sheet_entry'),
          subtitle: this.localPath !== '' ? $r('app.string.ap_bg_source_local') : $r('app.string.ap_bg_local_sheet_sub'),
          iconSymbol: $r('sys.symbol.picture'),
          iconTint: this.accent(),
          onTap: (): void => {
            this.loadUploaded();
            this.openSheet('local');
          }
        });
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      this.solidPaletteCard();

      AppearanceSectionHeader({ title: $r('app.string.ap_bg_gallery_title') });
      if (this.loadState === 'loading') {
        Column({ space: 8 }) {
          LoadingProgress().width(28).height(28).color(this.accent());
          Text($r('app.string.cb_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%')
        .padding(24)
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);
      } else if (this.loadState === 'error') {
        Column({ space: 8 }) {
          Text($r('app.string.ap_bg_gallery_retry'))
            .fontSize(14.5)
            .fontColor(this.accent());
        }
        .width('100%')
        .padding(22)
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS)
        .onClick((): void => { this.loadGallery(); });
      } else {
        GridRow({ columns: 3, gutter: 10 }) {
          ForEach(this.rows, (row: GalleryRow) => {
            GridCol({ span: 1 }) {
              AppearanceGalleryTile({
                row: row,
                cellW: this.cellWidth(),
                onTap: (): void => { this.requestGalleryApply(row); }
              });
            }
          }, (row: GalleryRow): string => row.key);
        }
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          const w: number = Number(newArea.width);
          if (w > 0 && w !== this.gridWidth) { this.gridWidth = w; }
        });
      }

      if (!this.isAppBg || this.hasAppBackgroundSet()) {
        Column() {
          if (!this.isAppBg && this.localPath !== '') {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.trash')).fontSize(17).fontColor([COLOR_TEXT_SECONDARY]);
              Text(str('ap_bg_reset_chat_local_mode', this.modeText()))
                .fontSize(15.5)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1);
            }
            .width('100%')
            .height(50)
            .padding({ left: 16, right: 16 })
            .onClick((): void => { this.clearLocal(); });
            AppearanceDivider();
          }
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(17).fontColor(['#D93025']);
            Text(this.isAppBg
              ? str('ap_bg_reset_app_mode', this.modeText())
              : str('ap_bg_reset_chat_account_mode', this.modeText()))
              .fontSize(15.5)
              .fontColor('#D93025')
              .layoutWeight(1);
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 16 })
          .onClick((): void => { this.requestAccountReset(false); });
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);
      }
    }
    .width('100%')
    .padding({
      left: 12,
      right: 12,
      top: this.isStickyPreview() ? 6 : Math.max(EDGE_OVERLAY_VP, this.topSafe + 56),
      bottom: this.bottomSafe + 28
    });
  }

  build() {
    HdsSubDestination({
      title: this.langEpoch >= 0
        ? (this.isAppBg ? $r('app.string.ap_app_bg_title') : $r('app.string.ap_chat_bg_title'))
        : '',
      scroller: this.scroller
    }) {
      Column() {
        if (this.isStickyPreview()) {
          Column() {
            this.previewCard();
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: Math.max(EDGE_OVERLAY_VP, this.topSafe + 56), bottom: 6 });

          Scroll(this.scroller) {
            this.settingsBody();
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .clip(true)
          .edgeEffect(EdgeEffect.Spring);
        } else {
          Scroll(this.scroller) {
            this.settingsBody();
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .clip(false)
          .edgeEffect(EdgeEffect.Spring);
        }
      }
      .width('100%')
      .height('100%')
      .bindContentCover($$this.fullscreenOpen, this.fullscreenModal(), {
        modalTransition: ModalTransition.ALPHA
      })
      .bindSheet($$this.sheetOpen, this.activeSheetBuilder(), {
        height: SheetSize.FIT_CONTENT,
        preferType: adaptiveSheetPreferType(this.widthBp),
        enableHoverMode: true,
        showClose: false,
        dragBar: true,
        backgroundColor: COLOR_SURFACE,
        onDisappear: (): void => {
          this.closeSheet();
        }
      });
    }
  }
}
