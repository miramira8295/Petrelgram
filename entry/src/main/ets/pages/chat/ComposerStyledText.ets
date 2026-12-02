import { LengthMetrics } from '@kit.ArkUI';
import { TdObject } from '../../tdkit/TdTypes';
import { composerInlineRuns } from '../../util/richText';
import { COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

// The TDLib entities remain the editable document's source of truth. The
// native spans carry appearance only, so a mention ID or custom emoji is
// never reconstructed from the character, color or URL seen on screen.
export function composerStyledText(text: string, entities: TdObject[], accent: ResourceColor,
  hideSpoilers: boolean = false): StyledString {
  const styles: StyleOptions[] = [];
  // Apply block backgrounds before inline runs so inline code/spoiler pills
  // inside a BlockQuote stay visible instead of being overwritten.
  for (const entity of entities) {
    const type = (entity['type'] as TdObject)['@type'] as string;
    const isQuote = type === 'textEntityTypeBlockQuote' || type === 'textEntityTypeExpandableBlockQuote';
    const isPre = type === 'textEntityTypePre' || type === 'textEntityTypePreCode';
    if (!isQuote && !isPre) { continue; }
    const start = entity['offset'] as number, length = entity['length'] as number;
    styles.push({ start, length, styledKey: StyledStringKey.BACKGROUND_COLOR,
      styledValue: new BackgroundColorStyle({ color: isQuote ? '#162478D0' : '#22828B97' }) });
  }
  for (const run of composerInlineRuns(text, entities)) {
    const start = run.offset, length = run.text.length;
    const color: ResourceColor = run.spoiler && hideSpoilers ? COLOR_TEXT_SECONDARY :
      (run.link ? accent : COLOR_TEXT_PRIMARY);
    const font: TextStyleInterface = {
      fontColor: color, fontSize: LengthMetrics.fp(16),
      fontWeight: run.bold ? FontWeight.Bold : FontWeight.Normal,
      fontStyle: run.italic ? FontStyle.Italic : FontStyle.Normal
    };
    if (run.code) { font.fontFamily = 'monospace'; }
    styles.push({ start, length, styledKey: StyledStringKey.FONT, styledValue: new TextStyle(font) });
    if (run.underline || run.strike || run.link) {
      const decoration = run.strike ? TextDecorationType.LineThrough : TextDecorationType.Underline;
      styles.push({ start, length, styledKey: StyledStringKey.DECORATION,
        styledValue: new DecorationStyle({ type: decoration, color }) });
    }
    if (run.code || run.spoiler) {
      styles.push({ start, length, styledKey: StyledStringKey.BACKGROUND_COLOR,
        styledValue: new BackgroundColorStyle({ color: run.spoiler && hideSpoilers ? COLOR_TEXT_SECONDARY : '#35828B97' }) });
    }
  }
  for (const entity of entities) {
    const type = (entity['type'] as TdObject)['@type'] as string;
    if (type !== 'textEntityTypePre' && type !== 'textEntityTypePreCode') { continue; }
    const start = entity['offset'] as number, length = entity['length'] as number;
    styles.push({ start, length, styledKey: StyledStringKey.FONT,
      styledValue: new TextStyle({ fontFamily: 'monospace', fontSize: LengthMetrics.fp(16), fontColor: COLOR_TEXT_PRIMARY }) });
  }
  return new StyledString(text, styles);
}
