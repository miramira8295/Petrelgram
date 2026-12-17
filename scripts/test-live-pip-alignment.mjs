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
}

const pipManager = read('entry/src/main/ets/services/SystemPipManager.ets');
assert.equal(pipManager.includes('unregisterAsync('), true, 'SystemPipManager must expose unregisterAsync');
assert.equal(pipManager.includes('pendingTeardown'), true, 'SystemPipManager must serialize teardown via pendingTeardown');

const ability = read('entry/src/main/ets/entryability/EntryAbility.ets');
assert.equal(ability.includes('floatingLiveWindow.resumeMedia()'), true, 'EntryAbility must call floatingLiveWindow.resumeMedia() in onForeground');

console.log('LIVE PIP ALIGNMENT CONTRACT TEST: PASS');
