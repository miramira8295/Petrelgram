import { DrawnTextUnits } from '../../util/drawnTextUnits';
import { UIContext } from '@kit.ArkUI';
import { common2D, drawing } from '@kit.ArkGraphics2D';
import { DrawnTextLine, DrawnTextLineCache, drawnColor } from './DrawnTextLine';

export const SENDER_BADGE_SIZE_VP: number = 16;
export const SENDER_BADGE_GAP_VP: number = 3;

const STAR_PATH_CACHE_LIMIT: number = 8;
const starPathCache: Map<number, drawing.Path> = new Map();

export function premiumStarSvgPath(sizePx: number): string {
  const cx: number = sizePx * 0.5;
  const cy: number = sizePx * 0.52;
  const outerR: number = sizePx * 0.44;
  const innerR: number = sizePx * 0.21;
  const px: number[] = [];
  const py: number[] = [];
  for (let i: number = 0; i < 10; i++) {
    const angle: number = -Math.PI / 2 + i * (Math.PI / 5);
    const r: number = i % 2 === 0 ? outerR : innerR;
    px.push(cx + r * Math.cos(angle));
    py.push(cy + r * Math.sin(angle));
  }
  const t: number = 0.22;
  let d: string = '';
  for (let i: number = 0; i < 10; i++) {
    const prev: number = (i + 9) % 10;
    const next: number = (i + 1) % 10;
    const ax: number = px[i] + (px[prev] - px[i]) * t;
    const ay: number = py[i] + (py[prev] - py[i]) * t;
    const bx: number = px[i] + (px[next] - px[i]) * t;
    const by: number = py[i] + (py[next] - py[i]) * t;
    d += i === 0
      ? `M ${ax.toFixed(2)} ${ay.toFixed(2)}`
      : ` L ${ax.toFixed(2)} ${ay.toFixed(2)}`;
    d += ` Q ${px[i].toFixed(2)} ${py[i].toFixed(2)} ${bx.toFixed(2)} ${by.toFixed(2)}`;
  }
  return `${d} Z`;
}

function cachedPremiumStarPath(sizePx: number): drawing.Path | null {
  const key: number = Math.round(sizePx * 4);
  const existing = starPathCache.get(key);
  if (existing !== undefined) {
    return existing;
  }
  const path = new drawing.Path();
  if (!path.buildFromSvgString(premiumStarSvgPath(sizePx))) {
    return null;
  }
  if (starPathCache.size >= STAR_PATH_CACHE_LIMIT) {
    starPathCache.clear();
  }
  starPathCache.set(key, path);
  return path;
}

export class DrawnSenderHeader {
  name: DrawnTextLine;
  role: DrawnTextLine | null;
  widthPx: number;
  heightPx: number;
  roleX: number;
  roleY: number;
  density: number;
  background: common2D.Color;
  nameColor: common2D.Color;
  pill: drawing.RoundRect | null;
  badgeKind: string;
  badgeX: number;
  badgeY: number;
  badgeSizePx: number;
  textEnvironment: string;
  private starPath: drawing.Path | null;

  constructor(
    name: DrawnTextLine,
    role: DrawnTextLine | null,
    density: number,
    background: common2D.Color,
    nameColor: common2D.Color = { alpha: 255, red: 0, green: 0, blue: 0 },
    badgeKind: string = '',
    textEnvironment: string = ''
  ) {
    this.name = name; this.role = role; this.density = density;
    this.background = background; this.nameColor = nameColor;
    this.textEnvironment = textEnvironment;
    const hasBadge: boolean = badgeKind === 'star' || badgeKind === 'emoji';
    this.badgeKind = hasBadge ? badgeKind : '';
    this.badgeSizePx = hasBadge ? SENDER_BADGE_SIZE_VP * density : 0;
    this.heightPx = Math.max(name.heightPx, this.badgeSizePx, role !== null ? role.heightPx + 2 * density : 0);
    this.badgeX = hasBadge ? name.widthPx + SENDER_BADGE_GAP_VP * density : 0;
    this.badgeY = hasBadge ? (this.heightPx - this.badgeSizePx) / 2 : 0;
    const afterName: number = hasBadge ? this.badgeX + this.badgeSizePx : name.widthPx;
    this.roleX = afterName + 5 * density;
    this.roleY = role !== null ? (this.heightPx - role.heightPx - 2 * density) / 2 : 0;
    this.widthPx = role !== null ? this.roleX + role.widthPx + 12 * density : afterName;
    this.pill = role !== null ? new drawing.RoundRect({ left: this.roleX, top: this.roleY,
      right: this.widthPx, bottom: this.heightPx - this.roleY }, 7 * density, 7 * density) : null;
    this.starPath = this.badgeKind === 'star' ? cachedPremiumStarPath(this.badgeSizePx) : null;
  }

  paint(canvas: drawing.Canvas, brush: drawing.Brush, onPending?: () => void): void {
    const nameY: number = (this.heightPx - this.name.heightPx) / 2;
    this.name.paragraph.paint(canvas, 0, nameY);
    if (this.name.paintEmoji !== undefined) {
      this.name.paintEmoji(canvas, 0, nameY, onPending);
    }
    if (this.badgeKind === 'star' && this.starPath !== null) {
      canvas.save();
      canvas.translate(this.badgeX, this.badgeY);
      brush.setColor(this.nameColor);
      canvas.attachBrush(brush);
      canvas.drawPath(this.starPath);
      canvas.detachBrush();
      canvas.restore();
    }
    if (this.role !== null && this.pill !== null) {
      brush.setColor(this.background);
      canvas.attachBrush(brush); canvas.drawRoundRect(this.pill); canvas.detachBrush();
      const roleTextX: number = this.roleX + 6 * this.density;
      const roleTextY: number = this.roleY + this.density;
      this.role.paragraph.paint(canvas, roleTextX, roleTextY);
      if (this.role.paintEmoji !== undefined) {
        this.role.paintEmoji(canvas, roleTextX, roleTextY, onPending);
      }
    }
  }
}

export class DrawnSenderHeaderCache {
  private units: DrawnTextUnits = new DrawnTextUnits();
  private name: DrawnTextLineCache = new DrawnTextLineCache();
  private role: DrawnTextLineCache = new DrawnTextLineCache();
  private current: DrawnSenderHeader | null = null;
  private appearance: string = '';
  private nameColor: ResourceColor = '';
  private tagColor: ResourceColor = '';
  private tagFill: ResourceColor = '';

  prepare(ui: UIContext, name: string, role: string, maxPx: number, nameColor: ResourceColor,
    tagColor: ResourceColor, tagFill: ResourceColor, textEnvironment: string, appearance: string,
    badgeKind: string = ''): DrawnSenderHeader {
    this.units.prepare(ui, textEnvironment);
    const density: number = this.units.density;
    const normalizedBadge: string = badgeKind === 'star' || badgeKind === 'emoji' ? badgeKind : '';
    const badgeSlotPx: number = normalizedBadge !== ''
      ? (SENDER_BADGE_SIZE_VP + SENDER_BADGE_GAP_VP) * density : 0;
    // Match the native header: the tag keeps its space (55% cap); the name shrinks.
    const tag = role !== '' ? this.role.prepare(role, Math.max(1, maxPx * 0.55 - 12 * density),
      this.units.fp2px(11), drawnColor(tagColor), textEnvironment) : null;
    const nameMax: number = Math.max(1, maxPx - badgeSlotPx - (tag !== null ? tag.widthPx + 17 * density : 0));
    const resolvedNameColor: common2D.Color = drawnColor(nameColor);
    const sender = this.name.prepare(name, nameMax, this.units.fp2px(14), resolvedNameColor, textEnvironment, true);
    if (this.current !== null && this.current.name === sender && this.current.role === tag &&
      this.current.badgeKind === normalizedBadge &&
      this.current.density === density && this.appearance === appearance && this.nameColor === nameColor &&
      this.tagColor === tagColor && this.tagFill === tagFill) { return this.current; }
    this.current = new DrawnSenderHeader(sender, tag, density, drawnColor(tagFill),
      resolvedNameColor, normalizedBadge, textEnvironment);
    this.appearance = appearance; this.nameColor = nameColor; this.tagColor = tagColor; this.tagFill = tagFill;
    return this.current;
  }
}
