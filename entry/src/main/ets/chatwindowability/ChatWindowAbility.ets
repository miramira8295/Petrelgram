import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window, UIContext } from '@kit.ArkUI';
import { applyDefaultOrientation } from '../util/appOrientation';
import {
  KEY_HEIGHT_BREAKPOINT, KEY_WIDTH_BREAKPOINT, KEY_WINDOW_PORTRAIT,
  heightBreakpointOfSize, widthBreakpointOfVp
} from '../util/layoutBreakpoint';
import { parseChatWindowParams, ChatWindowLaunchParams } from '../util/chatWindowLaunch';
import { logE } from '../util/log';

// 应用内多窗（全景多窗 / 分屏双开）独立会话窗口 UIAbility。
// 与 EntryAbility 同属主进程，共享单例 TdClient / ChatStore / MessageStore，
// 但窗口尺寸、安全区、断点与键盘高度全部隔离在本窗口专属 LocalStorage 中，
// 绝不覆写 EntryAbility 在全局 AppStorage 维护的主窗口断点与布局状态。
export const KEY_WIN_CHAT_ID: string = 'winChatId';
export const KEY_WIN_CHAT_TITLE: string = 'winChatTitle';
export const KEY_WIN_SCREEN_W: string = 'winScreenWidthVp';
export const KEY_WIN_SCREEN_H: string = 'winScreenHeightVp';
export const KEY_WIN_WIDTH_BP: string = 'winWidthBp';
export const KEY_WIN_HEIGHT_BP: string = 'winHeightBp';
export const KEY_WIN_PORTRAIT: string = 'winPortrait';
export const KEY_WIN_TOP_SAFE: string = 'winTopSafeHeight';
export const KEY_WIN_BOTTOM_SAFE: string = 'winBottomSafeHeight';
export const KEY_WIN_KEYBOARD_H: string = 'winKeyboardHeightVp';

export default class ChatWindowAbility extends UIAbility {
  private subWin: window.Window | null = null;
  private windowStorage: LocalStorage = new LocalStorage();
  private launchParams: ChatWindowLaunchParams = { chatId: 0, title: '' };

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const rawParams: Record<string, Object> | undefined =
      want.parameters !== undefined ? (want.parameters as Record<string, Object>) : undefined;
    this.launchParams = parseChatWindowParams(rawParams);
    this.windowStorage.setOrCreate<number>(KEY_WIN_CHAT_ID, this.launchParams.chatId);
    this.windowStorage.setOrCreate<string>(KEY_WIN_CHAT_TITLE, this.launchParams.title);
    this.windowStorage.setOrCreate<number>(KEY_WIN_SCREEN_W, 390);
    this.windowStorage.setOrCreate<number>(KEY_WIN_SCREEN_H, 780);
    this.windowStorage.setOrCreate<number>(KEY_WIN_WIDTH_BP, widthBreakpointOfVp(390));
    this.windowStorage.setOrCreate<number>(KEY_WIN_HEIGHT_BP, heightBreakpointOfSize(390, 780));
    this.windowStorage.setOrCreate<boolean>(KEY_WIN_PORTRAIT, true);
    this.windowStorage.setOrCreate<number>(KEY_WIN_TOP_SAFE, 0);
    this.windowStorage.setOrCreate<number>(KEY_WIN_BOTTOM_SAFE, 0);
    this.windowStorage.setOrCreate<number>(KEY_WIN_KEYBOARD_H, 0);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const rawParams: Record<string, Object> | undefined =
      want.parameters !== undefined ? (want.parameters as Record<string, Object>) : undefined;
    const next: ChatWindowLaunchParams = parseChatWindowParams(rawParams);
    if (next.chatId !== 0) {
      this.launchParams = next;
      this.windowStorage.setOrCreate<number>(KEY_WIN_CHAT_ID, next.chatId);
      this.windowStorage.setOrCreate<string>(KEY_WIN_CHAT_TITLE, next.title);
    }
  }

  private publishWindowGeometry(win: window.Window, widthPx: number, heightPx: number): void {
    try {
      let uiCtx: UIContext | null = null;
      try {
        uiCtx = win.getUIContext();
      } catch (_e) {
        uiCtx = null;
      }
      const wVp: number = uiCtx !== null ? uiCtx.px2vp(widthPx) : Math.max(1, widthPx / 3);
      const hVp: number = uiCtx !== null ? uiCtx.px2vp(heightPx) : Math.max(1, heightPx / 3);
      const widthBp: number = uiCtx !== null
        ? Number(uiCtx.getWindowWidthBreakpoint()) : widthBreakpointOfVp(wVp);
      const heightBp: number = uiCtx !== null
        ? Number(uiCtx.getWindowHeightBreakpoint()) : heightBreakpointOfSize(wVp, hVp);
      this.windowStorage.setOrCreate<number>(KEY_WIN_WIDTH_BP, widthBp);
      this.windowStorage.setOrCreate<number>(KEY_WIN_HEIGHT_BP, heightBp);
      this.windowStorage.setOrCreate<boolean>(KEY_WIN_PORTRAIT, !(wVp > hVp));
      this.windowStorage.setOrCreate<number>(KEY_WIN_SCREEN_W, wVp);
      this.windowStorage.setOrCreate<number>(KEY_WIN_SCREEN_H, hVp);
    } catch (e) {
      logE(`ChatWindowAbility.publishWindowGeometry failed: ${(e as Error).message}`);
    }
  }

  private refreshInsets(win: window.Window): void {
    try {
      const uiCtx: UIContext = win.getUIContext();
      const topPx: number = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
      const bottomPx: number =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
      this.windowStorage.setOrCreate<number>(KEY_WIN_TOP_SAFE, uiCtx.px2vp(topPx));
      this.windowStorage.setOrCreate<number>(KEY_WIN_BOTTOM_SAFE, uiCtx.px2vp(bottomPx));
    } catch (e) {
      logE(`ChatWindowAbility.refreshInsets failed: ${(e as Error).message}`);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      this.subWin = win;
      applyDefaultOrientation(win);
      win.setWindowLayoutFullScreen(true).catch((e: Error): void => {
        logE(`ChatWindowAbility.setWindowLayoutFullScreen failed: ${e.message}`);
      });

      win.on('windowSizeChange', (size: window.Size): void => {
        this.publishWindowGeometry(win, size.width, size.height);
      });
      win.on('avoidAreaChange', (data: window.AvoidAreaOptions): void => {
        try {
          const uiCtx: UIContext = win.getUIContext();
          if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
            this.windowStorage.setOrCreate<number>(KEY_WIN_TOP_SAFE, uiCtx.px2vp(data.area.topRect.height));
          } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
            this.windowStorage.setOrCreate<number>(KEY_WIN_BOTTOM_SAFE, uiCtx.px2vp(data.area.bottomRect.height));
          }
        } catch (_e) {
        }
      });
      win.on('keyboardHeightChange', (hPx: number): void => {
        try {
          const uiCtx: UIContext = win.getUIContext();
          this.windowStorage.setOrCreate<number>(KEY_WIN_KEYBOARD_H, uiCtx.px2vp(hPx));
        } catch (_e) {
        }
      });

      // 保持与 KEY_WIDTH_BREAKPOINT / KEY_HEIGHT_BREAKPOINT / KEY_WINDOW_PORTRAIT 语义一致，
      // 仅用于内部日志核对，不写入主窗口 AppStorage。
      const rect: window.Rect = win.getWindowProperties().windowRect;
      if (rect.width > 0 && rect.height > 0 &&
        KEY_WIDTH_BREAKPOINT !== '' && KEY_HEIGHT_BREAKPOINT !== '' && KEY_WINDOW_PORTRAIT !== '') {
        this.publishWindowGeometry(win, rect.width, rect.height);
      }

      windowStage.loadContent('pages/chat/ChatWindowPage', this.windowStorage, (err): void => {
        if (err.code) {
          logE(`ChatWindowAbility.loadContent failed: ${JSON.stringify(err)}`);
          return;
        }
        const loadedRect: window.Rect = win.getWindowProperties().windowRect;
        this.publishWindowGeometry(win, loadedRect.width, loadedRect.height);
        this.refreshInsets(win);
      });
    } catch (e) {
      logE(`ChatWindowAbility.onWindowStageCreate failed: ${(e as Error).message}`);
    }
  }

  onWindowStageDestroy(): void {
    const win: window.Window | null = this.subWin;
    this.subWin = null;
    if (win !== null) {
      try {
        win.off('windowSizeChange');
        win.off('avoidAreaChange');
        win.off('keyboardHeightChange');
      } catch (_e) {
      }
    }
  }
}
