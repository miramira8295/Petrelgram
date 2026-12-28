import { window } from '@kit.ArkUI';
import { logE } from './log';

// 应用的默认旋转策略（手机锁竖屏，平板 / 折叠屏展开态 / Pura X Max 展开态可转）。
//
// 采用系统原生的 FOLLOW_DESKTOP（与 module.json5 中 orientation: "follow_desktop" 一致）：
//   · 直板机、Pura X 内外屏、Pura X Max 折叠态、Mate X 折叠态 → 系统自动锁竖屏
//   · Pura X Max 展开态、Mate X 展开态、三折叠展开态、平板 → 系统自动支持随传感器旋转
//
// 相比早期按物理屏短边手动切换 PORTRAIT / AUTO_ROTATION_UNSPECIFIED，FOLLOW_DESKTOP 由
// 窗口框架在配置层与运行时统一接管，避免冷/热启动闪切与后台开合屏后方向卡滞。
// 查看器 / 直播全屏临时接管方向退出后同样回到 FOLLOW_DESKTOP。

const DEFAULT_APP_ORIENTATION: window.Orientation = window.Orientation.FOLLOW_DESKTOP;

let defaultOrientation: window.Orientation = DEFAULT_APP_ORIENTATION;
// 查看器 / 直播全屏临时接管方向期间，开合屏与回前台不去抢它；退出时它会回到默认值。
let overrideActive: boolean = false;

export function defaultAppOrientation(): window.Orientation {
  return defaultOrientation;
}

// 临时接管方向的一方（查看器横屏、直播全屏）进出时调，true = 接管中。
export function setOrientationOverride(active: boolean): void {
  overrideActive = active;
}

// 将默认方向策略同步到主窗口（没人临时接管时生效）。
export function applyDefaultOrientation(win: window.Window): void {
  defaultOrientation = DEFAULT_APP_ORIENTATION;
  if (overrideActive) {
    return;
  }
  win.setPreferredOrientation(defaultOrientation).catch((e: Error): void => {
    logE(`appOrientation: setPreferredOrientation failed: ${e.message}`);
  });
}
