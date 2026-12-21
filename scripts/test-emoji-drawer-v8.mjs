import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';

const chatDir = 'entry/src/main/ets/pages/chat';
const read = (name) => fs.readFileSync(path.join(chatDir, name), 'utf8');
const stripComments = (src) => src.replace(/\/\/.*$/gm, '');

// 1. BottomDrawerShell exposes drawerRadius defaulting to 18; only emoji drawer passes 21.
const shell = read('BottomDrawerShell.ets');
assert.match(shell, /@Prop drawerRadius:\s*number\s*=\s*18/, 'BottomDrawerShell must default drawerRadius to 18');
assert.match(shell, /radius:\s*this\.drawerRadius/, 'BottomDrawerShell must pass drawerRadius to SystemGlassSurface');

const host = read('ChatComposerHost.ets');
const radiusMatches = host.match(/drawerRadius:\s*21/g) ?? [];
assert.equal(radiusMatches.length, 1, 'ChatComposerHost must pass drawerRadius: 21 only to the emoji drawer');
const attachShellMatch = host.match(/activeSlot === 'attach'[\s\S]*?BottomDrawerShell\(\{([\s\S]*?)\}\);/);
assert.ok(attachShellMatch, 'ChatComposerHost must render BottomDrawerShell for attach drawer');
assert.doesNotMatch(attachShellMatch[1], /drawerRadius/, 'Attach drawer must keep default radius 18');

// 2. EmojiPanel merges expand button into tab bar and expands content height by 36vp.
const panel = stripComments(read('EmojiPanel.ets'));
assert.match(panel, /panelHeight\s*-\s*EMOJI_TAB_BAR_HEIGHT\)/, 'EmojiPanel content height must drop -36');
assert.doesNotMatch(panel, /panelHeight\s*-\s*EMOJI_TAB_BAR_HEIGHT\s*-\s*36/, 'EmojiPanel must not subtract removed 36vp chevron row');
assert.match(panel, /const PACK_ROW_BAND:\s*number\s*=\s*44/, 'PACK_ROW_BAND must remain 44');
assert.match(panel, /const SWIPE_TAB_THRESHOLD:\s*number\s*=\s*60/, 'SWIPE_TAB_THRESHOLD must remain 60');
assert.match(panel, /\.parallelGesture\(PanGesture\(\{\s*direction:\s*PanDirection\.Vertical/, 'Tab bar must use parallelGesture vertical pan');
assert.equal((panel.match(/showActionHints:\s*true/g) ?? []).length, 2, 'Both StickerPicker instances in EmojiPanel must pass showActionHints: true');
assert.doesNotMatch(panel, /@Link\b/, 'EmojiPanel must not use @Link');

// 3. StickerPicker keeps virtualization, defaults showActionHints false, has sticky header, no NativeGlassHost/blur.
const sticker = stripComments(read('StickerPicker.ets'));
assert.match(sticker, /showActionHints:\s*boolean\s*=\s*false/, 'StickerPicker must default showActionHints to false');
assert.match(sticker, /LazyForEach\(this\.gridData/, 'StickerPicker must keep LazyForEach');
assert.match(sticker, /GridLayoutOptions/, 'StickerPicker must keep GridLayoutOptions');
assert.match(sticker, /\.cachedCount\(1\)/, 'StickerPicker must keep cachedCount(1)');
assert.match(sticker, /this\.showStickyHeader/, 'StickerPicker must render sticky header gated by showStickyHeader');
assert.doesNotMatch(sticker, /NativeGlassHost/, 'StickerPicker must not mount NativeGlassHost on pack strip search button');
assert.doesNotMatch(sticker, /\.\s*(?:backdropBlur|backgroundBlurStyle|blur)\s*\(/, 'StickerPicker must not apply blur modifiers');

// 4. StickerGridCell must not use @Reusable.
const cell = stripComments(read('StickerGridCell.ets'));
assert.doesNotMatch(cell, /@Reusable\b/, 'StickerGridCell must not use @Reusable');

// 5. GifPicker header identity diff + search results header + action hint.
const gif = stripComments(read('GifPicker.ets'));
assert.match(gif, /previous\[i\]\.header\s*!==\s*next\[i\]\.header/, 'GifDataSource.update must compare header identity');
assert.match(gif, /sp_search_results/, 'GifPicker must render sp_search_results header');
assert.match(gif, /emoji_hint_send/, 'GifPicker must render emoji_hint_send on first header');
assert.doesNotMatch(gif, /@Link\b/, 'GifPicker must not use @Link');

// 6. StickerPreviewDialog keeps HitTestMode.None & hold.bounds while adding release hints.
const preview = stripComments(read('StickerPreviewDialog.ets'));
assert.match(preview, /sp_preview_drag_hint/, 'StickerPreviewDialog must show drag hint');
assert.match(preview, /sp_preview_release_send/, 'StickerPreviewDialog must show release-to-send hint');
assert.match(preview, /HitTestMode\.None/, 'StickerPreviewDialog must preserve HitTestMode.None');
assert.match(preview, /this\.hold\.bounds\(/, 'StickerPreviewDialog must preserve hold.bounds()');

// 7. All 20 locales parse cleanly and contain all 7 new V8 keys.
const expectedLocales = [
  'ar', 'base', 'de', 'en_US', 'es', 'fa', 'fr', 'hi', 'id', 'it',
  'ja', 'ko', 'ms', 'pt', 'ru', 'th', 'tr', 'uk', 'vi', 'zh_Hant'
];
const requiredKeys = [
  'emoji_hint_input', 'emoji_hint_send', 'sp_search_custom_emoji',
  'sp_custom_emoji_section', 'sp_search_results',
  'sp_preview_drag_hint', 'sp_preview_release_send'
];
for (const locale of expectedLocales) {
  const filePath = path.join('entry/src/main/resources', locale, 'element', 'string.json');
  const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'));
  const names = new Set(parsed.string.map((entry) => entry.name));
  for (const key of requiredKeys) {
    assert.ok(names.has(key), `${locale} missing string key ${key}`);
  }
}

console.log(`EMOJI DRAWER V8 CONTRACT: PASS (6 ui files, ${expectedLocales.length} locales, ${requiredKeys.length} keys)`);
