import { common2D, drawing, text } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { EmojiTextSegment, EmojiTileCoord } from '../../util/emojiSpriteIndex';
import { emojiPackStore } from '../../services/EmojiPackStore';
import { drawnWeightNormal } from '../../util/systemFontWeight';

export interface DrawnEmojiGlyph {
  tileId: number;
  src: common2D.Rect;
  dst: common2D.Rect;
  fallback: text.Paragraph;
  fallbackY: number;
}

export interface PendingEmojiSlot {
  text: string;
  sheetIndex: number;
  hidden: boolean;
  color: common2D.Color;
}

export type EmojiPaintCallback = (
  canvas: drawing.Canvas,
  x: number,
  y: number,
  onPending?: () => void
) => void;

let sharedSampling: drawing.SamplingOptions | null = null;
const sharedDst: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };

export function emojiPackEnvKey(): string {
  return emojiPackStore.environmentKey();
}

export function emojiPackIsActive(): boolean {
  return emojiPackStore.isActive();
}

export function emojiBoxSizePx(fontPx: number, linePx: number = 0, maxPx: number = 0): number {
  let size: number = linePx > 0 ? Math.min(fontPx * 1.16, linePx) : fontPx * 1.15;
  if (maxPx > 0 && size > maxPx) {
    size = maxPx;
  }
  return Math.max(1, size);
}

export function scanPackEmoji(content: string): EmojiTextSegment[] | null {
  return emojiPackStore.scan(content);
}

export function addEmojiSegmentedText(
  builder: text.ParagraphBuilder,
  content: string,
  emojiPx: number,
  color: common2D.Color,
  hidden: boolean = false
): PendingEmojiSlot[] | null {
  if (!emojiPackStore.isActive() || content.length === 0) {
    builder.addText(content);
    return null;
  }
  const segments: EmojiTextSegment[] | null = emojiPackStore.scan(content);
  if (segments === null) {
    builder.addText(content);
    return null;
  }
  const slots: PendingEmojiSlot[] = [];
  for (let i: number = 0; i < segments.length; i++) {
    const seg: EmojiTextSegment = segments[i];
    if (seg.isEmoji) {
      builder.addPlaceholder({
        width: emojiPx,
        height: emojiPx,
        align: text.PlaceholderAlignment.CENTER_OF_ROW_BOX,
        baseline: text.TextBaseline.ALPHABETIC,
        baselineOffset: 0
      });
      slots.push({
        text: seg.text,
        sheetIndex: seg.sheetIndex,
        hidden,
        color
      });
    } else {
      builder.addText(seg.text);
    }
  }
  return slots;
}

function getOrCreateFallback(
  emoji: string,
  fontPx: number,
  boxPx: number,
  color: common2D.Color,
  cache: Map<string, text.Paragraph>
): text.Paragraph {
  const key: string = `${emoji}:${color.alpha}:${color.red}:${color.green}:${color.blue}`;
  const hit: text.Paragraph | undefined = cache.get(key);
  if (hit !== undefined) { return hit; }
  const builder: text.ParagraphBuilder = new text.ParagraphBuilder({
    textStyle: {
      fontSize: fontPx,
      color,
      fontWeight: drawnWeightNormal()
    },
    maxLines: 1,
    align: text.TextAlign.CENTER,
    textDirection: text.TextDirection.LTR
  }, text.FontCollection.getGlobalInstance());
  builder.addText(emoji);
  const p: text.Paragraph = builder.build();
  p.layoutSync(Math.max(boxPx, fontPx * 1.4));
  cache.set(key, p);
  return p;
}

export function buildEmojiGlyphFromRect(
  slot: PendingEmojiSlot,
  rect: common2D.Rect,
  fontPx: number,
  shiftX: number,
  fallbackCache: Map<string, text.Paragraph>
): DrawnEmojiGlyph | null {
  if (slot.hidden) { return null; }
  const w: number = rect.right - rect.left;
  const h: number = rect.bottom - rect.top;
  if (!(w > 0) || !(h > 0)) { return null; }
  const coord: EmojiTileCoord | null = emojiPackStore.coordForSheetIndex(slot.sheetIndex);
  if (coord === null) { return null; }
  const side: number = Math.min(w, h);
  const left: number = rect.left + shiftX + (w - side) / 2;
  const top: number = rect.top + (h - side) / 2;
  const fallback: text.Paragraph = getOrCreateFallback(slot.text, fontPx, side, slot.color, fallbackCache);
  const fallbackY: number = top + (side - fallback.getHeight()) / 2;
  return {
    tileId: coord.tileId,
    src: {
      left: coord.srcLeft,
      top: coord.srcTop,
      right: coord.srcRight,
      bottom: coord.srcBottom
    },
    dst: {
      left,
      top,
      right: left + side,
      bottom: top + side
    },
    fallback,
    fallbackY
  };
}

export function resolveEmojiGlyphs(
  paragraph: text.Paragraph,
  slots: PendingEmojiSlot[] | null,
  fontPx: number,
  maxHeightPx: number = -1,
  shiftX: number = 0
): DrawnEmojiGlyph[] | null {
  if (slots === null || slots.length === 0) { return null; }
  const boxes: text.TextBox[] = paragraph.getRectsForPlaceholders();
  const count: number = Math.min(boxes.length, slots.length);
  if (count === 0) { return null; }
  const glyphs: DrawnEmojiGlyph[] = [];
  const fallbackCache: Map<string, text.Paragraph> = new Map<string, text.Paragraph>();
  for (let i: number = 0; i < count; i++) {
    const rect: common2D.Rect = boxes[i].rect;
    if (maxHeightPx > 0 && rect.top >= maxHeightPx) { continue; }
    const glyph: DrawnEmojiGlyph | null = buildEmojiGlyphFromRect(
      slots[i],
      rect,
      fontPx,
      shiftX,
      fallbackCache
    );
    if (glyph !== null) {
      glyphs.push(glyph);
    }
  }
  return glyphs.length > 0 ? glyphs : null;
}

export function paintEmojiGlyphs(
  canvas: drawing.Canvas,
  x: number,
  y: number,
  glyphs: DrawnEmojiGlyph[],
  onPending?: () => void
): void {
  if (glyphs.length === 0) { return; }
  if (sharedSampling === null) {
    sharedSampling = new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR);
  }
  for (let i: number = 0; i < glyphs.length; i++) {
    const g: DrawnEmojiGlyph = glyphs[i];
    const pm: image.PixelMap | null = emojiPackStore.getTileSync(g.tileId);
    if (pm !== null) {
      sharedDst.left = x + g.dst.left;
      sharedDst.top = y + g.dst.top;
      sharedDst.right = x + g.dst.right;
      sharedDst.bottom = y + g.dst.bottom;
      canvas.drawImageRectWithSrc(
        pm,
        g.src,
        sharedDst,
        sharedSampling,
        drawing.SrcRectConstraint.STRICT
      );
    } else {
      g.fallback.paint(canvas, x + g.dst.left, y + g.fallbackY);
      emojiPackStore.ensureTileLoaded(g.tileId, onPending);
    }
  }
}

export function makeEmojiPaintCallback(glyphs: DrawnEmojiGlyph[] | null): EmojiPaintCallback | undefined {
  if (glyphs === null || glyphs.length === 0) { return undefined; }
  return (canvas: drawing.Canvas, x: number, y: number, onPending?: () => void): void => {
    paintEmojiGlyphs(canvas, x, y, glyphs, onPending);
  };
}
