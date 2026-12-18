import { SearchSegment, searchSegments } from '../../util/searchPresentation';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

@Component
export struct SearchHitText {
  @Prop text: string = '';
  @Prop query: string = '';
  @Prop textSize: number = 14;
  @Prop lines: number = 2;
  @Prop color: ResourceColor = COLOR_TEXT_PRIMARY;
  @Prop highlightBg: boolean = false;
  @Prop baseWeight: FontWeight = FontWeight.Normal;
  @Prop lineHeightVp: number = 0;

  @Builder
  hitSpans() {
    ForEach(searchSegments(this.text, this.query), (part: SearchSegment) => {
      Span(part.text)
        .fontColor(part.hit ? COLOR_PRIMARY : this.color)
        .fontWeight(part.hit ? FontWeight.Bold : this.baseWeight)
        .textBackgroundStyle({
          color: part.hit && this.highlightBg ? $r('app.color.search_hit_bg') : Color.Transparent,
          radius: part.hit && this.highlightBg ? 4 : 0
        });
    }, (part: SearchSegment, index: number): string => `${index}:${part.hit}:${part.text}`);
  }

  build() {
    if (this.lineHeightVp > 0) {
      Text() {
        this.hitSpans();
      }
      .fontSize(this.textSize)
      .lineHeight(this.lineHeightVp)
      .maxLines(this.lines)
      .textOverflow({ overflow: TextOverflow.Ellipsis });
    } else {
      Text() {
        this.hitSpans();
      }
      .fontSize(this.textSize)
      .maxLines(this.lines)
      .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
  }
}
