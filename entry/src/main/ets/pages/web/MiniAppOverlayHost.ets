import { ComponentContent, OverlayManager, UIContext, curves, promptAction } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { vibrator } from '@kit.SensorServiceKit';
import { getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { closeMiniApp } from '../../store/BotApi';
import { refreshWebBridge } from '../../store/ProxyApi';
import { computeInitials } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import { NativeGlassHost } from '../chat/NativeGlassHost';
import { openTelegramTargetPicker } from '../common/TelegramTargetPickerSheet';
import {
  MiniAppLaunch, MiniAppSession, isSameMiniAppLaunch, miniAppOrigin, miniAppTheme
} from '../../util/miniAppModel';
import {
  MiniAppBridge, MiniAppEvent, MiniAppButton, classifyMiniAppNavigation,
  miniAppButton, miniAppBootstrap, miniAppBridgePermission,
  miniAppCustomMethodResultScript, miniAppReceiveScript, miniAppString,
  miniAppColor, miniAppUrlWithFullscreenSupport, parseMiniAppChatTypes,
  resolveMiniAppTelegramUrl
} from '../../util/miniAppBridge';
import {
  MiniAppEdgeSide, MiniAppFloatBounds, MiniAppFloatPos, MiniAppSnapResult,
  clampMiniAppDragPos, computeMiniAppSnap, dockedMiniAppFloatPos,
  expandedMiniAppFloatPos
} from '../../util/miniAppFloating';
import { KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { registerMiniAppHost } from '../../util/miniAppRuntime';
import { formatInlineDraft } from '../../util/telegramTargetPicker';
import { openTelegramLink } from '../../util/openTelegramLink';
import { normalizeTelegramLink } from '../../util/linkNav';
import { normalizeTgScheme } from '../../util/deepLink';
import { openUrl } from '../../util/openUrl';
import { openWebUrl } from '../../util/webBrowserNav';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { currentUIContext } from '../../util/uiContext';
import { showToast } from '../../util/toast';
import { str } from '../../util/strings';
import { logE, logW } from '../../util/log';
import { relativeLuminance } from '../../util/colorMath';
import { MATERIAL_EPOCH } from '../../util/overlayMaterial';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, COLOR_SURFACE,
  COLOR_PAGE_BG, KEY_APP_DARK
} from '../../util/theme';

const MINI_APP_LOAD_TIMEOUT_MS: number = 60000;
const MINI_APP_AUTO_RETRY_DELAY_MS: number = 2000;
const MINI_APP_AUTO_RETRY_LIMIT: number = 3;
const MINI_APP_FULLSCREEN_BAR_HEIGHT: number = 46;
const FLOAT_PILL_W: number = 148;
const FLOAT_PILL_H: number = 46;
const FLOAT_PILL_RADIUS: number = 23;
const FLOAT_DOCKED_W: number = 44;
const FLOAT_MARGIN_X: number = 12;
const FLOAT_TOP_EXTRA: number = 10;
const FLOAT_BOTTOM_EXTRA: number = 84;
const FLOAT_AUTO_DOCK_MS: number = 3000;
const FLOAT_UNDOCK_AUTO_MS: number = 3500;

interface MiniAppOverlayHooks {
  minimize: () => void;
  restore: () => void;
  close: () => void;
  handleBackPress: () => boolean;
  isMinimized: () => boolean;
  getLaunch: () => MiniAppLaunch | null;
}

class MiniAppOverlayArgs {
  owner: number;
  launch: MiniAppLaunch;
  controller: MiniAppOverlayController;

  constructor(owner: number, launch: MiniAppLaunch, controller: MiniAppOverlayController) {
    this.owner = owner;
    this.launch = launch;
    this.controller = controller;
  }
}

export class MiniAppOverlayController {
  private manager: OverlayManager | null = null;
  private content: ComponentContent<MiniAppOverlayArgs> | null = null;
  private generation: number = 0;
  private activeLaunch: MiniAppLaunch | null = null;
  private hooks: MiniAppOverlayHooks | null = null;
  private unregisterRuntime: (() => void) | null = null;

  install(): void {
    if (this.unregisterRuntime !== null) { return; }
    this.unregisterRuntime = registerMiniAppHost({
      open: (launch: MiniAppLaunch): boolean => this.open(launch),
      minimize: (): void => { this.minimize(); },
      restore: (): void => { this.restore(); },
      close: (): void => { this.close(); },
      handleBackPress: (): boolean => this.handleBackPress(),
      isOpen: (): boolean => this.content !== null,
      isMinimized: (): boolean => this.hooks?.isMinimized() ?? false
    });
  }

  open(launch: MiniAppLaunch): boolean {
    const ui: UIContext | null = currentUIContext();
    if (ui === null) { return false; }
    if (this.content !== null && isSameMiniAppLaunch(this.activeLaunch, launch)) {
      this.restore();
      return true;
    }
    this.destroyImmediate();
    try {
      const manager: OverlayManager = ui.getOverlayManager();
      const owner: number = ++this.generation;
      this.activeLaunch = launch;
      this.manager = manager;
      const content = new ComponentContent<MiniAppOverlayArgs>(
        ui,
        wrapBuilder(buildMiniAppOverlay),
        new MiniAppOverlayArgs(owner, launch, this)
      );
      this.content = content;
      manager.addComponentContent(content);
      return true;
    } catch (error) {
      logE(`[miniapp-overlay] open failed: ${error}`);
      this.destroyImmediate();
      return false;
    }
  }

  bindHooks(owner: number, hooks: MiniAppOverlayHooks | null): void {
    if (owner !== this.generation) { return; }
    this.hooks = hooks;
  }

  minimize(): void {
    this.hooks?.minimize();
  }

  restore(): void {
    this.hooks?.restore();
  }

  close(): void {
    if (this.hooks !== null) {
      this.hooks.close();
      return;
    }
    this.destroyImmediate();
  }

  finishClose(owner: number): void {
    if (owner !== this.generation) { return; }
    this.destroyImmediate();
  }

  handleBackPress(): boolean {
    if (this.content === null || this.hooks === null) { return false; }
    if (this.hooks.isMinimized()) { return false; }
    return this.hooks.handleBackPress();
  }

  destroyImmediate(): void {
    this.generation++;
    this.hooks = null;
    this.activeLaunch = null;
    const content = this.content;
    const manager = this.manager;
    this.content = null;
    this.manager = null;
    if (content !== null) {
      try { manager?.removeComponentContent(content); }
      catch (error) { logE(`[miniapp-overlay] remove failed: ${error}`); }
      content.dispose();
    }
  }
}

export const miniAppOverlayController: MiniAppOverlayController = new MiniAppOverlayController();

export function installMiniAppOverlayHost(): void {
  miniAppOverlayController.install();
}

@Component
struct MiniAppOverlayView {
  owner: number = 0;
  launch: MiniAppLaunch = { kind: 'web', chatId: 0, botUserId: 0, title: '' };
  overlayController: MiniAppOverlayController = miniAppOverlayController;

  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp('topSafeHeight') @Watch('onBoundsChanged') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') @Watch('onBoundsChanged') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') @Watch('onBoundsChanged') screenW: number = 360;
  @StorageProp('screenHeightVp') @Watch('onBoundsChanged') screenH: number = 780;
  @StorageProp('keyboardHeightVp') @Watch('onBoundsChanged') keyboardH: number = 0;
  @StorageProp(KEY_APP_DARK) @Watch('themeChanged') private appDark: boolean = false;
  @StorageProp('appIsForeground') @Watch('onAppForegroundChanged') private appForeground: boolean = true;

  @State private title: string = '';
  @State private appUrl: string = '';
  @State private origin: string = '';
  @State private progress: number = 0;
  @State private loading: boolean = true;
  @State private failed: boolean = false;
  @State private backVisible: boolean = false;
  @State private settingsVisible: boolean = false;
  @State private mainButton: MiniAppButton = miniAppButton({});
  @State private secondaryButton: MiniAppButton = miniAppButton({});
  @State private headerColor: string = '';
  @State private pageBackground: string = '';
  @State private bottomBarColor: string = '';
  @State private fullscreen: boolean = false;
  @State private chromeMenuShown: boolean = false;

  @State private minimized: boolean = false;
  @State private floatSide: MiniAppEdgeSide = 'right';
  @State private floatDocked: boolean = false;
  @State private pillPressed: boolean = false;
  @State private floatX: number = 200;
  @State private floatY: number = 560;
  @State private botAvatarPath: string = '';
  @State private botInitials: string = '?';
  @State private frozenW: number = 0;
  @State private frozenH: number = 0;

  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: MiniAppBridge = new MiniAppBridge((event: MiniAppEvent): void => this.onEvent(event));
  private session: MiniAppSession = new MiniAppSession(
    (request: TdRequest) => getTdClient().send(request, 20000), closeMiniApp);
  private botUsername: string = '';
  private requireSameOrigin: boolean = false;
  private currentOrigin: string = '';
  private disposed: boolean = false;
  private closing: boolean = false;
  private sendingData: boolean = false;
  private needsCloseConfirmation: boolean = false;
  private dialogOpen: boolean = false;
  private scanningQr: boolean = false;
  private loadTimer: number = -1;
  private autoDockTimer: number = -1;
  private restoreFocusTimer: number = -1;
  private autoRetryCount: number = 0;
  private viewportHeight: number = 0;
  private dragStartX: number = 0;
  private dragStartY: number = 0;
  private dragMoved: boolean = false;
  private floatInitialized: boolean = false;

  aboutToAppear(): void {
    refreshWebBridge();
    this.title = this.launch.title;
    this.botInitials = computeInitials(this.title !== '' ? this.title : 'A');
    this.ensureFloatPosition();
    this.overlayController.bindHooks(this.owner, {
      minimize: (): void => { this.minimize(); },
      restore: (): void => { this.restore(); },
      close: (): void => { this.close(); },
      handleBackPress: (): boolean => this.handleBackPress(),
      isMinimized: (): boolean => this.minimized,
      getLaunch: (): MiniAppLaunch | null => this.launch
    });
    this.loadBotIdentity();
    this.start();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.overlayController.bindHooks(this.owner, null);
    this.clearAutoDockTimer();
    this.clearRestoreFocusTimer();
    this.clearLoadTimer();
    this.bridge.dispose();
    this.session.close();
    try { this.controller.deleteJavaScriptRegister('PetrelMiniApp'); } catch (_) {}
  }

  private floatBounds(): MiniAppFloatBounds {
    return {
      screenW: Math.max(200, this.screenW),
      screenH: Math.max(320, this.screenH),
      topSafe: Math.max(0, this.topSafe),
      bottomSafe: Math.max(0, this.bottomSafe),
      keyboardH: Math.max(0, this.keyboardH),
      pillW: FLOAT_PILL_W,
      pillH: FLOAT_PILL_H,
      marginX: FLOAT_MARGIN_X,
      topExtra: FLOAT_TOP_EXTRA,
      bottomExtra: FLOAT_BOTTOM_EXTRA
    };
  }

  private ensureFloatPosition(): void {
    const bounds: MiniAppFloatBounds = this.floatBounds();
    const targetY: number = this.floatInitialized ? this.floatY : bounds.screenH;
    const pos: MiniAppFloatPos = this.floatDocked
      ? dockedMiniAppFloatPos(this.floatSide, targetY, bounds, FLOAT_DOCKED_W)
      : expandedMiniAppFloatPos(this.floatSide, targetY, bounds);
    this.floatX = pos.x;
    this.floatY = pos.y;
    this.floatInitialized = true;
  }

  private onBoundsChanged(): void {
    this.ensureFloatPosition();
  }

  private clearAutoDockTimer(): void {
    if (this.autoDockTimer !== -1) {
      clearTimeout(this.autoDockTimer);
      this.autoDockTimer = -1;
    }
  }

  private clearRestoreFocusTimer(): void {
    if (this.restoreFocusTimer !== -1) {
      clearTimeout(this.restoreFocusTimer);
      this.restoreFocusTimer = -1;
    }
  }

  private runSpring(curve: ICurve, action: () => void): void {
    const smooth: boolean = AppStorage.get<boolean>(KEY_POWER_SMOOTH_TRANSITIONS) ?? true;
    if (smooth) {
      this.getUIContext().animateTo({ curve }, action);
    } else {
      action();
    }
  }

  private scheduleAutoDock(delayMs: number = FLOAT_AUTO_DOCK_MS): void {
    this.clearAutoDockTimer();
    this.autoDockTimer = setTimeout((): void => {
      this.autoDockTimer = -1;
      if (this.disposed || !this.minimized || this.floatDocked) { return; }
      this.dockPill();
    }, delayMs);
  }

  private dockPill(): void {
    this.clearAutoDockTimer();
    const pos: MiniAppFloatPos = dockedMiniAppFloatPos(
      this.floatSide, this.floatY, this.floatBounds(), FLOAT_DOCKED_W
    );
    this.runSpring(curves.springMotion(0.36, 0.86), (): void => {
      this.floatDocked = true;
      this.floatX = pos.x;
      this.floatY = pos.y;
    });
  }

  private undockPill(): void {
    const pos: MiniAppFloatPos = expandedMiniAppFloatPos(
      this.floatSide, this.floatY, this.floatBounds()
    );
    this.runSpring(curves.springMotion(0.34, 0.82), (): void => {
      this.floatDocked = false;
      this.floatX = pos.x;
      this.floatY = pos.y;
    });
    this.scheduleAutoDock(FLOAT_UNDOCK_AUTO_MS);
  }

  private pillBorderRadius(): BorderRadiuses {
    if (!this.floatDocked) {
      return {
        topLeft: FLOAT_PILL_RADIUS,
        bottomLeft: FLOAT_PILL_RADIUS,
        topRight: FLOAT_PILL_RADIUS,
        bottomRight: FLOAT_PILL_RADIUS
      };
    }
    if (this.floatSide === 'left') {
      return {
        topLeft: 0,
        bottomLeft: 0,
        topRight: FLOAT_PILL_RADIUS,
        bottomRight: FLOAT_PILL_RADIUS
      };
    }
    return {
      topLeft: FLOAT_PILL_RADIUS,
      bottomLeft: FLOAT_PILL_RADIUS,
      topRight: 0,
      bottomRight: 0
    };
  }

  private loadBotIdentity(): void {
    const botId: number = this.launch.botUserId;
    if (botId <= 0) { return; }
    const req: TdRequest = { '@type': 'getUser' };
    req['user_id'] = botId;
    getTdClient().send(req, 10000).then((user: TdObject): void => {
      if (this.disposed) { return; }
      const usernames = user['usernames'] as TdObject | undefined;
      const activeList = (usernames?.['active_usernames'] as string[] | undefined) ?? [];
      if (activeList.length > 0 && activeList[0] !== '') {
        this.botUsername = activeList[0];
      }
      const first: string = (user['first_name'] as string | undefined) ?? '';
      const last: string = (user['last_name'] as string | undefined) ?? '';
      const fullName: string = `${first} ${last}`.trim();
      if (fullName !== '') {
        this.botInitials = computeInitials(fullName);
        if (this.title === '') { this.title = fullName; }
      }
      const photo = user['profile_photo'] as TdObject | undefined;
      const small = photo?.['small'] as TdObject | undefined;
      const local = small?.['local'] as TdObject | undefined;
      const localPath: string = (local?.['path'] as string | undefined) ?? '';
      const completed: boolean = local?.['is_downloading_completed'] === true;
      if (completed && localPath !== '') {
        this.botAvatarPath = localPath;
        return;
      }
      const fileId: number = (small?.['id'] as number | undefined) ?? 0;
      if (fileId > 0) {
        const dl: TdRequest = { '@type': 'downloadFile' };
        dl['file_id'] = fileId;
        dl['priority'] = 16;
        dl['synchronous'] = true;
        getTdClient().send(dl, 15000).then((file: TdObject): void => {
          if (this.disposed) { return; }
          const dlLocal = file['local'] as TdObject | undefined;
          const dlPath: string = (dlLocal?.['path'] as string | undefined) ?? '';
          if (dlLocal?.['is_downloading_completed'] === true && dlPath !== '') {
            this.botAvatarPath = dlPath;
          }
        }).catch((): void => {});
      }
    }).catch((): void => {});
  }

  private async ensureBotUsername(): Promise<string> {
    if (this.botUsername !== '') { return this.botUsername; }
    const botId: number = this.launch.botUserId;
    if (botId <= 0) { return ''; }
    try {
      const req: TdRequest = { '@type': 'getUser' };
      req['user_id'] = botId;
      const user: TdObject = await getTdClient().send(req, 10000);
      const usernames = user['usernames'] as TdObject | undefined;
      const activeList = (usernames?.['active_usernames'] as string[] | undefined) ?? [];
      if (activeList.length > 0 && activeList[0] !== '') {
        this.botUsername = activeList[0];
        return this.botUsername;
      }
    } catch (_err) {}
    return '';
  }

  // Only pause ArkWeb timers when the whole App moves to the system background.
  // Minimizing into the floating pill keeps WebView active so login polling/JS run uninterrupted.
  private onAppForegroundChanged(): void {
    if (this.disposed || this.appUrl === '') { return; }
    const active: boolean = this.appForeground;
    this.emit('visibility_changed', { 'is_visible': active });
    try {
      if (active) { this.controller.onActive(); }
      else { this.controller.onInactive(); }
    } catch (_) {}
  }

  private minimize(): void {
    if (this.disposed || this.minimized) { return; }
    this.clearRestoreFocusTimer();
    this.chromeMenuShown = false;
    this.floatDocked = false;
    this.pillPressed = false;
    try { this.getUIContext().getFocusController().clearFocus(); } catch (_) {}
    this.ensureFloatPosition();
    if (this.frozenW <= 0) { this.frozenW = this.screenW; }
    if (this.frozenH <= 0) { this.frozenH = this.screenH; }
    this.minimized = true;
    this.scheduleAutoDock(FLOAT_AUTO_DOCK_MS);
  }

  private restore(): void {
    if (this.disposed || !this.minimized) { return; }
    this.clearAutoDockTimer();
    this.clearRestoreFocusTimer();
    this.pillPressed = false;
    this.floatDocked = false;
    this.minimized = false;
    try {
      if (this.appForeground) {
        this.controller.onActive();
      }
      this.controller.runJavaScript('try{window.dispatchEvent(new Event("focus"));}catch(e){}')
        .catch((): void => {});
    } catch (_) {}
    this.restoreFocusTimer = setTimeout((): void => {
      this.restoreFocusTimer = -1;
      if (!this.disposed && !this.minimized) {
        try { this.controller.requestFocus(); } catch (_) {}
      }
    }, 40);
    this.emit('visibility_changed', { 'is_visible': true });
  }

  private headerInk(): ResourceColor {
    if (this.headerColor === '') { return COLOR_TEXT_PRIMARY; }
    return relativeLuminance(this.headerColor) > 0.179 ? '#000000' : '#ffffff';
  }

  private chromePillFill(): ResourceColor {
    return this.appDark ? '#52FFFFFF' : '#4D000000';
  }

  @Builder
  chromeMenu() {
    Column() {
      Text(str('web_reload')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).width('100%').height(44)
        .padding({ left: 16, right: 16 }).textAlign(TextAlign.Start)
        .onClick((): void => { this.chromeMenuShown = false; this.reload(); });
      if (this.settingsVisible) {
        Text(str('miniapp_settings')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).width('100%').height(44)
          .padding({ left: 16, right: 16 }).textAlign(TextAlign.Start)
          .onClick((): void => {
            this.chromeMenuShown = false;
            this.emit('settings_button_pressed');
          });
      }
      Text(str('tglink_close')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY).width('100%').height(44)
        .padding({ left: 16, right: 16 }).textAlign(TextAlign.Start)
        .onClick((): void => { this.chromeMenuShown = false; this.close(true); });
    }.width(160).backgroundColor(COLOR_SURFACE).borderRadius(12)
      .padding({ top: 4, bottom: 4 });
  }

  private async start(): Promise<void> {
    if (this.disposed) { return; }
    this.failed = false;
    this.loading = true;
    try {
      const result = await this.session.open(this.launch, this.appDark);
      if (result === null || this.disposed) { return; }
      this.requireSameOrigin = result.requireSameOrigin;
      this.origin = miniAppOrigin(result.url);
      this.currentOrigin = this.origin;
      this.appUrl = miniAppUrlWithFullscreenSupport(result.url);
      this.armLoadTimer();
    } catch (caught) {
      const msg: string = (caught as Error)?.message ?? `${caught}`;
      logE(`[miniapp-overlay] start failed kind=${this.launch.kind} bot=${this.launch.botUserId}: ${msg}`);
      if (!this.disposed) { this.failed = true; this.loading = false; }
    }
  }

  private clearLoadTimer(): void {
    if (this.loadTimer !== -1) { clearTimeout(this.loadTimer); this.loadTimer = -1; }
  }

  private armLoadTimer(): void {
    this.clearLoadTimer();
    this.loadTimer = setTimeout((): void => {
      this.loadTimer = -1;
      if (this.retryOnce('load-timeout')) { return; }
      this.failed = true;
      this.loading = false;
    }, MINI_APP_LOAD_TIMEOUT_MS);
  }

  private loaded(): void {
    this.clearLoadTimer();
    this.loading = false;
    this.autoRetryCount = 0;
  }

  private retryOnce(_reason: string): boolean {
    if (this.autoRetryCount >= MINI_APP_AUTO_RETRY_LIMIT || this.appUrl === '' || this.disposed) {
      return false;
    }
    this.autoRetryCount++;
    setTimeout((): void => { if (!this.disposed) { this.reload(); } }, MINI_APP_AUTO_RETRY_DELAY_MS);
    return true;
  }

  private reload(): void {
    if (this.appUrl === '') { this.start(); return; }
    this.failed = false;
    this.loading = true;
    this.progress = 0;
    this.armLoadTimer();
    try { this.controller.refresh(); } catch (_) { this.failed = true; this.loaded(); }
  }

  private emit(name: string, data: Record<string, Object> = {}): void {
    if (this.disposed || this.appUrl === '') { return; }
    try {
      this.controller.runJavaScript(miniAppReceiveScript(name, data)).catch((): void => {});
    } catch (_) {}
  }

  private themeChanged(): void {
    this.headerColor = '';
    this.pageBackground = '';
    this.bottomBarColor = '';
    this.emit('theme_changed', { 'theme_params': miniAppTheme(this.appDark) });
  }

  private viewportChanged(): void {
    if (this.viewportHeight <= 0 || this.minimized) { return; }
    this.emit('viewport_changed', {
      'height': this.viewportHeight,
      'is_state_stable': true,
      'is_expanded': true
    });
    this.safeAreaChanged();
  }

  private safeAreaChanged(): void {
    const bottom = this.mainButton.visible || this.secondaryButton.visible ? 0 : this.bottomSafe;
    const top = this.fullscreen ? this.topSafe : 0;
    const contentTop = this.fullscreen ? MINI_APP_FULLSCREEN_BAR_HEIGHT : 0;
    this.emit('safe_area_changed', { 'top': top, 'bottom': bottom, 'left': 0, 'right': 0 });
    this.emit('content_safe_area_changed', { 'top': contentTop, 'bottom': 0, 'left': 0, 'right': 0 });
  }

  private armSafeAreaRepeats(): void {
    const delays: number[] = [200, 700, 1600];
    for (let i = 0; i < delays.length; i++) {
      const delay: number = delays[i];
      setTimeout((): void => {
        if (this.disposed || !this.fullscreen) { return; }
        this.safeAreaChanged();
      }, delay);
    }
  }

  private requestFullscreen(data: Record<string, Object>): void {
    if (this.fullscreen) { this.emit('fullscreen_failed', { 'error': 'ALREADY_FULLSCREEN' }); return; }
    this.fullscreen = true;
    this.emit('fullscreen_changed', { 'is_fullscreen': true, 'blur_enabled': data['blur'] !== false });
    this.viewportChanged();
    this.armSafeAreaRepeats();
  }

  private exitFullscreen(): void {
    const wasFullscreen = this.fullscreen;
    this.fullscreen = false;
    this.emit('fullscreen_changed', { 'is_fullscreen': false });
    if (wasFullscreen) { this.viewportChanged(); }
  }

  private async close(force: boolean = false): Promise<void> {
    if (this.closing || this.disposed) { return; }
    this.closing = true;
    this.chromeMenuShown = false;
    if (!force && this.needsCloseConfirmation) {
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: str('miniapp_close_title'),
          message: str('miniapp_close_message'),
          buttons: [
            { text: str('cancel'), color: '#707579' },
            { text: str('tglink_close'), color: '#3390ec' }
          ]
        });
        if (result.index !== 1) { this.closing = false; return; }
      } catch (_) { this.closing = false; return; }
    }
    this.clearRestoreFocusTimer();
    try { this.getUIContext().getFocusController().clearFocus(); } catch (_) {}
    if (!this.disposed) {
      this.session.close();
      this.overlayController.finishClose(this.owner);
    }
  }

  private async promptBackExit(): Promise<void> {
    if (this.dialogOpen || this.closing || this.disposed || this.minimized) { return; }
    this.dialogOpen = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: str('miniapp_back_exit_title'),
        message: str('miniapp_back_exit_message'),
        buttons: [
          { text: str('miniapp_minimize_run'), color: '#3390ec' },
          { text: str('miniapp_exit'), color: '#e53935' },
          { text: str('cancel'), color: '#707579' }
        ]
      });
      if (this.disposed || this.minimized) { return; }
      if (result.index === 0) {
        this.minimize();
      } else if (result.index === 1) {
        this.close(true);
      }
    } catch (_) {
    } finally {
      this.dialogOpen = false;
    }
  }

  private handleBackPress(): boolean {
    if (this.minimized || this.disposed) { return false; }
    if (this.chromeMenuShown) {
      this.chromeMenuShown = false;
      return true;
    }
    if (this.backVisible && !this.failed) {
      this.emit('back_button_pressed');
      return true;
    }
    try {
      if (this.controller.accessBackward()) {
        this.controller.backward();
        return true;
      }
    } catch (_) {}
    this.promptBackExit();
    return true;
  }

  private routeTelegramUrl(url: string): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const normalized: string = normalizeTgScheme(url.trim());
    if (normalized === '') { return; }
    this.minimize();
    openTelegramLink(context, normalized, false);
  }

  private openLink(url: string, telegram: boolean, tryBrowser: boolean = false): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const trimmed: string = url.trim();
    if (trimmed === '') { return; }
    if (telegram) {
      const resolved: string = resolveMiniAppTelegramUrl(trimmed);
      if (resolved !== '') {
        this.routeTelegramUrl(resolved);
      }
      return;
    }
    if (normalizeTelegramLink(trimmed) !== '' || /^tg:/i.test(trimmed)) {
      this.routeTelegramUrl(resolveMiniAppTelegramUrl(trimmed) || trimmed);
      return;
    }
    if (/^https?:\/\//i.test(trimmed)) {
      if (tryBrowser) {
        openUrl(context, trimmed);
      } else {
        this.minimize();
        openWebUrl(context, trimmed);
      }
      return;
    }
    if (/^[a-z][a-z0-9+.-]*:/i.test(trimmed)) {
      const lower: string = trimmed.toLowerCase();
      if (!lower.startsWith('javascript:') && !lower.startsWith('file:') && !lower.startsWith('content:')) {
        openUrl(context, trimmed);
      }
    }
  }

  private interceptNavigation(url: string, isMainFrame: boolean): boolean {
    const decision = classifyMiniAppNavigation(url, isMainFrame);
    if (decision === 'allow') { return false; }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (decision === 'telegram') {
      this.routeTelegramUrl(url);
      return true;
    }
    if (decision === 'external_web') {
      this.minimize();
      openWebUrl(context, url, (): void => {}, true);
      return true;
    }
    if (decision === 'external_scheme') {
      openUrl(context, url, (): void => {});
      return true;
    }
    return true;
  }

  private proxyConfig(): JavaScriptProxy {
    if (this.requireSameOrigin) {
      return {
        object: this.bridge, name: 'PetrelMiniApp', methodList: ['postEvent'],
        controller: this.controller, permission: miniAppBridgePermission(this.appUrl)
      };
    }
    return {
      object: this.bridge, name: 'PetrelMiniApp', methodList: ['postEvent'],
      controller: this.controller
    };
  }

  private invokeCustomMethod(data: Record<string, Object>): void {
    const reqId = miniAppString(data, 'req_id');
    const method = miniAppString(data, 'method').trim();
    const botUserId = this.launch.botUserId;
    if (botUserId <= 0 || method === '') {
      this.emit('custom_method_invoked', { 'req_id': reqId, 'error': 'UNSUPPORTED_METHOD' });
      return;
    }
    const rawParams: Object | undefined = data['params'];
    let parameters: string = '{}';
    if (typeof rawParams === 'string') {
      parameters = rawParams === '' ? '{}' : rawParams;
    } else if (rawParams !== undefined && rawParams !== null) {
      try { parameters = JSON.stringify(rawParams); } catch (_) { parameters = '{}'; }
    }
    const req: TdRequest = { '@type': 'sendWebAppCustomRequest' };
    req['bot_user_id'] = botUserId;
    req['method'] = method;
    req['parameters'] = parameters;
    getTdClient().send(req, 20000).then((res: TdObject): void => {
      if (this.disposed || this.appUrl === '') { return; }
      const rawResult = (res['result'] as string | undefined) ?? '';
      try {
        this.controller.runJavaScript(miniAppCustomMethodResultScript(reqId, rawResult)).catch((): void => {});
      } catch (_) {}
    }).catch((error: TdError): void => {
      if (this.disposed || this.appUrl === '') { return; }
      logW(`[miniapp-overlay] custom method ${method} failed: ${error.code} ${error.message}`);
      this.emit('custom_method_invoked', {
        'req_id': reqId,
        'error': error.message !== '' ? error.message : 'UNKNOWN_ERROR'
      });
    });
  }

  private async requestWriteAccess(): Promise<void> {
    const botUserId = this.launch.botUserId;
    if (botUserId <= 0 || this.dialogOpen) {
      this.emit('write_access_requested', { 'status': 'cancelled' });
      return;
    }
    const checkReq: TdRequest = { '@type': 'canBotSendMessages' };
    checkReq['bot_user_id'] = botUserId;
    try {
      await getTdClient().send(checkReq, 15000);
      if (!this.disposed) { this.emit('write_access_requested', { 'status': 'allowed' }); }
      return;
    } catch (caught) {
      const err = caught as TdError;
      if (err.code !== 404) {
        logW(`[miniapp-overlay] canBotSendMessages failed bot=${botUserId}: ${err.code} ${err.message}`);
        if (!this.disposed) { this.emit('write_access_requested', { 'status': 'cancelled' }); }
        return;
      }
    }
    if (this.disposed || this.dialogOpen) {
      this.emit('write_access_requested', { 'status': 'cancelled' });
      return;
    }
    this.dialogOpen = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: str('miniapp_write_access_title'),
        message: str('miniapp_write_access_message'),
        buttons: [
          { text: str('cancel'), color: '#707579' },
          { text: str('color_picker_confirm'), color: '#3390ec' }
        ]
      });
      if (this.disposed) { this.dialogOpen = false; return; }
      if (result.index !== 1) {
        this.emit('write_access_requested', { 'status': 'cancelled' });
        this.dialogOpen = false;
        return;
      }
      const allowReq: TdRequest = { '@type': 'allowBotToSendMessages' };
      allowReq['bot_user_id'] = botUserId;
      await getTdClient().send(allowReq, 15000);
      if (!this.disposed) { this.emit('write_access_requested', { 'status': 'allowed' }); }
    } catch (caught) {
      const err = caught as TdError;
      logW(`[miniapp-overlay] allowBotToSendMessages failed bot=${botUserId}: ${err.code} ${err.message}`);
      if (!this.disposed) { this.emit('write_access_requested', { 'status': 'cancelled' }); }
    }
    this.dialogOpen = false;
  }

  private async requestPhone(): Promise<void> {
    const botUserId = this.launch.botUserId;
    if (botUserId <= 0 || this.dialogOpen) {
      this.emit('phone_requested', { 'status': 'cancelled' });
      return;
    }
    this.dialogOpen = true;
    try {
      const botName: string = this.headerTitleText();
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: str('miniapp_phone_title'),
        message: str('miniapp_phone_message', botName),
        buttons: [
          { text: str('cancel'), color: '#707579' },
          { text: str('miniapp_phone_share'), color: '#3390ec' }
        ]
      });
      if (this.disposed) { this.dialogOpen = false; return; }
      if (result.index !== 1) {
        this.emit('phone_requested', { 'status': 'cancelled' });
        this.dialogOpen = false;
        return;
      }
      const req: TdRequest = { '@type': 'sharePhoneNumber' };
      req['user_id'] = botUserId;
      await getTdClient().send(req, 15000);
      if (!this.disposed) { this.emit('phone_requested', { 'status': 'sent' }); }
    } catch (caught) {
      const err = caught as TdError;
      logW(`[miniapp-overlay] sharePhoneNumber failed bot=${botUserId}: ${err.code} ${err.message}`);
      if (!this.disposed) { this.emit('phone_requested', { 'status': 'cancelled' }); }
    }
    this.dialogOpen = false;
  }

  private async openScanQrPopup(): Promise<void> {
    if (this.scanningQr || this.disposed) { return; }
    this.scanningQr = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const result = await scanBarcode.startScanForResult(context, {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true
      });
      if (this.disposed) { return; }
      const scanned: string = (result.originalValue ?? '').trim();
      if (scanned !== '') {
        this.emit('qr_text_received', { 'data': scanned });
      }
      this.emit('scan_qr_popup_closed');
    } catch (_err) {
      if (!this.disposed) {
        this.emit('scan_qr_popup_closed');
      }
    } finally {
      this.scanningQr = false;
    }
  }

  private async switchInlineQuery(data: Record<string, Object>): Promise<void> {
    const query: string = miniAppString(data, 'query');
    const chatTypes: string[] = parseMiniAppChatTypes(data['chat_types']);
    const username: string = await this.ensureBotUsername();
    if (this.disposed) { return; }
    if (username === '') {
      showToast(str('tglink_inline_bot_missing'), 1800);
      return;
    }
    this.minimize();
    if (chatTypes.length === 0 && this.launch.chatId !== 0) {
      navigateToChat({
        'chatId': this.launch.chatId,
        'draftText': formatInlineDraft(username, query)
      }, 'content').catch(logChatNavFailure);
      return;
    }
    openTelegramTargetPicker({
      mode: 'inline_query',
      botUserId: this.launch.botUserId,
      botUsername: username,
      query,
      chatTypes
    });
  }

  private triggerHaptic(data: Record<string, Object>): void {
    const type: string = miniAppString(data, 'type');
    let effectId: string = 'haptic.effect.soft';
    let intensity: number = 50;
    if (type === 'impact') {
      const style: string = miniAppString(data, 'impact_style');
      if (style === 'heavy' || style === 'rigid') { effectId = 'haptic.effect.hard'; intensity = 85; }
      else if (style === 'medium') { effectId = 'haptic.effect.sharp'; intensity = 65; }
      else { effectId = 'haptic.effect.soft'; intensity = 45; }
    } else if (type === 'notification') {
      const nType: string = miniAppString(data, 'notification_type');
      effectId = nType === 'error' ? 'haptic.effect.hard' : 'haptic.effect.sharp';
      intensity = nType === 'error' ? 90 : 70;
    } else {
      effectId = 'haptic.effect.soft';
      intensity = 35;
    }
    try {
      vibrator.startVibration(
        { type: 'preset', effectId, count: 1, intensity },
        { id: 0, usage: 'touch' }
      ).catch((): void => {});
    } catch (_) {}
  }

  private sendKeyboardWebAppData(data: Record<string, Object>): void {
    const buttonText = this.launch.buttonText ?? '';
    if (this.launch.kind !== 'keyboard' || this.launch.botUserId <= 0 || buttonText === '') {
      this.unsupported();
      return;
    }
    if (this.sendingData || this.closing) { return; }
    this.sendingData = true;
    const req: TdRequest = { '@type': 'sendWebAppData' };
    req['bot_user_id'] = this.launch.botUserId;
    req['button_text'] = buttonText;
    req['data'] = miniAppString(data, 'data');
    getTdClient().send(req, 15000).then((): void => {
      this.sendingData = false;
      if (!this.disposed) {
        this.closing = true;
        this.session.close();
        this.overlayController.finishClose(this.owner);
      }
    }).catch((error: TdError): void => {
      this.sendingData = false;
      logE(`[miniapp-overlay] sendWebAppData failed bot=${this.launch.botUserId}: ${error.code} ${error.message}`);
      showToast($r('app.string.action_failed_retry'));
    });
  }

  private async popup(data: Record<string, Object>): Promise<void> {
    if (this.dialogOpen) { return; }
    const message = miniAppString(data, 'message').substring(0, 256);
    if (message === '') { this.emit('popup_closed'); return; }
    const rawButtons = data['buttons'];
    const buttons: Record<string, Object>[] = Array.isArray(rawButtons)
      ? (rawButtons as Record<string, Object>[]).slice(0, 3) : [];
    const labels: promptAction.Button[] = [];
    const ids: string[] = [];
    for (const button of buttons) {
      if (button === null || typeof button !== 'object') { continue; }
      const type = miniAppString(button, 'type');
      const label = type === 'cancel' ? str('cancel') : type === 'close' ? str('tglink_close')
        : type === 'ok' ? str('color_picker_confirm') : miniAppString(button, 'text').substring(0, 64);
      if (label === '') { continue; }
      labels.push({ text: label, color: type === 'destructive' ? '#e53935' : '#3390ec' });
      ids.push(miniAppString(button, 'id').substring(0, 64));
    }
    if (labels.length === 0) { labels.push({ text: str('color_picker_confirm'), color: '#3390ec' }); ids.push(''); }
    this.dialogOpen = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: miniAppString(data, 'title').substring(0, 64),
        message,
        buttons: labels
      });
      this.emit('popup_closed', { 'button_id': ids[result.index] ?? '' });
    } catch (_) { this.emit('popup_closed'); }
    this.dialogOpen = false;
  }

  private unsupported(): void {
    showToast($r('app.string.miniapp_feature_unsupported'));
  }

  private onEvent(event: MiniAppEvent): void {
    if (this.disposed) { return; }
    if (this.currentOrigin === '') { return; }
    if (this.requireSameOrigin && this.origin !== '' && this.currentOrigin !== this.origin) { return; }
    const data = event.data;
    switch (event.name) {
      case 'web_app_ready': this.loaded(); this.viewportChanged(); break;
      case 'web_app_close': this.close(true); break;
      case 'web_app_request_theme':
        this.emit('theme_changed', { 'theme_params': miniAppTheme(this.appDark) }); break;
      case 'web_app_expand':
      case 'web_app_request_viewport': this.viewportChanged(); break;
      case 'web_app_request_safe_area':
      case 'web_app_request_content_safe_area':
        this.safeAreaChanged(); break;
      case 'web_app_setup_back_button': this.backVisible = data['is_visible'] === true; break;
      case 'web_app_setup_settings_button': this.settingsVisible = data['is_visible'] === true; break;
      case 'web_app_setup_main_button': this.mainButton = miniAppButton(data); break;
      case 'web_app_setup_secondary_button': this.secondaryButton = miniAppButton(data); break;
      case 'web_app_setup_closing_behavior': this.needsCloseConfirmation = data['need_confirmation'] === true; break;
      case 'web_app_set_header_color':
        this.headerColor = miniAppColor(miniAppString(data, 'color'),
          miniAppTheme(this.appDark)[miniAppString(data, 'color_key')] ?? miniAppTheme(this.appDark)['bg_color']); break;
      case 'web_app_set_background_color':
        this.pageBackground = miniAppColor(miniAppString(data, 'color'), miniAppTheme(this.appDark)['bg_color']); break;
      case 'web_app_set_bottom_bar_color':
        this.bottomBarColor = miniAppColor(miniAppString(data, 'color'), miniAppTheme(this.appDark)['bottom_bar_bg_color']); break;
      case 'web_app_open_link':
        this.openLink(miniAppString(data, 'url'), false, data['try_browser'] === true); break;
      case 'web_app_open_tg_link':
        this.openLink(miniAppString(data, 'path_full'), true); break;
      case 'web_app_open_popup': this.popup(data); break;
      case 'web_app_open_invoice':
        this.emit('invoice_closed', { 'slug': miniAppString(data, 'slug'), 'status': 'cancelled' });
        this.unsupported(); break;
      case 'web_app_request_write_access': this.requestWriteAccess(); break;
      case 'web_app_request_phone': this.requestPhone(); break;
      case 'web_app_read_text_from_clipboard':
        this.emit('clipboard_text_received', { 'req_id': miniAppString(data, 'req_id') }); break;
      case 'web_app_invoke_custom_method': this.invokeCustomMethod(data); break;
      case 'web_app_request_fullscreen': this.requestFullscreen(data); break;
      case 'web_app_exit_fullscreen': this.exitFullscreen(); break;
      case 'web_app_data_send': this.sendKeyboardWebAppData(data); break;
      case 'web_app_switch_inline_query': this.switchInlineQuery(data); break;
      case 'web_app_open_scan_qr_popup': this.openScanQrPopup(); break;
      case 'web_app_close_scan_qr_popup': break;
      case 'web_app_trigger_haptic_feedback': this.triggerHaptic(data); break;
    }
  }

  private headerTitleText(): string {
    const raw = this.title.trim();
    if (raw === '' || raw.indexOf('://') >= 0) { return str('gs_mini_app'); }
    return raw;
  }

  @Builder
  header() {
    Row() {
      Button() {
        SymbolGlyph(this.backVisible ? $r('sys.symbol.chevron_left') : $r('sys.symbol.xmark'))
          .fontSize(20).fontColor([this.headerInk()]);
      }
      .width(40).height(40).borderRadius(20).backgroundColor(Color.Transparent)
      .accessibilityText(str(this.backVisible ? 'back' : 'tglink_close'))
      .onClick((): void => { if (this.backVisible) { this.handleBackPress(); } else { this.close(true); } });

      Text(this.headerTitleText())
        .layoutWeight(1).textAlign(TextAlign.Center).fontSize(17).fontWeight(FontWeight.Medium)
        .fontColor(this.headerInk()).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 8, right: 8 })
        .hitTestBehavior(HitTestMode.None);

      Row({ space: 2 }) {
        Button() { SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(20).fontColor([this.headerInk()]); }
          .width(38).height(40).borderRadius(19).backgroundColor(Color.Transparent)
          .accessibilityText(str('miniapp_minimize'))
          .onClick((): void => { this.minimize(); });
        Button() {
          Column({ space: 3.5 }) {
            Row().width(4).height(4).borderRadius(2).backgroundColor(this.headerInk());
            Row().width(4).height(4).borderRadius(2).backgroundColor(this.headerInk());
            Row().width(4).height(4).borderRadius(2).backgroundColor(this.headerInk());
          }
        }
        .width(38).height(40).borderRadius(19).backgroundColor(Color.Transparent)
        .accessibilityText(str('web_reload'))
        .onClick((): void => { this.chromeMenuShown = !this.chromeMenuShown; })
        .bindPopup(this.chromeMenuShown, {
          builder: this.chromeMenu,
          placement: Placement.BottomRight,
          onStateChange: (e: PopupStateChangeParam): void => {
            if (!e.isVisible) { this.chromeMenuShown = false; }
          }
        });
      }
    }.width('100%').height(54 + this.topSafe)
      .padding({ top: this.topSafe, left: 6, right: 6 })
      .backgroundColor(this.headerColor || COLOR_SURFACE);
  }

  @Builder
  fullscreenHeader() {
    Column() {
      Row().width('100%').height(this.topSafe).backgroundColor(this.headerColor || COLOR_SURFACE);
      Row() {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([Color.White]);
          Text(str('tglink_close')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White).maxLines(1);
        }.height(37).padding({ left: 15, right: 18 }).borderRadius(18.5)
          .backgroundColor(this.chromePillFill())
          .accessibilityText(str('tglink_close'))
          .onClick((): void => { this.close(true); });

        Blank();

        Row() {
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(19).fontColor([Color.White])
            .accessibilityText(str('miniapp_minimize'))
            .onClick((): void => { this.minimize(); });
          Column({ space: 3.5 }) {
            Row().width(4.5).height(4.5).borderRadius(2.25).backgroundColor(Color.White);
            Row().width(4.5).height(4.5).borderRadius(2.25).backgroundColor(Color.White);
            Row().width(4.5).height(4.5).borderRadius(2.25).backgroundColor(Color.White);
          }.padding({ left: 19 })
            .accessibilityText(str('web_reload'))
            .onClick((): void => { this.chromeMenuShown = !this.chromeMenuShown; })
            .bindPopup(this.chromeMenuShown, {
              builder: this.chromeMenu,
              placement: Placement.BottomRight,
              onStateChange: (e: PopupStateChangeParam): void => {
                if (!e.isVisible) { this.chromeMenuShown = false; }
              }
            });
        }.height(37).padding({ left: 16, right: 16 }).borderRadius(18.5)
          .backgroundColor(this.chromePillFill());
      }.width('100%').height(MINI_APP_FULLSCREEN_BAR_HEIGHT).padding({ left: 8, right: 8 });
    }.width('100%');
  }

  @Builder
  actionButton(button: MiniAppButton, event: string) {
    Button() {
      Row({ space: 8 }) {
        if (button.progress) { LoadingProgress().width(18).height(18).color(button.textColor); }
        Text(button.text).fontSize(15).fontWeight(FontWeight.Medium).fontColor(button.textColor)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }.justifyContent(FlexAlign.Center);
    }.height(46).layoutWeight(1).borderRadius(12).backgroundColor(button.color)
      .enabled(button.active && !button.progress).onClick((): void => this.emit(event));
  }

  @Builder
  floatingAvatar() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.botAvatarPath !== '' || this.botInitials !== '') {
        AvatarView({
          avatarPath: this.botAvatarPath,
          initials: this.botInitials,
          colorSeed: this.launch.botUserId,
          avatarSize: 30,
          boxRadius: 10
        });
      } else {
        Row() {
          SymbolGlyph($r('sys.symbol.square_grid_2x2')).fontSize(16).fontColor([Color.White]);
        }.width(30).height(30).borderRadius(10).backgroundColor(COLOR_PRIMARY)
          .justifyContent(FlexAlign.Center);
      }
      Row()
        .width(8).height(8).borderRadius(4)
        .backgroundColor('#34C759')
        .border({ width: 1.5, color: this.appDark ? '#17212B' : '#FFFFFF' })
        .offset({ x: 2, y: 2 });
    }.width(30).height(30);
  }

  @Builder
  floatingPill() {
    Stack({ alignContent: Alignment.Center }) {
      NativeGlassHost({
        hostWidth: this.floatDocked ? FLOAT_DOCKED_W : FLOAT_PILL_W,
        hostHeight: FLOAT_PILL_H,
        hostRadius: FLOAT_PILL_RADIUS,
        dark: this.appDark,
        surface: 'menu'
      })
        .hitTestBehavior(HitTestMode.None);

      if (this.floatDocked) {
        Row({ space: 2 }) {
          if (this.floatSide === 'right') {
            Row().width(3).height(18).borderRadius(1.5)
              .backgroundColor(this.appDark ? '#66FFFFFF' : '#40000000');
          }
          this.floatingAvatar();
          if (this.floatSide === 'left') {
            Row().width(3).height(18).borderRadius(1.5)
              .backgroundColor(this.appDark ? '#66FFFFFF' : '#40000000');
          }
        }
        .width(FLOAT_DOCKED_W)
        .height(FLOAT_PILL_H)
        .padding({
          left: this.floatSide === 'right' ? 5 : 4,
          right: this.floatSide === 'left' ? 5 : 4
        })
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .accessibilityText(str('miniapp_restore'))
        .onClick((): void => {
          if (!this.dragMoved) {
            this.undockPill();
          }
        });
      } else {
        Row({ space: 6 }) {
          Row({ space: 8 }) {
            this.floatingAvatar();
            Text(this.headerTitleText())
              .fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
          }
          .layoutWeight(1)
          .height('100%')
          .alignItems(VerticalAlign.Center)
          .accessibilityText(str('miniapp_restore'))
          .onClick((): void => {
            if (!this.dragMoved) {
              this.restore();
            }
          });

          Row() {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(12).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width(28).height(28).borderRadius(14)
          .justifyContent(FlexAlign.Center)
          .accessibilityText(str('tglink_close'))
          .onClick((): void => {
            this.clearAutoDockTimer();
            this.close(true);
          });
        }
        .width(FLOAT_PILL_W)
        .height(FLOAT_PILL_H)
        .padding({ left: 8, right: 6 })
        .alignItems(VerticalAlign.Center);
      }
    }
    .width(this.floatDocked ? FLOAT_DOCKED_W : FLOAT_PILL_W)
    .height(FLOAT_PILL_H)
    .borderRadius(this.pillBorderRadius())
    .clip(true)
    .opacity(this.floatDocked ? 0.92 : 1)
    .scale({ x: this.pillPressed ? 0.94 : 1, y: this.pillPressed ? 0.94 : 1 })
    .border({ width: 0.5, color: this.appDark ? '#26FFFFFF' : '#1A000000' })
    .shadow({ radius: 14, color: this.appDark ? '#55000000' : '#26000000', offsetX: 0, offsetY: 4 })
    .position({ x: this.floatX, y: this.floatY })
    .focusable(false)
    .hitTestBehavior(HitTestMode.BLOCK_HIERARCHY)
    .transition(
      TransitionEffect.scale({ x: 0.72, y: 0.72 })
        .combine(TransitionEffect.OPACITY)
        .animation({ curve: curves.springMotion(0.32, 0.82) })
    )
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.runSpring(curves.springMotion(0.2, 0.85), (): void => { this.pillPressed = true; });
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.runSpring(curves.springMotion(0.24, 0.82), (): void => { this.pillPressed = false; });
      }
    })
    .gesture(
      PanGesture({ distance: 4 })
        .onActionStart((): void => {
          this.clearAutoDockTimer();
          this.dragMoved = false;
          if (this.floatDocked) {
            const expanded: MiniAppFloatPos = expandedMiniAppFloatPos(
              this.floatSide, this.floatY, this.floatBounds()
            );
            this.dragStartX = expanded.x;
            this.dragStartY = expanded.y;
            this.runSpring(curves.responsiveSpringMotion(0.18, 0.86), (): void => {
              this.floatDocked = false;
              this.floatX = expanded.x;
              this.floatY = expanded.y;
            });
          } else {
            this.dragStartX = this.floatX;
            this.dragStartY = this.floatY;
          }
        })
        .onActionUpdate((event: GestureEvent): void => {
          this.dragMoved = true;
          const pos: MiniAppFloatPos = clampMiniAppDragPos(
            this.dragStartX + event.offsetX,
            this.dragStartY + event.offsetY,
            this.floatBounds()
          );
          this.runSpring(curves.responsiveSpringMotion(0.15, 0.86), (): void => {
            this.floatX = pos.x;
            this.floatY = pos.y;
          });
        })
        .onActionEnd((event: GestureEvent): void => {
          const bounds: MiniAppFloatBounds = this.floatBounds();
          const snap: MiniAppSnapResult = computeMiniAppSnap(
            this.dragStartX + event.offsetX,
            this.dragStartY + event.offsetY,
            event.velocityX,
            bounds
          );
          this.floatSide = snap.side;
          if (snap.dockImmediately) {
            const dockPos: MiniAppFloatPos = dockedMiniAppFloatPos(
              snap.side, snap.y, bounds, FLOAT_DOCKED_W
            );
            this.runSpring(curves.springMotion(0.35, 0.82), (): void => {
              this.floatDocked = true;
              this.floatX = dockPos.x;
              this.floatY = dockPos.y;
            });
          } else {
            this.runSpring(curves.springMotion(0.35, 0.82), (): void => {
              this.floatDocked = false;
              this.floatX = snap.x;
              this.floatY = snap.y;
            });
            this.scheduleAutoDock(FLOAT_AUTO_DOCK_MS);
          }
          setTimeout((): void => { this.dragMoved = false; }, 60);
        })
    );
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Persistent WebView host: kept mounted, on-screen, and active during minimize
      // inside a 1x1 clipped shell (same verified pattern as WebProxyCarrierView) so
      // JS timers/fetch/WebSocket/login polling never pause.
      Stack({ alignContent: Alignment.TopStart }) {
        Stack({ alignContent: Alignment.Top }) {
          Column() {
            if (!this.fullscreen) {
              this.header();
              Progress({ value: this.loading ? this.progress : 100, total: 100, type: ProgressType.Linear })
                .height(2).width('100%').color(COLOR_PRIMARY).opacity(this.loading ? 1 : 0);
            }
            Stack() {
              if (this.appUrl !== '') {
                Web({ src: this.appUrl, controller: this.controller })
                  .javaScriptAccess(true).domStorageAccess(true).onlineImageAccess(true)
                  .multiWindowAccess(true).allowWindowOpenMethod(true)
                  .fileAccess(false).mixedMode(MixedMode.None)
                  .darkMode(this.appDark ? WebDarkMode.On : WebDarkMode.Off).forceDarkAccess(false)
                  .keyboardAvoidMode(WebKeyboardAvoidMode.RESIZE_CONTENT)
                  .focusable(!this.minimized)
                  .backgroundColor(this.pageBackground || COLOR_PAGE_BG)
                  .javaScriptProxy(this.proxyConfig())
                  .javaScriptOnDocumentStart([{
                    script: miniAppBootstrap(),
                    scriptRules: this.requireSameOrigin ? [this.origin] : ['*']
                  }])
                  .onWindowNew((event): void => {
                    event.handler.setWebController(null);
                    const target: string = (event.targetUrl ?? '').trim();
                    if (target !== '') {
                      this.openLink(target, false, false);
                    }
                  })
                  .onLoadIntercept((event): boolean =>
                    this.interceptNavigation(event.data.getRequestUrl(), event.data.isMainFrame()))
                  .onPageBegin((event): void => {
                    const url = event?.url ?? '';
                    if (url !== '') { this.currentOrigin = miniAppOrigin(url); }
                    this.failed = false; this.loading = true; this.progress = 0; this.fullscreen = false;
                    this.backVisible = false; this.settingsVisible = false;
                    this.mainButton = miniAppButton({}); this.secondaryButton = miniAppButton({});
                    this.needsCloseConfirmation = false;
                    this.armLoadTimer();
                  })
                  .onPageEnd((): void => {
                    this.loaded();
                    this.emit('theme_changed', { 'theme_params': miniAppTheme(this.appDark) });
                    this.viewportChanged();
                    this.onAppForegroundChanged();
                    this.armSafeAreaRepeats();
                    if (!this.minimized) {
                      try { this.controller.requestFocus(); } catch (_) {}
                    }
                  })
                  .onTitleReceive((event): void => {
                    if (event && this.launch.title === '') { this.title = event.title; }
                  })
                  .onProgressChange((event): void => { if (event) { this.progress = event.newProgress; } })
                  .onErrorReceive((event): void => {
                    if (event && event.request.isMainFrame()) {
                      logW(`[miniapp-overlay] main-frame error code=${event.error.getErrorCode()} info=${event.error.getErrorInfo()}`);
                      if (this.retryOnce('main-frame-error')) { return; }
                      this.failed = true;
                      this.loaded();
                    }
                  })
                  .onHttpErrorReceive((event): void => {
                    if (event && event.request.isMainFrame() && event.response.getResponseCode() >= 400) {
                      logW(`[miniapp-overlay] main-frame http error status=${event.response.getResponseCode()}`);
                      this.failed = true; this.loaded();
                    }
                  })
                  .width('100%').height('100%');
              }
              if (this.appUrl === '' && !this.failed) {
                Column({ space: 12 }) {
                  LoadingProgress().width(36).height(36).color(COLOR_PRIMARY);
                  Text($r('app.string.loading_short')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
                }.width('100%').height('100%').justifyContent(FlexAlign.Center);
              }
              if (this.failed) {
                Column({ space: 14 }) {
                  SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(44).fontColor([COLOR_TEXT_SECONDARY]);
                  Text($r('app.string.cp_cannot_open_miniapp')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
                  Button($r('app.string.settings_reload')).onClick((): void => this.reload());
                }.width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor(COLOR_PAGE_BG);
              }
            }
            .layoutWeight(1).width('100%')
            .onAreaChange((_old: Area, area: Area): void => {
              if (!this.minimized) {
                this.viewportHeight = Number(area.height);
                this.viewportChanged();
              }
            });

            if (!this.failed && (this.mainButton.visible || this.secondaryButton.visible)) {
              Row({ space: 10 }) {
                if (this.secondaryButton.visible) { this.actionButton(this.secondaryButton, 'secondary_button_pressed'); }
                if (this.mainButton.visible) { this.actionButton(this.mainButton, 'main_button_pressed'); }
              }.width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 + this.bottomSafe })
                .backgroundColor(this.bottomBarColor || COLOR_SURFACE);
            }
          }.width('100%').height('100%');

          if (this.fullscreen) {
            this.fullscreenHeader();
          }
        }
        .width(this.minimized ? (this.frozenW > 0 ? this.frozenW : this.screenW) : '100%')
        .height(this.minimized ? (this.frozenH > 0 ? this.frozenH : this.screenH) : '100%')
        .backgroundColor(this.pageBackground || COLOR_PAGE_BG);
      }
      .width(this.minimized ? 1 : '100%')
      .height(this.minimized ? 1 : '100%')
      .clip(this.minimized)
      .opacity(this.minimized ? 0.01 : 1)
      .hitTestBehavior(this.minimized ? HitTestMode.BLOCK_DESCENDANTS : HitTestMode.BLOCK_HIERARCHY)
      .focusable(!this.minimized)
      .accessibilityLevel(this.minimized ? 'no-hide-descendants' : 'auto')
      .onAreaChange((_old: Area, area: Area): void => {
        if (!this.minimized) {
          const w: number = Number(area.width);
          const h: number = Number(area.height);
          if (w > 10) { this.frozenW = w; }
          if (h > 10) { this.frozenH = h; }
        }
      });

      if (this.minimized) {
        this.floatingPill();
      }
    }
    .width('100%')
    .height('100%')
    .focusable(!this.minimized)
    .hitTestBehavior(HitTestMode.Transparent)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}

@Builder
function buildMiniAppOverlay(args: MiniAppOverlayArgs) {
  Stack({ alignContent: Alignment.TopStart }) {
    MiniAppOverlayView({
      owner: args.owner,
      launch: args.launch,
      overlayController: args.controller
    })
      .hitTestBehavior(HitTestMode.Transparent);
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent);
}
