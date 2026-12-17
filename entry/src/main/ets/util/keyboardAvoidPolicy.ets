export type KeyboardAvoidSetting = 'resize' | 'none';

export const KEYBOARD_AVOID_RESTORE_DELAY_MS: number = 750;

export interface KeyboardAvoidPolicyHooks {
  applyMode: (mode: KeyboardAvoidSetting) => void;
  scheduleTimer: (delayMs: number, cb: () => void) => number;
  cancelTimer: (id: number) => void;
  now: () => number;
}

/**
 * Coordinates per-page KeyboardAvoidMode.NONE leases with a cooldown timer so
 * keyboard dismissal during navigation transitions does not trigger RESIZE
 * thrashing on the outgoing stack.
 */
export class KeyboardAvoidPolicy {
  private readonly hooks: KeyboardAvoidPolicyHooks;
  private noneLeases: Set<number> = new Set<number>();
  private mode: KeyboardAvoidSetting = 'resize';
  private keyboardHeightVp: number = 0;
  private keyboardClosedAtMs: number = -1;
  private restoreTimerId: number = -1;

  constructor(hooks: KeyboardAvoidPolicyHooks) {
    this.hooks = hooks;
  }

  currentMode(): KeyboardAvoidSetting {
    return this.mode;
  }

  hasActiveNoneLease(): boolean {
    return this.noneLeases.size > 0;
  }

  acquireNone(token: number): KeyboardAvoidSetting {
    this.noneLeases.add(token);
    this.clearRestoreTimer();
    this.setMode('none');
    return this.mode;
  }

  releaseNone(token: number, imeHintOpen: boolean = false): KeyboardAvoidSetting {
    this.noneLeases.delete(token);
    if (this.noneLeases.size > 0) {
      return this.mode;
    }
    if (this.mode !== 'resize') {
      const ts: number = this.hooks.now();
      const recentlyClosed: boolean = this.keyboardClosedAtMs >= 0 &&
        (ts - this.keyboardClosedAtMs) < KEYBOARD_AVOID_RESTORE_DELAY_MS;
      if (!imeHintOpen && this.keyboardHeightVp <= 0 && !recentlyClosed) {
        this.clearRestoreTimer();
        this.setMode('resize');
        return this.mode;
      }
      const delayMs: number = (imeHintOpen || this.keyboardHeightVp > 0)
        ? KEYBOARD_AVOID_RESTORE_DELAY_MS
        : Math.max(16, KEYBOARD_AVOID_RESTORE_DELAY_MS - (ts - this.keyboardClosedAtMs));
      this.clearRestoreTimer();
      this.restoreTimerId = this.hooks.scheduleTimer(delayMs, (): void => {
        this.restoreTimerId = -1;
        if (this.noneLeases.size === 0 && this.mode !== 'resize') {
          this.setMode('resize');
        }
      });
      return this.mode;
    }
    this.clearRestoreTimer();
    return this.mode;
  }

  onKeyboardHeightChanged(heightVp: number): KeyboardAvoidSetting {
    const prev: number = this.keyboardHeightVp;
    const next: number = heightVp > 0 ? heightVp : 0;
    this.keyboardHeightVp = next;
    if (prev > 0 && next <= 0) {
      this.keyboardClosedAtMs = this.hooks.now();
    }
    if (next > 0) {
      this.keyboardClosedAtMs = -1;
      if (this.noneLeases.size === 0 && this.mode === 'none') {
        this.clearRestoreTimer();
        this.setMode('resize');
      }
    }
    return this.mode;
  }

  ensureResizeNow(): KeyboardAvoidSetting {
    if (this.noneLeases.size === 0 && this.mode !== 'resize') {
      this.clearRestoreTimer();
      this.setMode('resize');
    }
    return this.mode;
  }

  reset(): void {
    this.clearRestoreTimer();
    this.noneLeases.clear();
    this.mode = 'resize';
    this.keyboardHeightVp = 0;
    this.keyboardClosedAtMs = -1;
  }

  private clearRestoreTimer(): void {
    if (this.restoreTimerId !== -1) {
      const id: number = this.restoreTimerId;
      this.restoreTimerId = -1;
      this.hooks.cancelTimer(id);
    }
  }

  private setMode(next: KeyboardAvoidSetting): void {
    if (this.mode !== next) {
      this.mode = next;
      this.hooks.applyMode(next);
    }
  }
}
