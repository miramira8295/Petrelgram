import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const base = 'entry/src/main/ets/';

function transpile(code) {
  return ts.transpileModule(code, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
}

function loadInto(ctx, relPath, exportNames) {
  const src = fs.readFileSync(base + relPath, 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '')
    .replace(/\bexport\s+/g, '');
  vm.runInContext(
    transpile(src + '\n' + exportNames.map(n => `globalThis.${n} = ${n};`).join('\n')),
    ctx
  );
}

// 1. Test premiumStickerEffect pure helpers & download cache invalidation
{
  const sendCalls = [];
  const ctx = vm.createContext({
    logW: () => {},
    console
  });
  loadInto(ctx, 'util/premiumStickerEffect.ets', [
    'computePremiumEffectRect',
    'hasAutoPlayedPremiumEffect',
    'markAutoPlayedPremiumEffect',
    'clearAutoPlayedPremiumEffectsForTest',
    'invalidatePremiumEffectPath',
    'clearPremiumEffectPathCache',
    'resolvePremiumStickerEffectPath'
  ]);

  // Outgoing (right-side) sticker expands leftward/upward without mirror
  const outRect = ctx.computePremiumEffectRect({ x: 192, y: 300, width: 160, height: 160 }, 360, 760, true);
  assert.equal(outRect.mirror, false, 'outgoing sticker effect must not mirror');
  assert.equal(outRect.size, 320, '160vp sticker produces 320vp effect');
  assert.ok(outRect.x >= 0 && outRect.x + outRect.size <= 360, 'outgoing effect clamped inside host width');
  assert.ok(outRect.y >= 0 && outRect.y + outRect.size <= 760, 'outgoing effect clamped inside host height');

  // Incoming (left-side) sticker mirrors horizontally and stays clamped
  const inRect = ctx.computePremiumEffectRect({ x: 48, y: 300, width: 160, height: 160 }, 360, 760, false);
  assert.equal(inRect.mirror, true, 'incoming sticker effect must mirror horizontally');
  assert.equal(inRect.size, 320);
  assert.ok(inRect.x >= 0 && inRect.x + inRect.size <= 360, 'incoming effect clamped inside host width');
  assert.ok(inRect.y >= 0 && inRect.y + inRect.size <= 760, 'incoming effect clamped inside host height');

  // Narrow viewport clamps effect size/x safely while preserving vertical alignment for scroll clipping
  const narrowRect = ctx.computePremiumEffectRect({ x: 10, y: 10, width: 160, height: 160 }, 280, 500, false);
  assert.equal(narrowRect.size, 272, 'size clamped to hostW - 8');
  assert.equal(narrowRect.x, 0, 'x clamped to 0');
  assert.equal(narrowRect.y, -46, 'y preserves centered anchor alignment for viewport clip');

  // Auto-play dedupe
  ctx.clearAutoPlayedPremiumEffectsForTest();
  assert.equal(ctx.hasAutoPlayedPremiumEffect(-1001, 42), false);
  ctx.markAutoPlayedPremiumEffect(-1001, 42);
  assert.equal(ctx.hasAutoPlayedPremiumEffect(-1001, 42), true);
  assert.equal(ctx.hasAutoPlayedPremiumEffect(-1002, 42), false);

  // Download cache hit + clear invalidation
  let version = 1;
  const fakeClient = {
    send: async (req) => {
      sendCalls.push(req);
      return {
        id: req.file_id,
        local: { is_downloading_completed: true, path: `/cache/prem_${req.file_id}_v${version}.tgs` }
      };
    }
  };
  const p1 = await ctx.resolvePremiumStickerEffectPath(fakeClient, 777, '');
  assert.equal(p1, '/cache/prem_777_v1.tgs');
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0]['@type'], 'downloadFile');
  assert.equal(sendCalls[0].file_id, 777);

  // Second call hits cache without extra RPC
  const p2 = await ctx.resolvePremiumStickerEffectPath(fakeClient, 777, '');
  assert.equal(p2, '/cache/prem_777_v1.tgs');
  assert.equal(sendCalls.length, 1, 'cached premium effect path must not refetch');

  // After cache clear, refetches fresh path
  version = 2;
  ctx.clearPremiumEffectPathCache();
  const p3 = await ctx.resolvePremiumStickerEffectPath(fakeClient, 777, '');
  assert.equal(p3, '/cache/prem_777_v2.tgs');
  assert.equal(sendCalls.length, 2, 'cleared cache must refetch fresh path');

  // Stale knownPath or cached path rejected by pathExists triggers refetch
  version = 3;
  const p4 = await ctx.resolvePremiumStickerEffectPath(
    fakeClient, 777, '/cache/deleted_777.tgs', (p) => p.includes('_v3.tgs')
  );
  assert.equal(p4, '/cache/prem_777_v3.tgs');
  assert.equal(sendCalls.length, 3, 'stale knownPath and missing cached path must refetch');

  // Single-entry invalidation forces refetch on next resolve
  version = 4;
  ctx.invalidatePremiumEffectPath(777);
  const p5 = await ctx.resolvePremiumStickerEffectPath(fakeClient, 777, '');
  assert.equal(p5, '/cache/prem_777_v4.tgs');
  assert.equal(sendCalls.length, 4, 'invalidated fileId must refetch');
}

// 2. Test formatMsgContent parses stickerFullTypeRegular.premium_animation
{
  const ctx = vm.createContext({
    logI: () => {},
    formatPreview: () => '',
    stickerSetIdOf: () => '999',
    remoteUniqueIdOf: () => '',
    str: k => k,
    console
  });
  loadInto(ctx, 'util/formatMsgContent.ets', ['formatMsgContent']);

  const premMsg = {
    id: 101,
    content: {
      '@type': 'messageSticker',
      sticker: {
        width: 512,
        height: 512,
        emoji: '👍',
        format: { '@type': 'stickerFormatTgs' },
        full_type: {
          '@type': 'stickerFullTypeRegular',
          premium_animation: {
            id: 555,
            size: 40960,
            local: { is_downloading_completed: true, path: '/cache/prem_555.tgs' }
          }
        },
        sticker: { id: 444, size: 12345, local: { is_downloading_completed: true, path: '/cache/s_444.tgs' } },
        thumbnail: {
          format: { '@type': 'thumbnailFormatWebp' },
          file: { id: 333, size: 1024, local: { is_downloading_completed: true, path: '/cache/t_333.webp' } }
        }
      }
    }
  };
  const parsedPrem = ctx.formatMsgContent(premMsg);
  assert.equal(parsedPrem.contentType, 'sticker');
  assert.equal(parsedPrem.stickerFileId, 444);
  assert.equal(parsedPrem.premiumAnimationFileId, 555);
  assert.equal(parsedPrem.premiumAnimationLocalPath, '/cache/prem_555.tgs');

  const regularMsg = {
    id: 102,
    content: {
      '@type': 'messageSticker',
      sticker: {
        width: 512,
        height: 512,
        emoji: '🙂',
        format: { '@type': 'stickerFormatTgs' },
        full_type: { '@type': 'stickerFullTypeRegular' },
        sticker: { id: 445, size: 1000, local: { is_downloading_completed: false, path: '' } }
      }
    }
  };
  const parsedReg = ctx.formatMsgContent(regularMsg);
  assert.equal(parsedReg.premiumAnimationFileId, 0);
  assert.equal(parsedReg.premiumAnimationLocalPath, '');
}

// 3. Test staggered chatStickerGate keeps main gate closed while opening stickers early
{
  const timers = new Map();
  let nextTimerId = 0;
  const schedule = (fn) => { timers.set(++nextTimerId, fn); return nextTimerId; };
  const cancel = (id) => { timers.delete(id); };
  const flushTimers = () => {
    const pending = [...timers.values()];
    timers.clear();
    for (const fn of pending) fn();
  };
  const ctx = vm.createContext({ setTimeout: schedule, clearTimeout: cancel, console });
  loadInto(ctx, 'util/animationGate.ets', ['AnimationGate']);
  loadInto(ctx, 'util/chatAnimationGate.ets', [
    'setChatAnimationSuspended',
    'chatAnimationSuspended',
    'setChatStickerAnimationSuspended',
    'chatStickerAnimationSuspended',
    'subscribeChatAnimationGate',
    'subscribeChatStickerAnimationGate',
    'setChatGateTimersForTest',
    'resetChatAnimationGateForTest'
  ]);
  ctx.resetChatAnimationGateForTest();
  ctx.setChatGateTimersForTest(schedule, cancel);

  let avatarSuspended = false;
  let stickerSuspended = false;
  ctx.subscribeChatAnimationGate(s => { avatarSuspended = s; }, () => true);
  ctx.subscribeChatStickerAnimationGate(s => { stickerSuspended = s; }, () => true);

  // Closing main gate suspends both
  ctx.setChatAnimationSuspended(true);
  assert.equal(avatarSuspended, true);
  assert.equal(stickerSuspended, true);
  assert.equal(ctx.chatAnimationSuspended(), true);
  assert.equal(ctx.chatStickerAnimationSuspended(), true);

  // Early sticker release wakes ONLY sticker sub-gate; avatars/videos stay suspended
  ctx.setChatStickerAnimationSuspended(false);
  flushTimers();
  assert.equal(stickerSuspended, false, 'sticker sub-gate should wake early');
  assert.equal(avatarSuspended, true, 'main gate (avatars/videos) must stay suspended');

  // Re-opening main gate wakes avatars/videos as well
  ctx.setChatAnimationSuspended(false);
  flushTimers();
  assert.equal(avatarSuspended, false);
  assert.equal(stickerSuspended, false);
}

console.log('premium sticker effect & staggered gate: PASS');
