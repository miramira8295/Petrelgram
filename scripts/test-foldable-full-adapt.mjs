// Full 12-item HarmonyOS Foldable (Bi-fold Mate X / Tri-fold Mate XT / Wide-fold Pura X / Flip Pocket) adaptation verification suite.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;

const root = 'entry/src/main/ets/';
const ctx = vm.createContext({
  Array, Math, Number, String, JSON, Object, Error, Date,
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
  'widthBreakpointOfVp', 'heightBreakpointOfSize', 'isSplitByBreakpoint'
]);
loadPure('util/splitMetrics.ets', [
  'FOLDER_RAIL_MIN_WINDOW_VP', 'FOLDER_RAIL_NAV_MIN',
  'showSplitFolderRail', 'splitNavMaxWidth', 'splitNavMinWidth', 'splitContentMinWidth'
]);
loadPure('util/mediaBox.ets', [
  'MEDIA_MAX_WIDTH', 'MEDIA_WIDE_COLUMN_VP', 'mediaThumbWidth', 'mediaBoxFor'
]);
loadPure('util/foldHover.ets', [
  'FOLD_STATUS_EXPANDED', 'FOLD_STATUS_FOLDED', 'FOLD_STATUS_HALF_FOLDED',
  'FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED', 'FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED',
  'shouldReopenCameraOnFoldStatus', 'computeFoldHoverMetrics'
]);
loadPure('util/foldContinuity.ets', [
  'shouldRestoreViewportAnchorOnWidthChange', 'computeListRestoreIndex', 'computeGridRestoreIndex'
]);
loadPure('util/chatWindowLaunch.ets', [
  'buildChatWindowParameters', 'parseChatWindowParams', 'supportsInAppMultiWindow'
]);
loadPure('util/externalWidgetSnapshot.ets', [
  'serializeExternalWidgetSnapshot', 'parseExternalWidgetSnapshot',
  'formatExternalUnreadBadge', 'buildExternalCardFormData'
]);
loadPure('util/handwriteExport.ets', [
  'isValidHandwriteRect', 'handwriteDraftFilePath', 'handwriteImageFilePath'
]);
loadPure('util/focusKeyNav.ets', [
  'KEY_CODE_ENTER', 'KEY_CODE_SPACE', 'KEY_CODE_ESCAPE', 'KEY_TYPE_DOWN', 'KEY_TYPE_UP',
  'isFocusActivateKey', 'shouldConsumeFocusActivateKeyDown', 'isFocusEscapeKey'
]);

const splitAt = (w, h, force = false) =>
  ctx.isSplitByBreakpoint(ctx.widthBreakpointOfVp(w), ctx.heightBreakpointOfSize(w, h), force, !(w > h));

// Item 1: md x md bi-fold unfolded & tri-fold M-state split in portrait and landscape
assert.equal(splitAt(711, 798), true, 'Mate X5 unfolded portrait must split');
assert.equal(splitAt(712, 776), true, 'Mate XTs M-state portrait must split');
assert.equal(splitAt(682, 744), true, 'Mate XT 2 RM-state portrait must split');
assert.equal(splitAt(809, 376), false, 'Landscape phone (#125) stays single-column');
assert.equal(splitAt(632, 924), false, 'Tall portrait tablet stays single-column');
assert.equal(splitAt(711, 798, true), false, 'forceSingleColumn overrides md x md split');

// Item 2: Tri-fold G-state (1061 / 1107vp) automatically enables 3-column folder rail
assert.equal(ctx.FOLDER_RAIL_MIN_WINDOW_VP, 1040);
assert.equal(ctx.showSplitFolderRail(1061, true, 1), true, 'Mate XT 2 G-state must enable 3-col rail');
assert.equal(ctx.showSplitFolderRail(1107, true, 2), true, 'Mate XTs G-state must enable 3-col rail');
assert.equal(ctx.showSplitFolderRail(1039, true, 2), false);
assert.ok(ctx.FOLDER_RAIL_NAV_MIN <= ctx.splitNavMaxWidth(1040));

// Item 3: mediaBox pure width cap (no deviceType === 'phone' exemption)
assert.equal(ctx.mediaThumbWidth(368, 0, 'phone'), 320);
assert.equal(ctx.mediaThumbWidth(711, 0, 'phone'), 280);
assert.equal(ctx.mediaThumbWidth(665, 0, 'phone'), 280);
assert.equal(ctx.mediaThumbWidth(960, 0, 'tablet'), 280);

// Item 4: EntryAbility systemDensityChange updates uiDensity
const entrySrc = fs.readFileSync(root + 'entryability/EntryAbility.ets', 'utf8');
assert.match(entrySrc, /systemDensityChange[\s\S]{0,1500}this\.uiDensity\s*=\s*nextDensity/);

// Item 5: Camera foldStatusChange on VideoNoteRecorderView & CallPage/CallSession
const vnSrc = fs.readFileSync(root + 'pages/chat/VideoNoteRecorderView.ets', 'utf8');
assert.match(vnSrc, /display\.on\('foldStatusChange'/);
assert.match(vnSrc, /FolderStack\(\{\s*upperItems:\s*\['video_note_upper_stage'\]\s*\}\)/);
const callSrc = fs.readFileSync(root + 'pages/call/CallPage.ets', 'utf8');
assert.match(callSrc, /display\.on\('foldStatusChange'/);
assert.match(callSrc, /refreshLocalCameraOnFold/);
assert.equal(ctx.shouldReopenCameraOnFoldStatus(ctx.FOLD_STATUS_EXPANDED, ctx.FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED), true);

// Item 6: Fold continuity across timeline, chat lists, contacts, search grid
const timelineSrc = fs.readFileSync(root + 'pages/chat/ChatTimelineSession.ets', 'utf8');
assert.match(timelineSrc, /shouldRestoreViewportAnchorOnWidthChange/);
const mainTabSrc = fs.readFileSync(root + 'pages/chatlist/MainTabBody.ets', 'utf8');
assert.match(mainTabSrc, /computeListRestoreIndex/);
const chatListViewSrc = fs.readFileSync(root + 'pages/chatlist/ChatListView.ets', 'utf8');
assert.match(chatListViewSrc, /computeListRestoreIndex/);
const gsSrc = fs.readFileSync(root + 'pages/search/GlobalSearchPage.ets', 'utf8');
assert.match(gsSrc, /computeGridRestoreIndex/);

// Item 7: Music player hover mode + crease calculation
const hover = ctx.computeFoldHoverMetrics(ctx.FOLD_STATUS_HALF_FOLDED, [{ left: 0, top: 1050, width: 2224, height: 120 }], 2220, (px) => px / 3);
assert.equal(hover.isHover, true);
assert.equal(hover.creaseTopVp, 350);
const musicCenterSrc = fs.readFileSync(root + 'pages/music/MusicCenterPage.ets', 'utf8');
assert.match(musicCenterSrc, /readCurrentFoldHoverMetrics/);
const musicPlayerSrc = fs.readFileSync(root + 'pages/music/MusicPlayerView.ets', 'utf8');
assert.match(musicPlayerSrc, /hoverPlayerContent/);

// Item 8: SheetType.POPUP + PopoverDialog + Contacts holding-hand FAB
const adaptSheetSrc = fs.readFileSync(root + 'util/adaptiveSheet.ets', 'utf8');
assert.match(adaptSheetSrc, /SheetType\.POPUP/);
assert.match(adaptSheetSrc, /shouldUsePopoverDialog/);
const popoverSrc = fs.readFileSync(root + 'pages/common/AdaptiveConfirmPopover.ets', 'utf8');
assert.match(popoverSrc, /PopoverDialog\(/);
const contactsSrc = fs.readFileSync(root + 'pages/main/ContactsPage.ets', 'utf8');
assert.match(contactsSrc, /ChatHoldingHand/);
assert.match(contactsSrc, /contactsHoldingFab/);

// Item 9: MultiWindowEntryInAPP + ChatWindowAbility isolated LocalStorage
const moduleJson5 = fs.readFileSync('entry/src/main/module.json5', 'utf8');
assert.match(moduleJson5, /"name"\s*:\s*"ChatWindowAbility"/);
assert.match(moduleJson5, /"launchType"\s*:\s*"multiton"/);
const chatHeaderSrc = fs.readFileSync(root + 'pages/chat/ChatHeader.ets', 'utf8');
assert.match(chatHeaderSrc, /MultiWindowEntryInAPP\(/);
assert.equal(ctx.supportsInAppMultiWindow(ctx.WIDTH_BP_MD, ctx.HEIGHT_BP_MD, false), true);
assert.equal(ctx.supportsInAppMultiWindow(ctx.WIDTH_BP_LG, ctx.HEIGHT_BP_SM, true), false);

// Item 10: Pocket / Nova Flip circular external widget
assert.match(moduleJson5, /"name"\s*:\s*"ExternalUnreadFormAbility"/);
const formCfg = JSON.parse(fs.readFileSync('entry/src/main/resources/base/profile/form_config.json', 'utf8'));
assert.ok(formCfg.forms[0].supportShapes.includes('circle'), 'form_config.json must support circle shape');
const snapRaw = ctx.serializeExternalWidgetSnapshot({ unreadTotal: 108, chats: [{ chatId: 7, title: 'TG', unread: 3, preview: 'hi' }], updatedAtMs: 1 });
assert.equal(ctx.buildExternalCardFormData(ctx.parseExternalWidgetSnapshot(snapRaw)).unreadBadge, '99+');

// Item 11: Pen Kit HandwriteComponent
const hwSrc = fs.readFileSync(root + 'pages/chat/HandwriteSketchSheet.ets', 'utf8');
assert.match(hwSrc, /HandwriteComponent\(/);
assert.match(hwSrc, /getThumbnail\(/);
assert.equal(ctx.isValidHandwriteRect(0, 0, 100, 200), true);

// Item 12: Keyboard focus navigation across core lists/rails
for (const rel of [
  'pages/chatlist/ChatRow.ets',
  'pages/chatlist/FolderTabButton.ets',
  'pages/main/SettingsEntryRow.ets',
  'pages/main/ContactsPage.ets'
]) {
  const src = fs.readFileSync(root + rel, 'utf8');
  assert.match(src, /isFocusActivateKey/, `${rel} must handle keyboard focus activation`);
  assert.match(src, /\.focusable\(/, `${rel} must set focusable`);
}

console.log('PASS: Full 12-item HarmonyOS foldable adaptation suite verified.');
