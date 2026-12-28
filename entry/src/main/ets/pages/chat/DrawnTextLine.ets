import { drawnWeightMedium, drawnWeightNormal, systemFontWeightScale } from '../../util/systemFontWeight';
import { drawnFirstStrongRtl } from '../../util/drawnTextDirection';
import { ColorMetrics } from '@kit.ArkUI';
import { common2D, text } from '@kit.ArkGraphics2D';
import {
  DrawnEmojiGlyph, EmojiPaintCallback, PendingEmojiSlot, addEmojiSegmentedText, emojiBoxSizePx,
  emojiPackEnvKey, makeEmojiPaintCallback, resolveEmojiGlyphs
} from './DrawnEmojiText';

export function drawnColor(color: ResourceColor): common2D.Color {
  const resolved = ColorMetrics.resourceColor(color);
  return { alpha: resolved.alpha, red: resolved.red, green: resolved.green, blue: resolved.blue };
}

function colorsEqual(a: common2D.Color, b: common2D.Color): boolean {
  return a.alpha === b.alpha && a.red === b.red && a.green === b.green && a.blue === b.blue;
}

export class DrawnTextLine {
  paragraph: text.Paragraph;
  widthPx: number;
  heightPx: number;
  paintEmoji?: EmojiPaintCallback;
  private color: common2D.Color;

  constructor(paragraph: text.Paragraph, widthPx: number, color: common2D.Color, paintEmoji?: EmojiPaintCallback) {
    this.paragraph = paragraph;
    this.widthPx = widthPx;
    this.heightPx = paragraph.getHeight();
    this.color = color;
    this.paintEmoji = paintEmoji;
  }

  recolor(color: common2D.Color): void {
    if (!colorsEqual(this.color, color)) {
      this.paragraph.updateColor(color);
      this.color = color;
    }
  }
}

// One native paragraph per label slot, owned by one bubble. Paint-only changes
// update its color; asynchronous role/reply edits never invalidate body text.
export class DrawnTextLineCache {
  private current: DrawnTextLine | null = null;
  private content: string = '';
  private environment: string = '';
  private maxPx: number = 0;
  private fontPx: number = 0;
  private linePx: number = 0;
  private medium: boolean = false;
  private weightScale: number = 0;
  private emojiEnv: string = '';

  prepare(content: string, maxPx: number, fontPx: number, color: common2D.Color,
    environment: string, medium: boolean = false, linePx: number = 0): DrawnTextLine {
    const curEmojiEnv: string = emojiPackEnvKey();
    if (this.current !== null && this.content === content && this.environment === environment &&
      this.maxPx === maxPx && this.fontPx === fontPx && this.medium === medium && this.linePx === linePx &&
      this.weightScale === systemFontWeightScale() && this.emojiEnv === curEmojiEnv) {
      this.current.recolor(color);
      return this.current;
    }
    if (!(maxPx > 0) || !(fontPx > 0)) { throw new Error('invalid drawn label width/font'); }
    const style: text.TextStyle = {
      fontSize: fontPx, color: color, fontWeight: medium ? drawnWeightMedium() : drawnWeightNormal(),
      ellipsis: '\u2026'
    };
    if (linePx > 0) {
      style.heightOnly = true;
      style.heightScale = linePx / fontPx;
      style.halfLeading = true;
    }
    const paragraphBuilder = new text.ParagraphBuilder({ textStyle: style, maxLines: 1,
      textDirection: drawnFirstStrongRtl(content) ? text.TextDirection.RTL : text.TextDirection.LTR, align: text.TextAlign.LEFT }, text.FontCollection.getGlobalInstance());
    const emojiPx: number = emojiBoxSizePx(fontPx, linePx, maxPx);
    const emojiSlots: PendingEmojiSlot[] | null = addEmojiSegmentedText(paragraphBuilder, content, emojiPx, color, false);
    const paragraph = paragraphBuilder.build();
    paragraph.layoutSync(maxPx);
    // Only visible laid-out glyphs determine width; hidden lines after a newline
    // must not widen a one-line reply/name.
    const width: number = Math.min(maxPx, Math.ceil(paragraph.getLongestLine()));
    if (!Number.isFinite(width) || !Number.isFinite(paragraph.getHeight())) {
      throw new Error('invalid drawn label metrics');
    }
    const emojiGlyphs: DrawnEmojiGlyph[] | null = resolveEmojiGlyphs(paragraph, emojiSlots, fontPx, paragraph.getHeight(), 0);
    const result = new DrawnTextLine(paragraph, width, color, makeEmojiPaintCallback(emojiGlyphs));
    this.current = result;
    this.content = content; this.environment = environment; this.maxPx = maxPx;
    this.fontPx = fontPx; this.medium = medium; this.linePx = linePx;
    this.weightScale = systemFontWeightScale(); this.emojiEnv = curEmojiEnv;
    return result;
  }
}
