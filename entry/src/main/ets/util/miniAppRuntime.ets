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

export function registerMiniAppHost(hooks: MiniAppHostHooks): () => void {
  activeHost = hooks;
  return (): void => {
    if (activeHost === hooks) {
      activeHost = null;
    }
  };
}

export function openMiniAppOverlay(launch: MiniAppLaunch): boolean {
  return activeHost?.open(launch) ?? false;
}

export function minimizeMiniAppOverlay(): void {
  activeHost?.minimize();
}

export function restoreMiniAppOverlay(): void {
  activeHost?.restore();
}

export function closeMiniAppOverlay(): void {
  activeHost?.close();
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
