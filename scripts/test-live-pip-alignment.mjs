#!/usr/bin/env node
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');

function read(relPath) {
  return readFileSync(resolve(ROOT, relPath), 'utf8');
}

const liveFloating = read('entry/src/main/ets/pages/chat/LiveFloatingWindow.ets');
assert.equal(liveFloating.includes('OverlayManager'), false, 'LiveFloatingWindow must not import/use OverlayManager');
assert.equal(liveFloating.includes('FloatingLiveOverlay'), false, 'LiveFloatingWindow must not define FloatingLiveOverlay');
assert.equal(liveFloating.includes('buildFloatingLiveOverlay'), false, 'LiveFloatingWindow must not define buildFloatingLiveOverlay');
assert.equal(liveFloating.includes('decideHeadlessLivePipStopAction'), true, 'LiveFloatingWindow must use decideHeadlessLivePipStopAction');
assert.equal(liveFloating.includes('startSystemPipSeamless'), true, 'LiveFloatingWindow must expose startSystemPipSeamless');
assert.equal(liveFloating.includes('restoreFullPage'), true, 'LiveFloatingWindow must expose restoreFullPage');

for (const pagePath of [
  'entry/src/main/ets/pages/chat/LiveStreamViewerPage.ets',
  'entry/src/main/ets/pages/chat/RtmpLiveStreamViewerPage.ets'
]) {
  const src = read(pagePath);
  assert.equal(src.includes('minimizeToFloating'), false, `${pagePath} must not contain minimizeToFloating`);
  assert.equal(src.includes("MenuItem({ content: $r('app.string.lv_minimise') })"), false, `${pagePath} must not have duplicate lv_minimise menu item`);
  assert.equal(src.includes('systemPipManager.isSupported()'), true, `${pagePath} must guard PiP controls with systemPipManager.isSupported()`);
  assert.equal(src.includes('unregisterAsync'), true, `${pagePath} must await unregisterAsync before startSystemPipSeamless`);
  assert.equal(src.includes('startSystemPipSeamless'), true, `${pagePath} must hand off to startSystemPipSeamless`);
  assert.equal(src.includes('shouldBindLivePageSurface'), true, `${pagePath} must guard surface binding with shouldBindLivePageSurface`);
  assert.equal(src.includes('autoStartEnabled: false'), true, `${pagePath} must not auto-start PiP when user did not explicitly enter PiP`);
  assert.equal(src.includes('pauseForBackgroundIfNotPip'), true, `${pagePath} must pause on background and reconnect on foreground when not in PiP`);
}

const pipManager = read('entry/src/main/ets/services/SystemPipManager.ets');
assert.equal(pipManager.includes('unregisterAsync('), true, 'SystemPipManager must expose unregisterAsync');
assert.equal(pipManager.includes('pendingTeardown'), true, 'SystemPipManager must serialize teardown via pendingTeardown');
// ArkUI C++ XComponent bridge invokes XComponentController subclass onSurface*
// with a receiver lacking JS subclass instance fields (jscrash 2026-12-22).
const xcompClassRe = /class\s+(\w+)\s+extends\s+XComponentController\s*\{([\s\S]*?)\n\}/g;
let xcompMatch;
let xcompCount = 0;
while ((xcompMatch = xcompClassRe.exec(pipManager)) !== null) {
  xcompCount++;
  const className = xcompMatch[1];
  const classBody = xcompMatch[2];
  assert.equal(/\bthis\./.test(classBody), false,
    `${className} must not access 'this.' inside XComponentController callbacks; use module-level dispatch`);
}
assert.equal(xcompCount >= 2, true, 'SystemPipManager must define both XComponentController subclasses');
// Live/Call tgcalls CPU frame writer requires XComponentType.TEXTURE (handle->virAddr is null on SURFACE PiP).
assert.equal(pipManager.includes('PipTextureVideoNodeController'), true, 'SystemPipManager must host TEXTURE XComponent via customUIController for tgcalls PiP');
assert.equal(pipManager.includes('XComponentType.TEXTURE'), true, 'SystemPipManager must use XComponentType.TEXTURE for live/call PiP');

const ability = read('entry/src/main/ets/entryability/EntryAbility.ets');
assert.equal(ability.includes('floatingLiveWindow.resumeMedia()'), true, 'EntryAbility must call floatingLiveWindow.resumeMedia() in onForeground');

console.log('LIVE PIP ALIGNMENT CONTRACT TEST: PASS');
