export const KEY_SCREEN_CORNER_TL_VP: string = 'screenCornerTopLeftVp';
export const KEY_SCREEN_CORNER_TR_VP: string = 'screenCornerTopRightVp';
export const KEY_SCREEN_CORNER_BL_VP: string = 'screenCornerBottomLeftVp';
export const KEY_SCREEN_CORNER_BR_VP: string = 'screenCornerBottomRightVp';
export const KEY_SCREEN_CORNERS_ACTIVE: string = 'screenCornersActive';

export const DEFAULT_PANEL_CORNER_VP: number = 16;
export const MIN_PHYSICAL_SCREEN_CORNER_VP: number = 12;
export const MAX_PHYSICAL_SCREEN_CORNER_VP: number = 80;
export const MIN_CONCENTRIC_CORNER_VP: number = 12;
export const MAX_CONCENTRIC_CORNER_VP: number = 64;

export const CORNER_TOP_LEFT: number = 0;
export const CORNER_TOP_RIGHT: number = 1;
export const CORNER_BOTTOM_RIGHT: number = 2;
export const CORNER_BOTTOM_LEFT: number = 3;

export interface RawRoundedCorner {
  readonly type: number;
  readonly radius: number;
}

export interface ScreenCornerRadii {
  topLeft: number;
  topRight: number;
  bottomLeft: number;
  bottomRight: number;
}

export const ZERO_SCREEN_CORNERS: ScreenCornerRadii = {
  topLeft: 0,
  topRight: 0,
  bottomLeft: 0,
  bottomRight: 0
};

export function roundHalfVp(vp: number): number {
  if (!Number.isFinite(vp)) {
    return 0;
  }
  return Math.round(vp * 2) / 2;
}

function clampPhysicalCornerVp(vp: number): number {
  if (!Number.isFinite(vp) || vp <= 0) {
    return 0;
  }
  return Math.min(MAX_PHYSICAL_SCREEN_CORNER_VP, roundHalfVp(vp));
}

export function parseRoundedCornersVp(
  raw: ReadonlyArray<RawRoundedCorner>,
  px2vpFn: (px: number) => number
): ScreenCornerRadii {
  let topLeft: number = 0;
  let topRight: number = 0;
  let bottomLeft: number = 0;
  let bottomRight: number = 0;
  for (let i: number = 0; i < raw.length; i++) {
    const item: RawRoundedCorner = raw[i];
    if (!Number.isFinite(item.radius) || item.radius <= 0) {
      continue;
    }
    const vp: number = clampPhysicalCornerVp(px2vpFn(item.radius));
    if (item.type === CORNER_TOP_LEFT) {
      topLeft = vp;
    } else if (item.type === CORNER_TOP_RIGHT) {
      topRight = vp;
    } else if (item.type === CORNER_BOTTOM_RIGHT) {
      bottomRight = vp;
    } else if (item.type === CORNER_BOTTOM_LEFT) {
      bottomLeft = vp;
    }
  }
  return {
    topLeft: topLeft,
    topRight: topRight,
    bottomLeft: bottomLeft,
    bottomRight: bottomRight
  };
}

export function hasPhysicalScreenCorners(corners: ScreenCornerRadii): boolean {
  const maxCorner: number = Math.max(
    corners.topLeft,
    corners.topRight,
    corners.bottomLeft,
    corners.bottomRight
  );
  return maxCorner >= MIN_PHYSICAL_SCREEN_CORNER_VP;
}

export function concentricCornerVp(physicalVp: number, marginVp: number): number {
  if (!Number.isFinite(physicalVp) || physicalVp < MIN_PHYSICAL_SCREEN_CORNER_VP) {
    return DEFAULT_PANEL_CORNER_VP;
  }
  const margin: number = Number.isFinite(marginVp) ? Math.max(0, marginVp) : 0;
  const inner: number = roundHalfVp(physicalVp - margin);
  return Math.min(MAX_CONCENTRIC_CORNER_VP, Math.max(MIN_CONCENTRIC_CORNER_VP, inner));
}

export function homePanelBorderRadii(
  tl: number,
  tr: number,
  bl: number,
  br: number,
  edgeMarginVp: number,
  matchTop: boolean,
  matchBottom: boolean
): ScreenCornerRadii {
  return {
    topLeft: matchTop ? concentricCornerVp(tl, edgeMarginVp) : DEFAULT_PANEL_CORNER_VP,
    topRight: matchTop ? concentricCornerVp(tr, edgeMarginVp) : DEFAULT_PANEL_CORNER_VP,
    bottomLeft: matchBottom ? concentricCornerVp(bl, edgeMarginVp) : DEFAULT_PANEL_CORNER_VP,
    bottomRight: matchBottom ? concentricCornerVp(br, edgeMarginVp) : DEFAULT_PANEL_CORNER_VP
  };
}

export function homePanelTopInsetVp(safeTopVp: number, edgeMarginVp: number): number {
  const top: number = Number.isFinite(safeTopVp) ? safeTopVp : 0;
  const margin: number = Number.isFinite(edgeMarginVp) ? Math.max(0, edgeMarginVp) : 0;
  return Math.max(0, top - margin);
}
