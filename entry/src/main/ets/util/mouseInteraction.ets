// Pure helpers for mouse right-click triggers, mouse press-drift suppression,
// and device-specific Enter-to-send defaults. No @kit.* imports so host tests can
// import directly.

export function isRightClickContextTrigger(
  isRightButton: boolean,
  isReleaseAction: boolean
): boolean {
  return isRightButton && isReleaseAction;
}

export function shouldSuppressTouchFollow(isMouseSource: boolean): boolean {
  return isMouseSource;
}

export function defaultSendByEnterForDevice(deviceType: string): boolean {
  return deviceType === '2in1';
}
