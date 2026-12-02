import { TdObject } from '../tdkit/TdTypes';
import { checkedComposeFormattedText, composeFormattedText, isSplitSurrogate, remapComposerEdit } from './composeMarkdown';

export { remapComposerEdit } from './composeMarkdown';

const INLINE_STYLES: string[] = ['textEntityTypeBold', 'textEntityTypeItalic', 'textEntityTypeUnderline',
  'textEntityTypeStrikethrough', 'textEntityTypeSpoiler'];
const CODE = 'textEntityTypeCode';
const LINK = 'textEntityTypeTextUrl';
const PRE = 'textEntityTypePre';
const QUOTE = 'textEntityTypeBlockQuote';

export const MD_HEADING = 'mdHeading';
export const MD_LIST = 'mdList';
export const MD_ORDERED_LIST = 'mdOrderedList';
export const MD_TASK = 'mdTask';
export const MD_DIVIDER = 'mdDivider';
export const MD_TABLE = 'mdTable';

export const FMT_BOLD: number = 1 << 0;
export const FMT_ITALIC: number = 1 << 1;
export const FMT_UNDERLINE: number = 1 << 2;
export const FMT_STRIKE: number = 1 << 3;
export const FMT_SPOILER: number = 1 << 4;
export const FMT_CODE: number = 1 << 5;
export const FMT_LINK: number = 1 << 6;
export const FMT_QUOTE: number = 1 << 7;
export const FMT_CODE_BLOCK: number = 1 << 8;
export const FMT_HEADING: number = 1 << 9;
export const FMT_LIST: number = 1 << 10;
export const FMT_TASK: number = 1 << 11;
export const FMT_ORDERED_LIST: number = 1 << 12;

const LINK_PATTERN: RegExp = /^(?:(?:https?|tg):\/\/[^\s/?#]+\S*|(?:mailto|tel):\S+)$/i;

export function formatBitOf(kind: string): number {
  switch (kind) {
    case 'textEntityTypeBold': return FMT_BOLD;
    case 'textEntityTypeItalic': return FMT_ITALIC;
    case 'textEntityTypeUnderline': return FMT_UNDERLINE;
    case 'textEntityTypeStrikethrough': return FMT_STRIKE;
    case 'textEntityTypeSpoiler': return FMT_SPOILER;
    case CODE: return FMT_CODE;
    case LINK: return FMT_LINK;
    case QUOTE:
    case 'textEntityTypeExpandableBlockQuote': return FMT_QUOTE;
    case PRE:
    case 'textEntityTypePreCode': return FMT_CODE_BLOCK;
    case MD_HEADING: return FMT_HEADING;
    case MD_LIST: return FMT_LIST;
    case MD_ORDERED_LIST: return FMT_ORDERED_LIST;
    case MD_TASK: return FMT_TASK;
    default: return 0;
  }
}

export function normalizeComposerLink(raw: string): string {
  const value = raw.trim();
  if (value === '' || /^(?:https?|tg|mailto|tel):/i.test(value)) { return value; }
  // Preserve explicit unknown schemes (such as javascript:) so validation rejects them.
  const firstDelimiter = value.search(/[/?#]/);
  const head = firstDelimiter >= 0 ? value.substring(0, firstDelimiter) : value;
  if (head.indexOf(':') >= 0 || /\s/.test(value)) { return value; }
  if (/^[^\s.@][^\s]*\.[^\s.@]+$/.test(head)) { return `https://${value}`; }
  return value;
}

export function isValidComposerLink(url: string): boolean {
  return LINK_PATTERN.test(url);
}

interface FormatRange { start: number; end: number; }

function kindOf(entity: TdObject): string { return (entity['type'] as TdObject)['@type'] as string; }
function startOf(entity: TdObject): number { return entity['offset'] as number; }
function endOf(entity: TdObject): number { return startOf(entity) + (entity['length'] as number); }
function preKind(kind: string): boolean {
  return kind === PRE || kind === 'textEntityTypePreCode';
}
function codeKind(kind: string): boolean {
  return kind === CODE || preKind(kind);
}
function quoteKind(kind: string): boolean {
  return kind === QUOTE || kind === 'textEntityTypeExpandableBlockQuote';
}
function entityAt(start: number, end: number, type: TdObject): TdObject {
  return { '@type': 'textEntity', 'offset': start, 'length': end - start, 'type': type };
}
function sortedRanges(entities: TdObject[]): FormatRange[] {
  const sorted = entities.slice().sort((a, b): number => startOf(a) - startOf(b));
  const result: FormatRange[] = [];
  for (const entity of sorted) {
    const start = startOf(entity), end = endOf(entity), last = result[result.length - 1];
    if (last !== undefined && last.end >= start) { last.end = Math.max(last.end, end); }
    else { result.push({ start, end }); }
  }
  return result;
}
function insideRange(ranges: FormatRange[], offset: number): number {
  let lo = 0, hi = ranges.length;
  while (lo < hi) {
    const mid = Math.floor((lo + hi) / 2);
    if (ranges[mid].end <= offset) { lo = mid + 1; } else { hi = mid; }
  }
  return lo < ranges.length && ranges[lo].start < offset ? lo : -1;
}
function withoutCode(ranges: FormatRange[], codes: FormatRange[]): FormatRange[] {
  const result: FormatRange[] = [];
  let i = 0;
  for (const range of ranges) {
    let start = range.start;
    while (i < codes.length && codes[i].end <= start) { i++; }
    for (let j = i; j < codes.length && codes[j].start < range.end; j++) {
      if (start < codes[j].start) { result.push({ start, end: codes[j].start }); }
      start = Math.max(start, codes[j].end);
    }
    if (start < range.end) { result.push({ start, end: range.end }); }
  }
  return result;
}

// TDLib accepts nested entity intervals but rejects crossing ones. Add styles
// one kind at a time. Split just the crossing edge of each style; never split
// the identity of a named mention, custom emoji, explicit link or blockquote.
function normalizeStyles(entities: TdObject[]): TdObject[] {
  const out = entities.filter(entity => INLINE_STYLES.indexOf(kindOf(entity)) < 0);
  const codes = sortedRanges(out.filter(entity => codeKind(kindOf(entity))));
  for (const kind of INLINE_STYLES) {
    const ranges = withoutCode(sortedRanges(entities.filter(entity => kindOf(entity) === kind)), codes);
    if (ranges.length === 0) { continue; }
    const cuts: number[][] = ranges.map((): number[] => []);
    for (const fixed of out) {
      const start = startOf(fixed), end = endOf(fixed);
      const a = insideRange(ranges, start), b = insideRange(ranges, end);
      if (a >= 0 && ranges[a].end < end) { cuts[a].push(start); }
      if (b >= 0 && ranges[b].start > start) { cuts[b].push(end); }
    }
    const type: TdObject = { '@type': kind };
    ranges.forEach((range: FormatRange, i: number): void => {
      let start = range.start;
      for (const edge of cuts[i].sort((a, b): number => a - b)) {
        if (edge > start) { out.push(entityAt(start, edge, type)); start = edge; }
      }
      out.push(entityAt(start, range.end, type));
    });
  }
  return out.sort((a, b): number => startOf(a) - startOf(b) || endOf(b) - endOf(a));
}

// Empty kind clears selected formatting. TextUrl with an empty URL removes
// the link; a supplied URL sets/replaces it. Semantic entities are preserved.
export function toggleComposerFormat(text: string, entities: TdObject[], start: number, end: number,
  kind: string, url: string = ''): TdObject[] {
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 0 || start >= end ||
    end > text.length || isSplitSurrogate(text, start) || isSplitSurrogate(text, end)) { return entities; }
  if (kind !== '' && kind !== CODE && kind !== LINK && kind !== PRE && kind !== QUOTE &&
    INLINE_STYLES.indexOf(kind) < 0) {
    throw new Error('Unsupported format');
  }
  checkedComposeFormattedText(composeFormattedText(text, entities));
  const same = sortedRanges(entities.filter((entity: TdObject): boolean => {
    const original = kindOf(entity);
    if (kind === QUOTE) { return quoteKind(original); }
    if (kind === PRE) { return preKind(original); }
    return original === kind;
  }));
  const apply = kind === LINK ? url !== '' : kind !== '' && !same.some(range => range.start <= start && range.end >= end);
  if (kind === LINK && apply && !isValidComposerLink(url)) {
    throw new Error('Invalid link');
  }
  const result: TdObject[] = [];
  for (const entity of entities) {
    const a = startOf(entity), b = endOf(entity), original = kindOf(entity);
    if (a >= end || b <= start) { result.push(entity); continue; }
    const style = INLINE_STYLES.indexOf(original) >= 0;
    if (apply && (kind === CODE || kind === LINK) && original !== kind && !style) {
      if (!quoteKind(original) || a > start || b < end) { throw new Error('Overlapping text entity'); }
    }
    if (apply && kind === PRE && !preKind(original) && !style) {
      throw new Error('Overlapping text entity');
    }
    if (apply && kind === QUOTE && !quoteKind(original) && !style) {
      if (preKind(original) || a < start || b > end) { throw new Error('Overlapping text entity'); }
    }
    const remove = kind === original || (kind === QUOTE && quoteKind(original)) ||
      (kind === PRE && preKind(original)) || (kind === '' && (style || codeKind(original) || original === LINK));
    if (remove) {
      const type = entity['type'] as TdObject;
      if (a < start) { result.push(entityAt(a, start, type)); }
      if (b > end) { result.push(entityAt(end, b, type)); }
    } else if (!(kind === '' && quoteKind(original) && a >= start && b <= end)) {
      result.push(entity);
    }
  }
  if (apply) {
    const type: TdObject = { '@type': kind };
    if (kind === LINK) { type['url'] = url; }
    result.push(entityAt(start, end, type));
  }
  return normalizeStyles(result);
}

const ALL_FORMAT_KINDS: string[] = [
  'textEntityTypeBold', 'textEntityTypeItalic', 'textEntityTypeUnderline',
  'textEntityTypeStrikethrough', 'textEntityTypeSpoiler', CODE, LINK, QUOTE, PRE
];

export function activeRichFormatMask(entities: TdObject[], start: number, end: number): number {
  if (entities.length === 0 || start < 0 || end < start) { return 0; }
  let mask = 0;
  for (const kind of ALL_FORMAT_KINDS) {
    const matching = entities.filter((entity: TdObject): boolean => {
      const original = kindOf(entity);
      if (kind === QUOTE) { return quoteKind(original); }
      if (kind === PRE) { return preKind(original); }
      return original === kind;
    });
    if (matching.length === 0) { continue; }
    const ranges = sortedRanges(matching);
    const active = start < end
      ? ranges.some((range: FormatRange): boolean => range.start <= start && range.end >= end)
      : ranges.some((range: FormatRange): boolean => range.start <= start && range.end > start);
    if (active) { mask |= formatBitOf(kind); }
  }
  return mask;
}

interface InlineWrapSpan {
  openStart: number;
  openEnd: number;
  closeStart: number;
  closeEnd: number;
}

interface CodeFenceSpan {
  openStart: number;
  openLineEnd: number;
  closeLineStart: number;
  closeEnd: number;
}

export interface MarkdownLinkMatch {
  fullStart: number;
  fullEnd: number;
  labelStart: number;
  labelEnd: number;
  label: string;
  url: string;
}

function isEscapedAt(text: string, pos: number): boolean {
  let slashes = 0;
  for (let i = pos - 1; i >= 0 && text.charAt(i) === '\\'; i--) { slashes++; }
  return (slashes & 1) === 1;
}

function matchesMarkerAt(text: string, pos: number, marker: string): boolean {
  if (pos < 0 || pos + marker.length > text.length || isEscapedAt(text, pos)) { return false; }
  if (text.slice(pos, pos + marker.length) !== marker) { return false; }
  if (marker === '*') {
    const prevStar = pos > 0 && text.charAt(pos - 1) === '*';
    const nextStar = pos + 1 < text.length && text.charAt(pos + 1) === '*';
    if (prevStar || nextStar) {
      // Allow single-star matching on triple-star (***bold+italic***) outer/inner edges,
      // but never treat a plain **bold** delimiter as *italic*.
      let runStart = pos;
      while (runStart > 0 && text.charAt(runStart - 1) === '*') { runStart--; }
      let runEnd = pos + 1;
      while (runEnd < text.length && text.charAt(runEnd) === '*') { runEnd++; }
      return (runEnd - runStart) === 3;
    }
  }
  return true;
}

function findEnclosingInlineWrap(text: string, a: number, b: number, marker: string): InlineWrapSpan | null {
  const len = marker.length;
  if (len === 0 || a < 0 || b < a || b > text.length) { return null; }
  if (a >= len && b + len <= text.length &&
    matchesMarkerAt(text, a - len, marker) && matchesMarkerAt(text, b, marker)) {
    return { openStart: a - len, openEnd: a, closeStart: b, closeEnd: b + len };
  }
  if (b - a >= len * 2 &&
    matchesMarkerAt(text, a, marker) && matchesMarkerAt(text, b - len, marker)) {
    return { openStart: a, openEnd: a + len, closeStart: b - len, closeEnd: b };
  }
  if (a !== b) { return null; }
  const lineStart = a > 0 ? text.lastIndexOf('\n', a - 1) + 1 : 0;
  const nextBreak = text.indexOf('\n', lineStart);
  const lineEnd = nextBreak >= 0 ? nextBreak : text.length;
  const positions: number[] = [];
  let i = lineStart;
  while (i <= lineEnd - len) {
    if (text.charAt(i) === '\\') { i += 2; continue; }
    if (marker === '*') {
      if (text.charAt(i) === '*') {
        let runEnd = i;
        while (runEnd < lineEnd && text.charAt(runEnd) === '*') { runEnd++; }
        const runLen = runEnd - i;
        if (runLen === 1) {
          positions.push(i);
        } else if (runLen === 3) {
          positions.push(positions.length % 2 === 0 ? i + 2 : i);
        }
        i = runEnd;
        continue;
      }
      i++;
      continue;
    }
    if (text.slice(i, i + len) === marker) {
      positions.push(i);
      i += len;
      continue;
    }
    i++;
  }
  for (let p = 0; p + 1 < positions.length; p += 2) {
    const openStart = positions[p];
    const openEnd = openStart + len;
    const closeStart = positions[p + 1];
    const closeEnd = closeStart + len;
    if (a >= openEnd && a <= closeStart) {
      return { openStart, openEnd, closeStart, closeEnd };
    }
  }
  return null;
}

export function findMarkdownLinkAt(text: string, start: number, end: number): MarkdownLinkMatch | null {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  if (text.slice(a, b).indexOf('\n') >= 0) { return null; }
  const lineStart = a > 0 ? text.lastIndexOf('\n', a - 1) + 1 : 0;
  const nextBreak = text.indexOf('\n', lineStart);
  const lineEnd = nextBreak >= 0 ? nextBreak : text.length;
  let i = lineStart;
  while (i < lineEnd) {
    if (text.charAt(i) === '\\') { i += 2; continue; }
    if (text.charAt(i) === '!' && i + 1 < lineEnd && text.charAt(i + 1) === '[') { i += 2; continue; }
    if (text.charAt(i) !== '[') { i++; continue; }
    let closeBracket = -1;
    for (let j = i + 1; j < lineEnd; j++) {
      if (text.charAt(j) === '\\') { j++; continue; }
      if (text.charAt(j) === '[') { break; }
      if (text.charAt(j) === ']') { closeBracket = j; break; }
    }
    if (closeBracket < 0 || closeBracket + 1 >= lineEnd || text.charAt(closeBracket + 1) !== '(') {
      i++;
      continue;
    }
    let closeParen = -1;
    let depth = 0;
    for (let j = closeBracket + 2; j < lineEnd; j++) {
      const ch = text.charAt(j);
      if (ch === '\\') { j++; continue; }
      if (ch === '(') { depth++; continue; }
      if (ch === ')') {
        if (depth === 0) { closeParen = j; break; }
        depth--;
      }
    }
    if (closeParen < 0) { i++; continue; }
    const fullStart = i;
    const fullEnd = closeParen + 1;
    if (a >= fullStart && b <= fullEnd) {
      const rawUrl = text.slice(closeBracket + 2, closeParen);
      return {
        fullStart,
        fullEnd,
        labelStart: i + 1,
        labelEnd: closeBracket,
        label: text.slice(i + 1, closeBracket),
        url: rawUrl.replace(/\\\)/g, ')')
      };
    }
    i = fullEnd;
  }
  return null;
}

export function defaultMarkdownLinkLabel(url: string): string {
  const cleaned = url.trim().replace(/^(?:https?:\/\/|mailto:|tel:)/i, '').replace(/\/+$/, '');
  if (cleaned === '') { return url.trim(); }
  if (cleaned.length <= 32) { return cleaned; }
  const slash = cleaned.search(/[/?#]/);
  return slash > 0 ? cleaned.slice(0, slash) : cleaned.slice(0, 32);
}

function findEnclosingCodeFence(text: string, start: number, end: number): CodeFenceSpan | null {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  let pos = 0;
  let openStart = -1;
  let openLineEnd = -1;
  while (pos <= text.length) {
    const next = text.indexOf('\n', pos);
    const lineEnd = next >= 0 ? next : text.length;
    const line = text.slice(pos, lineEnd);
    if (openStart < 0) {
      if (/^[ \t]*```/.test(line)) {
        openStart = pos;
        openLineEnd = lineEnd;
      }
    } else if (/^[ \t]*```[ \t]*$/.test(line)) {
      const closeLineStart = pos;
      const closeEnd = lineEnd;
      if (a >= openStart && b <= closeEnd) {
        return { openStart, openLineEnd, closeLineStart, closeEnd };
      }
      openStart = -1;
      openLineEnd = -1;
    }
    if (next < 0) { break; }
    pos = next + 1;
  }
  return null;
}

function matchBlockPrefixLen(line: string, targetPrefix: string): number {
  if (targetPrefix === '## ') {
    const match = line.match(/^#{1,6}[ \t]+/);
    return match !== null ? match[0].length : 0;
  }
  if (targetPrefix === '- [ ] ') {
    const match = line.match(/^[-*+][ \t]+\[[ xX]\][ \t]+/);
    return match !== null ? match[0].length : 0;
  }
  if (targetPrefix === '- ') {
    if (/^[-*+][ \t]+\[[ xX]\][ \t]+/.test(line)) { return 0; }
    const match = line.match(/^[-*+][ \t]+/);
    return match !== null ? match[0].length : 0;
  }
  if (targetPrefix === '1. ') {
    const match = line.match(/^\d+\.[ \t]+/);
    return match !== null ? match[0].length : 0;
  }
  if (targetPrefix === '> ') {
    const match = line.match(/^>[ \t]?/);
    return match !== null ? match[0].length : 0;
  }
  return 0;
}

function anyBlockPrefixLen(line: string): number {
  const candidates: string[] = ['## ', '- [ ] ', '- ', '1. ', '> '];
  for (const prefix of candidates) {
    const len = matchBlockPrefixLen(line, prefix);
    if (len > 0) { return len; }
  }
  return 0;
}

export function activeMarkdownFormatMask(text: string, start: number, end: number, post: boolean): number {
  if (start < 0 || end < start || end > text.length) { return 0; }
  let mask = 0;
  if (findEnclosingInlineWrap(text, start, end, '**') !== null) { mask |= FMT_BOLD; }
  if (findEnclosingInlineWrap(text, start, end, post ? '*' : '__') !== null) { mask |= FMT_ITALIC; }
  if (findEnclosingInlineWrap(text, start, end, '~~') !== null) { mask |= FMT_STRIKE; }
  if (findEnclosingInlineWrap(text, start, end, '||') !== null) { mask |= FMT_SPOILER; }
  if (findEnclosingInlineWrap(text, start, end, '`') !== null) { mask |= FMT_CODE; }
  if (findMarkdownLinkAt(text, start, end) !== null) { mask |= FMT_LINK; }
  if (findEnclosingCodeFence(text, start, end) !== null) { mask |= FMT_CODE_BLOCK; }
  if (post) {
    const lineStart = start > 0 ? text.lastIndexOf('\n', start - 1) + 1 : 0;
    const nextBreak = text.indexOf('\n', lineStart);
    const line = text.slice(lineStart, nextBreak >= 0 ? nextBreak : text.length);
    if (matchBlockPrefixLen(line, '## ') > 0) { mask |= FMT_HEADING; }
    if (matchBlockPrefixLen(line, '- [ ] ') > 0) { mask |= FMT_TASK; }
    else if (matchBlockPrefixLen(line, '- ') > 0) { mask |= FMT_LIST; }
    else if (matchBlockPrefixLen(line, '1. ') > 0) { mask |= FMT_ORDERED_LIST; }
    if (matchBlockPrefixLen(line, '> ') > 0) { mask |= FMT_QUOTE; }
  }
  return mask;
}

export interface MarkdownEditResult {
  text: string;
  entities: TdObject[];
  start: number;
  end: number;
}

export function toggleMarkdownInlineWrap(text: string, entities: TdObject[], start: number, end: number,
  marker: string): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const len = marker.length;
  if (len === 0) { return { text, entities, start: a, end: b }; }
  const wrap = findEnclosingInlineWrap(text, a, b, marker);
  if (wrap !== null) {
    // Collapsed caret resting at the end of non-empty styled text (e.g. **abc|**):
    // jump cleanly past the closing delimiter so typing continues unformatted.
    if (a === b && a === wrap.closeStart && wrap.closeStart > wrap.openEnd) {
      return { text, entities, start: wrap.closeEnd, end: wrap.closeEnd };
    }
    const withEnd = text.slice(0, wrap.closeStart) + text.slice(wrap.closeEnd);
    const withEndEntities = remapComposerEdit(text, entities, wrap.closeStart, wrap.closeEnd, '');
    const result = withEnd.slice(0, wrap.openStart) + withEnd.slice(wrap.openEnd);
    const nextEntities = remapComposerEdit(withEnd, withEndEntities, wrap.openStart, wrap.openEnd, '');
    const mapOffset = (offset: number): number => {
      if (offset <= wrap.openStart) { return offset; }
      if (offset <= wrap.openEnd) { return wrap.openStart; }
      if (offset <= wrap.closeStart) { return offset - len; }
      if (offset <= wrap.closeEnd) { return wrap.closeStart - len; }
      return offset - len * 2;
    };
    return { text: result, entities: nextEntities, start: mapOffset(a), end: mapOffset(b) };
  }
  const withEnd = text.slice(0, b) + marker + text.slice(b);
  const withEndEntities = remapComposerEdit(text, entities, b, b, marker);
  const result = withEnd.slice(0, a) + marker + withEnd.slice(a);
  const nextEntities = remapComposerEdit(withEnd, withEndEntities, a, a, marker);
  const nextStart = a + len;
  return { text: result, entities: nextEntities, start: nextStart, end: nextStart + (b - a) };
}

export function applyMarkdownLink(text: string, entities: TdObject[], start: number, end: number,
  url: string): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const existing = findMarkdownLinkAt(text, a, b);
  if (url === '') {
    if (existing === null) { return { text, entities, start: a, end: b }; }
    const withTail = text.slice(0, existing.labelEnd) + text.slice(existing.fullEnd);
    const withTailEntities = remapComposerEdit(text, entities, existing.labelEnd, existing.fullEnd, '');
    const result = withTail.slice(0, existing.fullStart) + withTail.slice(existing.labelStart);
    const nextEntities = remapComposerEdit(withTail, withTailEntities, existing.fullStart, existing.labelStart, '');
    return {
      text: result,
      entities: nextEntities,
      start: existing.fullStart,
      end: existing.fullStart + existing.label.length
    };
  }
  const escaped = url.replace(/\)/g, '\\)');
  if (existing !== null) {
    const urlStart = existing.labelEnd + 2;
    const urlEnd = existing.fullEnd - 1;
    const result = text.slice(0, urlStart) + escaped + text.slice(urlEnd);
    const nextEntities = remapComposerEdit(text, entities, urlStart, urlEnd, escaped);
    return { text: result, entities: nextEntities, start: existing.labelStart, end: existing.labelEnd };
  }
  const suffix = '](' + escaped + ')';
  if (a < b) {
    const withEnd = text.slice(0, b) + suffix + text.slice(b);
    const withEndEntities = remapComposerEdit(text, entities, b, b, suffix);
    const result = withEnd.slice(0, a) + '[' + withEnd.slice(a);
    const nextEntities = remapComposerEdit(withEnd, withEndEntities, a, a, '[');
    return { text: result, entities: nextEntities, start: a + 1, end: a + 1 + (b - a) };
  }
  const label = defaultMarkdownLinkLabel(url);
  const insertion = '[' + label + suffix;
  const result = text.slice(0, a) + insertion + text.slice(a);
  const nextEntities = remapComposerEdit(text, entities, a, a, insertion);
  return { text: result, entities: nextEntities, start: a + 1, end: a + 1 + label.length };
}

export function toggleMarkdownLinePrefix(text: string, entities: TdObject[], start: number, end: number,
  prefix: string): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const lineStart = a > 0 ? text.lastIndexOf('\n', a - 1) + 1 : 0;
  const probeEnd = b > a && text.charAt(b - 1) === '\n' ? b - 1 : b;
  const nextBreak = text.indexOf('\n', probeEnd);
  const lineEnd = nextBreak >= 0 ? nextBreak : text.length;
  const lineStarts: number[] = [];
  const lineEnds: number[] = [];
  let cursor = lineStart;
  while (cursor <= lineEnd) {
    const br = text.indexOf('\n', cursor);
    const finish = br >= 0 && br < lineEnd ? br : lineEnd;
    lineStarts.push(cursor);
    lineEnds.push(finish);
    if (finish >= lineEnd) { break; }
    cursor = finish + 1;
  }
  let targetLines = 0;
  let matchedLines = 0;
  for (let i = 0; i < lineStarts.length; i++) {
    const line = text.slice(lineStarts[i], lineEnds[i]);
    if (lineStarts.length > 1 && line.trim() === '') { continue; }
    targetLines++;
    if (matchBlockPrefixLen(line, prefix) > 0) { matchedLines++; }
  }
  const removeAll = targetLines > 0 && matchedLines === targetLines;
  let currentText = text;
  let currentEntities = entities;
  let nextStart = a;
  let nextEnd = b;
  for (let i = lineStarts.length - 1; i >= 0; i--) {
    const ls = lineStarts[i], le = lineEnds[i];
    const line = currentText.slice(ls, le);
    if (lineStarts.length > 1 && line.trim() === '') { continue; }
    let oldLen = 0;
    let replacement = '';
    if (removeAll) {
      oldLen = matchBlockPrefixLen(line, prefix);
      if (oldLen === 0) { continue; }
    } else {
      if (matchBlockPrefixLen(line, prefix) > 0) { continue; }
      oldLen = anyBlockPrefixLen(line);
      replacement = prefix;
    }
    const oldEnd = ls + oldLen;
    const delta = replacement.length - oldLen;
    currentEntities = remapComposerEdit(currentText, currentEntities, ls, oldEnd, replacement);
    currentText = currentText.slice(0, ls) + replacement + currentText.slice(oldEnd);
    if (ls <= nextStart) { nextStart = Math.max(ls, nextStart + delta); }
    if (ls <= nextEnd) { nextEnd = Math.max(ls, nextEnd + delta); }
  }
  return { text: currentText, entities: currentEntities, start: nextStart, end: nextEnd };
}

export function toggleMarkdownOrderedList(text: string, entities: TdObject[], start: number,
  end: number): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const lineStart = a > 0 ? text.lastIndexOf('\n', a - 1) + 1 : 0;
  const probeEnd = b > a && text.charAt(b - 1) === '\n' ? b - 1 : b;
  const nextBreak = text.indexOf('\n', probeEnd);
  const lineEnd = nextBreak >= 0 ? nextBreak : text.length;
  const lineStarts: number[] = [];
  const lineEnds: number[] = [];
  let cursor = lineStart;
  while (cursor <= lineEnd) {
    const br = text.indexOf('\n', cursor);
    const finish = br >= 0 && br < lineEnd ? br : lineEnd;
    lineStarts.push(cursor);
    lineEnds.push(finish);
    if (finish >= lineEnd) { break; }
    cursor = finish + 1;
  }
  const ordinals: number[] = [];
  let targetLines = 0;
  let matchedLines = 0;
  for (let i = 0; i < lineStarts.length; i++) {
    const line = text.slice(lineStarts[i], lineEnds[i]);
    if (lineStarts.length > 1 && line.trim() === '') { ordinals.push(0); continue; }
    targetLines++;
    ordinals.push(targetLines);
    if (matchBlockPrefixLen(line, '1. ') > 0) { matchedLines++; }
  }
  const removeAll = targetLines > 0 && matchedLines === targetLines;
  let currentText = text;
  let currentEntities = entities;
  let nextStart = a;
  let nextEnd = b;
  for (let i = lineStarts.length - 1; i >= 0; i--) {
    if (ordinals[i] === 0) { continue; }
    const ls = lineStarts[i], le = lineEnds[i];
    const line = currentText.slice(ls, le);
    const oldLen = removeAll ? matchBlockPrefixLen(line, '1. ') : anyBlockPrefixLen(line);
    const replacement = removeAll ? '' : `${ordinals[i]}. `;
    if (removeAll && oldLen === 0) { continue; }
    const oldEnd = ls + oldLen;
    const delta = replacement.length - oldLen;
    currentEntities = remapComposerEdit(currentText, currentEntities, ls, oldEnd, replacement);
    currentText = currentText.slice(0, ls) + replacement + currentText.slice(oldEnd);
    if (ls <= nextStart) { nextStart = Math.max(ls, nextStart + delta); }
    if (ls <= nextEnd) { nextEnd = Math.max(ls, nextEnd + delta); }
  }
  return { text: currentText, entities: currentEntities, start: nextStart, end: nextEnd };
}

export function insertMarkdownDivider(text: string, entities: TdObject[], start: number,
  end: number): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  let lead = '';
  if (a > 0) {
    if (text.charAt(a - 1) !== '\n') { lead = '\n\n'; }
    else if (a >= 2 && text.charAt(a - 2) !== '\n') { lead = '\n'; }
  }
  let trail = '\n\n';
  if (b < text.length && text.charAt(b) === '\n') {
    trail = b + 1 < text.length && text.charAt(b + 1) === '\n' ? '' : '\n';
  }
  const insertion = lead + '---' + trail;
  const result = text.slice(0, a) + insertion + text.slice(b);
  const nextEntities = remapComposerEdit(text, entities, a, b, insertion);
  const caret = a + lead.length + 3 + (trail.length > 0 ? trail.length : 1);
  return { text: result, entities: nextEntities, start: Math.min(caret, result.length), end: Math.min(caret, result.length) };
}

export function insertMarkdownTable(text: string, entities: TdObject[], start: number, end: number,
  colLabel: string): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const c1 = `${colLabel} 1`;
  const c2 = `${colLabel} 2`;
  const lead = a > 0 && text.charAt(a - 1) !== '\n' ? '\n' : '';
  const trail = b < text.length && text.charAt(b) !== '\n' ? '\n' : '';
  const body = `| ${c1} | ${c2} |\n| --- | --- |\n|  |  |`;
  const insertion = lead + body + trail;
  const result = text.slice(0, a) + insertion + text.slice(b);
  const nextEntities = remapComposerEdit(text, entities, a, b, insertion);
  const selStart = a + lead.length + 2;
  return { text: result, entities: nextEntities, start: selStart, end: selStart + c1.length };
}

export function toggleMarkdownCodeBlock(text: string, entities: TdObject[], start: number,
  end: number): MarkdownEditResult {
  const a = Math.max(0, Math.min(start, text.length));
  const b = Math.max(a, Math.min(end, text.length));
  const fence = findEnclosingCodeFence(text, a, b);
  if (fence !== null) {
    if (fence.openLineEnd + 1 === fence.closeLineStart) {
      // Empty fence (```\n```): remove the entire block cleanly.
      const result = text.slice(0, fence.openStart) + text.slice(fence.closeEnd);
      const nextEntities = remapComposerEdit(text, entities, fence.openStart, fence.closeEnd, '');
      return { text: result, entities: nextEntities, start: fence.openStart, end: fence.openStart };
    }
    const closeRemoveStart = fence.closeLineStart > 0 && text.charAt(fence.closeLineStart - 1) === '\n'
      ? fence.closeLineStart - 1 : fence.closeLineStart;
    const withEnd = text.slice(0, closeRemoveStart) + text.slice(fence.closeEnd);
    const withEndEntities = remapComposerEdit(text, entities, closeRemoveStart, fence.closeEnd, '');
    const openRemoveEnd = fence.openLineEnd < withEnd.length && withEnd.charAt(fence.openLineEnd) === '\n'
      ? fence.openLineEnd + 1 : fence.openLineEnd;
    const result = withEnd.slice(0, fence.openStart) + withEnd.slice(openRemoveEnd);
    const nextEntities = remapComposerEdit(withEnd, withEndEntities, fence.openStart, openRemoveEnd, '');
    const openRemoved = openRemoveEnd - fence.openStart;
    const closeRemoved = fence.closeEnd - closeRemoveStart;
    const mapOffset = (offset: number): number => {
      if (offset <= fence.openStart) { return offset; }
      if (offset <= openRemoveEnd) { return fence.openStart; }
      if (offset <= closeRemoveStart) { return offset - openRemoved; }
      if (offset <= fence.closeEnd) { return closeRemoveStart - openRemoved; }
      return offset - openRemoved - closeRemoved;
    };
    return { text: result, entities: nextEntities, start: mapOffset(a), end: mapOffset(b) };
  }
  const open = '```\n', close = '\n```';
  const lead = (a > 0 && text.charAt(a - 1) !== '\n' ? '\n' : '') + open;
  const trail = close + (b < text.length && text.charAt(b) !== '\n' ? '\n' : '');
  const withEnd = text.slice(0, b) + trail + text.slice(b);
  const withEndEntities = remapComposerEdit(text, entities, b, b, trail);
  const result = withEnd.slice(0, a) + lead + withEnd.slice(a);
  const nextEntities = remapComposerEdit(withEnd, withEndEntities, a, a, lead);
  const nextStart = a + lead.length;
  return { text: result, entities: nextEntities, start: nextStart, end: nextStart + (b - a) };
}

export function clearMarkdownSelectionFormat(text: string, entities: TdObject[], start: number, end: number,
  post: boolean): MarkdownEditResult {
  let currentText = text;
  let currentEntities = entities;
  let a = Math.max(0, Math.min(start, text.length));
  let b = Math.max(a, Math.min(end, text.length));
  if (a >= b) {
    const link = findMarkdownLinkAt(currentText, a, a);
    if (link !== null) {
      return applyMarkdownLink(currentText, currentEntities, a, a, '');
    }
    const fence = findEnclosingCodeFence(currentText, a, a);
    if (fence !== null) {
      return toggleMarkdownCodeBlock(currentText, currentEntities, a, a);
    }
    if (post) {
      const lineStart = a > 0 ? currentText.lastIndexOf('\n', a - 1) + 1 : 0;
      const nextBreak = currentText.indexOf('\n', lineStart);
      const lineEnd = nextBreak >= 0 ? nextBreak : currentText.length;
      const prefixLen = anyBlockPrefixLen(currentText.slice(lineStart, lineEnd));
      if (prefixLen > 0) {
        currentEntities = remapComposerEdit(currentText, currentEntities, lineStart, lineStart + prefixLen, '');
        currentText = currentText.slice(0, lineStart) + currentText.slice(lineStart + prefixLen);
        const caret = Math.max(lineStart, a - prefixLen);
        return { text: currentText, entities: currentEntities, start: caret, end: caret };
      }
    }
    return { text: currentText, entities: currentEntities, start: a, end: b };
  }
  const initialText = currentText;
  if (currentEntities.length > 0) {
    currentEntities = toggleComposerFormat(currentText, currentEntities, a, b, '');
  }
  const markers: string[] = post ? ['**', '~~', '||', '`', '*'] : ['**', '__', '~~', '||', '`'];
  let strippedOuter = true;
  while (strippedOuter) {
    strippedOuter = false;
    for (const marker of markers) {
      const len = marker.length;
      if (a >= len && b + len <= currentText.length &&
        matchesMarkerAt(currentText, a - len, marker) && matchesMarkerAt(currentText, b, marker)) {
        const withEnd = currentText.slice(0, b) + currentText.slice(b + len);
        const withEndEntities = remapComposerEdit(currentText, currentEntities, b, b + len, '');
        const headStart = a - len;
        currentText = withEnd.slice(0, headStart) + withEnd.slice(a);
        currentEntities = remapComposerEdit(withEnd, withEndEntities, headStart, a, '');
        a = headStart;
        b = a + (b - (headStart + len));
        strippedOuter = true;
        break;
      }
      if ((b - a) >= len * 2 && matchesMarkerAt(currentText, a, marker) &&
        matchesMarkerAt(currentText, b - len, marker)) {
        const tailStart = b - len;
        const withEnd = currentText.slice(0, tailStart) + currentText.slice(b);
        const withEndEntities = remapComposerEdit(currentText, currentEntities, tailStart, b, '');
        currentText = withEnd.slice(0, a) + withEnd.slice(a + len);
        currentEntities = remapComposerEdit(withEnd, withEndEntities, a, a + len, '');
        b = b - len * 2;
        strippedOuter = true;
        break;
      }
    }
  }
  const enclosingLink = findMarkdownLinkAt(currentText, a, b);
  if (enclosingLink !== null) {
    const unwrapped = applyMarkdownLink(currentText, currentEntities, a, b, '');
    currentText = unwrapped.text;
    currentEntities = unwrapped.entities;
    a = unwrapped.start;
    b = unwrapped.end;
  }
  const hasProtectedInside = currentEntities.some((entity: TdObject): boolean =>
    startOf(entity) < b && endOf(entity) > a);
  if (!hasProtectedInside) {
    let cleaned = currentText.slice(a, b)
      .replace(/\[([^\[\]\n]+)\]\((?:\\.|[^)\n])+\)/g, '$1')
      .replace(/\*\*([\s\S]+?)\*\*/g, '$1')
      .replace(/~~([\s\S]+?)~~/g, '$1')
      .replace(/\|\|([\s\S]+?)\|\|/g, '$1')
      .replace(/`([^`\n]+)`/g, '$1');
    cleaned = post
      ? cleaned.replace(/\*([^*\n]+)\*/g, '$1')
      : cleaned.replace(/__([\s\S]+?)__/g, '$1');
    if (cleaned !== currentText.slice(a, b)) {
      currentEntities = remapComposerEdit(currentText, currentEntities, a, b, cleaned);
      currentText = currentText.slice(0, a) + cleaned + currentText.slice(b);
      b = a + cleaned.length;
    }
  }
  const changedInline = currentText !== initialText;
  const fence = findEnclosingCodeFence(currentText, a, b);
  if (fence !== null && (!changedInline || a <= fence.openLineEnd || b >= fence.closeLineStart)) {
    const unwrapped = toggleMarkdownCodeBlock(currentText, currentEntities, a, b);
    currentText = unwrapped.text;
    currentEntities = unwrapped.entities;
    a = unwrapped.start;
    b = unwrapped.end;
  }
  if (post) {
    const lineStart = a > 0 ? currentText.lastIndexOf('\n', a - 1) + 1 : 0;
    const multiLine = currentText.slice(a, b).indexOf('\n') >= 0;
    if (a === lineStart || multiLine || !changedInline) {
      const probeEnd = b > a && currentText.charAt(b - 1) === '\n' ? b - 1 : b;
      const nextBreak = currentText.indexOf('\n', probeEnd);
      const lineEnd = nextBreak >= 0 ? nextBreak : currentText.length;
      const lineStarts: number[] = [];
      const lineEnds: number[] = [];
      let cursor = lineStart;
      while (cursor <= lineEnd) {
        const br = currentText.indexOf('\n', cursor);
        const finish = br >= 0 && br < lineEnd ? br : lineEnd;
        lineStarts.push(cursor);
        lineEnds.push(finish);
        if (finish >= lineEnd) { break; }
        cursor = finish + 1;
      }
      for (let i = lineStarts.length - 1; i >= 0; i--) {
        const ls = lineStarts[i];
        const line = currentText.slice(ls, lineEnds[i]);
        const prefixLen = anyBlockPrefixLen(line);
        if (prefixLen === 0) { continue; }
        currentEntities = remapComposerEdit(currentText, currentEntities, ls, ls + prefixLen, '');
        currentText = currentText.slice(0, ls) + currentText.slice(ls + prefixLen);
        if (ls < a) { a = Math.max(ls, a - prefixLen); }
        if (ls < b) { b = Math.max(ls, b - prefixLen); }
      }
    }
  }
  return { text: currentText, entities: currentEntities, start: a, end: b };
}

export function autoContinueMarkdownList(before: string, after: string, entities: TdObject[],
  insertPos: number = -1): MarkdownEditResult | null {
  if (after.length !== before.length + 1) { return null; }
  let pos = insertPos;
  if (pos < 0 || pos > before.length || after.charAt(pos) !== '\n' ||
    before.slice(0, pos) !== after.slice(0, pos) || before.slice(pos) !== after.slice(pos + 1)) {
    pos = 0;
    while (pos < before.length && before.charCodeAt(pos) === after.charCodeAt(pos)) { pos++; }
    if (after.charAt(pos) !== '\n' || before.slice(pos) !== after.slice(pos + 1)) { return null; }
  }
  if (findEnclosingCodeFence(before, pos, pos) !== null) { return null; }
  const lineStart = pos > 0 ? before.lastIndexOf('\n', pos - 1) + 1 : 0;
  const prevLine = before.slice(lineStart, pos);
  let nextPrefix = '';
  let emptyBody = false;
  const taskMatch = prevLine.match(/^([ \t]*)([-*+])[ \t]+\[[ xX]\][ \t]+(.*)$/);
  if (taskMatch !== null) {
    emptyBody = taskMatch[3].trim() === '';
    nextPrefix = `${taskMatch[1]}${taskMatch[2]} [ ] `;
  } else {
    const ulMatch = prevLine.match(/^([ \t]*)([-*+])[ \t]+(.*)$/);
    if (ulMatch !== null) {
      emptyBody = ulMatch[3].trim() === '';
      nextPrefix = `${ulMatch[1]}${ulMatch[2]} `;
    } else {
      const olMatch = prevLine.match(/^([ \t]*)(\d+)\.[ \t]+(.*)$/);
      if (olMatch !== null) {
        emptyBody = olMatch[3].trim() === '';
        nextPrefix = `${olMatch[1]}${parseInt(olMatch[2], 10) + 1}. `;
      } else {
        const quoteMatch = prevLine.match(/^([ \t]*>[ \t]?)(.*)$/);
        if (quoteMatch !== null) {
          emptyBody = quoteMatch[2].trim() === '';
          nextPrefix = quoteMatch[1];
        } else {
          return null;
        }
      }
    }
  }
  if (emptyBody) {
    const result = after.slice(0, lineStart) + after.slice(pos + 1);
    const nextEntities = remapComposerEdit(after, entities, lineStart, pos + 1, '');
    return { text: result, entities: nextEntities, start: lineStart, end: lineStart };
  }
  const insertAt = pos + 1;
  const result = after.slice(0, insertAt) + nextPrefix + after.slice(insertAt);
  const nextEntities = remapComposerEdit(after, entities, insertAt, insertAt, nextPrefix);
  const caret = insertAt + nextPrefix.length;
  return { text: result, entities: nextEntities, start: caret, end: caret };
}

export interface ComposerSnapshot {
  text: string;
  entities: TdObject[];
  start: number;
  end: number;
}

const MAX_UNDO_HISTORY = 50;
const TYPING_COALESCE_MS = 800;

export class ComposerUndoStack {
  private past: ComposerSnapshot[] = [];
  private future: ComposerSnapshot[] = [];
  private lastKey: string = '';
  private lastAt: number = 0;

  canUndo(): boolean { return this.past.length > 0; }
  canRedo(): boolean { return this.future.length > 0; }

  clear(): void {
    this.past = [];
    this.future = [];
    this.lastKey = '';
    this.lastAt = 0;
  }

  record(before: ComposerSnapshot, coalesceKey: string, nowMs: number): void {
    const coalesce = coalesceKey === 'typing' && this.lastKey === 'typing' &&
      this.past.length > 0 && (nowMs - this.lastAt) < TYPING_COALESCE_MS;
    this.lastKey = coalesceKey;
    this.lastAt = nowMs;
    this.future = [];
    if (coalesce) { return; }
    this.past.push({
      text: before.text,
      entities: before.entities.slice(),
      start: before.start,
      end: before.end
    });
    if (this.past.length > MAX_UNDO_HISTORY) { this.past.shift(); }
  }

  undo(current: ComposerSnapshot): ComposerSnapshot | null {
    const previous = this.past.pop();
    if (previous === undefined) { return null; }
    this.future.push({
      text: current.text,
      entities: current.entities.slice(),
      start: current.start,
      end: current.end
    });
    this.lastKey = '';
    this.lastAt = 0;
    return previous;
  }

  redo(current: ComposerSnapshot): ComposerSnapshot | null {
    const next = this.future.pop();
    if (next === undefined) { return null; }
    this.past.push({
      text: current.text,
      entities: current.entities.slice(),
      start: current.start,
      end: current.end
    });
    this.lastKey = '';
    this.lastAt = 0;
    return next;
  }
}
