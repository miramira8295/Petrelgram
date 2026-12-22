#!/usr/bin/env node
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => readFileSync(resolve(ROOT, rel), 'utf8');

// 1. Free PiP black-screen fix in SystemPipManager.ets
const pipMgr = read('entry/src/main/ets/services/SystemPipManager.ets');
assert.equal(pipMgr.includes('class FreePipXComponentController'), true, 'SystemPipManager must define FreePipXComponentController');
assert.equal(pipMgr.includes("typeNode.createNode(uiContext, 'XComponent'"), true, 'SystemPipManager must create a real typeNode.XComponent for free PiP');
assert.equal(pipMgr.includes('PiPWindow.create(pipConfig, createdFreeNode)'), true, 'SystemPipManager must call 2-arg PiPWindow.create(pipConfig, createdFreeNode)');
assert.equal(pipMgr.includes('unregisterAsync('), true, 'SystemPipManager must preserve unregisterAsync');
assert.equal(pipMgr.includes('pendingTeardown'), true, 'SystemPipManager must preserve pendingTeardown');
assert.equal(pipMgr.includes('private freePipController: FreePipXComponentController | null = null'), true, 'SystemPipManager must allocate a fresh FreePipXComponentController per activation');

// 2. LiveFloatingWindow.ets state hygiene
const floating = read('entry/src/main/ets/pages/chat/LiveFloatingWindow.ets');
assert.equal(floating.includes('this.selfParticipantId = null;'), true, 'LiveFloatingWindow.resetFields must clear selfParticipantId');
assert.equal(floating.includes('this.selfCanUnmute = true;'), true, 'LiveFloatingWindow.resetFields must reset selfCanUnmute');
assert.equal(floating.includes('groupCallGone('), true, 'LiveFloatingWindow must handle 404 groupCallGone');

// 3. RtmpLiveStreamViewerPage.ets V8 & bug-fix contract
const rtmp = read('entry/src/main/ets/pages/chat/RtmpLiveStreamViewerPage.ets');
assert.equal(rtmp.includes('KEY_APP_DARK'), true, 'RtmpLiveStreamViewerPage must follow KEY_APP_DARK');
assert.equal(rtmp.includes('clearRecoveryUi()'), true, 'RtmpLiveStreamViewerPage must call clearRecoveryUi()');
assert.equal(rtmp.includes('channelId !== 0'), true, 'RtmpLiveStreamViewerPage must check channelId !== 0 for audio-only PiP');
assert.equal(rtmp.includes('backdropBlur('), false, 'RtmpLiveStreamViewerPage must not apply backdropBlur over live video');
assert.equal(rtmp.includes('fallback'), true, 'RtmpLiveStreamViewerPage must gate channel fallback behind confirmation sheet');

// 4. LiveStreamViewerPage.ets V8 & bug-fix contract
const viewer = read('entry/src/main/ets/pages/chat/LiveStreamViewerPage.ets');
assert.equal(viewer.includes('正在发言'), false, 'LiveStreamViewerPage must not hardcode 正在发言');
assert.equal(/\$\{[^}]*\$r\(/.test(viewer), false, 'LiveStreamViewerPage must not interpolate $r() inside template literal');
assert.equal(viewer.includes('pulseTimer'), false, 'LiveStreamViewerPage must not run a root pulseTimer');
assert.equal(viewer.includes('pulseExpanded'), false, 'LiveStreamViewerPage must not keep root pulseExpanded state');
assert.equal(viewer.includes('KEY_APP_DARK'), true, 'LiveStreamViewerPage must follow KEY_APP_DARK');
assert.equal(viewer.includes('LiveAudioStage('), true, 'LiveStreamViewerPage must use LiveAudioStage');
assert.equal(viewer.includes('LiveViewerHeader('), true, 'LiveStreamViewerPage must use LiveViewerHeader');
assert.equal(viewer.includes('fullscreenSideMembers'), true, 'LiveStreamViewerPage must implement split-shrink fullscreen side panel');
assert.equal(viewer.includes('clearRecoveryUi()'), true, 'LiveStreamViewerPage must call clearRecoveryUi()');
assert.equal(viewer.includes('this.bindPipSurface()'), true, 'LiveStreamViewerPage must call bindPipSurface() on PiP activation');
assert.equal(viewer.includes("Text('╱')"), false, 'LiveStreamViewerPage must not render Text("╱")');
assert.equal(viewer.includes("Text('↻')"), false, 'LiveStreamViewerPage must not render Text("↻")');
assert.equal(viewer.includes('backdropBlur('), false, 'LiveStreamViewerPage must not apply backdropBlur over live video');

// 5. ChatProfilePage.ets handoff routing
const profile = read('entry/src/main/ets/pages/profile/ChatProfilePage.ets');
assert.equal(profile.includes('floatingLiveWindow'), true, 'ChatProfilePage must coordinate openLiveViewer with floatingLiveWindow');
assert.equal(profile.includes('initialTitle'), true, 'ChatProfilePage must pass initialTitle to live viewer');
assert.equal(profile.includes('initialParticipantCount'), true, 'ChatProfilePage must pass initialParticipantCount to live viewer');

// 6. 20-locale parity check for all Live V8 keys
const requiredKeys = [
  'lv_action_failed', 'lv_allow_messages', 'lv_allowed_participant_speak',
  'lv_audio_stage_badge', 'lv_camera_off_short', 'lv_camera_on_short',
  'lv_cannot_unmute_self', 'lv_confirm_end_title', 'lv_copy_invite_link',
  'lv_fallback_title', 'lv_fallback_warn', 'lv_flip_short',
  'lv_invite_link_copied', 'lv_manage_sheet_title', 'lv_mic_mute_short',
  'lv_mic_unmute_short', 'lv_mute_member_title', 'lv_mute_new_participants',
  'lv_online_count_short', 'lv_room_settings_title', 'lv_rtmp_credentials_title',
  'lv_screen_share_warn_title', 'lv_speaking_banner', 'lv_start_scheduled_title',
  'lv_stop_share_short', 'lv_view_rtmp_key'
];
const locales = [
  'ar', 'base', 'de', 'en_US', 'es', 'fa', 'fr', 'hi', 'id', 'it',
  'ja', 'ko', 'ms', 'pt', 'ru', 'th', 'tr', 'uk', 'vi', 'zh_Hant'
];
for (const loc of locales) {
  const json = JSON.parse(read(`entry/src/main/resources/${loc}/element/string.json`));
  const names = new Set(json.string.map((x) => x.name));
  for (const key of requiredKeys) {
    assert.equal(names.has(key), true, `Locale ${loc} missing key ${key}`);
  }
}

console.log(`LIVE V8 CONTRACT TEST: PASS (${locales.length} locales, ${requiredKeys.length} core keys)`);
