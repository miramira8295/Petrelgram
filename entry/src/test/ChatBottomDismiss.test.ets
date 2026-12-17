import { describe, expect, it } from '@ohos/hypium';
import { SLOT_COMMANDS, SLOT_NONE } from '../main/ets/util/bottomSlot';
import { ChatBottomPopupState, hasDismissibleBottomPopup } from '../main/ets/util/chatBottomDismiss';

function closedPopupState(writable: boolean = true): ChatBottomPopupState {
  return {
    keyboardVisible: false,
    bottomSlot: SLOT_NONE,
    attachPanelOpen: false,
    emojiPanelVisible: false,
    emojiPanelClosing: false,
    drawerShellHeight: 0,
    replyKeyboardVisible: false,
    commandPanelActive: false,
    mentionOpen: false,
    inlineResultsOpen: false,
    stickerSuggestionsOpen: false,
    searchSendersOpen: false,
    writable
  };
}

function copyState(base: ChatBottomPopupState): ChatBottomPopupState {
  return {
    keyboardVisible: base.keyboardVisible,
    bottomSlot: base.bottomSlot,
    attachPanelOpen: base.attachPanelOpen,
    emojiPanelVisible: base.emojiPanelVisible,
    emojiPanelClosing: base.emojiPanelClosing,
    drawerShellHeight: base.drawerShellHeight,
    replyKeyboardVisible: base.replyKeyboardVisible,
    commandPanelActive: base.commandPanelActive,
    mentionOpen: base.mentionOpen,
    inlineResultsOpen: base.inlineResultsOpen,
    stickerSuggestionsOpen: base.stickerSuggestionsOpen,
    searchSendersOpen: base.searchSendersOpen,
    writable: base.writable
  };
}

export default function chatBottomDismissTest() {
  describe('ChatBottomDismiss', () => {
    it('returns false when all popups are closed including hardware keyboard focus state', 0, () => {
      expect(hasDismissibleBottomPopup(closedPopupState(true))).assertFalse();
      expect(hasDismissibleBottomPopup(closedPopupState(false))).assertFalse();
    });

    it('detects soft keyboard and search sender panel regardless of writable state', 0, () => {
      for (const writable of [true, false]) {
        const kbState = copyState(closedPopupState(writable));
        kbState.keyboardVisible = true;
        expect(hasDismissibleBottomPopup(kbState)).assertTrue();

        const senderState = copyState(closedPopupState(writable));
        senderState.searchSendersOpen = true;
        expect(hasDismissibleBottomPopup(senderState)).assertTrue();
      }
    });

    it('detects drawers and closing animation windows so rapid taps do not bleed through', 0, () => {
      const cmdSlot = copyState(closedPopupState(false));
      cmdSlot.bottomSlot = SLOT_COMMANDS;
      expect(hasDismissibleBottomPopup(cmdSlot)).assertTrue();

      const attachState = copyState(closedPopupState(false));
      attachState.attachPanelOpen = true;
      expect(hasDismissibleBottomPopup(attachState)).assertTrue();

      const shellState = copyState(closedPopupState(true));
      shellState.drawerShellHeight = 18;
      expect(hasDismissibleBottomPopup(shellState)).assertTrue();

      const closingState = copyState(closedPopupState(true));
      closingState.emojiPanelClosing = true;
      expect(hasDismissibleBottomPopup(closingState)).assertTrue();
    });

    it('detects every writable composer popup including emoji, reply keyboard, commands, mention, inline, and sticker', 0, () => {
      const emoji = copyState(closedPopupState(true));
      emoji.emojiPanelVisible = true;
      expect(hasDismissibleBottomPopup(emoji)).assertTrue();

      const replyKb = copyState(closedPopupState(true));
      replyKb.replyKeyboardVisible = true;
      expect(hasDismissibleBottomPopup(replyKb)).assertTrue();

      const cmd = copyState(closedPopupState(true));
      cmd.commandPanelActive = true;
      expect(hasDismissibleBottomPopup(cmd)).assertTrue();

      const mention = copyState(closedPopupState(true));
      mention.mentionOpen = true;
      expect(hasDismissibleBottomPopup(mention)).assertTrue();

      const inlineRes = copyState(closedPopupState(true));
      inlineRes.inlineResultsOpen = true;
      expect(hasDismissibleBottomPopup(inlineRes)).assertTrue();

      const sticker = copyState(closedPopupState(true));
      sticker.stickerSuggestionsOpen = true;
      expect(hasDismissibleBottomPopup(sticker)).assertTrue();
    });

    it('ignores writable-only popups when chat is non-writable unless keyboard or search sender is active', 0, () => {
      const readOnlyAll = copyState(closedPopupState(false));
      readOnlyAll.emojiPanelVisible = true;
      readOnlyAll.replyKeyboardVisible = true;
      readOnlyAll.commandPanelActive = true;
      readOnlyAll.mentionOpen = true;
      readOnlyAll.inlineResultsOpen = true;
      readOnlyAll.stickerSuggestionsOpen = true;
      expect(hasDismissibleBottomPopup(readOnlyAll)).assertFalse();

      readOnlyAll.searchSendersOpen = true;
      expect(hasDismissibleBottomPopup(readOnlyAll)).assertTrue();
    });
  });
}
