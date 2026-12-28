// Unit + contract test suite for Wide Foldable (Pura X / Pura X Max / Pura X View) adaptation.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;

const root = 'entry/src/main/ets/';
const ctx = vm.createContext({
  Array, Math, Number, String, JSON, Object, Error,
  DOCK_MODE_BOTTOM: 'bottom',
  DOCK_MODE_LEFT_FLOATING: 'left_floating'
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

loadPure('util/layoutBreakpoint.ets', [
  'WIDTH_BP_XS', 'WIDTH_BP_SM', 'WIDTH_BP_MD', 'WIDTH_BP_LG', 'WIDTH_BP_XL',
  'HEIGHT_BP_SM', 'HEIGHT_BP_MD', 'HEIGHT_BP_LG',
  'widthBreakpointOfVp', 'heightBreakpointOfSize', 'isSmallSquare',
  'isSplitByBreakpoint', 'allowsRotationForDisplay'
]);
loadPure('util/wideFoldableAdapt.ets', [
  'COMPACT_IMMERSIVE_MAX_HEIGHT_VP',
  'isCompactHeightImmersive', 'isWideSheetViewport',
  'adaptiveMediaGridColumns', 'mediaGridColumnsTemplate',
  'compactQrSize', 'compactQrDialogPadding',
  'compactStickerAvatarSheetHeight', 'compactStickerPreviewBox',
  'computeVideoNoteRecorderMetrics'
]);
loadPure('util/mediaGrid.ets', [
  'MEDIA_GRID_COLS', 'MEDIA_GRID_GAP', 'MEDIA_GRID_MIN_CELL',
  'mediaCellSize', 'mediaFallbackContentWidth', 'mediaRowHeight'
]);

// ── 1. Pure math: compact-height immersive dock policy ─────────────────────
// Pura X outer (326x326, sm/md) -> true
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_SM, ctx.HEIGHT_BP_MD, 326), true);
// Pura X unfolded (440x707, sm/lg, height <= 720) -> true
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_SM, ctx.HEIGHT_BP_LG, 707), true);
// Pura X Max outer (459x672, sm/lg, height <= 720) -> true
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_SM, ctx.HEIGHT_BP_LG, 672), true);
// Normal tall phone (390x844, sm/lg, height > 720) -> false
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_SM, ctx.HEIGHT_BP_LG, 844), false);
// Pura X View (440x744, sm/lg, height > 720) -> false
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_SM, ctx.HEIGHT_BP_LG, 744), false);
// Pura X Max unfolded (939x664, lg/sm) -> false (split layout uses left dock)
assert.equal(ctx.isCompactHeightImmersive(ctx.WIDTH_BP_LG, ctx.HEIGHT_BP_SM, 664), false);

// ── 2. Pure math: adaptive media grid columns ──────────────────────────────
assert.equal(ctx.adaptiveMediaGridColumns(326), 3);
assert.equal(ctx.adaptiveMediaGridColumns(390), 3);
assert.equal(ctx.adaptiveMediaGridColumns(440), 4);
assert.equal(ctx.adaptiveMediaGridColumns(459), 4);
assert.equal(ctx.adaptiveMediaGridColumns(720), 5);
assert.equal(ctx.adaptiveMediaGridColumns(939), 5);
assert.equal(ctx.adaptiveMediaGridColumns(1100), 6);
assert.equal(ctx.mediaGridColumnsTemplate(5), '1fr 1fr 1fr 1fr 1fr');
// MediaGrid backward compatibility + multi-column fitting
for (const w of [391, 459, 720, 939, 1100]) {
  const cols = ctx.adaptiveMediaGridColumns(w);
  const content = ctx.mediaFallbackContentWidth(w);
  const cell = ctx.mediaCellSize(content, cols);
  assert.ok(cols * (cell + ctx.MEDIA_GRID_GAP) <= content, `cells overflow at width=${w}, cols=${cols}`);
}

// ── 3. Pure math: compact dialog & sheet sizing ────────────────────────────
assert.equal(ctx.compactQrSize(390, 844), 220);
assert.ok(ctx.compactQrSize(326, 326) <= 170 && ctx.compactQrSize(326, 326) >= 128);
assert.equal(ctx.compactQrDialogPadding(326, 326), 14);
assert.equal(ctx.compactQrDialogPadding(390, 844), 24);
assert.equal(ctx.compactStickerAvatarSheetHeight(844), 400);
assert.ok(ctx.compactStickerAvatarSheetHeight(326) < 280);
assert.equal(ctx.compactStickerPreviewBox(390, 844), 240);
assert.ok(ctx.compactStickerPreviewBox(326, 326) <= 220);
assert.equal(ctx.isWideSheetViewport(ctx.WIDTH_BP_SM), false);
assert.equal(ctx.isWideSheetViewport(ctx.WIDTH_BP_MD), true);
assert.equal(ctx.isWideSheetViewport(ctx.WIDTH_BP_LG), true);

// ── 4. Pure math: VideoNoteRecorder fits 326x326 outer screen & landscape ──
const outerMetrics = ctx.computeVideoNoteRecorderMetrics(326, 326, 28, 16);
assert.equal(outerMetrics.compact, true);
assert.ok(outerMetrics.previewSide < outerMetrics.ringSide);
const outerTotalH = 28 + outerMetrics.topBarHeight + outerMetrics.ringSide +
  outerMetrics.timerTopMargin + 18 + outerMetrics.hintTopMargin + 18 +
  outerMetrics.recordOuterSize + outerMetrics.bottomMargin;
assert.ok(outerTotalH <= 326, `Pura X outer recorder height ${outerTotalH} exceeded 326vp`);

const phoneMetrics = ctx.computeVideoNoteRecorderMetrics(390, 844, 44, 28);
assert.equal(phoneMetrics.compact, false);
assert.equal(phoneMetrics.previewSide, 260);
assert.equal(phoneMetrics.ringSide, 276);
assert.equal(phoneMetrics.recordOuterSize, 96);

const landscapeMetrics = ctx.computeVideoNoteRecorderMetrics(809, 376, 0, 16);
assert.equal(landscapeMetrics.compact, true);
const landscapeTotalH = landscapeMetrics.topBarHeight + landscapeMetrics.ringSide +
  landscapeMetrics.timerTopMargin + 18 + landscapeMetrics.hintTopMargin + 18 +
  landscapeMetrics.recordOuterSize + landscapeMetrics.bottomMargin;
assert.ok(landscapeTotalH <= 376, `Landscape recorder height ${landscapeTotalH} exceeded 376vp`);

// ── 5. Source contracts across all 5 adaptation items ──────────────────────
// Item 1: follow_desktop orientation policy
const moduleJson5 = fs.readFileSync('entry/src/main/module.json5', 'utf8');
assert.match(moduleJson5, /"orientation"\s*:\s*"follow_desktop"/,
  'EntryAbility must declare orientation: "follow_desktop" in module.json5');
const appOrientSrc = fs.readFileSync(root + 'util/appOrientation.ets', 'utf8');
assert.match(appOrientSrc, /window\.Orientation\.FOLLOW_DESKTOP/,
  'appOrientation.ets must default to window.Orientation.FOLLOW_DESKTOP');
const entryAbilitySrc = fs.readFileSync(root + 'entryability/EntryAbility.ets', 'utf8');
assert.match(entryAbilitySrc, /onForeground\(\):\s*void\s*\{[\s\S]{0,1200}applyDefaultOrientation\(this\.mainWin\)/,
  'EntryAbility.onForeground must sync default orientation');

// Item 2: VideoNoteRecorder fold & orientation refresh
const vnViewSrc = fs.readFileSync(root + 'pages/chat/VideoNoteRecorderView.ets', 'utf8');
assert.match(vnViewSrc, /foldDisplayModeChange/, 'VideoNoteRecorderView must listen to foldDisplayModeChange');
assert.match(vnViewSrc, /computeVideoNoteRecorderMetrics/, 'VideoNoteRecorderView must compute responsive metrics');
const vnSvcSrc = fs.readFileSync(root + 'services/VideoNoteRecorder.ets', 'utf8');
assert.match(vnSvcSrc, /refreshOrientation\(\)/, 'VideoNoteRecorder must expose refreshOrientation()');
assert.match(vnSvcSrc, /actualFront/, 'VideoNoteRecorder must report actualFront camera position');

// Item 3: Compact dialogs & zero hardcoded preferType: SheetType.BOTTOM
const qrSrc = fs.readFileSync(root + 'pages/common/QrDialog.ets', 'utf8');
assert.match(qrSrc, /constraintSize\(\{\s*maxHeight:\s*'90%'\s*\}\)/, 'QrDialog must clamp maxHeight');
assert.match(qrSrc, /compactQrSize/, 'QrDialog must scale QR dynamically');
const myProfSrc = fs.readFileSync(root + 'pages/main/MyProfilePage.ets', 'utf8');
assert.doesNotMatch(myProfSrc, /StickerAvatarDialog[\s\S]*\.height\(400\)/, 'StickerAvatarDialog must not hardcode .height(400)');
assert.match(myProfSrc, /compactStickerAvatarSheetHeight/, 'StickerAvatarDialog must use compactStickerAvatarSheetHeight');
for (const gaFile of [
  'pages/groupadmin/GroupInfoEditPage.ets',
  'pages/groupadmin/GroupInviteLinksPage.ets',
  'pages/groupadmin/GroupMembersManagePage.ets',
  'pages/groupadmin/GroupJoinRequestsPage.ets',
  'pages/groupadmin/GroupPinnedManagePage.ets'
]) {
  const src = fs.readFileSync(root + gaFile, 'utf8');
  assert.doesNotMatch(src, /preferType:\s*SheetType\.BOTTOM/, `${gaFile} must not hardcode SheetType.BOTTOM`);
  assert.match(src, /adaptiveSheetPreferTypeByWidth/, `${gaFile} must use adaptiveSheetPreferTypeByWidth`);
}

// Item 4: FolderStack hover-state layouts
for (const [relPath, stageId] of [
  ['pages/call/CallPage.ets', 'call_upper_stage'],
  ['pages/chat/MediaViewerOverlay.ets', 'viewer_media_stage'],
  ['pages/chat/LiveStreamViewerPage.ets', 'live_fullscreen_stage'],
  ['pages/chat/RtmpLiveStreamViewerPage.ets', 'rtmp_fullscreen_stage']
]) {
  const src = fs.readFileSync(root + relPath, 'utf8');
  assert.match(src, new RegExp(`FolderStack\\(\\{\\s*upperItems:\\s*\\['${stageId}'\\]\\s*\\}\\)`),
    `${relPath} must use FolderStack with upperItems ['${stageId}']`);
  assert.match(src, new RegExp(`\\.id\\('${stageId}'\\)`),
    `${relPath} must assign .id('${stageId}') to upper stage`);
  assert.match(src, /\.autoHalfFold\(true\)/, `${relPath} must enable autoHalfFold(true)`);
}

// Item 5: Adaptive media grids + compact-height immersive dock
const gsSrc = fs.readFileSync(root + 'pages/search/GlobalSearchPage.ets', 'utf8');
assert.match(gsSrc, /mediaGridColumnsTemplate\(this\.mediaGridColumns\(\)\)/,
  'GlobalSearchPage media grid must use adaptive columns template');
assert.match(gsSrc, /\.columnEnd\(this\.mediaGridColumns\(\)\s*-\s*1\)/,
  'GlobalSearchPage media pagination footer must span dynamic columns');
const mainTabSrc = fs.readFileSync(root + 'pages/chatlist/MainTabBody.ets', 'utf8');
assert.match(mainTabSrc, /isCompactHeightImmersive\(this\.widthBp,\s*this\.heightBp,\s*this\.screenH\)/,
  'MainTabBody must use isCompactHeightImmersive');
const mainScreenSrc = fs.readFileSync(root + 'pages/main/MainScreen.ets', 'utf8');
assert.match(mainScreenSrc, /isCompactHeightImmersive\(this\.widthBp,\s*this\.heightBp,\s*this\.screenH\)/,
  'MainScreen must use isCompactHeightImmersive');

console.log('PASS: Wide foldable adaptation (5 items: follow_desktop, VideoNoteRecorder, dialogs/sheets, FolderStack hover, media grids & compact dock).');
