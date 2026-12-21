import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
const read = (rel) => fs.readFileSync(root + rel, 'utf8');

// 1. All 9 new routes exist in router_map.json and target .ets exports buildFunction.
const routerMap = JSON.parse(fs.readFileSync('entry/src/main/resources/base/profile/router_map.json', 'utf8'));
const expectedRoutes = [
  ['AppearanceAccentPage', 'src/main/ets/pages/main/AppearanceAccentPage.ets', 'AppearanceAccentPageBuilder'],
  ['AppearanceBubblePage', 'src/main/ets/pages/main/AppearanceBubblePage.ets', 'AppearanceBubblePageBuilder'],
  ['AppearanceMaterialPage', 'src/main/ets/pages/main/AppearanceMaterialPage.ets', 'AppearanceMaterialPageBuilder'],
  ['AppearanceEdgeBlurPage', 'src/main/ets/pages/main/AppearanceEdgeBlurPage.ets', 'AppearanceEdgeBlurPageBuilder'],
  ['AppearanceChatListPage', 'src/main/ets/pages/main/AppearanceChatListPage.ets', 'AppearanceChatListPageBuilder'],
  ['AppearanceIconPage', 'src/main/ets/pages/main/AppearanceIconPage.ets', 'AppearanceIconPageBuilder'],
  ['AppearanceAppBgPage', 'src/main/ets/pages/main/AppearanceBackgroundPage.ets', 'AppearanceAppBgPageBuilder'],
  ['AppearanceChatBgPage', 'src/main/ets/pages/main/AppearanceBackgroundPage.ets', 'AppearanceChatBgPageBuilder'],
  ['AccountColorsPage', 'src/main/ets/pages/main/AccountColorsPage.ets', 'AccountColorsPageBuilder']
];
for (const [name, sourceFile, buildFunction] of expectedRoutes) {
  const hit = routerMap.routerMap.find((r) => r.name === name);
  assert.ok(hit, `router_map.json missing ${name}`);
  assert.equal(hit.pageSourceFile, sourceFile, `${name} pageSourceFile mismatch`);
  assert.equal(hit.buildFunction, buildFunction, `${name} buildFunction mismatch`);
  const src = fs.readFileSync(`entry/${sourceFile}`, 'utf8');
  assert.match(src, new RegExp(`export function ${buildFunction}\\(`), `${sourceFile} must export ${buildFunction}`);
}

// 2. Zero blur modifiers on card surfaces across all Appearance pages and ChatSettingsPage.
const v8Pages = [
  'pages/main/AppearanceShared.ets',
  'pages/main/AppearanceAccentPage.ets',
  'pages/main/AppearanceBubblePage.ets',
  'pages/main/AppearanceMaterialPage.ets',
  'pages/main/AppearanceEdgeBlurPage.ets',
  'pages/main/AppearanceChatListPage.ets',
  'pages/main/AppearanceIconPage.ets',
  'pages/main/AppearanceBackgroundPage.ets',
  'pages/main/AccountColorsPage.ets',
  'pages/main/ChatSettingsPage.ets'
];
for (const rel of v8Pages) {
  const src = read(rel);
  assert.doesNotMatch(src, /\.\s*(?:backgroundBlurStyle|backdropBlur|blur)\s*\(/, `${rel} must not apply blur modifiers on card surfaces`);
}

// 3. VM execution of AppearanceShared.ets pure helpers (including P2-08 cloud vs local detection).
const stored = new Map();
const resourceIds = new Map();
const ctx = vm.createContext({
  AppStorage: { get: (k) => stored.get(k), setOrCreate: (k, v) => stored.set(k, v) },
  $r: (name) => {
    if (!resourceIds.has(name)) { resourceIds.set(name, 200 + resourceIds.size); }
    return { id: resourceIds.get(name), name };
  },
  str: (key, ...args) => args.length > 0 ? `${key}:${args.join(',')}` : key,
  parseSnapshot: (raw) => raw ? JSON.parse(raw) : null,
  emptyChatBackground: () => ({ custom: false, colors: [], angle: 180, path: '', isPattern: false, imageOpacity: 1, bubbleOutColor: '' }),
  localWallpaperState: (path) => ({ custom: true, colors: [], angle: 180, path, isPattern: false, imageOpacity: 1, bubbleOutColor: '' }),
  defaultChatBackgroundSnapshot: (dark) => dark
    ? { custom: false, colors: ['#112233', '#223344'], angle: 135, path: '', isPattern: false, imageOpacity: 1, bubbleOutColor: '' }
    : { custom: false, colors: [], angle: 180, path: '', isPattern: false, imageOpacity: 1, bubbleOutColor: '' },
  slotIsApp: (slot) => slot.startsWith('app'),
  slotIsDark: (slot) => slot.endsWith('Dark'),
  wallpaperSlotKeys: (slot) => ({ state: `state_${slot}`, pattern: `pat_${slot}`, dim: `dim_${slot}` }),
  isUploadedWallpaperFile: (name) =>
    !name.endsWith('.thumb.jpg') &&
    (name.startsWith('local_bg_light_') || name.startsWith('local_bg_dark_') || name.startsWith('app_bg_')),
  KEY_LOCAL_BG_DARK: 'localBgDark',
  KEY_LOCAL_BG_LIGHT: 'localBgLight',
  defaultHexFor: () => '#3390EC',
  hexOrDefault: (raw, fb) => (raw && raw.startsWith('#') ? raw.toUpperCase() : fb),
  recomputeAppearance: () => {},
  setString: (k, v) => stored.set(k, v),
  THICKNESS_OFF: -3,
  THICKNESS_ULTRA_THIN: -2,
  THICKNESS_THIN: -1,
  THICKNESS_REGULAR: 0,
  THICKNESS_THICK: 1,
  THICKNESS_ULTRA_THICK: 2,
  LIGHT_SMOOTH: 'smooth',
  LIGHT_GENTLE: 'gentle',
  LIGHT_ADAPTIVE: 'adaptive',
  LIGHT_EXQUISITE: 'exquisite',
  SYSTEM_MATERIAL_APP_DEFAULT: -4,
  normalizeSystemMaterial: (v) => (Number.isInteger(v) && v >= -4 && v <= 2 ? v : -4),
  bubbleTintLevel: (v) => (Number.isInteger(v) && v >= -2 && v <= 2 ? v : 0)
});
function evalHelperFunctions(rel) {
  const src = read(rel);
  const ast = ts.createSourceFile(rel, src, ts.ScriptTarget.Latest, true);
  const keep = ast.statements
    .filter((s) =>
      (ts.isVariableStatement(s) && s.declarationList.declarations.some((d) =>
        ['AP_LIGHT_CHOICES'].includes(d.name.getText(ast)))) ||
      (ts.isFunctionDeclaration(s) && [
        'opacityPercentForLevel', 'opacityLabel', 'materialModeKindOf',
        'materialModeLabel', 'materialLightLabel', 'wallpaperFileNameOf',
        'wallpaperSlotSourceLabel', 'buildWallpaperThumbSpec',
        'useStickyAppearancePreview'
      ].includes(s.name?.text))
    )
    .map((s) => s.getText(ast).replace(/\bexport\s+/g, ''))
    .join('\n');
  const out = ts.transpileModule(keep, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  vm.runInContext(out, ctx, { filename: rel });
}
evalHelperFunctions('pages/main/AppearanceShared.ets');

assert.equal(ctx.opacityPercentForLevel(-2), 60);
assert.equal(ctx.opacityPercentForLevel(-1), 70);
assert.equal(ctx.opacityPercentForLevel(0), 80);
assert.equal(ctx.opacityPercentForLevel(1), 90);
assert.equal(ctx.opacityPercentForLevel(2), 95);
assert.equal(ctx.opacityLabel(false, 0), 'ap_material_opacity_solid');
assert.equal(ctx.opacityLabel(true, 0), 'ap_material_opacity_pct:80');
assert.equal(ctx.materialModeKindOf(-3), 0);
assert.equal(ctx.materialModeKindOf(-4), 1);
assert.equal(ctx.materialModeKindOf(0), 2);
assert.equal(ctx.materialModeLabel(-3), 'material_mode_solid');
assert.equal(ctx.materialModeLabel(-4), 'material_mode_balanced');
assert.equal(ctx.materialModeLabel(2), 'material_mode_immersive');
assert.equal(ctx.materialLightLabel('exquisite'), 'material_light_exquisite');
assert.equal(ctx.materialLightLabel('unknown'), 'material_light_adaptive');
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', null), 'ap_bg_source_system');
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', { colors: ['#112233'], path: '', isPattern: false, custom: false, angle: 180 }), 'ap_bg_source_solid');
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', { colors: ['#112233', '#445566'], path: '', isPattern: false, custom: false, angle: 180 }), 'ap_bg_source_gradient');
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', { colors: ['#112233'], path: '/p.svg', isPattern: true, custom: false, angle: 180 }), 'ap_bg_source_pattern');
// P2-08: cloud wallpaper with custom=true MUST be labeled photo, not local.
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', { colors: [], path: '/tdlib/wallpapers/12345.jpg', isPattern: false, custom: true, angle: 180 }), 'ap_bg_source_photo');
assert.equal(ctx.wallpaperSlotSourceLabel('appLight', { colors: [], path: '/files/app_bg_light_999.jpg', isPattern: false, custom: true, angle: 180 }), 'ap_bg_source_local');
stored.set('localBgLight', '/files/local_bg_light_1.jpg');
assert.equal(ctx.wallpaperSlotSourceLabel('chatLight', null), 'ap_bg_source_local');
const patternThumb = ctx.buildWallpaperThumbSpec({ colors: ['#111111', '#222222'], angle: 90, path: '/p.svg', isPattern: true });
assert.equal(patternThumb.has, true);
assert.equal(patternThumb.path, '');
assert.equal(patternThumb.colors.length, 2);
assert.equal(patternThumb.colors[1][1], 1);
assert.equal(ctx.useStickyAppearancePreview(390, 844), true);
assert.equal(ctx.useStickyAppearancePreview(840, 600), false);
assert.equal(ctx.useStickyAppearancePreview(390, 560), false);

// 4. Risk #1: dropLocalForChatSlot() only runs inside .then(...) after remote success.
for (const rel of ['pages/main/AppearanceBackgroundPage.ets', 'pages/main/ChatBackgroundPage.ets']) {
  const src = read(rel);
  const solidIdx = src.indexOf('applySolidDefaultBackground(');
  assert.ok(solidIdx > 0, `${rel} calls applySolidDefaultBackground`);
  const beforeSolid = src.slice(Math.max(0, solidIdx - 260), solidIdx);
  assert.doesNotMatch(beforeSolid, /dropLocalForChatSlot\(/, `${rel} must not drop local override before applySolidDefaultBackground succeeds`);
  const resetIdx = src.indexOf('resetDefaultBackground(');
  assert.ok(resetIdx > 0, `${rel} calls resetDefaultBackground`);
  const beforeReset = src.slice(Math.max(0, resetIdx - 260), resetIdx);
  assert.doesNotMatch(beforeReset, /dropLocalForChatSlot\(/, `${rel} must not drop local override before resetDefaultBackground succeeds`);
}

// 5. Risk #5: AppearanceEdgeBlurPage does not gate chat edge blur on systemMaterialLevel.
const edgeBlurPage = read('pages/main/AppearanceEdgeBlurPage.ets')
  .replace(/\/\/[^\n]*/g, '')
  .replace(/\/\*[\s\S]*?\*\//g, '');
assert.doesNotMatch(edgeBlurPage, /\bchatMaterialEnabled\b|\bsystemMaterialLevel\b/);

// 6. Draft-only color editing on V8 Accent & Bubble pages; legacy AppearanceCards restores raw ''.
for (const rel of ['pages/main/AppearanceAccentPage.ets', 'pages/main/AppearanceBubblePage.ets']) {
  const src = read(rel);
  const onChangeMatch = src.match(/onChange:\s*\(hex:\s*string\):\s*void\s*=>\s*\{([\s\S]*?)\}/);
  assert.ok(onChangeMatch, `${rel} must define onChange handler`);
  assert.match(onChangeMatch[1], /this\.draftHex\s*=\s*hex/, `${rel} onChange must update draftHex`);
  assert.doesNotMatch(onChangeMatch[1], /applyAppearanceHex|setString/, `${rel} onChange must not persist before Confirm`);
}
const legacyCards = read('pages/main/AppearanceCards.ets');
assert.match(legacyCards, /pickerBeforeRaw\s*=\s*AppStorage\.get<string>\(key\)\s*\?\?\s*''/, 'AppearanceCards must snapshot raw string');
assert.match(legacyCards, /this\.pickerBeforeRaw/, 'AppearanceCards must restore raw string on cancel/dismiss');

// 7. Option A conditional sliders + no duplicate sliders in fullscreen preview.
const bgV8 = read('pages/main/AppearanceBackgroundPage.ets');
assert.match(bgV8, /if\s*\(\s*this\.currentIsPattern\(\)\s*\|\|\s*this\.showsDim\(\)\s*\)/);
assert.match(bgV8, /if\s*\(\s*this\.currentIsPattern\(\)\s*\)/);
assert.match(bgV8, /if\s*\(\s*this\.showsDim\(\)\s*\)/);
const fsStart = bgV8.indexOf('fullscreenModal()');
const fsEnd = bgV8.indexOf('localSheetBuilder()', fsStart);
assert.ok(fsStart > 0 && fsEnd > fsStart);
assert.doesNotMatch(bgV8.slice(fsStart, fsEnd), /\bSlider\s*\(/, 'fullscreenModal must not duplicate sliders');

// 8. Touch light writes both keys & solid mode collapses opacity rows.
const matPage = read('pages/main/AppearanceMaterialPage.ets');
assert.match(matPage, /setString\(KEY_MATERIAL_LIGHT,\s*value\)/);
assert.match(matPage, /setString\(KEY_MATERIAL_LIGHT_DARK,\s*value\)/);
assert.match(matPage, /if\s*\(\s*this\.modeKind\(\)\s*!==\s*0\s*\)/);

// 9. Review.md P1/P2 & Section 02/03 regression gates.
// Single .bindSheet per page on Material and Background pages.
assert.equal((matPage.match(/\.bindSheet\(/g) ?? []).length, 1, 'AppearanceMaterialPage must use a single .bindSheet');
assert.equal((bgV8.match(/\.bindSheet\(/g) ?? []).length, 1, 'AppearanceBackgroundPage must use a single .bindSheet');
// Material page uses 'control' surface (not 'menu') and observes KEY_POWER_ACTIVE.
assert.doesNotMatch(matPage, /surface:\s*'menu'/, 'AppearanceMaterialPage must use surface control');
assert.match(matPage, /surface:\s*'control'/);
assert.match(matPage, /KEY_POWER_ACTIVE/);
// P1-01 & P2-09: Bubble page uses AppearanceColorRow (no frozen parameterized colorRow) and conditional reset confirmation.
const bubblePage = read('pages/main/AppearanceBubblePage.ets');
assert.match(bubblePage, /AppearanceColorRow\(/);
assert.doesNotMatch(bubblePage, /@Builder\s*\n\s*colorRow\(/);
assert.match(bubblePage, /hasCustomBubbleColors\(\)/);
assert.match(bubblePage, /openResetConfirm\(\)/);
// P1-02 & P2-07: Both background pages validate downloaded files and isolate thumb load runs.
for (const rel of ['pages/main/AppearanceBackgroundPage.ets', 'pages/main/ChatBackgroundPage.ets']) {
  const src = read(rel);
  assert.match(src, /fs\.accessSync\(usable\)/, `${rel} must verify downloaded wallpaper file exists`);
  assert.match(src, /download returned empty path/, `${rel} must reject empty download path`);
  assert.match(src, /new ThumbLoadRun<GalleryRow>/, `${rel} must isolate thumbnail load runs`);
}
// P1-04: Explicit pendingAction (no fallback else reset) and detached local override cleanup.
assert.match(bgV8, /if\s*\(\s*this\.pendingAction\s*===\s*''\s*\|\|\s*this\.applyingId\s*!==\s*''\s*\)/);
assert.match(bgV8, /else if\s*\(\s*action\s*===\s*'followSystem'\s*\)/);
assert.match(bgV8, /cleanupDetachedLocalOverride\(/);
// P1-05 (2A): AccountColorsCard preview-first + explicit sync + retry on load failure.
assert.match(legacyCards, /syncToAccount\(/);
assert.match(legacyCards, /hasPendingChanges\(/);
assert.match(legacyCards, /selectionState\s*===\s*'error'/);
assert.match(legacyCards, /ap_account_colors_sync_cta/);
assert.match(legacyCards, /ap_account_colors_retry/);
// P2-06: Overview uses AppearanceWallpaperRow and EdgeBlur uses EdgeBlurPageRow.
const chatSettings = read('pages/main/ChatSettingsPage.ets');
assert.match(chatSettings, /AppearanceWallpaperRow\(/);
assert.doesNotMatch(chatSettings, /@Builder\s*\n\s*wallpaperNavRow\(/);
assert.match(edgeBlurPage, /EdgeBlurPageRow\(/);
assert.doesNotMatch(edgeBlurPage, /@Builder\s*\n\s*pageOverrideRow\(/);
// P2-09: ColorPickerSheet disables confirm on invalid HEX; AppearanceConfirmSheet uses COLOR_ON_PRIMARY.
const pickerSrc = read('pages/common/ColorPickerSheet.ets');
assert.match(pickerSrc, /canConfirm\(\)/);
assert.match(pickerSrc, /\.enabled\(this\.canConfirm\(\)\)/);
const sharedSrc = read('pages/main/AppearanceShared.ets');
assert.match(sharedSrc, /this\.destructive \? Color\.White : COLOR_ON_PRIMARY/);

// 10. Migrated settings & full-title keywords in SettingsPage.
const ixPage = read('pages/main/InteractionSettingsPage.ets');
assert.match(ixPage, /KEY_HIDE_PINNED_DEFAULT/);
assert.match(ixPage, /KEY_SEND_BY_ENTER/);
assert.match(ixPage, /this\.externalLinkAction !== EXT_LINK_COPY[\s\S]*?KEY_IN_APP_BROWSER/);
const powerPage = read('pages/main/PowerUsagePage.ets');
assert.match(powerPage, /KEY_REDUCE_ANIM/);
assert.match(powerPage, /AppearanceMaterialPage/);
const accountEdit = read('pages/main/AccountEditPage.ets');
assert.match(accountEdit, /AccountColorsPage/);
const settingsPage = read('pages/main/SettingsPage.ets');
assert.match(settingsPage, /item\.keywords/);
for (const key of [
  'chat_settings_hide_pinned', 'chat_settings_send_by_enter',
  'chat_settings_in_app_browser', 'chat_settings_reduce_anim',
  'accent_name_colour', 'accent_profile_colour', 'ap_display_mode',
  'ap_bubbles_title', 'ap_chat_list_title', 'ap_app_bg_title', 'ap_chat_bg_title'
]) {
  assert.match(settingsPage, new RegExp(`str\\('${key}'\\)`), `SettingsPage keywords must include str('${key}')`);
}

// 11. Preserved gate contracts.
assert.match(read('pages/main/ChatBackgroundPage.ets'), /private galleryEdgeBlur\(/);
for (const sym of ['THICKNESS_OPTIONS', 'TINT_OPTIONS', 'SYSTEM_MATERIAL_OPTIONS', 'systemMaterialIndex', 'systemMaterialSelectRow']) {
  assert.match(chatSettings, new RegExp(`\\b${sym}\\b`), `ChatSettingsPage must preserve ${sym}`);
}

// 12. Format placeholder integrity & full 20-locale coverage for all ap_* keys.
const baseRes = JSON.parse(fs.readFileSync('entry/src/main/resources/base/element/string.json', 'utf8'));
const baseAp = baseRes.string.filter((e) => e.name.startsWith('ap_'));
const placeholderShape = (s) => [...new Set((s.match(/%\d+\$[sd]/g) ?? []))].sort().join(',');
const allLocales = ['en_US', 'zh_Hant', 'ru', 'uk', 'fa', 'ar', 'id', 'ms', 'tr', 'vi', 'th', 'ja', 'ko', 'de', 'fr', 'es', 'pt', 'it', 'hi'];
for (const loc of allLocales) {
  const res = JSON.parse(fs.readFileSync(`entry/src/main/resources/${loc}/element/string.json`, 'utf8'));
  const byName = new Map(res.string.map((e) => [e.name, e.value]));
  for (const item of baseAp) {
    assert.ok(byName.has(item.name), `${loc} missing ${item.name}`);
    assert.equal(placeholderShape(byName.get(item.name)), placeholderShape(item.value),
      `${loc} ${item.name} placeholder mismatch`);
  }
  assert.equal(byName.get('ap_material_opacity_pct'), '%1$d%%', `${loc} ap_material_opacity_pct must use %1$d%%`);
}

// 13. Sticky-preview & fixed-header scroll clipping regression gates.
for (const rel of [
  'pages/main/AppearanceBackgroundPage.ets',
  'pages/main/AppearanceBubblePage.ets',
  'pages/main/AppearanceAccentPage.ets',
  'pages/main/AppearanceMaterialPage.ets',
  'pages/main/AppearanceEdgeBlurPage.ets',
  'pages/main/AppearanceChatListPage.ets'
]) {
  const src = read(rel);
  const start = src.indexOf('if (this.isStickyPreview())');
  assert.ok(start > 0, `${rel} missing sticky preview branch`);
  const end = src.indexOf('} else {', start);
  assert.ok(end > start, `${rel} missing non-sticky else branch`);
  const stickyBranch = src.slice(start, end);
  assert.match(stickyBranch, /\.clip\(true\)/, `${rel} sticky Scroll must clip(true)`);
  assert.doesNotMatch(stickyBranch, /\.clip\(false\)/, `${rel} sticky Scroll must not clip(false)`);
}
const stickerSrc = read('pages/main/StickerSetsPage.ets');
assert.match(stickerSrc, /\.clip\(true\);/, 'StickerSetsPage List must clip(true)');
assert.doesNotMatch(stickerSrc, /\.clip\(false\)/, 'StickerSetsPage must not clip(false)');
for (const rel of ['pages/profile/MemberPromotePage.ets', 'pages/profile/MemberRestrictPage.ets']) {
  const src = read(rel);
  const buildIdx = src.indexOf('build() {');
  assert.ok(buildIdx > 0, `${rel} missing build()`);
  const loadingIdx = src.indexOf("if (this.loadState === 'loading')", buildIdx);
  assert.ok(loadingIdx > buildIdx, `${rel} missing loading state branch`);
  const buildHead = src.slice(buildIdx, loadingIdx);
  assert.match(buildHead, /Stack\(\{\s*alignContent:\s*Alignment\.Top\s*\}\)\s*\{/, `${rel} build() must use floating-header Stack`);
  assert.doesNotMatch(buildHead, /this\.header\(\);/, `${rel} must not render duplicate header before loading branch`);
}

console.log(`PASS: Appearance V8 routes, P1/P2 review fixes, single bindSheet, draft-only color editing, 20-locale ap_* (${baseAp.length} keys), and preserved gates.`);
