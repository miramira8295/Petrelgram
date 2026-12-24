import { MiniAppLaunch } from './miniAppModel';

// UI-free ownership hooks for the window-level persistent Mini App overlay host.
// Keeps router pages, navigation destinations, and TDLib teardown decoupled from ArkUI.
export interface MiniAppHostHooks {
  open: (launch: MiniAppLaunch) => boolean;
  minimize: () => void;
  restore: () => void;
  close: () => void;
  handleBackPress: () => boolean;
  isOpen: () => boolean;
  isMinimized: () => boolean;
}

let activeHost: MiniAppHostHooks | null = null;
const miniAppListeners: Set<() => void> = new Set<() => void>();

function notifyMiniAppOverlayChange(): void {
  miniAppListeners.forEach((cb: () => void): void => {
    try { cb(); } catch (_e) {}
  });
}

export function subscribeMiniAppOverlayChange(cb: () => void): () => void {
  miniAppListeners.add(cb);
  return (): void => { miniAppListeners.delete(cb); };
}

export function registerMiniAppHost(hooks: MiniAppHostHooks): () => void {
  activeHost = hooks;
  return (): void => {
    if (activeHost === hooks) {
      activeHost = null;
    }
  };
}

export function openMiniAppOverlay(launch: MiniAppLaunch): boolean {
  const ok: boolean = activeHost?.open(launch) ?? false;
  if (ok) { notifyMiniAppOverlayChange(); }
  return ok;
}

export function minimizeMiniAppOverlay(): void {
  activeHost?.minimize();
  notifyMiniAppOverlayChange();
}

export function restoreMiniAppOverlay(): void {
  activeHost?.restore();
  notifyMiniAppOverlayChange();
}

export function closeMiniAppOverlay(): void {
  activeHost?.close();
  notifyMiniAppOverlayChange();
}

export function handleMiniAppBackPress(): boolean {
  return activeHost?.handleBackPress() ?? false;
}

export function hasActiveMiniAppOverlay(): boolean {
  return activeHost?.isOpen() ?? false;
}

export function isMiniAppOverlayMinimized(): boolean {
  return activeHost?.isMinimized() ?? false;
}
