// 外接键鼠焦点导航按键判据（遵循华为《三折叠应用开发》键鼠与焦点导航规范）：
//   · Enter / Space / DPadCenter 在 KeyUp 时触发当前获焦项点击，并返回 true 消费事件；
//   · Escape 用于关闭局部浮层/菜单，已处理时返回 true 阻断向上冒泡。

// 与 @kit.InputKit KeyCode 数值一致，保留纯数字常量以便无 Kit 宿主单测。
export const KEY_CODE_DPAD_CENTER: number = 2016;
export const KEY_CODE_SPACE: number = 2050;
export const KEY_CODE_ENTER: number = 2054;
export const KEY_CODE_NUMPAD_ENTER: number = 2119;
export const KEY_CODE_ESCAPE: number = 2070;

// 对应 ArkUI KeyType.Down=0 / KeyType.Up=1。
export const KEY_TYPE_DOWN: number = 0;
export const KEY_TYPE_UP: number = 1;

export function isFocusActivateKey(keyCode: number, keyType: number): boolean {
  if (keyType !== KEY_TYPE_UP) {
    return false;
  }
  return keyCode === KEY_CODE_ENTER ||
    keyCode === KEY_CODE_NUMPAD_ENTER ||
    keyCode === KEY_CODE_SPACE ||
    keyCode === KEY_CODE_DPAD_CENTER;
}

export function shouldConsumeFocusActivateKeyDown(keyCode: number, keyType: number): boolean {
  if (keyType !== KEY_TYPE_DOWN) {
    return false;
  }
  return keyCode === KEY_CODE_ENTER ||
    keyCode === KEY_CODE_NUMPAD_ENTER ||
    keyCode === KEY_CODE_SPACE ||
    keyCode === KEY_CODE_DPAD_CENTER;
}

export function isFocusEscapeKey(keyCode: number, keyType: number): boolean {
  return keyType === KEY_TYPE_UP && keyCode === KEY_CODE_ESCAPE;
}
