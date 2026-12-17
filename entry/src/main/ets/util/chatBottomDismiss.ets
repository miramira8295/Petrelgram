import { SLOT_COMMANDS } from './bottomSlot';

export interface ChatBottomPopupState {
  keyboardVisible: boolean;
  bottomSlot: string;
  attachPanelOpen: boolean;
  emojiPanelVisible: boolean;
  emojiPanelClosing: boolean;
  drawerShellHeight: number;
  replyKeyboardVisible: boolean;
  commandPanelActive: boolean;
  mentionOpen: boolean;
  inlineResultsOpen: boolean;
  stickerSuggestionsOpen: boolean;
  searchSendersOpen: boolean;
  writable: boolean;
}

export function hasDismissibleBottomPopup(state: ChatBottomPopupState): boolean {
  if (state.keyboardVisible || state.searchSendersOpen) {
    return true;
  }
  if (state.drawerShellHeight > 0 || state.emojiPanelClosing) {
    return true;
  }
  if (state.bottomSlot === SLOT_COMMANDS || state.attachPanelOpen) {
    return true;
  }
  if (!state.writable) {
    return false;
  }
  return state.emojiPanelVisible || state.replyKeyboardVisible || state.commandPanelActive ||
    state.mentionOpen || state.inlineResultsOpen || state.stickerSuggestionsOpen;
}
