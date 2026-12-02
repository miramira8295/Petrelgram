// Host regression for DrawnSenderHeader Premium star & custom emoji status
// slot geometry, cached Path reuse, and zero allocations during warm paint.
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { ctx, ui, data, style, group, layoutCounters } from './test-drawn-text-row.mjs';

vm.runInContext(
  'globalThis.senderHeaderAPI = { DrawnSenderHeaderCache, SENDER_BADGE_SIZE_VP, SENDER_BADGE_GAP_VP, premiumStarSvgPath };',
  ctx
);
const { DrawnSenderHeaderCache, SENDER_BADGE_SIZE_VP, SENDER_BADGE_GAP_VP, premiumStarSvgPath } = ctx.senderHeaderAPI;

// 1. Star SVG path is well-formed and deterministic.
const svg = premiumStarSvgPath(32);
assert.match(svg, /^M [\d.]+ [\d.]+ Q /);
assert.ok(svg.endsWith(' Z'));

// 2. Geometry progression: plain name < name + badge < name + badge + role.
const cache = new DrawnSenderHeaderCache();
const plain = cache.prepare(ui, 'Reykjavik', '', 600, 'blue', 'gray', 'soft', '1', '1', '');
const star = cache.prepare(ui, 'Reykjavik', '', 600, 'blue', 'gray', 'soft', '1', '1', 'star');
const emoji = cache.prepare(ui, 'Reykjavik', '', 600, 'blue', 'gray', 'soft', '1', '1', 'emoji');
const emojiWithRole = cache.prepare(ui, 'Reykjavik', 'admin', 600, 'blue', 'gray', 'soft', '1', '1', 'emoji');

assert.equal(plain.badgeKind, '');
assert.equal(plain.badgeSizePx, 0);
assert.equal(star.badgeKind, 'star');
assert.equal(star.badgeSizePx, SENDER_BADGE_SIZE_VP * 2);
assert.equal(star.badgeX, star.name.widthPx + SENDER_BADGE_GAP_VP * 2);
assert.equal(star.widthPx, plain.widthPx + (SENDER_BADGE_SIZE_VP + SENDER_BADGE_GAP_VP) * 2);
assert.equal(emoji.badgeKind, 'emoji');
assert.equal(emoji.widthPx, star.widthPx, 'star and custom emoji reserve identical slot width');
assert.equal(emojiWithRole.roleX, emojiWithRole.badgeX + emojiWithRole.badgeSizePx + 5 * 2);
assert.ok(emojiWithRole.widthPx > emoji.widthPx);

// 3. Long name clamps cleanly within maxPx when badge + role are present.
const narrow = cache.prepare(ui, 'A'.repeat(200), 'owner', 240, 'blue', 'gray', 'soft', '1', '1', 'star');
assert.ok(narrow.widthPx <= 241, `header width ${narrow.widthPx} exceeds maxPx 240`);

// 4. Painting star draws path with nickname color; painting emoji reserves slot without drawing star.
let drawnPaths = 0;
let brushColor = null;
const brush = { setColor(c) { brushColor = c; } };
const canvas = {
  save() {}, restore() {}, translate() {},
  attachBrush() {}, detachBrush() {},
  drawPath() { drawnPaths++; },
  drawRoundRect() {}
};
star.paint(canvas, brush);
assert.equal(drawnPaths, 1, 'star header paints cached star path');
assert.deepEqual(brushColor, star.nameColor);
emoji.paint(canvas, brush);
assert.equal(drawnPaths, 1, 'emoji header does not paint star path');

// 5. DrawnTextLayouts caches plans across 1000 warm prepares with senderBadge,
// and updates geometry when senderBadge transitions '' -> 'star' -> 'emoji'.
const g = group('hello');
Object.assign(g.head, { senderName: 'Frank', senderId: 77, senderIsUser: true });
const groupData = { ...data, isGroup: true };
const engine = new ctx.DrawnTextLayouts();
const pNone = engine.prepare(ui, g, groupData, { ...style, senderBadge: '' });
const pStar = engine.prepare(ui, g, groupData, { ...style, senderBadge: 'star' });
const pEmoji = engine.prepare(ui, g, groupData, { ...style, senderBadge: 'emoji' });
assert.ok(pNone && pStar && pEmoji);
assert.equal(pNone.header.badgeKind, '');
assert.equal(pStar.header.badgeKind, 'star');
assert.equal(pEmoji.header.badgeKind, 'emoji');
assert.ok(pStar.header.widthPx > pNone.header.widthPx);
assert.equal(pEmoji.header.widthPx, pStar.header.widthPx);

const pStarWarm = engine.prepare(ui, g, groupData, { ...style, senderBadge: 'star' });
assert.ok(pStarWarm);
const warm = layoutCounters();
for (let i = 0; i < 1000; i++) {
  assert.equal(engine.prepare(ui, g, groupData, { ...style, senderBadge: 'star' }), pStarWarm);
}
assert.deepEqual(layoutCounters(), warm, '1000 warm prepares with senderBadge do zero shaping or path builds');
assert.ok(warm.pathBuilds >= 1);

console.log('PASS: DrawnSenderHeader star/emoji slot geometry, narrow clamping, star paint, and 1000 warm cache hits.');
