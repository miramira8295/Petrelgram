import { DrawnDocumentWidget } from './drawnDocumentWidget';
import { DrawnDocumentMedia } from './drawnDocumentMedia';
import { DrawnPageButtonAction } from './drawnPageButton';
import { drawnFirstStrongRtl } from './drawnTextDirection';
import { TdObject } from '../tdkit/TdTypes';
import { parseFormattedText, RichRun, RichSegment } from './richText';
import { linkTextHidesUrl } from './messageLinkAction';
import { DrawnPlainLayoutCache } from './drawnPlainTextPolicy';
import { DrawnSourcePool } from './drawnSourcePool';


export interface DrawnRichLink {
  group?: DrawnRichLink;
  button?: DrawnPageButtonAction;
  action?: 'page-button' | 'copy' | 'quote' | 'spoiler' | 'voice-transcribe' | 'translation-toggle' | 'translation-retry' | 'web-preview' | 'rich-task-toggle';
  blockOffset?: number;
  taskId?: number;
  taskChecked?: boolean;
  start: number;
  end: number;
  label: string;
  url: string;
  hidesUrl: boolean;
  // Several styled runs can belong to one continuous spoken link. Physical
  // clicks keep each run's existing confirmation semantics.
  accessibilityLabel: string;
  accessibilityFirst: boolean;
}

export interface DrawnRichButton { source: DrawnRichSource; action: DrawnPageButtonAction; style: string; }

export interface DrawnRichTaskState { id: number; checked: boolean; }

export interface DrawnRichBlock {
  task?: DrawnRichTaskState;
  article?: DrawnDocumentWidget;
  divider?: boolean;
  anchorName?: string;
  widget?: DrawnDocumentWidget;
  media?: DrawnDocumentMedia;
  gallery?: DrawnDocumentMedia[];
  buttons?: DrawnRichButton[];
  buttonAlign?: string;
  marker?: string;
  title?: DrawnRichSource;
  initiallyOpen?: boolean;
  preview?: boolean;
  previewUrl?: string;
  imageRatio?: number;
  fontSize?: number;
  lineLimit?: number;
  action?: 'voice-transcribe' | 'translation-toggle' | 'translation-retry' | 'web-preview';
  source: DrawnRichSource;
  kind: string;
  offset: number;
  expandable: boolean;
  language: string;
}

// Preserve one physical text column when logical indentation exhausts a narrow
// viewport. Deep lists/quotes retain their content and controls without growing
// the measured paragraph outside its allocated bubble width.
export function drawnRichBlockPadding(block: DrawnRichBlock, width: number): number {
  const requested = block.kind === 'pre' || block.kind === 'quote' || block.preview ? 9 : block.kind === 'list-item' ? 24 : 0;
  return Math.min(requested, Math.max(0, (width - 1) / 2));
}

export interface DrawnRichTableCell {
  source: DrawnRichSource;
  header: boolean;
  align: string;
  valign?: string;
  colspan: number;
  rowspan: number;
}

export interface DrawnRichTable {
  rows: DrawnRichTableCell[][];
  bordered: boolean;
  striped: boolean;
  compact?: boolean;
}

export interface DrawnAnchorBranch { offset: number; initiallyOpen: boolean; parent: DrawnAnchorBranch | null; }
export interface DrawnRichSource {
  degradedCount?: number;
  degradedReason?: string;
  nestingDepth?: number;
  hasEmbed?: boolean;
  codeBlock?: boolean;
  anchorNames?: string[];
  anchorPaths?: Map<string, DrawnAnchorBranch | null>;
  footnotes?: Map<string, DrawnRichSource>;
  mediaItems?: DrawnDocumentMedia[];
  audioItems?: DrawnDocumentWidget[];
  hasMath?: boolean;
  table?: DrawnRichTable;
  rtl?: boolean;
  blocks?: DrawnRichBlock[];
  content: string;
  runs: RichRun[];
  links: DrawnRichLink[];
  targets: Set<string>;
}

export type DrawnRichParser = (content: string, entities: TdObject[]) => RichSegment[];

interface DrawnRichSourceKey {
  content: string;
  entities: TdObject[];
}

interface DrawnRichSourceDecision { source: DrawnRichSource | null; reason: string; }
const sharedDrawnSources: DrawnSourcePool<DrawnRichSourceDecision> = new DrawnSourcePool();

function drawnSourceCost(content: string, source: DrawnRichSource | null): number {
  let cost = content.length * 2 + 128;
  if (source === null) { return cost; }
  for (const block of source.blocks ?? []) { cost += 128 + drawnSourceCost(block.source.content, block.source); }
  for (const run of source.runs) {
    cost += 128 + 2 * (run.text.length + run.url.length + run.customEmojiId.length);
  }
  for (const link of source.links) {
    cost += 128 + 2 * (link.label.length + link.url.length + link.accessibilityLabel.length);
  }
  return cost;
}

// Four source snapshots per text owner, including negative results. The existing
// parser already uses a WeakMap, sorted entity events and active-entity heaps.
// Width, theme, status and drawing never cause another source parse here.
export class DrawnRichSourceCache {
  private content: string = '';
  private entities: TdObject[] | null = null;
  private result: DrawnRichSource | null = null;
  private parser: DrawnRichParser;
  private shared: boolean;
  // Reason travels with positive/negative cache entries; never reparse for diagnostics.
  reason: string = '';
  private reject = (reason: string): DrawnRichSource | null => { this.reason = reason; return null; };
  private sources: DrawnPlainLayoutCache<DrawnRichSourceKey, DrawnRichSourceDecision> =
    new DrawnPlainLayoutCache<DrawnRichSourceKey, DrawnRichSourceDecision>(
      (a: DrawnRichSourceKey, b: DrawnRichSourceKey): boolean => a.content === b.content && a.entities === b.entities);

  constructor(parser: DrawnRichParser = parseFormattedText) {
    this.parser = parser; this.shared = parser === parseFormattedText;
  }

  prepare(content: string, entities: TdObject[]): DrawnRichSource | null {
    if (this.entities === entities && this.content === content) { return this.result; }
    this.content = content; this.entities = entities; this.result = null; this.reason = '';
    const key: DrawnRichSourceKey = { content, entities };
    const hit = this.sources.get(key);
    if (hit !== undefined) { this.result = hit.source; this.reason = hit.reason; return this.result; }
    const shared = this.shared ? sharedDrawnSources.get(content, entities) : undefined;
    if (shared !== undefined) {
      this.result = shared.source; this.reason = shared.reason;
      this.sources.put(key, shared);
      return this.result;
    }
    try {
      this.result = this.prepareSource(content, entities);
      if (this.shared) {
        sharedDrawnSources.put(content, entities, { source: this.result, reason: this.reason },
          drawnSourceCost(content, this.result));
      }
      return this.result;
    } catch (error) {
      this.reason = 'parser-exception'; throw error as Error;
    } finally {
      this.sources.put(key, { source: this.result, reason: this.reason });
    }
  }

  private prepareSource(content: string, entities: TdObject[]): DrawnRichSource | null {
    if (content.length === 0) { return this.reject('empty'); }
    const segments = this.parser(content, entities);
    if (segments.length !== 1 || segments[0].kind !== 'text') {
      const blocks: DrawnRichBlock[] = [];
      const targets = new Set<string>();
      const links: DrawnRichLink[] = [];
      for (const segment of segments) {
        const source = drawnRichBlockSource(segment);
        if (source === null) { return this.reject(`segment-kind:${segment.kind}`); }
        blocks.push({ source, kind: segment.kind, offset: segment.offset,
          expandable: segment.expandable, language: segment.language });
        for (const link of source.links) { links.push(link); }
        for (const target of source.targets) { targets.add(target); }
      }
      return { content, runs: [], links, targets, blocks };
    }
    if (segments[0].offset !== 0) { return this.reject('segment-offset'); }
    const runs = segments[0].runs;
    if (runs.length === 0) { return this.reject('run-limit'); }
    return buildDrawnRichSource(content, runs, this.reject);
  }
}

function discardDrawnRichSource(_reason: string): DrawnRichSource | null { return null; }

export function buildDrawnRichSource(content: string, runs: RichRun[],
  reject: (reason: string) => DrawnRichSource | null = discardDrawnRichSource,
  includeInlineCode: boolean = true): DrawnRichSource | null {
  const links: DrawnRichLink[] = [];
  const targets = new Set<string>();
  let position: number = 0;
  let spokenStart: number = 0;
  let spokenFirst: DrawnRichLink | null = null;
  let previousLink: DrawnRichLink | null = null;
  let copyGroupStart: number = -1;
  // O(text length + runs): no per-character entity search, pairwise run
  // comparisons or growing concatenation. Cached parser output is read-only.
  for (const run of runs) {
    if (run.text.length === 0) { return reject('empty-run'); }
    if (run.offset !== position || !content.startsWith(run.text, position)) { return reject('run-offset'); }
    const end: number = position + run.text.length;
    if (run.url !== '') {
      const continued: boolean = previousLink !== null && previousLink.action === undefined &&
        previousLink.end === position && previousLink.url === run.url;
      if (!continued && spokenFirst !== null && previousLink !== null) {
        const groupText: string = content.substring(spokenStart, previousLink.end);
        spokenFirst.accessibilityLabel = groupText;
        if (copyGroupStart >= 0) {
          for (let k: number = copyGroupStart; k < links.length; k++) { links[k].label = groupText; }
          copyGroupStart = -1;
        }
      }
      const link: DrawnRichLink = {
        start: position, end, label: run.text, url: run.url,
        hidesUrl: linkTextHidesUrl(run.text, run.url),
        accessibilityLabel: run.text, accessibilityFirst: !continued
      };
      if (!continued) {
        spokenStart = position; spokenFirst = link;
      } else if (spokenFirst !== null) {
        link.group = spokenFirst;
      }
      links.push(link); targets.add(run.url); previousLink = link;
    } else if (includeInlineCode && run.code && run.math === undefined) {
      const continued: boolean = previousLink !== null && previousLink.action === 'copy' &&
        previousLink.end === position;
      if (!continued && spokenFirst !== null && previousLink !== null) {
        const groupText: string = content.substring(spokenStart, previousLink.end);
        spokenFirst.accessibilityLabel = groupText;
        if (copyGroupStart >= 0) {
          for (let k: number = copyGroupStart; k < links.length; k++) { links[k].label = groupText; }
          copyGroupStart = -1;
        }
      }
      const link: DrawnRichLink = {
        action: 'copy',
        start: position, end, label: run.text, url: '',
        hidesUrl: false,
        accessibilityLabel: run.text, accessibilityFirst: !continued
      };
      if (!continued) {
        spokenStart = position; spokenFirst = link; copyGroupStart = links.length;
      } else if (spokenFirst !== null) {
        link.group = spokenFirst;
      }
      links.push(link); previousLink = link;
    } else {
      if (spokenFirst !== null && previousLink !== null) {
        const groupText: string = content.substring(spokenStart, previousLink.end);
        spokenFirst.accessibilityLabel = groupText;
        if (copyGroupStart >= 0) {
          for (let k: number = copyGroupStart; k < links.length; k++) { links[k].label = groupText; }
          copyGroupStart = -1;
        }
      }
      spokenFirst = null; previousLink = null; copyGroupStart = -1;
    }
    position = end;
  }
  if (spokenFirst !== null && previousLink !== null) {
    const groupText: string = content.substring(spokenStart, previousLink.end);
    spokenFirst.accessibilityLabel = groupText;
    if (copyGroupStart >= 0) {
      for (let k: number = copyGroupStart; k < links.length; k++) { links[k].label = groupText; }
    }
  }
  if (position !== content.length) { return reject('text-coverage'); }
  return { content, runs, links, targets, rtl: drawnFirstStrongRtl(content) };
}

// Parser-owned segments are immutable and weakly held. Source normalization
// happens once per segment, not once per render/width/theme or once per link.
const segmentSources: WeakMap<RichSegment, DrawnRichSource | null> = new WeakMap();

export function drawnRichSegmentSource(segment: RichSegment): DrawnRichSource | null {
  return segment.kind === 'text' ? drawnRichBlockSource(segment) : null;
}

export function drawnRichBlockSource(segment: RichSegment): DrawnRichSource | null {
  const cached = segmentSources.get(segment);
  if (cached !== undefined) { return cached; }
  let result: DrawnRichSource | null = null;
  if (segment.kind === 'pre' && segment.text.length > 0) {
    const run: RichRun = { offset: 0, text: segment.text, code: true, spoiler: false,
      bold: false, italic: false, underline: false, strike: false,
      customEmojiId: '', link: false, url: '' };
    result = buildDrawnRichSource(segment.text, [run], discardDrawnRichSource, false);
    if (result !== null) { result.codeBlock = true; }
  } else if ((segment.kind === 'text' || segment.kind === 'quote') && segment.runs.length > 0) {
    const parts: string[] = [];
    const runs: RichRun[] = [];
    let position: number = 0;
    let supported: boolean = true;
    for (const run of segment.runs) {
      if (run.text.length === 0) { supported = false; break; }
      parts.push(run.text);
      // Block separators may have been trimmed. Local offsets belong to the
      // displayed paragraph, never to the message's original entity ranges.
      runs.push({ offset: position, text: run.text, bold: run.bold, italic: run.italic,
        underline: run.underline, strike: run.strike, code: run.code, spoiler: run.spoiler,
        customEmojiId: run.customEmojiId, link: run.link, url: run.url,
        icon: run.icon, script: run.script, marked: run.marked, math: run.math });
      position += run.text.length;
    }
    if (supported) {
      const content: string = parts.join('');
      result = buildDrawnRichSource(content, runs);
    }
  }
  segmentSources.set(segment, result);
  return result;
}

export interface DrawnRichRect {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface DrawnRichHit {
  key: string;
  link: DrawnRichLink;
  x: number;
  y: number;
  widthVp: number;
  heightVp: number;
  accessible: boolean;
}

export function isWholeBlockSingleLink(source: DrawnRichSource): boolean {
  if (source.content.length === 0 || source.links.length === 0) { return false; }
  const first = source.links[0];
  if (first.action !== undefined) { return false; }
  if (first.start !== 0 || source.links[source.links.length - 1].end !== source.content.length) { return false; }
  for (let i: number = 1; i < source.links.length; i++) {
    if ((source.links[i].group ?? source.links[i]) !== first) { return false; }
  }
  return true;
}

export function sameDrawnRichHitTarget(a: DrawnRichHit | null, b: DrawnRichHit | null): boolean {
  if (a === null || b === null) { return false; }
  if (a === b) { return true; }
  if ((a.link.group ?? a.link) === (b.link.group ?? b.link)) { return true; }
  return a.link.url !== '' && a.link.url === b.link.url &&
    ((a.link.action === undefined && b.link.action === 'web-preview') ||
      (a.link.action === 'web-preview' && b.link.action === undefined));
}

// Visits only returned rectangles: across all links this is O(total boxes),
// not links × all glyphs. Empty/invalid boxes trigger native fallback upstream.
export function appendDrawnRichHits(hits: DrawnRichHit[], boxes: DrawnRichRect[], link: DrawnRichLink,
  density: number, maxPx: number, heightPx: number, generation: number): boolean {
  if (!(density > 0) || !Number.isFinite(density)) { return false; }
  const before: number = hits.length;
  for (const box of boxes) {
    if (!Number.isFinite(box.left) || !Number.isFinite(box.top) ||
      !Number.isFinite(box.right) || !Number.isFinite(box.bottom)) {
      return false;
    }
    const left: number = Math.max(0, box.left);
    const right: number = Math.min(maxPx, box.right);
    const top: number = Math.max(0, box.top);
    const bottom: number = Math.min(heightPx, box.bottom);
    if (right <= left || bottom <= top) { continue; }
    hits.push({ key: `${generation}:${link.start}:${hits.length}`, link,
      x: left / density, y: top / density, widthVp: (right - left) / density,
      heightVp: (bottom - top) / density, accessible: link.accessibilityFirst && hits.length === before });
  }
  return hits.length > before;
}
