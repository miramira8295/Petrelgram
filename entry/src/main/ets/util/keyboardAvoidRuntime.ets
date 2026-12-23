import { KeyboardAvoidMode, UIContext } from '@kit.ArkUI';
import { currentUIContext } from './uiContext';
import { logE } from './log';
import { KeyboardAvoidPolicy, KeyboardAvoidSetting } from './keyboardAvoidPolicy';

let activeUi: UIContext | null = null;
let currentKeyboardAvoidMode: KeyboardAvoidSetting = 'resize';

function applyToUi(mode: KeyboardAvoidSetting): void {
  currentKeyboardAvoidMode = mode;
  const ui: UIContext | null = activeUi ?? currentUIContext();
  if (ui === null) {
    return;
  }
  try {
    ui.setKeyboardAvoidMode(mode === 'none' ? KeyboardAvoidMode.NONE : KeyboardAvoidMode.RESIZE);
  } catch (e) {
    logE(`setKeyboardAvoidMode(${mode}) failed: ${JSON.stringify(e)}`);
  }
}

const policy: KeyboardAvoidPolicy = new KeyboardAvoidPolicy({
  applyMode: (mode: KeyboardAvoidSetting): void => {
    applyToUi(mode);
  },
  scheduleTimer: (delayMs: number, cb: () => void): number => {
    return setTimeout(cb, delayMs);
  },
  cancelTimer: (id: number): void => {
    clearTimeout(id);
  },
  now: (): number => Date.now()
});

export function initKeyboardAvoidMode(ui: UIContext): void {
  activeUi = ui;
  policy.reset();
  applyToUi('resize');
}

export function acquireKeyboardAvoidNone(token: number, ui?: UIContext): void {
  if (ui !== undefined) {
    activeUi = ui;
  }
  policy.acquireNone(token);
}

export function releaseKeyboardAvoidNone(token: number, imeHintOpen: boolean = false, ui?: UIContext): void {
  if (ui !== undefined) {
    activeUi = ui;
  }
  policy.releaseNone(token, imeHintOpen);
}

export function notifyKeyboardHeightForAvoidMode(heightVp: number): void {
  policy.onKeyboardHeightChanged(heightVp);
}

export function ensureKeyboardAvoidResizeNow(ui?: UIContext): void {
  if (ui !== undefined) {
    activeUi = ui;
  }
  policy.ensureResizeNow();
}

export function isKeyboardAvoidNoneActive(): boolean {
  return currentKeyboardAvoidMode === 'none';
}

export function teardownKeyboardAvoidMode(): void {
  policy.reset();
  currentKeyboardAvoidMode = 'resize';
  activeUi = null;
}
