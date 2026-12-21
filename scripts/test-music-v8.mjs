import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';

const musicDir = 'entry/src/main/ets/pages/music';
const styleFile = 'entry/src/main/ets/util/musicCenterStyle.ets';
const favoriteFlowFile = 'entry/src/main/ets/pages/chat/AudioFavoriteFlow.ets';
const resRoot = 'entry/src/main/resources';

// 1. Zero blur/backdropBlur/backgroundBlurStyle across all Music Center UI files & style helper.
const musicFiles = fs.readdirSync(musicDir)
  .filter((name) => name.endsWith('.ets'))
  .map((name) => path.join(musicDir, name));
musicFiles.push(styleFile);

for (const file of musicFiles) {
  const src = fs.readFileSync(file, 'utf8');
  assert.doesNotMatch(
    src,
    /\.\s*(?:backgroundBlurStyle|backdropBlur|blur)\s*\(/,
    `${file} must not apply blur modifiers`
  );
}

// 2. MusicCenterPage: no glow(), Scroll views clip(true), tabs hidden in detail view, delete confirm wired.
const pageSrc = fs.readFileSync(path.join(musicDir, 'MusicCenterPage.ets'), 'utf8');
assert.doesNotMatch(pageSrc, /\bglow\s*\(/, 'MusicCenterPage must not retain glow()');
assert.doesNotMatch(pageSrc, /musicGlowColors/, 'MusicCenterPage must not reference musicGlowColors');
assert.match(pageSrc, /if\s*\(this\.detailId\s*===\s*''\)\s*\{\s*this\.tabsBar\(\);/, 'tabsBar must be hidden in detail view');
assert.match(pageSrc, /SHEET_DELETE_CONFIRM/, 'MusicCenterPage must wire SHEET_DELETE_CONFIRM');
assert.match(pageSrc, /MusicDeleteConfirmDialog/, 'MusicCenterPage must render MusicDeleteConfirmDialog');
const clipMatches = pageSrc.match(/\.clip\(true\)/g) ?? [];
assert.ok(clipMatches.length >= 3, `Expected >= 3 .clip(true) calls in MusicCenterPage, got ${clipMatches.length}`);
assert.doesNotMatch(pageSrc, /\.clip\(false\)/, 'MusicCenterPage must not use .clip(false)');

// 3. MusicCollectionMosaic: strictly cache-only (no network/resolver fetches).
const mosaicSrc = fs.readFileSync(path.join(musicDir, 'MusicCollectionMosaic.ets'), 'utf8');
assert.doesNotMatch(mosaicSrc, /resolveMusicTracks/, 'MusicCollectionMosaic must never call resolveMusicTracks');
assert.doesNotMatch(mosaicSrc, /ensureMusicCover/, 'MusicCollectionMosaic must never call ensureMusicCover');
assert.match(mosaicSrc, /cachedMusicTrack/, 'MusicCollectionMosaic must read cachedMusicTrack');
assert.match(mosaicSrc, /cachedMusicCover/, 'MusicCollectionMosaic must read cachedMusicCover');

// 4. AudioFavoriteFlow: V2 host wires onClose and existingNames without @Link.
const favSrc = fs.readFileSync(favoriteFlowFile, 'utf8');
assert.match(favSrc, /existingNames:/, 'AudioFavoriteFlow must pass existingNames to MusicCreateDialog');
assert.match(favSrc, /onClose:\s*\(\):\s*void\s*=>\s*\{\s*this\.close\(\);/, 'AudioFavoriteFlow must pass onClose to MusicAddToSheet');
const sheetsSrc = fs.readFileSync(path.join(musicDir, 'MusicSheets.ets'), 'utf8').replace(/\/\/.*$/gm, '');
assert.doesNotMatch(sheetsSrc, /@Link\b/, 'MusicSheets must not use @Link (AudioFavoriteFlow is @ComponentV2)');

// 5. All 20 locales parse cleanly and contain every new/updated V8 mc_* key.
const expectedLocales = [
  'ar', 'base', 'de', 'en_US', 'es', 'fa', 'fr', 'hi', 'id', 'it',
  'ja', 'ko', 'ms', 'pt', 'ru', 'th', 'tr', 'uk', 'vi', 'zh_Hant'
];
const requiredKeys = [
  'mc_shuffle', 'mc_info_off',
  'mc_empty_play_title', 'mc_empty_play_desc', 'mc_empty_play_cta', 'mc_empty_play_list',
  'mc_source_msg', 'mc_source_post', 'mc_longpost_no_collect',
  'mc_cast_switch_section', 'mc_cast_empty_sub', 'mc_playlist_source', 'mc_add_to_hint',
  'mc_create_duplicate', 'mc_empty_collections_title', 'mc_empty_collections_desc',
  'mc_detail_tracks', 'mc_detail_unavailable', 'mc_delete_confirm_title', 'mc_delete_confirm_desc',
  'mc_search_intro', 'mc_search_all_count', 'mc_search_library_count', 'mc_search_library_empty_sub',
  'mc_search_chatbot_btn', 'mc_search_chatbot_again', 'mc_search_chatbot_retry', 'mc_search_bot_note'
];
for (const locale of expectedLocales) {
  const filePath = path.join(resRoot, locale, 'element', 'string.json');
  const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'));
  const names = new Set(parsed.string.map((entry) => entry.name));
  for (const key of requiredKeys) {
    assert.ok(names.has(key), `${locale} missing string key ${key}`);
  }
}

console.log(`MUSIC V8 CONTRACT: PASS (${musicFiles.length} ets files, ${expectedLocales.length} locales, ${requiredKeys.length} keys)`);
