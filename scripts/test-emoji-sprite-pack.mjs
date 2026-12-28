// Unit + contract test suite for Scheme A (TG Official / Apple Emoji WebP Sprite Pack).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;

const root = 'entry/src/main/ets/';
const ctx = vm.createContext({
  Map, Set, Array, Uint8Array, Math, Number, String, JSON, Object, Error, parseInt
});

function loadPure(relPath, exportsList) {
  const src = fs.readFileSync(root + relPath, 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '')
    .replace(/\bexport\s+/g, '');
  const js = ts.transpileModule(
    src + '\n' + exportsList.map((n) => `globalThis.${n} = ${n};`).join('\n'),
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
  ).outputText;
  vm.runInContext(js, ctx, { filename: relPath });
}

loadPure('util/emojiSpriteIndex.ets', [
  'EMOJI_PACK_SYSTEM', 'EMOJI_PACK_APPLE', 'EMOJI_PACK_MANIFEST_VERSION',
  'APPLE_SHEET_COLUMNS', 'APPLE_SHEET_ROWS', 'APPLE_SHEET_CELL_STRIDE',
  'APPLE_SHEET_GLYPH_PAD', 'APPLE_SHEET_GLYPH_SIZE', 'APPLE_SHEET_TILE_CELLS',
  'APPLE_SHEET_TILES_PER_ROW', 'APPLE_SHEET_TILE_COUNT',
  'normalizeEmojiPackId', 'decodeUnifiedHex', 'buildCompactGlyphIndex',
  'parseEmojiPackManifest', 'emojiTileCoord', 'createDefaultAppleManifest',
  'EmojiSpriteTable'
]);

// 1. Hex decoding & normalization.
assert.equal(ctx.normalizeEmojiPackId('apple'), 'apple');
assert.equal(ctx.normalizeEmojiPackId('system'), 'system');
assert.equal(ctx.normalizeEmojiPackId('unknown'), 'system');
assert.equal(ctx.normalizeEmojiPackId(undefined), 'system');

assert.equal(ctx.decodeUnifiedHex('1F600'), '😀');
assert.equal(ctx.decodeUnifiedHex('2764-FE0F'), '❤️');
assert.equal(ctx.decodeUnifiedHex('1F468-200D-1F469-200D-1F467-200D-1F466'), '👨‍👩‍👧‍👦');
assert.equal(ctx.decodeUnifiedHex('0031-FE0F-20E3'), '1️⃣');
assert.equal(ctx.decodeUnifiedHex('1F1E8-1F1F3'), '🇨🇳');
assert.equal(ctx.decodeUnifiedHex(''), '');
assert.equal(ctx.decodeUnifiedHex('ZZZZ'), '');

// 2. Build compact index from realistic emoji-datasource-apple entries.
const sampleEmojiJson = JSON.stringify([
  { unified: '1F600', non_qualified: null, sheet_x: 0, sheet_y: 0, has_img_apple: true },
  { unified: '1F525', non_qualified: null, sheet_x: 7, sheet_y: 7, has_img_apple: true },
  { unified: '2764-FE0F', non_qualified: '2764', sheet_x: 8, sheet_y: 0, has_img_apple: true },
  {
    unified: '1F44D',
    non_qualified: null,
    sheet_x: 10,
    sheet_y: 12,
    has_img_apple: true,
    skin_variations: {
      '1F3FD': { unified: '1F44D-1F3FD', non_qualified: null, sheet_x: 11, sheet_y: 12, has_img_apple: true }
    }
  },
  { unified: '1F468-200D-1F469-200D-1F467-200D-1F466', non_qualified: null, sheet_x: 20, sheet_y: 30, has_img_apple: true },
  { unified: '1F1E8-1F1F3', non_qualified: null, sheet_x: 5, sheet_y: 4, has_img_apple: true },
  { unified: '0031-FE0F-20E3', non_qualified: '0031-20E3', sheet_x: 2, sheet_y: 1, has_img_apple: true },
  { unified: '0023-FE0F-20E3', non_qualified: '0023-20E3', sheet_x: 3, sheet_y: 1, has_img_apple: true },
  { unified: '00A9-FE0F', non_qualified: '00A9', sheet_x: 61, sheet_y: 61, has_img_apple: true },
  { unified: '25B6-FE0F', non_qualified: '25B6', sheet_x: 56, sheet_y: 56, has_img_apple: true },
  // Entry without Apple image must be ignored
  { unified: '1F999', non_qualified: null, sheet_x: 1, sheet_y: 1, has_img_apple: false }
]);

const built = ctx.buildCompactGlyphIndex(sampleEmojiJson, 62);
assert.equal(built.glyphCount, 11, '10 base + 1 skin variation with has_img_apple=true');
assert.equal(built.maxSheetX, 61);
assert.equal(built.maxSheetY, 61);

const table = ctx.EmojiSpriteTable.fromCompactText(built.compactText);
assert.ok(table.size >= 11);

// 3. Zero-emoji fast path & false-positive prevention (ASCII digits, '#', text-default symbols, U+FE0E).
const plainTexts = [
  '',
  'Hello World 1234567890 #tag *bold*',
  '今天下午 14:30 开会，版本 1.7.3',
  '© 2026 Petrelgram ▶ 播放',
  '❤\uFE0E 文字心形不替换'
];
for (const txt of plainTexts) {
  assert.equal(table.containsEmoji(txt), false, `plain text must not match emoji: ${txt}`);
  assert.equal(table.scan(txt), null, `plain text scan must return null: ${txt}`);
}
assert.equal(table.lookupExact('🦙'), -1, 'has_img_apple=false must not be registered');

// 4. Positive matches: greedy longest match for ZWJ, skin tones, flags, keycaps, non-qualified ❤️/❤, qualified ©️/▶️.
assert.equal(table.lookupExact('😀'), 0);
assert.equal(table.lookupExact('❤️'), 8);
assert.equal(table.lookupExact('❤'), 8);
assert.equal(table.lookupExact('👍🏽'), 12 * 62 + 11);
assert.equal(table.lookupExact('👍'), 12 * 62 + 10);
assert.equal(table.lookupExact('©️'), 61 * 62 + 61);
assert.equal(table.lookupExact('©'), -1, 'unqualified copyright symbol stays plain text');

const mixed = '你好😀👍🏽👨‍👩‍👧‍👦🇨🇳1️⃣#️⃣©️❤!';
assert.equal(table.containsEmoji(mixed), true);
const segs = table.scan(mixed);
assert.ok(segs !== null);
assert.deepEqual(
  Array.from(segs, (s) => [s.isEmoji, s.text]),
  [
    [false, '你好'],
    [true, '😀'],
    [true, '👍🏽'],
    [true, '👨‍👩‍👧‍👦'],
    [true, '🇨🇳'],
    [true, '1️⃣'],
    [true, '#️⃣'],
    [true, '©️'],
    [true, '❤'],
    [false, '!']
  ],
  'greedy longest-match must keep ZWJ, skin tone, flag, keycaps, and qualified symbols intact'
);

// Non-qualified keycap 1\u20E3 also matches cleanly, while plain 1 does not.
const keycapSegs = table.scan('第1名 1\u20E3');
assert.deepEqual(
  Array.from(keycapSegs, (s) => [s.isEmoji, s.text]),
  [[false, '第1名 '], [true, '1\u20E3']]
);

// 5. Tile coordinate math across corners, tile boundaries, and edge tiles (396x396).
const plain = (o) => JSON.parse(JSON.stringify(o));
const manifest = ctx.createDefaultAppleManifest(3783, 4500000, 1700000000000);
const parsedManifest = ctx.parseEmojiPackManifest(JSON.stringify(manifest));
assert.deepEqual(plain(parsedManifest), plain(manifest));
assert.equal(ctx.parseEmojiPackManifest('{bad json'), null);
assert.equal(ctx.parseEmojiPackManifest(JSON.stringify({ version: 999 })), null);

assert.deepEqual(plain(ctx.emojiTileCoord(0, manifest)), {
  tileId: 0, srcLeft: 1, srcTop: 1, srcRight: 65, srcBottom: 65
});
assert.deepEqual(plain(ctx.emojiTileCoord(7 * 62 + 7, manifest)), {
  tileId: 0, srcLeft: 7 * 66 + 1, srcTop: 7 * 66 + 1, srcRight: 7 * 66 + 65, srcBottom: 7 * 66 + 65
});
assert.deepEqual(plain(ctx.emojiTileCoord(8, manifest)), {
  tileId: 1, srcLeft: 1, srcTop: 1, srcRight: 65, srcBottom: 65
});
const lastCell = plain(ctx.emojiTileCoord(61 * 62 + 61, manifest));
assert.deepEqual(lastCell, {
  tileId: 63, srcLeft: 5 * 66 + 1, srcTop: 5 * 66 + 1, srcRight: 5 * 66 + 65, srcBottom: 5 * 66 + 65
});
assert.ok(lastCell.srcRight <= 396 && lastCell.srcBottom <= 396, 'edge tile crop must stay inside 396x396 tile');

// 6. Contract checks: router, zero blur on AppearanceEmojiPage, EntryAbility wiring, zero bundled rawfile assets.
const routerMap = JSON.parse(fs.readFileSync('entry/src/main/resources/base/profile/router_map.json', 'utf8'));
const emojiRoute = routerMap.routerMap.find((r) => r.name === 'AppearanceEmojiPage');
assert.ok(emojiRoute, 'router_map.json must register AppearanceEmojiPage');
assert.equal(emojiRoute.pageSourceFile, 'src/main/ets/pages/main/AppearanceEmojiPage.ets');
assert.equal(emojiRoute.buildFunction, 'AppearanceEmojiPageBuilder');

const emojiPageSrc = fs.readFileSync(root + 'pages/main/AppearanceEmojiPage.ets', 'utf8');
assert.match(emojiPageSrc, /export function AppearanceEmojiPageBuilder\(/);
assert.doesNotMatch(emojiPageSrc, /\.\s*(?:backgroundBlurStyle|backdropBlur|blur)\s*\(/, 'AppearanceEmojiPage must not apply blur modifiers');

const chatSettingsSrc = fs.readFileSync(root + 'pages/main/ChatSettingsPage.ets', 'utf8');
assert.match(chatSettingsSrc, /openSubPage\('AppearanceEmojiPage'\)/);

const abilitySrc = fs.readFileSync(root + 'entryability/EntryAbility.ets', 'utf8');
assert.match(abilitySrc, /emojiPackStore\.init\(this\.context\)/);
assert.match(abilitySrc, /emojiPackStore\.trimMemory\(\)/);

const rawfileDir = 'entry/src/main/resources/rawfile';
if (fs.existsSync(rawfileDir)) {
  const rawFiles = fs.readdirSync(rawfileDir);
  assert.ok(!rawFiles.some((f) => /emoji/i.test(f)), 'HAP rawfile must not bundle emoji sprite sheets');
}

// 7. Validate all 25 ap_emoji_* i18n keys and placeholders across all 20 locales.
const allLocales = [
  'base', 'en_US', 'zh_Hant', 'ru', 'uk', 'fa', 'ar', 'id', 'ms', 'tr',
  'vi', 'th', 'ja', 'ko', 'de', 'fr', 'es', 'pt', 'it', 'hi'
];
const expectedEmojiKeys = [
  'ap_emoji_title', 'ap_emoji_section_style', 'ap_emoji_section_storage',
  'ap_emoji_style_system', 'ap_emoji_style_system_short', 'ap_emoji_style_system_sub',
  'ap_emoji_style_apple', 'ap_emoji_style_apple_short', 'ap_emoji_apple_not_downloaded',
  'ap_emoji_apple_installed_sub', 'ap_emoji_download', 'ap_emoji_retry',
  'ap_emoji_downloading_pct', 'ap_emoji_processing_pct', 'ap_emoji_download_failed',
  'ap_emoji_download_done', 'ap_emoji_storage_title', 'ap_emoji_storage_sub',
  'ap_emoji_delete_pack', 'ap_emoji_delete_confirm_title', 'ap_emoji_delete_confirm_msg',
  'ap_emoji_deleted_toast', 'ap_emoji_preview_in', 'ap_emoji_preview_out', 'ap_emoji_footer_note'
];
const placeholdersOf = (s) => (s.match(/%(\d+\$)?[sd]|%%/g) || []).sort().join(',');
const baseMap = new Map(
  JSON.parse(fs.readFileSync('entry/src/main/resources/base/element/string.json', 'utf8')).string
    .map((e) => [e.name, e.value])
);
for (const loc of allLocales) {
  const arr = JSON.parse(fs.readFileSync(`entry/src/main/resources/${loc}/element/string.json`, 'utf8')).string;
  const m = new Map(arr.map((e) => [e.name, e.value]));
  for (const key of expectedEmojiKeys) {
    assert.ok(m.has(key) && m.get(key).length > 0, `${loc} missing ${key}`);
    assert.equal(placeholdersOf(m.get(key)), placeholdersOf(baseMap.get(key)), `${loc} placeholder mismatch on ${key}`);
  }
}

// 8. Active Apple emoji pack end-to-end test inside DrawnRichTextLayout (link offset projection,
//    concealed spoiler hides standard emoji, revealed spoiler paints tile, time reserve intact).
const activeRowMod = await import('./test-drawn-text-row.mjs');
const rctx = activeRowMod.ctx;
rctx.emojiPackStore = {
  isActive: () => true,
  environmentKey: () => 'apple:1',
  scan: (t) => table.scan(t),
  coordForSheetIndex: (idx) => ctx.emojiTileCoord(idx, manifest),
  getTileSync: (tileId) => (tileId === 0 ? { id: 'pm_tile_0' } : null),
  ensureTileLoaded: (tileId, cb) => { loadedTiles.push(tileId); if (cb) pendingCbs.push(cb); }
};
const loadedTiles = [];
const pendingCbs = [];
rctx.drawing.SamplingOptions = class { constructor(mode) { this.mode = mode; } };
rctx.drawing.FilterMode = { FILTER_MODE_LINEAR: 1 };
rctx.drawing.SrcRectConstraint = { STRICT: 0 };
const emojiTextSrc = fs.readFileSync(root + 'pages/chat/DrawnEmojiText.ets', 'utf8')
  .replace(/^import\s[\s\S]*?;\r?\n/gm, '')
  .replace(/\bexport\s+/g, '');
vm.runInContext(
  ts.transpileModule(
    emojiTextSrc + '\nObject.assign(globalThis, { DrawnRichTextLayouts, emojiPackEnvKey, emojiPackIsActive, emojiBoxSizePx, scanPackEmoji, addEmojiSegmentedText, resolveEmojiGlyphs, buildEmojiGlyphFromRect, paintEmojiGlyphs, makeEmojiPaintCallback });',
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
  ).outputText,
  rctx,
  { filename: 'pages/chat/DrawnEmojiText.ets' }
);
const entity = (kind, offset, length, more = {}) => ({ offset, length, type: { '@type': 'textEntityType' + kind, ...more } });
const richSources = new rctx.DrawnRichSourceCache();
// "😀 link ❤️ secret🔥" -> emoji at 0..2, link "link" at 3..7, emoji ❤️ at 8..10, spoiler "secret🔥" at 11..19
const msgText = '😀 link ❤️ secret🔥';
const msgEntities = [
  entity('TextUrl', 3, 4, { url: 'https://petrel.test' }),
  entity('Spoiler', 11, 8)
];
const richSrc = richSources.prepare(msgText, msgEntities);
assert.ok(richSrc);
const richLayouts = new rctx.DrawnRichTextLayouts();
const baseSpec = {
  source: richSrc, maxWidthVp: 320, minWidthVp: 0, fontSize: 16,
  reserve: ' 12:00 ', foreground: 'black', accent: 'blue', environment: 'e1'
};
const hiddenPlan = richLayouts.prepare(activeRowMod.ui, { ...baseSpec, spoilersRevealed: false });
const linkHits = hiddenPlan.hits.filter((h) => h.link.url === 'https://petrel.test');
assert.ok(linkHits.length >= 1, 'link hit preserved after std emoji placeholder');
assert.ok(linkHits[0].x > 0, 'link x must follow the preceding 😀 placeholder');
const drawCalls = [];
const fakeCanvas = {
  save() {}, restore() {}, translate() {}, attachBrush() {}, detachBrush() {}, drawRoundRect() {}, drawRect() {},
  drawImageRectWithSrc(pm, src, dst, _s, constraint) {
    drawCalls.push({ pm, src: { ...src }, dst: { ...dst }, constraint });
  }
};
hiddenPlan.paragraph.paint(fakeCanvas, 0, 0, () => {});
// Tile 0 (😀) was cached -> 1 drawImageRectWithSrc call; ❤️ is on tile 1 (not cached -> queued decode, fallback painted);
// 🔥 is inside concealed spoiler -> must NOT draw!
assert.equal(drawCalls.length, 1, 'only unhidden cached 😀 should draw via drawImageRectWithSrc');
assert.equal(drawCalls[0].pm.id, 'pm_tile_0');
assert.equal(drawCalls[0].constraint, 0, 'must pass SrcRectConstraint.STRICT');
assert.deepEqual(loadedTiles, [1], 'uncached tile 1 (❤️) must trigger async decode; concealed 🔥 must not');

// Reveal spoiler: now 🔥 (tile 0) also draws -> 2 drawImageRectWithSrc calls!
drawCalls.length = 0;
const revealedPlan = richLayouts.prepare(activeRowMod.ui, { ...baseSpec, spoilersRevealed: true });
revealedPlan.paragraph.paint(fakeCanvas, 0, 0, () => {});
assert.equal(drawCalls.length, 2, 'revealed spoiler must draw both 😀 and 🔥 from cached tile 0');

console.log('PASS: emojiSpriteIndex unit tests + 20-locale i18n + active DrawnRichTextLayout end-to-end.');
