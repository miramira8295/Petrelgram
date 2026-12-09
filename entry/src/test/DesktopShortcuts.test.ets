import { describe, expect, it } from '@ohos/hypium';
import {
  KEY_0, KEY_DPAD_LEFT, KEY_DPAD_RIGHT, KEY_DPAD_UP, KEY_ENTER, KEY_EQUALS,
  KEY_ESCAPE, KEY_MINUS, KEY_NUMPAD_ENTER, KEY_PLUS, KEY_SPACE,
  SHORTCUT_ESCAPE, SHORTCUT_FIND, SHORTCUT_FOLDER, SHORTCUT_GLOBAL_SEARCH,
  SHORTCUT_NEXT_CHAT, SHORTCUT_OPEN_SETTINGS, SHORTCUT_PREV_CHAT,
  resolveComposerKeyIntent, resolveGlobalShortcutTarget, resolveViewerKeyIntent
} from '../main/ets/util/desktopShortcuts';
import {
  clearDesktopShortcutHandlersForTest, dispatchDesktopShortcut,
  registerChatListShortcutHandlers, registerChatShortcutHandlers,
  registerMainShortcutHandlers, registerViewerShortcutHandler
} from '../main/ets/util/desktopShortcutBus';

export default function desktopShortcutsTest(): void {
  describe('DesktopShortcuts', () => {
    it('输入框按键意图区分回车发送、修饰键换行、IME 组合态、空草稿编辑与 Esc 取消', 0, (): void => {
      expect(resolveComposerKeyIntent(KEY_ENTER, false, false, false, false, true, false, false, false)).assertEqual('none');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, false, false, false, true, true, false, false)).assertEqual('none');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, false, false, false, true, false, false, false)).assertEqual('send');
      expect(resolveComposerKeyIntent(KEY_NUMPAD_ENTER, true, false, false, false, true, false, false, false)).assertEqual('send');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, false, true, false, true, false, false, false)).assertEqual('newline');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, true, false, false, true, false, false, false)).assertEqual('newline');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, false, false, true, true, false, false, false)).assertEqual('newline');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, false, false, false, false, false, false, false)).assertEqual('none');
      expect(resolveComposerKeyIntent(KEY_ENTER, true, true, false, false, false, false, false, false)).assertEqual('send');
      expect(resolveComposerKeyIntent(KEY_DPAD_UP, true, false, false, false, true, false, true, false)).assertEqual('editLast');
      expect(resolveComposerKeyIntent(KEY_DPAD_UP, true, false, false, false, true, false, false, false)).assertEqual('none');
      expect(resolveComposerKeyIntent(KEY_DPAD_UP, true, false, false, false, true, false, true, true)).assertEqual('none');
      expect(resolveComposerKeyIntent(KEY_ESCAPE, true, false, false, false, true, false, false, true)).assertEqual('cancelMode');
      expect(resolveComposerKeyIntent(KEY_ESCAPE, true, false, false, false, true, false, false, false)).assertEqual('none');
    });

    it('全屏查看器按键意图在转发面板打开时仅放行 Esc，常规状态下响应翻页播放与缩放', 0, (): void => {
      expect(resolveViewerKeyIntent(KEY_ESCAPE, true, false, false, false, true)).assertEqual('close');
      expect(resolveViewerKeyIntent(KEY_DPAD_LEFT, true, false, false, false, true)).assertEqual('none');
      expect(resolveViewerKeyIntent(KEY_SPACE, true, false, false, true, true)).assertEqual('none');
      expect(resolveViewerKeyIntent(KEY_DPAD_LEFT, true, false, false, false, false)).assertEqual('prev');
      expect(resolveViewerKeyIntent(KEY_DPAD_RIGHT, true, false, false, false, false)).assertEqual('next');
      expect(resolveViewerKeyIntent(KEY_SPACE, true, false, false, true, false)).assertEqual('togglePlay');
      expect(resolveViewerKeyIntent(KEY_SPACE, true, false, false, false, false)).assertEqual('none');
      expect(resolveViewerKeyIntent(KEY_PLUS, true, false, false, false, false)).assertEqual('zoomIn');
      expect(resolveViewerKeyIntent(KEY_EQUALS, true, true, false, false, false)).assertEqual('zoomIn');
      expect(resolveViewerKeyIntent(KEY_MINUS, true, false, false, false, false)).assertEqual('zoomOut');
      expect(resolveViewerKeyIntent(KEY_0, true, false, false, false, false)).assertEqual('zoomReset');
    });

    it('全局快捷键按查看器、浮层、会话层级优先级仲裁', 0, (): void => {
      expect(resolveGlobalShortcutTarget(SHORTCUT_ESCAPE, {
        viewerOpen: true, modalOrSheetOpen: true, chatOpen: true, inSplitLayout: false
      })).assertEqual('viewerEscape');
      expect(resolveGlobalShortcutTarget(SHORTCUT_ESCAPE, {
        viewerOpen: false, modalOrSheetOpen: true, chatOpen: true, inSplitLayout: false
      })).assertEqual('dismissModal');
      expect(resolveGlobalShortcutTarget(SHORTCUT_ESCAPE, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: false
      })).assertEqual('chatBack');
      expect(resolveGlobalShortcutTarget(SHORTCUT_FIND, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: true
      })).assertEqual('chatSearch');
      expect(resolveGlobalShortcutTarget(SHORTCUT_FIND, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: false, inSplitLayout: false
      })).assertEqual('globalSearch');
      expect(resolveGlobalShortcutTarget(SHORTCUT_GLOBAL_SEARCH, {
        viewerOpen: true, modalOrSheetOpen: false, chatOpen: false, inSplitLayout: false
      })).assertEqual('none');
      expect(resolveGlobalShortcutTarget(SHORTCUT_GLOBAL_SEARCH, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: false, inSplitLayout: false
      })).assertEqual('globalSearch');
      expect(resolveGlobalShortcutTarget(SHORTCUT_OPEN_SETTINGS, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: false
      })).assertEqual('openSettings');
      expect(resolveGlobalShortcutTarget(SHORTCUT_PREV_CHAT, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: true
      })).assertEqual('prevChat');
      expect(resolveGlobalShortcutTarget(SHORTCUT_NEXT_CHAT, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: true
      })).assertEqual('nextChat');
      expect(resolveGlobalShortcutTarget(SHORTCUT_FOLDER, {
        viewerOpen: false, modalOrSheetOpen: false, chatOpen: true, inSplitLayout: true
      })).assertEqual('switchFolder');
    });

    it('快捷键总线正确分发事件并支持注销与清理', 0, (): void => {
      clearDesktopShortcutHandlersForTest();
      const events: string[] = [];
      let hasModal: boolean = true;
      let chatIsOpen: boolean = true;
      const offMain: () => void = registerMainShortcutHandlers({
        onOpenSettings: (): void => { events.push('settings'); },
        onEscapeOverlay: (): boolean => {
          events.push('overlayEsc');
          hasModal = false;
          return true;
        },
        hasModalOverlay: (): boolean => hasModal,
        isSplitLayout: (): boolean => true
      });
      const offList: () => void = registerChatListShortcutHandlers({
        onGlobalSearch: (): void => { events.push('globalSearch'); },
        onSelectFolder: (index: number): void => { events.push(`folder:${index}`); },
        onStepChat: (delta: number): void => { events.push(`step:${delta}`); }
      });
      const offChat: () => void = registerChatShortcutHandlers({
        isOpen: (): boolean => chatIsOpen,
        onEscape: (): boolean => {
          events.push('chatEsc');
          chatIsOpen = false;
          return true;
        },
        onFind: (): boolean => {
          events.push('chatFind');
          return true;
        }
      });
      const offViewer: () => void = registerViewerShortcutHandler((): boolean => {
        events.push('viewerEsc');
        return true;
      });

      expect(dispatchDesktopShortcut(SHORTCUT_ESCAPE)).assertTrue();
      offViewer();
      expect(dispatchDesktopShortcut(SHORTCUT_ESCAPE)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_FIND)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_OPEN_SETTINGS)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_PREV_CHAT)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_NEXT_CHAT)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_FOLDER, 3)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_ESCAPE)).assertTrue();
      expect(dispatchDesktopShortcut(SHORTCUT_FIND)).assertTrue();

      expect(events.join(',')).assertEqual(
        'viewerEsc,overlayEsc,chatFind,settings,step:-1,step:1,folder:3,chatEsc,globalSearch'
      );

      offChat();
      offList();
      offMain();
      clearDesktopShortcutHandlersForTest();
      expect(dispatchDesktopShortcut(SHORTCUT_OPEN_SETTINGS)).assertFalse();
    });
  });
}
