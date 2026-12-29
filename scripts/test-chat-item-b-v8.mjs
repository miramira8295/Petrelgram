// Verification suite for Petrel Chat Item B UED upgrade & scroll performance guards.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

const rowSrc = read('entry/src/main/ets/pages/chatlist/ChatRow.ets');
const avatarSrc = read('entry/src/main/ets/pages/chatlist/AvatarView.ets');
const dotsSrc = read('entry/src/main/ets/pages/chatlist/ChatTypingDots.ets');
const mainTabSrc = read('entry/src/main/ets/pages/chatlist/MainTabBody.ets');
const listViewSrc = read('entry/src/main/ets/pages/chatlist/ChatListView.ets');

// 1. Zero per-row setInterval timers in ChatRow (typing & live animations isolated to leaf components).
assert.doesNotMatch(rowSrc, /setInterval\(/, 'ChatRow must not run per-row setInterval timers');
assert.match(rowSrc, /ChatTypingDots\(/, 'ChatRow must delegate typing animation to isolated ChatTypingDots');
assert.match(rowSrc, /fontFeature\('"tnum" 1'\)/, 'ChatRow must use tabular numbers for time and unread pill');
assert.match(rowSrc, /home_unread_pill_bg/, 'ChatRow must render B-scheme soft unread pill background');
assert.match(rowSrc, /home_unread_muted_pill_bg/, 'ChatRow must render muted B-scheme unread pill');
assert.match(rowSrc, /shouldShowChatPreviewThumb\(/, 'ChatRow must gate preview thumb against draft/typing');
assert.doesNotMatch(rowSrc, /showRightAlertDot/, 'ChatRow must not render redundant right alert dot next to solid unread pill');
assert.match(rowSrc, /showPinnedBoundaryDivider\(/, 'ChatRow must support pinned-section short divider');

// 2. Zero blur modifiers on ChatRow surface.
assert.doesNotMatch(rowSrc, /\.\s*(?:backgroundBlurStyle|backdropBlur|blur)\s*\(/,
  'ChatRow must never attach blur modifiers to row surfaces');

// 3. Isolated leaf components use renderGroup(true) and zero JS timer for live pulse.
assert.match(avatarSrc, /suppressCornerBadge/, 'AvatarView must support suppressCornerBadge');
assert.match(avatarSrc, /LiveAvatarPulseBadge/, 'AvatarView must isolate live pulse in declarative LiveAvatarPulseBadge');
assert.doesNotMatch(avatarSrc, /setInterval\(/, 'AvatarView live pulse must use declarative animation with zero setInterval');
assert.match(avatarSrc, /renderGroup\(true\)/, 'LiveAvatarPulseBadge must cache with renderGroup(true)');
assert.match(dotsSrc, /renderGroup\(true\)/, 'ChatTypingDots must cache with renderGroup(true)');

// 4. Both MainTabBody and ChatListView publish pinnedBoundary and narrow width.
for (const [name, src] of [['MainTabBody', mainTabSrc], ['ChatListView', listViewSrc]]) {
  assert.match(src, /computePinnedBoundaries\(/, `${name} must compute pinnedBoundary in flagsFor`);
  assert.match(src, /isNarrowChatListWidth\(/, `${name} must pass narrow width flag to ChatRow`);
}

// 5. All 5 B-scheme color tokens exist in both light and dark color.json.
const tokens = [
  'home_unread_pill_bg',
  'home_unread_pill_text',
  'home_unread_muted_pill_bg',
  'home_unread_muted_pill_text',
  'home_unread_selected_border'
];
for (const mode of ['base', 'dark']) {
  const arr = JSON.parse(read(`entry/src/main/resources/${mode}/element/color.json`)).color;
  const set = new Set(arr.map((c) => c.name));
  for (const t of tokens) {
    assert.ok(set.has(t), `${mode}/color.json missing ${t}`);
  }
}

console.log('PASS: Chat Item B UED layout, B-pill tokens, zero-timer leaf motion, and reuse guards.');
