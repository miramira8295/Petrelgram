// 把 util/systemBarsHidden 的仲裁结果推给窗口。记账在那边（纯函数、有单测），
// 这里只负责取窗口、排队、调 setWindowSystemBarEnable。
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import {
  isSystemBarsHiddenApplied, releaseAllViewerSystemBars, requestSystemBarsHidden,
  systemBarsApplyFailed
} from './systemBarsHidden';
import { logE } from './log';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_LG, WIDTH_BP_SM } from './layoutBreakpoint';
import { homeCardBottomMarginVp } from './pageMargin';
import {
  KEY_WINDOW_DECOR_HEIGHT_VP, KEY_WINDOW_DECOR_IMMERSIVE,
  KEY_WINDOW_TITLE_AVOID_RIGHT_VP, shouldMatchBottomTopMargin,
  shouldUseImmersiveWindowDecor
} from './windowDecorPolicy';

// 窗口操作串行排队；序号保证只有最新的决定落地。
let applyTask: Promise<void> = Promise.resolve();
let applySeq: number = 0;
let mainWinRef: window.Window | null = null;
let systemTopAvoidVp: number = 0;
let expectedTopSafeVp: number = 0;
let topAvoidWaiters: Array<() => void> = [];

const TOP_AVOID_RESTORE_TIMEOUT_MS: number = 90;
let matchBottomMargin: boolean = false;
let decorImmersiveActive: boolean = false;
let decorDarkOverride: boolean | null = null;
let lastDecorAppDark: boolean = false;
let desktopWasFloatingBeforeFullscreen: boolean = false;

function barsFor(hidden: boolean): Array<'status' | 'navigation'> {
  return hidden ? [] : ['status', 'navigation'];
}

export function setSystemBarsMainWindow(win: window.Window | null): void {
  mainWinRef = win;
  matchBottomMargin = false;
  if (win === null) {
    decorImmersiveActive = false;
    decorDarkOverride = null;
    desktopWasFloatingBeforeFullscreen = false;
  }
}

export function setWindowDecorImmersiveState(
  immersive: boolean,
  avoidRightVp: number,
  decorHeightVp: number
): void {
  decorImmersiveActive = immersive;
  AppStorage.setOrCreate<boolean>(KEY_WINDOW_DECOR_IMMERSIVE, immersive);
  AppStorage.setOrCreate<number>(KEY_WINDOW_TITLE_AVOID_RIGHT_VP, immersive ? avoidRightVp : 0);
  AppStorage.setOrCreate<number>(KEY_WINDOW_DECOR_HEIGHT_VP, immersive ? decorHeightVp : 0);
  noteSystemTopAvoidHeight(systemTopAvoidVp);
}

export function applyWindowDecorButtonTheme(appDark: boolean): void {
  lastDecorAppDark = appDark;
  const win = mainWinRef;
  if (win === null || !decorImmersiveActive) { return; }
  const effectiveDark: boolean = decorDarkOverride !== null ? decorDarkOverride : appDark;
  try {
    win.setDecorButtonStyle({
      colorMode: effectiveDark
        ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT,
      buttonBackgroundSize: 28,
      buttonIconSize: 20
    });
  } catch (e) {
    logE(`setDecorButtonStyle failed: ${(e as Error).message}`);
  }
}

export function setWindowDecorDarkOverride(dark: boolean | null, appDark: boolean = lastDecorAppDark): void {
  decorDarkOverride = dark;
  applyWindowDecorButtonTheme(appDark);
}

export function startDesktopWindowMove(): void {
  const win = mainWinRef;
  if (win === null || !decorImmersiveActive) { return; }
  try {
    win.startMoving().catch((e: Error): void => {
      logE(`startMoving failed: ${e.message}`);
    });
  } catch (e) {
    logE(`startMoving threw: ${(e as Error).message}`);
  }
}

export function setDesktopViewerFullscreen(enter: boolean): boolean {
  const win = mainWinRef;
  if (win === null) { return false; }
  try {
    const isFree: boolean = deviceInfo.sdkApiVersion >= 22
      ? win.isInFreeWindowMode()
      : deviceInfo.deviceType === '2in1';
    const status: number = Number(win.getWindowStatus());
    if (!shouldUseImmersiveWindowDecor(deviceInfo.deviceType, isFree, status) &&
      deviceInfo.deviceType !== '2in1') {
      return false;
    }
    if (enter) {
      desktopWasFloatingBeforeFullscreen = status === window.WindowStatusType.FLOATING;
      win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE).catch((e: Error): void => {
        logE(`viewer maximize enter failed: ${e.message}`);
      });
    } else if (desktopWasFloatingBeforeFullscreen) {
      desktopWasFloatingBeforeFullscreen = false;
      win.recover().catch((e: Error): void => {
        logE(`viewer recover failed: ${e.message}`);
      });
    } else {
      win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE).catch((e: Error): void => {
        logE(`viewer maximize exit failed: ${e.message}`);
      });
    }
    return true;
  } catch (e) {
    logE(`setDesktopViewerFullscreen failed: ${(e as Error).message}`);
    return false;
  }
}

function shouldMatchBottomMargin(): boolean {
  const win = mainWinRef;
  if (win === null) { return false; }
  try {
    // 平板/三折叠大屏三键区的放大键在铺满屏幕后也可能上报 MAXIMIZE。
    const status = win.getWindowStatus();
    const widthBp: number = AppStorage.get<number>(KEY_WIDTH_BREAKPOINT) ?? WIDTH_BP_SM;
    const isLargeViewport: boolean = widthBp >= WIDTH_BP_LG;
    // 浮窗的内容区从系统标题栏下沿开始；在内容区内留出与底部一致的间距。
    if (status === window.WindowStatusType.FLOATING) {
      return deviceInfo.sdkApiVersion >= 22 ? win.isInFreeWindowMode() : isLargeViewport;
    }
    if (status !== window.WindowStatusType.FULL_SCREEN && status !== window.WindowStatusType.MAXIMIZE) { return false; }
    // 大屏（平板/三折叠 G 态/PC）从浮窗进入全屏后，系统可能已经退出自由窗口状态。
    if (isLargeViewport || deviceInfo.deviceType === '2in1') {
      return true;
    }
    return deviceInfo.sdkApiVersion >= 22 && win.isInFreeWindowMode();
  } catch (e) {
    logE(`read window top margin failed: ${(e as Error).message}`);
    return false;
  }
}

export function refreshWindowTopMargin(): void {
  if (!matchBottomMargin || isSystemBarsHiddenApplied()) { return; }
  const widthBp = AppStorage.get<number>(KEY_WIDTH_BREAKPOINT) ?? WIDTH_BP_SM;
  const bottomSafe = AppStorage.get<number>('bottomSafeHeight') ?? 0;
  AppStorage.setOrCreate('topSafeHeight', homeCardBottomMarginVp(widthBp, bottomSafe));
}

export const KEY_RAW_SYSTEM_TOP_SAFE_VP: string = 'rawSystemTopSafeVp';

export function noteSystemTopAvoidHeight(topVp: number): void {
  systemTopAvoidVp = topVp;
  AppStorage.setOrCreate<number>(KEY_RAW_SYSTEM_TOP_SAFE_VP, Math.max(0, topVp));
  // 查看器或直播临时藏栏时保留底页位置；窗口自身进入全屏时，0 就是新的安全区。
  if (topVp > 0 || !isSystemBarsHiddenApplied()) {
    expectedTopSafeVp = topVp;
    matchBottomMargin = shouldMatchBottomTopMargin(topVp, decorImmersiveActive, topVp === 0 && shouldMatchBottomMargin());
    if (matchBottomMargin) {
      refreshWindowTopMargin();
    } else {
      AppStorage.setOrCreate('topSafeHeight', topVp);
    }
  }
  if (isSystemTopBarReady() && topAvoidWaiters.length > 0) {
    const waiters: Array<() => void> = topAvoidWaiters;
    topAvoidWaiters = [];
    for (const resolve of waiters) {
      resolve();
    }
  }
}

export function isSystemTopBarReady(): boolean {
  return !isSystemBarsHiddenApplied() && (expectedTopSafeVp <= 0 || systemTopAvoidVp > 0);
}

function waitForSystemTopAvoidReady(): Promise<void> {
  if (expectedTopSafeVp <= 0 || systemTopAvoidVp > 0) {
    return Promise.resolve();
  }
  return new Promise<void>((resolve: () => void): void => {
    let settled: boolean = false;
    const finish = (): void => {
      if (settled) {
        return;
      }
      settled = true;
      // 让同一轮 avoidAreaChange 先在 ArkUI SafeAreaManager 落定，再放开标题栏显隐。
      setTimeout((): void => { resolve(); }, 0);
    };
    const timer: number = setTimeout((): void => {
      finish();
    }, TOP_AVOID_RESTORE_TIMEOUT_MS);
    topAvoidWaiters.push((): void => {
      clearTimeout(timer);
      finish();
    });
  });
}

function enqueueWindowSystemBars(context: common.UIAbilityContext | null, next: boolean): Promise<void> {
  const seq: number = ++applySeq;
  const cachedWin: window.Window | null = mainWinRef;
  if (cachedWin !== null) {
    applyTask = applyTask.then((): Promise<void> => {
      if (seq !== applySeq) {
        return Promise.resolve();
      }
      return cachedWin.setWindowSystemBarEnable(barsFor(next));
    }).catch((caught: Error): void => {
      if (seq === applySeq) {
        systemBarsApplyFailed(next);
      }
      logE(`systemBarsWindow set failed: ${caught.message}`);
    });
    return applyTask;
  }
  if (context === null) {
    return Promise.resolve();
  }
  applyTask = applyTask.then((): Promise<void> => {
    if (seq !== applySeq) {
      return Promise.resolve();
    }
    return window.getLastWindow(context).then((win: window.Window): Promise<void> =>
      win.setWindowSystemBarEnable(barsFor(next)));
  }).catch((caught: Error): void => {
    if (seq === applySeq) {
      systemBarsApplyFailed(next);
    }
    logE(`systemBarsWindow set failed: ${caught.message}`);
  });
  return applyTask;
}

// 已经拿到窗口的调用方（直播全屏在同一串窗口操作里还要转屏）用这个。
export function applySystemBarsHiddenOn(win: window.Window, owner: string,
  hidden: boolean): Promise<void> {
  const next: boolean | null = requestSystemBarsHidden(owner, hidden);
  if (next === null) {
    return Promise.resolve();
  }
  return win.setWindowSystemBarEnable(barsFor(next)).catch((caught: Error): void => {
    systemBarsApplyFailed(next);
    logE(`systemBarsWindow apply failed: ${caught.message}`);
  });
}

// 手上只有 context 的调用方（媒体查看器）用这个：优先直接走已缓存的主窗口，只让最新的落地。
export function setSystemBarsHidden(context: common.UIAbilityContext, owner: string,
  hidden: boolean): void {
  const next: boolean | null = requestSystemBarsHidden(owner, hidden);
  if (next === null) {
    return;
  }
  enqueueWindowSystemBars(context, next);
}

// 媒体查看器开始退场时立即调用：在退场第 0 帧恢复系统状态栏与导航条，不等 300ms 后
// aboutToDisappear，并等待 TYPE_SYSTEM 安全区恢复后再兑现，防止 HdsNavDestination
// 标题栏在 TYPE_SYSTEM=0 期间先画在 y=0 再跳回状态栏下方。
export function restoreViewerSystemBars(context: common.UIAbilityContext | null = null): Promise<void> {
  const next: boolean | null = releaseAllViewerSystemBars();
  if (next !== null) {
    return enqueueWindowSystemBars(context, next).then((): Promise<void> => waitForSystemTopAvoidReady());
  }
  return waitForSystemTopAvoidReady();
}
