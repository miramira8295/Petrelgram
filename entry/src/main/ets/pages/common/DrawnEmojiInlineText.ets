import { ColorMetrics, DrawContext, UIContext } from '@kit.ArkUI';
import { common2D, text } from '@kit.ArkGraphics2D';
import { drawnFirstStrongRtl } from '../../util/drawnTextDirection';
import { drawnWeightMedium, drawnWeightNormal, systemFontWeightScale } from '../../util/systemFontWeight';
import { COLOR_TEXT_PRIMARY } from '../../util/theme';
import {
  DrawnEmojiGlyph, PendingEmojiSlot, addEmojiSegmentedText, emojiBoxSizePx,
  emojiPackEnvKey, paintEmojiGlyphs, resolveEmojiGlyphs
} from '../chat/DrawnEmojiText';

function toCommonColor(color: ResourceColor): common2D.Color {
  const c: ColorMetrics = ColorMetrics.resourceColor(color);
  return { alpha: c.alpha, red: c.red, green: c.green, blue: c.blue };
}

class DrawnEmojiInlinePainter extends DrawModifier {
  private paragraph: text.Paragraph | null = null;
  private glyphs: DrawnEmojiGlyph[] | null = null;
  private alive: boolean = true;
  private repaint = (): void => {
    if (this.alive) {
      this.invalidate();
    }
  };

  setPlan(paragraph: text.Paragraph | null, glyphs: DrawnEmojiGlyph[] | null): DrawnEmojiInlinePainter {
    this.alive = true;
    this.paragraph = paragraph;
    this.glyphs = glyphs;
    this.invalidate();
    return this;
  }

  dispose(): void {
    this.alive = false;
    this.paragraph = null;
    this.glyphs = null;
  }

  drawBehind(context: DrawContext): void {
    const p: text.Paragraph | null = this.paragraph;
    if (p === null) { return; }
    p.paint(context.canvas, 0, 0);
    if (this.glyphs !== null && this.glyphs.length > 0) {
      paintEmojiGlyphs(context.canvas, 0, 0, this.glyphs, this.repaint);
    }
  }
}

interface InlineMeasureResult {
  paragraph: text.Paragraph;
  glyphs: DrawnEmojiGlyph[] | null;
  widthVp: number;
  heightVp: number;
}

// Lightweight inline text + TG sprite emoji renderer for 1..2 line labels
// (ChatRow titles, ChatRow previews, Appearance preview bubbles).
// Only mounted when Apple emoji pack is active and text actually contains emoji.
@Component
export struct DrawnEmojiInlineText {
  @Prop @Watch('onPropsChanged') content: string = '';
  @Prop @Watch('onPropsChanged') prefix: string = '';
  @Prop @Watch('onPropsChanged') prefixColor: ResourceColor = Color.Transparent;
  @Prop @Watch('onPropsChanged') prefixMedium: boolean = false;
  @Prop @Watch('onPropsChanged') fontSize: number = 14;
  @Prop @Watch('onPropsChanged') fontColor: ResourceColor = COLOR_TEXT_PRIMARY;
  @Prop @Watch('onPropsChanged') fontMedium: boolean = false;
  @Prop @Watch('onPropsChanged') maxLines: number = 1;
  @Prop @Watch('onPropsChanged') lineHeightVp: number = 0;
  @Prop @Watch('onPropsChanged') shrinkToFit: boolean = false;
  @Prop @Watch('onPropsChanged') packEpoch: number = 0;
  @Prop @Watch('onPropsChanged') appearanceEpoch: number = 0;

  @State private layoutWidthVp: number = 0;
  @State private measuredHeightVp: number = 20;
  @State private naturalWidthVp: number = 0;

  private painter: DrawnEmojiInlinePainter = new DrawnEmojiInlinePainter();
  private lastKey: string = '';

  aboutToAppear(): void {
    this.measuredHeightVp = this.fallbackLineHeightVp();
    this.rebuild();
  }

  aboutToDisappear(): void {
    this.painter.dispose();
  }

  private onPropsChanged(): void {
    this.rebuild();
  }

  private fallbackLineHeightVp(): number {
    return this.lineHeightVp > 0 ? this.lineHeightVp : Math.ceil(this.fontSize * 1.32);
  }

  private buildParagraphForWidth(maxWidthVp: number): InlineMeasureResult | null {
    if (!(maxWidthVp > 0)) { return null; }
    const ui: UIContext = this.getUIContext();
    const density: number = ui.vp2px(1);
    const fontPx: number = ui.fp2px(this.fontSize);
    const maxPx: number = Math.max(1, maxWidthVp * density);
    const linePx: number = this.lineHeightVp > 0 ? this.lineHeightVp * density : fontPx * 1.32;
    const baseColor: common2D.Color = toCommonColor(this.fontColor);
    const emojiPx: number = emojiBoxSizePx(fontPx, linePx, maxPx);
    const fullForDir: string = this.prefix !== '' ? `${this.prefix}${this.content}` : this.content;

    const baseStyle: text.TextStyle = {
      fontSize: fontPx,
      color: baseColor,
      fontWeight: this.fontMedium ? drawnWeightMedium() : drawnWeightNormal(),
      ellipsis: '\u2026',
      heightOnly: true,
      heightScale: linePx / fontPx,
      halfLeading: true
    };
    const builder: text.ParagraphBuilder = new text.ParagraphBuilder({
      textStyle: baseStyle,
      maxLines: this.maxLines,
      wordBreak: text.WordBreak.BREAK_WORD,
      textDirection: drawnFirstStrongRtl(fullForDir) ? text.TextDirection.RTL : text.TextDirection.LTR,
      align: text.TextAlign.LEFT
    }, text.FontCollection.getGlobalInstance());

    const slots: PendingEmojiSlot[] = [];
    if (this.prefix !== '') {
      const pColor: common2D.Color = toCommonColor(this.prefixColor);
      builder.pushStyle({
        fontSize: fontPx,
        color: pColor,
        fontWeight: this.prefixMedium ? drawnWeightMedium() : drawnWeightNormal(),
        ellipsis: '\u2026',
        heightOnly: true,
        heightScale: linePx / fontPx,
        halfLeading: true
      });
      const prefixSlots: PendingEmojiSlot[] | null = addEmojiSegmentedText(builder, this.prefix, emojiPx, pColor, false);
      if (prefixSlots !== null) {
        for (let i: number = 0; i < prefixSlots.length; i++) { slots.push(prefixSlots[i]); }
      }
      builder.popStyle();
    }

    const bodySlots: PendingEmojiSlot[] | null = addEmojiSegmentedText(builder, this.content, emojiPx, baseColor, false);
    if (bodySlots !== null) {
      for (let i: number = 0; i < bodySlots.length; i++) { slots.push(bodySlots[i]); }
    }

    const paragraph: text.Paragraph = builder.build();
    paragraph.layoutSync(maxPx);
    const heightPx: number = paragraph.getHeight();
    const widthPx: number = Math.min(maxPx, Math.ceil(paragraph.getLongestLine()));
    const glyphs: DrawnEmojiGlyph[] | null = resolveEmojiGlyphs(paragraph, slots, fontPx, heightPx, 0);
    return {
      paragraph,
      glyphs,
      widthVp: Math.max(1, Math.ceil(widthPx / density)),
      heightVp: Math.max(this.fallbackLineHeightVp(), Math.ceil(heightPx / density))
    };
  }

  private rebuild(): void {
    try {
      const env: string = `${emojiPackEnvKey()}:${this.packEpoch}:${this.appearanceEpoch}:${systemFontWeightScale()}`;
      if (this.shrinkToFit) {
        const natural: InlineMeasureResult | null = this.buildParagraphForWidth(1200);
        if (natural !== null) {
          this.naturalWidthVp = natural.widthVp;
          if (this.layoutWidthVp <= 0 || this.layoutWidthVp >= natural.widthVp - 0.5) {
            this.measuredHeightVp = natural.heightVp;
            this.lastKey = `${env}:nat:${natural.widthVp}:${this.prefix}:${this.content}:${this.fontSize}:${this.maxLines}`;
            this.painter.setPlan(natural.paragraph, natural.glyphs);
            return;
          }
        }
      }
      const targetW: number = this.layoutWidthVp > 0 ? this.layoutWidthVp : (this.shrinkToFit ? this.naturalWidthVp : 240);
      const key: string = `${env}:${Math.round(targetW * 2)}:${this.prefix}:${this.content}:${this.fontSize}:${this.fontMedium}:${this.prefixMedium}:${this.maxLines}:${this.lineHeightVp}`;
      if (this.lastKey === key) { return; }
      const res: InlineMeasureResult | null = this.buildParagraphForWidth(targetW);
      if (res === null) { return; }
      this.lastKey = key;
      this.measuredHeightVp = res.heightVp;
      this.painter.setPlan(res.paragraph, res.glyphs);
    } catch (_e) {
      // Keep previous paint if UIContext is not yet attached.
    }
  }

  build() {
    Row()
      .width(this.shrinkToFit && this.naturalWidthVp > 0 ? this.naturalWidthVp : '100%')
      .constraintSize({ maxWidth: '100%' })
      .height(this.measuredHeightVp)
      .drawModifier(this.painter)
      .onSizeChange((_old: SizeOptions, next: SizeOptions): void => {
        if (typeof next.width === 'number' && next.width > 0 && Math.abs(next.width - this.layoutWidthVp) > 0.5) {
          this.layoutWidthVp = next.width;
          this.lastKey = '';
          this.rebuild();
        }
      });
  }
}
