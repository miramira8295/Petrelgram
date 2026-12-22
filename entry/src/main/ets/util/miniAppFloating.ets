// Pure math for positioning, edge-snapping, and edge-docking the minimized Mini App floating capsule.
export type MiniAppEdgeSide = 'left' | 'right';

export interface MiniAppFloatBounds {
  screenW: number;
  screenH: number;
  topSafe: number;
  bottomSafe: number;
  keyboardH: number;
  pillW: number;
  pillH: number;
  marginX: number;
  topExtra: number;
  bottomExtra: number;
}

export interface MiniAppFloatPos {
  x: number;
  y: number;
}

export interface MiniAppSnapResult {
  side: MiniAppEdgeSide;
  x: number;
  y: number;
  dockImmediately: boolean;
}

const FLING_VELOCITY_THRESHOLD: number = 450;

function minX(bounds: MiniAppFloatBounds): number {
  return Math.max(0, bounds.marginX);
}

function maxX(bounds: MiniAppFloatBounds): number {
  const limit: number = bounds.screenW - bounds.pillW - bounds.marginX;
  return Math.max(minX(bounds), limit);
}

function minY(bounds: MiniAppFloatBounds): number {
  return Math.max(0, bounds.topSafe + bounds.topExtra);
}

function maxY(bounds: MiniAppFloatBounds): number {
  const bottomInset: number = bounds.keyboardH > 0
    ? bounds.keyboardH + 12
    : bounds.bottomSafe + bounds.bottomExtra;
  const limit: number = bounds.screenH - bottomInset - bounds.pillH;
  return Math.max(minY(bounds), limit);
}

function clampY(y: number, bounds: MiniAppFloatBounds): number {
  return Math.min(maxY(bounds), Math.max(minY(bounds), y));
}

export function clampMiniAppFloatPos(x: number, y: number, bounds: MiniAppFloatBounds): MiniAppFloatPos {
  const loX: number = minX(bounds);
  const hiX: number = maxX(bounds);
  const clampedX: number = Math.min(hiX, Math.max(loX, x));
  return { x: clampedX, y: clampY(y, bounds) };
}

export function clampMiniAppDragPos(x: number, y: number, bounds: MiniAppFloatBounds): MiniAppFloatPos {
  const hiX: number = Math.max(0, bounds.screenW - bounds.pillW);
  const clampedX: number = Math.min(hiX, Math.max(0, x));
  return { x: clampedX, y: clampY(y, bounds) };
}

export function defaultMiniAppFloatPos(bounds: MiniAppFloatBounds): MiniAppFloatPos {
  return clampMiniAppFloatPos(maxX(bounds), maxY(bounds), bounds);
}

export function snapMiniAppFloatPos(x: number, y: number, bounds: MiniAppFloatBounds): MiniAppFloatPos {
  const clamped: MiniAppFloatPos = clampMiniAppFloatPos(x, y, bounds);
  const centerX: number = clamped.x + bounds.pillW / 2;
  const targetX: number = centerX < bounds.screenW / 2 ? minX(bounds) : maxX(bounds);
  return { x: targetX, y: clamped.y };
}

export function expandedMiniAppFloatPos(
  side: MiniAppEdgeSide,
  y: number,
  bounds: MiniAppFloatBounds
): MiniAppFloatPos {
  const targetX: number = side === 'left' ? minX(bounds) : maxX(bounds);
  return { x: targetX, y: clampY(y, bounds) };
}

export function dockedMiniAppFloatPos(
  side: MiniAppEdgeSide,
  y: number,
  bounds: MiniAppFloatBounds,
  dockedW: number
): MiniAppFloatPos {
  const targetX: number = side === 'left' ? 0 : Math.max(0, bounds.screenW - dockedW);
  return { x: targetX, y: clampY(y, bounds) };
}

export function computeMiniAppSnap(
  x: number,
  y: number,
  velocityX: number,
  bounds: MiniAppFloatBounds
): MiniAppSnapResult {
  const clampedY: number = clampY(y, bounds);
  let side: MiniAppEdgeSide;
  if (Math.abs(velocityX) >= FLING_VELOCITY_THRESHOLD) {
    side = velocityX < 0 ? 'left' : 'right';
  } else {
    const centerX: number = x + bounds.pillW / 2;
    side = centerX < bounds.screenW / 2 ? 'left' : 'right';
  }
  const edgeThreshold: number = bounds.marginX * 0.25;
  const dockImmediately: boolean = side === 'left'
    ? x <= edgeThreshold
    : (x + bounds.pillW) >= (bounds.screenW - edgeThreshold);
  const targetX: number = side === 'left' ? minX(bounds) : maxX(bounds);
  return { side, x: targetX, y: clampedY, dockImmediately };
}
