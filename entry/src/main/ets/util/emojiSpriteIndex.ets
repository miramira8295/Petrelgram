// Pure Unicode emoji sprite-sheet index & greedy longest-match scanner.
// Zero HarmonyOS Kit imports: safe to run on device and in host unit tests.

export const EMOJI_PACK_SYSTEM: string = 'system';
export const EMOJI_PACK_APPLE: string = 'apple';
export const EMOJI_PACK_MANIFEST_VERSION: number = 1;
export const EMOJI_APPLE_SOURCE_VERSION: string = '16.0.0';

// Verified geometry of emoji-datasource-apple@16.0.0 img/apple/sheets-256/64.png
// (4092 x 4092 px, 62 x 62 cells, 66 px stride, 1 px padding around 64 x 64 glyphs).
export const APPLE_SHEET_COLUMNS: number = 62;
export const APPLE_SHEET_ROWS: number = 62;
export const APPLE_SHEET_CELL_STRIDE: number = 66;
export const APPLE_SHEET_GLYPH_PAD: number = 1;
export const APPLE_SHEET_GLYPH_SIZE: number = 64;
export const APPLE_SHEET_TILE_CELLS: number = 8;
export const APPLE_SHEET_TILES_PER_ROW: number = 8;
export const APPLE_SHEET_TILE_COUNT: number = 64;

export interface EmojiPackManifest {
  version: number;
  packId: string;
  sourceVersion: string;
  columns: number;
  rows: number;
  cellStride: number;
  glyphPad: number;
  glyphSize: number;
  tileCells: number;
  tilesPerRow: number;
  tileCount: number;
  glyphCount: number;
  totalBytes: number;
  installedAt: number;
}

export interface EmojiTileCoord {
  tileId: number;
  srcLeft: number;
  srcTop: number;
  srcRight: number;
  srcBottom: number;
}

export interface EmojiTextSegment {
  isEmoji: boolean;
  text: string;
  start: number;
  end: number;
  sheetIndex: number;
}

export interface CompactGlyphBuildResult {
  compactText: string;
  glyphCount: number;
  aliasCount: number;
  maxSheetX: number;
  maxSheetY: number;
}

interface RawEmojiVariation {
  unified?: string;
  non_qualified?: string | null;
  sheet_x?: number;
  sheet_y?: number;
  has_img_apple?: boolean;
}

interface RawEmojiEntry {
  unified?: string;
  non_qualified?: string | null;
  sheet_x?: number;
  sheet_y?: number;
  has_img_apple?: boolean;
  skin_variations?: Record<string, RawEmojiVariation>;
}

interface RawManifestInput {
  version?: number;
  packId?: string;
  sourceVersion?: string;
  columns?: number;
  rows?: number;
  cellStride?: number;
  glyphPad?: number;
  glyphSize?: number;
  tileCells?: number;
  tilesPerRow?: number;
  tileCount?: number;
  glyphCount?: number;
  totalBytes?: number;
  installedAt?: number;
}

// Text-default BMP symbols that appear routinely in UI/prose (copyright, arrows,
// play triangles, punctuation). Only render these as color emoji when explicitly
// qualified with U+FE0F (Variation Selector-16).
const TEXT_DEFAULT_BMP_SYMBOLS: Set<number> = new Set<number>([
  0x00A9, // ©
  0x00AE, // ®
  0x203C, // ‼
  0x2049, // ⁉
  0x2122, // ™
  0x2139, // ℹ
  0x2194, // ↔
  0x2195, // ↕
  0x2196, // ↖
  0x2197, // ↗
  0x2198, // ↘
  0x2199, // ↙
  0x21A9, // ↩
  0x21AA, // ↪
  0x24C2, // Ⓜ
  0x25AA, // ▪
  0x25AB, // ▫
  0x25B6, // ▶
  0x25C0, // ◀
  0x25FB, // ◻
  0x25FC, // ◼
  0x2934, // ⤴
  0x2935, // ⤵
  0x2B05, // ⬅
  0x2B06, // ⬆
  0x2B07, // ⬇
  0x3030, // 〰
  0x303D, // 〽
  0x3297, // ㊗
  0x3299  // ㊙
]);

const VARIATION_TEXT: number = 0xFE0E;
const VARIATION_EMOJI: number = 0xFE0F;
const KEYCAP_COMBINER: number = 0x20E3;

export function normalizeEmojiPackId(raw: string | undefined): string {
  return raw === EMOJI_PACK_APPLE ? EMOJI_PACK_APPLE : EMOJI_PACK_SYSTEM;
}

export function decodeUnifiedHex(hex: string): string {
  if (hex.length === 0) { return ''; }
  const parts: string[] = hex.split('-');
  let out: string = '';
  for (let i: number = 0; i < parts.length; i++) {
    const token: string = parts[i].trim();
    if (token.length === 0) { return ''; }
    const cp: number = parseInt(token, 16);
    if (!Number.isFinite(cp) || cp < 0 || cp > 0x10FFFF) { return ''; }
    out += String.fromCodePoint(cp);
  }
  return out;
}

function isPlainTextDefaultSingle(seq: string): boolean {
  if (seq.length !== 1) { return false; }
  const code: number = seq.charCodeAt(0);
  if (code < 0x0080) { return true; }
  return TEXT_DEFAULT_BMP_SYMBOLS.has(code);
}

function stripEmojiVariationSelector(seq: string): string {
  if (seq.indexOf('\uFE0F') < 0) { return seq; }
  return seq.split('\uFE0F').join('');
}

function addEmojiMapping(
  map: Map<string, number>,
  unifiedHex: string,
  nonQualifiedHex: string,
  sheetIndex: number
): void {
  const unified: string = decodeUnifiedHex(unifiedHex);
  if (unified.length > 0 && !isPlainTextDefaultSingle(unified)) {
    map.set(unified, sheetIndex);
  }
  if (nonQualifiedHex.length > 0) {
    const nq: string = decodeUnifiedHex(nonQualifiedHex);
    if (nq.length > 0 && !isPlainTextDefaultSingle(nq) && !map.has(nq)) {
      map.set(nq, sheetIndex);
    }
  }
  if (unified.length > 0 && unified.indexOf('\uFE0F') >= 0) {
    const stripped: string = stripEmojiVariationSelector(unified);
    if (stripped.length > 0 && !isPlainTextDefaultSingle(stripped) && !map.has(stripped)) {
      map.set(stripped, sheetIndex);
    }
  }
}

export function buildCompactGlyphIndex(
  rawJson: string,
  columns: number = APPLE_SHEET_COLUMNS
): CompactGlyphBuildResult {
  const parsed: RawEmojiEntry[] = JSON.parse(rawJson) as RawEmojiEntry[];
  if (!Array.isArray(parsed)) {
    throw new Error('Invalid emoji.json root');
  }
  const map: Map<string, number> = new Map<string, number>();
  let glyphCount: number = 0;
  let maxSheetX: number = -1;
  let maxSheetY: number = -1;
  for (let i: number = 0; i < parsed.length; i++) {
    const entry: RawEmojiEntry = parsed[i];
    if (entry === null || entry === undefined) { continue; }
    if (entry.has_img_apple === true && typeof entry.unified === 'string' &&
      typeof entry.sheet_x === 'number' && typeof entry.sheet_y === 'number') {
      const sx: number = entry.sheet_x;
      const sy: number = entry.sheet_y;
      if (sx >= 0 && sy >= 0 && sx < columns) {
        const idx: number = sy * columns + sx;
        const nq: string = typeof entry.non_qualified === 'string' ? entry.non_qualified : '';
        addEmojiMapping(map, entry.unified, nq, idx);
        glyphCount++;
        if (sx > maxSheetX) { maxSheetX = sx; }
        if (sy > maxSheetY) { maxSheetY = sy; }
      }
    }
    const variations: Record<string, RawEmojiVariation> | undefined = entry.skin_variations;
    if (variations !== undefined && variations !== null) {
      const keys: string[] = Object.keys(variations);
      for (let k: number = 0; k < keys.length; k++) {
        const v: RawEmojiVariation | undefined = variations[keys[k]];
        if (v === undefined || v === null) { continue; }
        if (v.has_img_apple === true && typeof v.unified === 'string' &&
          typeof v.sheet_x === 'number' && typeof v.sheet_y === 'number') {
          const vsx: number = v.sheet_x;
          const vsy: number = v.sheet_y;
          if (vsx >= 0 && vsy >= 0 && vsx < columns) {
            const vidx: number = vsy * columns + vsx;
            const vnq: string = typeof v.non_qualified === 'string' ? v.non_qualified : '';
            addEmojiMapping(map, v.unified, vnq, vidx);
            glyphCount++;
            if (vsx > maxSheetX) { maxSheetX = vsx; }
            if (vsy > maxSheetY) { maxSheetY = vsy; }
          }
        }
      }
    }
  }
  const lines: string[] = [];
  map.forEach((sheetIdx: number, emoji: string): void => {
    lines.push(`${emoji}\t${sheetIdx}`);
  });
  return {
    compactText: lines.join('\n'),
    glyphCount,
    aliasCount: map.size,
    maxSheetX,
    maxSheetY
  };
}

export function parseEmojiPackManifest(rawJson: string): EmojiPackManifest | null {
  try {
    const raw: RawManifestInput = JSON.parse(rawJson) as RawManifestInput;
    if (raw === null || raw === undefined) { return null; }
    if (raw.version !== EMOJI_PACK_MANIFEST_VERSION) { return null; }
    if (typeof raw.packId !== 'string' || raw.packId.length === 0) { return null; }
    if (typeof raw.sourceVersion !== 'string' || raw.sourceVersion.length === 0) { return null; }
    if (typeof raw.columns !== 'number' || raw.columns <= 0) { return null; }
    if (typeof raw.rows !== 'number' || raw.rows <= 0) { return null; }
    if (typeof raw.cellStride !== 'number' || raw.cellStride <= 0) { return null; }
    if (typeof raw.glyphPad !== 'number' || raw.glyphPad < 0) { return null; }
    if (typeof raw.glyphSize !== 'number' || raw.glyphSize <= 0) { return null; }
    if (typeof raw.tileCells !== 'number' || raw.tileCells <= 0) { return null; }
    if (typeof raw.tilesPerRow !== 'number' || raw.tilesPerRow <= 0) { return null; }
    if (typeof raw.tileCount !== 'number' || raw.tileCount <= 0) { return null; }
    if (typeof raw.glyphCount !== 'number' || raw.glyphCount <= 0) { return null; }
    const totalBytes: number = typeof raw.totalBytes === 'number' && raw.totalBytes >= 0 ? raw.totalBytes : 0;
    const installedAt: number = typeof raw.installedAt === 'number' && raw.installedAt >= 0 ? raw.installedAt : 0;
    return {
      version: raw.version,
      packId: raw.packId,
      sourceVersion: raw.sourceVersion,
      columns: raw.columns,
      rows: raw.rows,
      cellStride: raw.cellStride,
      glyphPad: raw.glyphPad,
      glyphSize: raw.glyphSize,
      tileCells: raw.tileCells,
      tilesPerRow: raw.tilesPerRow,
      tileCount: raw.tileCount,
      glyphCount: raw.glyphCount,
      totalBytes,
      installedAt
    };
  } catch (_e) {
    return null;
  }
}

export function emojiTileCoord(sheetIndex: number, manifest: EmojiPackManifest): EmojiTileCoord {
  const sheetX: number = sheetIndex % manifest.columns;
  const sheetY: number = Math.floor(sheetIndex / manifest.columns);
  const tileCol: number = Math.floor(sheetX / manifest.tileCells);
  const tileRow: number = Math.floor(sheetY / manifest.tileCells);
  const tileId: number = tileRow * manifest.tilesPerRow + tileCol;
  const localX: number = sheetX - tileCol * manifest.tileCells;
  const localY: number = sheetY - tileRow * manifest.tileCells;
  const srcLeft: number = localX * manifest.cellStride + manifest.glyphPad;
  const srcTop: number = localY * manifest.cellStride + manifest.glyphPad;
  return {
    tileId,
    srcLeft,
    srcTop,
    srcRight: srcLeft + manifest.glyphSize,
    srcBottom: srcTop + manifest.glyphSize
  };
}

export function createDefaultAppleManifest(
  glyphCount: number,
  totalBytes: number,
  installedAt: number
): EmojiPackManifest {
  return {
    version: EMOJI_PACK_MANIFEST_VERSION,
    packId: EMOJI_PACK_APPLE,
    sourceVersion: EMOJI_APPLE_SOURCE_VERSION,
    columns: APPLE_SHEET_COLUMNS,
    rows: APPLE_SHEET_ROWS,
    cellStride: APPLE_SHEET_CELL_STRIDE,
    glyphPad: APPLE_SHEET_GLYPH_PAD,
    glyphSize: APPLE_SHEET_GLYPH_SIZE,
    tileCells: APPLE_SHEET_TILE_CELLS,
    tilesPerRow: APPLE_SHEET_TILES_PER_ROW,
    tileCount: APPLE_SHEET_TILE_COUNT,
    glyphCount,
    totalBytes,
    installedAt
  };
}

export class EmojiSpriteTable {
  private glyphs: Map<string, number> = new Map<string, number>();
  // 64 KB direct-indexed table: maps first UTF-16 code unit -> max emoji sequence length (0 = not a starter).
  // Gives O(1) zero-allocation fast-skip for ASCII/CJK/Latin text.
  private leadMaxLen: Uint8Array = new Uint8Array(65536);

  get size(): number {
    return this.glyphs.size;
  }

  static fromCompactText(compactText: string): EmojiSpriteTable {
    const table: EmojiSpriteTable = new EmojiSpriteTable();
    table.loadCompactText(compactText);
    return table;
  }

  loadCompactText(compactText: string): void {
    this.glyphs.clear();
    this.leadMaxLen.fill(0);
    let pos: number = 0;
    const total: number = compactText.length;
    while (pos < total) {
      let nl: number = compactText.indexOf('\n', pos);
      if (nl < 0) { nl = total; }
      const tab: number = compactText.indexOf('\t', pos);
      if (tab > pos && tab < nl) {
        const emoji: string = compactText.substring(pos, tab);
        const idx: number = parseInt(compactText.substring(tab + 1, nl), 10);
        if (emoji.length > 0 && Number.isFinite(idx) && idx >= 0) {
          this.glyphs.set(emoji, idx);
          const lead: number = emoji.charCodeAt(0);
          const clampedLen: number = emoji.length > 255 ? 255 : emoji.length;
          if (clampedLen > this.leadMaxLen[lead]) {
            this.leadMaxLen[lead] = clampedLen;
          }
        }
      }
      pos = nl + 1;
    }
  }

  lookupExact(emoji: string): number {
    if (emoji.length === 0 || this.glyphs.size === 0 || isPlainTextDefaultSingle(emoji)) { return -1; }
    const direct: number | undefined = this.glyphs.get(emoji);
    if (direct !== undefined) { return direct; }
    if (emoji.indexOf('\uFE0E') >= 0) { return -1; }
    const withVs16: number | undefined = this.glyphs.get(`${emoji}\uFE0F`);
    if (withVs16 !== undefined) { return withVs16; }
    if (emoji.indexOf('\uFE0F') >= 0) {
      const stripped: string = stripEmojiVariationSelector(emoji);
      if (!isPlainTextDefaultSingle(stripped)) {
        const alt: number | undefined = this.glyphs.get(stripped);
        if (alt !== undefined) { return alt; }
      }
    }
    return -1;
  }

  private matchAt(input: string, index: number, len: number): number {
    const code: number = input.charCodeAt(index);
    const maxLen: number = this.leadMaxLen[code];
    if (maxLen === 0) { return 0; }
    // Fast-skip plain ASCII digits, '#', '*' unless followed by keycap combiner U+20E3.
    if (code <= 0x0039) {
      const hasKeycap: boolean = (index + 1 < len && input.charCodeAt(index + 1) === KEYCAP_COMBINER) ||
        (index + 2 < len && input.charCodeAt(index + 1) === VARIATION_EMOJI &&
          input.charCodeAt(index + 2) === KEYCAP_COMBINER);
      if (!hasKeycap) { return 0; }
    }
    const upper: number = Math.min(maxLen, len - index);
    for (let l: number = upper; l >= 1; l--) {
      if (index + l < len && input.charCodeAt(index + l) === VARIATION_TEXT) {
        continue;
      }
      const candidate: string = input.substring(index, index + l);
      if (this.glyphs.has(candidate)) {
        return l;
      }
    }
    return 0;
  }

  containsEmoji(input: string): boolean {
    const len: number = input.length;
    if (len === 0 || this.glyphs.size === 0) { return false; }
    let i: number = 0;
    while (i < len) {
      const code: number = input.charCodeAt(i);
      if (this.leadMaxLen[code] !== 0) {
        if (this.matchAt(input, i, len) > 0) { return true; }
      }
      if (code >= 0xD800 && code <= 0xDBFF && i + 1 < len) {
        i += 2;
      } else {
        i += 1;
      }
    }
    return false;
  }

  // Returns null if input contains no pack emojis (zero allocations on the fast path).
  scan(input: string): EmojiTextSegment[] | null {
    const len: number = input.length;
    if (len === 0 || this.glyphs.size === 0) { return null; }
    let segments: EmojiTextSegment[] | null = null;
    let textStart: number = 0;
    let i: number = 0;
    while (i < len) {
      const code: number = input.charCodeAt(i);
      if (this.leadMaxLen[code] !== 0) {
        const matchedLen: number = this.matchAt(input, i, len);
        if (matchedLen > 0) {
          if (segments === null) {
            segments = [];
          }
          if (i > textStart) {
            segments.push({
              isEmoji: false,
              text: input.substring(textStart, i),
              start: textStart,
              end: i,
              sheetIndex: -1
            });
          }
          const emojiText: string = input.substring(i, i + matchedLen);
          const sheetIndex: number = this.glyphs.get(emojiText) ?? -1;
          segments.push({
            isEmoji: true,
            text: emojiText,
            start: i,
            end: i + matchedLen,
            sheetIndex
          });
          i += matchedLen;
          textStart = i;
          continue;
        }
      }
      if (code >= 0xD800 && code <= 0xDBFF && i + 1 < len) {
        i += 2;
      } else {
        i += 1;
      }
    }
    if (segments === null) { return null; }
    if (textStart < len) {
      segments.push({
        isEmoji: false,
        text: input.substring(textStart, len),
        start: textStart,
        end: len,
        sheetIndex: -1
      });
    }
    return segments;
  }
}
