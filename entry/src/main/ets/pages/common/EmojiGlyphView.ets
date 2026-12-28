import { DrawContext, UIContext } from '@kit.ArkUI';
import { common2D, drawing, text } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { EMOJI_PACK_EPOCH } from '../../store/AppSettings';
import { emojiPackStore } from '../../services/EmojiPackStore';
import { EmojiTileCoord } from '../../util/emojiSpriteIndex';

let glyphSampling: drawing.SamplingOptions | null = null;

class EmojiGlyphPainter extends DrawModifier {
  private emoji: string = '';
  private glyphSizeVp: number = 28;
  private boxSizeVp: number = 28;
  private density: number = 1;
  private packEpoch: number = -1;
  private coord: EmojiTileCoord | null = null;
  private src: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
  private dst: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
  private fallback: text.Paragraph | null = null;
  private fallbackY: number = 0;
  private alive: boolean = true;
  private repaint = (): void => {
    if (this.alive) {
      this.invalidate();
    }
  };

  dispose(): void {
    this.alive = false;
    this.coord = null;
    this.fallback = null;
  }

  bind(
    ui: UIContext,
    emoji: string,
    glyphSizeVp: number,
    boxSizeVp: number,
    packEpoch: number
  ): EmojiGlyphPainter {
    this.alive = true;
    const density: number = ui.vp2px(1);
    if (this.emoji === emoji && this.glyphSizeVp === glyphSizeVp &&
      this.boxSizeVp === boxSizeVp && this.density === density && this.packEpoch === packEpoch) {
      return this;
    }
    this.emoji = emoji;
    this.glyphSizeVp = glyphSizeVp;
    this.boxSizeVp = boxSizeVp;
    this.density = density;
    this.packEpoch = packEpoch;
    this.coord = emojiPackStore.lookupCoord(emoji);
    this.fallback = null;
    if (this.coord !== null) {
      this.src = {
        left: this.coord.srcLeft,
        top: this.coord.srcTop,
        right: this.coord.srcRight,
        bottom: this.coord.srcBottom
      };
      const boxPx: number = boxSizeVp * density;
      const glyphPx: number = glyphSizeVp * density;
      const left: number = (boxPx - glyphPx) / 2;
      const top: number = (boxPx - glyphPx) / 2;
      this.dst = { left, top, right: left + glyphPx, bottom: top + glyphPx };
    }
    this.invalidate();
    return this;
  }

  private ensureFallback(): text.Paragraph {
    if (this.fallback !== null) { return this.fallback; }
    const boxPx: number = this.boxSizeVp * this.density;
    const fontPx: number = this.glyphSizeVp * this.density;
    const builder: text.ParagraphBuilder = new text.ParagraphBuilder({
      textStyle: {
        fontSize: fontPx,
        color: { alpha: 255, red: 0, green: 0, blue: 0 }
      },
      maxLines: 1,
      align: text.TextAlign.CENTER,
      textDirection: text.TextDirection.LTR
    }, text.FontCollection.getGlobalInstance());
    builder.addText(this.emoji);
    const p: text.Paragraph = builder.build();
    p.layoutSync(Math.max(boxPx, fontPx * 1.4));
    this.fallback = p;
    this.fallbackY = (boxPx - p.getHeight()) / 2;
    return p;
  }

  drawBehind(context: DrawContext): void {
    const coord: EmojiTileCoord | null = this.coord;
    if (coord === null) { return; }
    const pm: image.PixelMap | null = emojiPackStore.getTileSync(coord.tileId);
    if (pm !== null) {
      if (glyphSampling === null) {
        glyphSampling = new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR);
      }
      context.canvas.drawImageRectWithSrc(
        pm,
        this.src,
        this.dst,
        glyphSampling,
        drawing.SrcRectConstraint.STRICT
      );
    } else {
      const fb: text.Paragraph = this.ensureFallback();
      fb.paint(context.canvas, 0, this.fallbackY);
      emojiPackStore.ensureTileLoaded(coord.tileId, this.repaint);
    }
  }
}

@Component
export struct EmojiGlyphView {
  @Prop emoji: string = '';
  @Prop glyphSize: number = 28;
  @Prop boxSize: number = 0;
  @Prop forceSystem: boolean = false;
  @StorageProp(EMOJI_PACK_EPOCH) private packEpoch: number = 0;
  private painter: EmojiGlyphPainter = new EmojiGlyphPainter();

  aboutToDisappear(): void {
    this.painter.dispose();
  }

  private resolvedBox(): number {
    return this.boxSize > 0 ? this.boxSize : this.glyphSize;
  }

  private useSprite(): boolean {
    if (this.forceSystem || this.packEpoch < 0) { return false; }
    return emojiPackStore.isActive() && emojiPackStore.lookupCoord(this.emoji) !== null;
  }

  build() {
    if (this.useSprite()) {
      Row()
        .width(this.resolvedBox())
        .height(this.resolvedBox())
        .drawModifier(
          this.painter.bind(
            this.getUIContext(),
            this.emoji,
            this.glyphSize,
            this.resolvedBox(),
            this.packEpoch
          )
        );
    } else {
      Text(this.emoji)
        .fontSize(this.glyphSize)
        .textAlign(TextAlign.Center)
        .width(this.resolvedBox())
        .height(this.resolvedBox());
    }
  }
}
