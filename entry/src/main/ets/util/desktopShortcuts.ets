// Pure desktop keyboard shortcut and composer/viewer key-intent classifiers.
// Numeric key codes match @ohos.multimodalInput.keyCode.d.ts; no @kit.* imports
// so Hypium host unit tests run cleanly.

export const KEY_0: number = 2000;
export const KEY_1: number = 2001;
export const KEY_2: number = 2002;
export const KEY_3: number = 2003;
export const KEY_4: number = 2004;
export const KEY_5: number = 2005;
export const KEY_6: number = 2006;
export const KEY_7: number = 2007;
export const KEY_8: number = 2008;
export const KEY_9: number = 2009;
export const KEY_DPAD_UP: number = 2012;
export const KEY_DPAD_DOWN: number = 2013;
export const KEY_DPAD_LEFT: number = 2014;
export const KEY_DPAD_RIGHT: number = 2015;
export const KEY_F: number = 2022;
export const KEY_K: number = 2027;
export const KEY_V: number = 2038;
export const KEY_COMMA: number = 2043;
export const KEY_SPACE: number = 2050;
export const KEY_ENTER: number = 2054;
export const KEY_MINUS: number = 2057;
export const KEY_EQUALS: number = 2058;
export const KEY_PLUS: number = 2066;
export const KEY_ESCAPE: number = 2070;
export const KEY_NUMPAD_ENTER: number = 2119;

export const SHORTCUT_ESCAPE: string = 'escape';
export const SHORTCUT_FIND: string = 'find';
export const SHORTCUT_GLOBAL_SEARCH: string = 'globalSearch';
export const SHORTCUT_OPEN_SETTINGS: string = 'openSettings';
export const SHORTCUT_PREV_CHAT: string = 'prevChat';
export const SHORTCUT_NEXT_CHAT: string = 'nextChat';
export const SHORTCUT_FOLDER: string = 'switchFolder';

export type ComposerKeyIntent = 'none' | 'send' | 'newline' | 'editLast' | 'cancelMode';

export function resolveComposerKeyIntent(
  keyCode: number,
  isKeyDown: boolean,
  ctrl: boolean,
  shift: boolean,
  alt: boolean,
  sendByEnter: boolean,
  hasComposingText: boolean,
  draftEmpty: boolean,
  hasReplyOrEdit: boolean
): ComposerKeyIntent {
  if (!isKeyDown || hasComposingText) {
    return 'none';
  }
  if (keyCode === KEY_ENTER || keyCode === KEY_NUMPAD_ENTER) {
    if (sendByEnter) {
      if (!shift && !ctrl && !alt) {
        return 'send';
      }
      return 'newline';
    }
    if (ctrl && !shift && !alt) {
      return 'send';
    }
    return 'none';
  }
  if (keyCode === KEY_DPAD_UP && !ctrl && !shift && !alt && draftEmpty && !hasReplyOrEdit) {
    return 'editLast';
  }
  if (keyCode === KEY_ESCAPE && !ctrl && !shift && !alt && hasReplyOrEdit) {
    return 'cancelMode';
  }
  return 'none';
}

export type ViewerKeyIntent =
  | 'none'
  | 'close'
  | 'prev'
  | 'next'
  | 'togglePlay'
  | 'zoomIn'
  | 'zoomOut'
  | 'zoomReset';

export function resolveViewerKeyIntent(
  keyCode: number,
  isKeyDown: boolean,
  ctrl: boolean,
  alt: boolean,
  isVideo: boolean,
  forwardOpen: boolean
): ViewerKeyIntent {
  if (!isKeyDown) {
    return 'none';
  }
  if (keyCode === KEY_ESCAPE && !ctrl && !alt) {
    return 'close';
  }
  if (forwardOpen) {
    return 'none';
  }
  if (keyCode === KEY_DPAD_LEFT && !ctrl && !alt) {
    return 'prev';
  }
  if (keyCode === KEY_DPAD_RIGHT && !ctrl && !alt) {
    return 'next';
  }
  if (keyCode === KEY_SPACE && !ctrl && !alt && isVideo) {
    return 'togglePlay';
  }
  if ((keyCode === KEY_PLUS || keyCode === KEY_EQUALS) && !alt) {
    return 'zoomIn';
  }
  if (keyCode === KEY_MINUS && !alt) {
    return 'zoomOut';
  }
  if (keyCode === KEY_0 && !alt) {
    return 'zoomReset';
  }
  return 'none';
}

export interface DesktopLayerState {
  viewerOpen: boolean;
  modalOrSheetOpen: boolean;
  chatOpen: boolean;
  inSplitLayout: boolean;
}

export type GlobalShortcutTarget =
  | 'none'
  | 'viewerEscape'
  | 'dismissModal'
  | 'chatBack'
  | 'chatSearch'
  | 'globalSearch'
  | 'openSettings'
  | 'switchFolder'
  | 'prevChat'
  | 'nextChat'
  | 'closeSplitChat';

export function resolveGlobalShortcutTarget(
  action: string,
  state: DesktopLayerState
): GlobalShortcutTarget {
  if (action === SHORTCUT_ESCAPE) {
    if (state.viewerOpen) {
      return 'viewerEscape';
    }
    if (state.modalOrSheetOpen) {
      return 'dismissModal';
    }
    if (state.chatOpen) {
      return 'chatBack';
    }
    return 'none';
  }
  if (action === SHORTCUT_FIND) {
    if (state.viewerOpen || state.modalOrSheetOpen) {
      return 'none';
    }
    return state.chatOpen ? 'chatSearch' : 'globalSearch';
  }
  if (action === SHORTCUT_GLOBAL_SEARCH) {
    return state.viewerOpen ? 'none' : 'globalSearch';
  }
  if (action === SHORTCUT_OPEN_SETTINGS) {
    return state.viewerOpen ? 'none' : 'openSettings';
  }
  if (action === SHORTCUT_PREV_CHAT) {
    return (state.viewerOpen || state.modalOrSheetOpen) ? 'none' : 'prevChat';
  }
  if (action === SHORTCUT_NEXT_CHAT) {
    return (state.viewerOpen || state.modalOrSheetOpen) ? 'none' : 'nextChat';
  }
  if (action === SHORTCUT_FOLDER) {
    return (state.viewerOpen || state.modalOrSheetOpen) ? 'none' : 'switchFolder';
  }
  return 'none';
}
