// Centralized callback bus for desktop keyboard shortcuts. Keeps shortcut
// routing out of @kit.* APIs so unit tests can exercise arbitration directly.

import {
  DesktopLayerState, GlobalShortcutTarget, SHORTCUT_ESCAPE, SHORTCUT_FIND,
  SHORTCUT_FOLDER, SHORTCUT_GLOBAL_SEARCH, SHORTCUT_NEXT_CHAT,
  SHORTCUT_OPEN_SETTINGS, SHORTCUT_PREV_CHAT, resolveGlobalShortcutTarget
} from './desktopShortcuts';

export interface ChatShortcutHandlers {
  isOpen: () => boolean;
  onEscape: () => boolean;
  onFind: () => boolean;
}

export interface ChatListShortcutHandlers {
  onGlobalSearch: () => void;
  onSelectFolder: (index: number) => void;
  onStepChat: (delta: number) => void;
}

export interface MainShortcutHandlers {
  onOpenSettings: () => void;
  onEscapeOverlay: () => boolean;
  hasModalOverlay: () => boolean;
  isSplitLayout: () => boolean;
}

let viewerEscapeHandler: (() => boolean) | null = null;
let chatHandlers: ChatShortcutHandlers | null = null;
let chatListHandlers: ChatListShortcutHandlers | null = null;
let mainHandlers: MainShortcutHandlers | null = null;

export function registerViewerShortcutHandler(handler: () => boolean): () => void {
  viewerEscapeHandler = handler;
  return (): void => {
    if (viewerEscapeHandler === handler) {
      viewerEscapeHandler = null;
    }
  };
}

export function registerChatShortcutHandlers(handlers: ChatShortcutHandlers): () => void {
  chatHandlers = handlers;
  return (): void => {
    if (chatHandlers === handlers) {
      chatHandlers = null;
    }
  };
}

export function registerChatListShortcutHandlers(handlers: ChatListShortcutHandlers): () => void {
  chatListHandlers = handlers;
  return (): void => {
    if (chatListHandlers === handlers) {
      chatListHandlers = null;
    }
  };
}

export function registerMainShortcutHandlers(handlers: MainShortcutHandlers): () => void {
  mainHandlers = handlers;
  return (): void => {
    if (mainHandlers === handlers) {
      mainHandlers = null;
    }
  };
}

export function clearDesktopShortcutHandlersForTest(): void {
  viewerEscapeHandler = null;
  chatHandlers = null;
  chatListHandlers = null;
  mainHandlers = null;
}

function currentLayerState(): DesktopLayerState {
  const viewerOpen: boolean = viewerEscapeHandler !== null;
  const modalOrSheetOpen: boolean = mainHandlers !== null ? mainHandlers.hasModalOverlay() : false;
  const chatOpen: boolean = chatHandlers !== null ? chatHandlers.isOpen() : false;
  const inSplitLayout: boolean = mainHandlers !== null ? mainHandlers.isSplitLayout() : false;
  return {
    viewerOpen: viewerOpen,
    modalOrSheetOpen: modalOrSheetOpen,
    chatOpen: chatOpen,
    inSplitLayout: inSplitLayout
  };
}

export function dispatchDesktopShortcut(action: string, folderIndex: number = 0): boolean {
  const target: GlobalShortcutTarget = resolveGlobalShortcutTarget(action, currentLayerState());
  if (target === 'viewerEscape') {
    return viewerEscapeHandler !== null ? viewerEscapeHandler() : false;
  }
  if (target === 'dismissModal') {
    return mainHandlers !== null ? mainHandlers.onEscapeOverlay() : false;
  }
  if (target === 'chatBack') {
    return chatHandlers !== null ? chatHandlers.onEscape() : false;
  }
  if (target === 'chatSearch') {
    return chatHandlers !== null ? chatHandlers.onFind() : false;
  }
  if (target === 'globalSearch') {
    if (chatListHandlers === null) {
      return false;
    }
    chatListHandlers.onGlobalSearch();
    return true;
  }
  if (target === 'openSettings') {
    if (mainHandlers === null) {
      return false;
    }
    mainHandlers.onOpenSettings();
    return true;
  }
  if (target === 'prevChat') {
    if (chatListHandlers === null) {
      return false;
    }
    chatListHandlers.onStepChat(-1);
    return true;
  }
  if (target === 'nextChat') {
    if (chatListHandlers === null) {
      return false;
    }
    chatListHandlers.onStepChat(1);
    return true;
  }
  if (target === 'switchFolder') {
    if (chatListHandlers === null || folderIndex < 0) {
      return false;
    }
    chatListHandlers.onSelectFolder(folderIndex);
    return true;
  }
  return false;
}
