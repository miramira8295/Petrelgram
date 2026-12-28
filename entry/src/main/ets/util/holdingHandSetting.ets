// 智感握持（智感握姿）开关：控制聊天页回到底部/@浮钮及首页悬浮底栏是否跟随单手握持方向左右自适应。
// 默认开启（true，保持既有行为）；唯一写入口为 AppSettings.setBoolean(KEY_HOLDING_HAND, value)。
export const KEY_HOLDING_HAND: string = 'holdingHandAdapt';
export const HOLDING_HAND_DEFAULT: boolean = true;

type HoldingHandPrefListener = (enabled: boolean) => void;

class HoldingHandPreference {
  private enabledValue: boolean = HOLDING_HAND_DEFAULT;
  private readonly listeners: Set<HoldingHandPrefListener> = new Set<HoldingHandPrefListener>();

  get enabled(): boolean {
    return this.enabledValue;
  }

  setEnabled(value: boolean): void {
    if (this.enabledValue === value) { return; }
    this.enabledValue = value;
    this.listeners.forEach((cb: HoldingHandPrefListener): void => {
      try {
        cb(value);
      } catch (_e) {}
    });
  }

  subscribe(listener: HoldingHandPrefListener): () => void {
    this.listeners.add(listener);
    return (): void => {
      this.listeners.delete(listener);
    };
  }
}

export const holdingHandPreference: HoldingHandPreference = new HoldingHandPreference();

export function holdingHandEnabled(): boolean {
  return holdingHandPreference.enabled;
}

export function setHoldingHandEnabled(enabled: boolean): void {
  holdingHandPreference.setEnabled(enabled);
}
