// Replay the real subscription with a deterministic clock and platform callbacks.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = fs.readFileSync('entry/src/main/ets/pages/chat/ChatHoldingHand.ets', 'utf8');
const program = ts.transpileModule(source, { compilerOptions: {
  target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS
} }).outputText;
const settingSource = fs.readFileSync('entry/src/main/ets/util/holdingHandSetting.ets', 'utf8');
const settingProgram = ts.transpileModule(settingSource, { compilerOptions: {
  target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS
} }).outputText;
const manifest = 'entry/src/main/module.json5';
const { config } = ts.parseConfigFileTextToJson(manifest, fs.readFileSync(manifest, 'utf8'));
assert.ok(config.module.requestPermissions.some(p => p.name === 'ohos.permission.DETECT_GESTURE'));

const status = { NOT_HELD: 0, LEFT_HAND_HELD: 1, RIGHT_HAND_HELD: 2, BOTH_HANDS_HELD: 3, UNKNOWN_STATUS: 16 };
const { LEFT_HAND_HELD: left, RIGHT_HAND_HELD: right } = status;
const event = 'holdingHandChanged';
function fixture(options = {}) {
  const on = [], off = [], sides = [], caps = [], jobs = new Map();
  let now = 0, serial = 0, insideCallback = false;
  let offInsideCallback = false;
  const motion = {
    HoldingHandStatus: status,
    on(type, cb) {
      on.push([type, cb]);
      if (options.initial !== undefined) {
        insideCallback = true;
        try { cb(options.initial); } finally { insideCallback = false; }
      }
      if (options.error) throw { code: options.error };
    },
    off(type, cb) {
      if (insideCallback) offInsideCallback = true;
      off.push([type, cb]);
      if (options.offError) throw { code: 31500003 };
    }
  };
  const settingExports = {};
  vm.runInNewContext(settingProgram, { exports: settingExports });
  if (options.enabled === false) {
    settingExports.setHoldingHandEnabled(false);
  }
  const exports = {};
  vm.runInNewContext(program, {
    exports,
    Date: { now: () => now },
    require(name) {
      if (name === '../../util/holdingHandSetting') {
        return settingExports;
      }
      assert.equal(name, '@kit.MultimodalAwarenessKit');
      return { motion };
    },
    canIUse(cap) { caps.push(cap); return options.supported !== false; },
    setTimeout(cb, ms) { jobs.set(++serial, { cb, at: now + ms, ms }); return serial; },
    clearTimeout(id) { jobs.delete(id); }
  });
  const hand = new exports.ChatHoldingHand(value => {
    sides.push(value);
    if (options.stopOnPublish) hand.setActive(false);
  });
  function tick(ms) {
    now += ms;
    const due = [...jobs.entries()].filter(([, job]) => job.at <= now).sort((a, b) => a[1].at - b[1].at);
    for (const [id, job] of due) {
      if (!jobs.has(id)) continue;
      jobs.delete(id);
      job.cb();
    }
  }
  function emit(value) {
    insideCallback = true;
    try { on.at(-1)[1](value); } finally { insideCallback = false; }
  }
  const active = value => hand.setActive(value);
  return {
    active, hand, exports, tick, jobs, on, off, sides, caps, emit,
    wasOffInsideCallback: () => offInsideCallback,
    suspend: () => exports.suspendHoldingHandSensor()
  };
}

for (const fallback of [right, status.NOT_HELD, status.BOTH_HANDS_HELD, status.UNKNOWN_STATUS]) {
  const f = fixture();
  f.active(true); f.active(true);
  assert.deepEqual(f.caps, ['SystemCapability.MultimodalAwareness.Motion']);
  assert.equal(f.on.length, 1); assert.equal(f.on[0][0], event);
  f.emit(status.UNKNOWN_STATUS); f.emit(left); f.emit(left);
  assert.deepEqual(f.sides, [true], 'first definite hand applies immediately');
  f.emit(fallback); f.tick(100); f.emit(left); f.tick(200);
  assert.deepEqual(f.sides, [true], 'short interruptions do not move the controls');
  f.emit(fallback); f.tick(179); f.emit(fallback);
  assert.equal(f.jobs.size, 1); assert.deepEqual(f.sides, [true]);
  f.tick(1); f.emit(right);
  assert.deepEqual(f.sides, [true, false], 'duplicates do not extend the 180ms window');
  f.emit(left); f.tick(179); assert.deepEqual(f.sides, [true, false]);
  f.tick(1); assert.deepEqual(f.sides, [true, false, true]);
  f.hand.dispose();
  assert.equal(f.off.length, 0, 'dispose defers motion.off until idle window elapses');
  f.tick(4999); assert.equal(f.off.length, 0);
  f.tick(1); assert.deepEqual(f.off, [f.on[0]]);
}

{
  // Rapid toggle within 5s must reuse the single fixed listener without churning on/off.
  const f = fixture({ offError: true });
  f.active(true); f.emit(left); f.emit(right);
  const late = [...f.jobs.values()][0].cb;
  f.active(false); f.active(false);
  assert.equal(f.on.length, 1);
  assert.equal(f.off.length, 0, 'quick hide keeps the singleton subscription alive');
  f.active(true);
  assert.equal(f.on.length, 1, 're-activate within idle window reuses existing subscription');
  assert.equal(f.off.length, 0);
  assert.deepEqual(f.sides, [true, false], 're-activate immediately applies latest cached hand');
  late(); f.tick(500);
  assert.deepEqual(f.sides, [true, false], 'cancelled stability timer is inert');
  f.emit(left); f.tick(180); assert.deepEqual(f.sides, [true, false, true]);
  f.emit(right); f.hand.dispose(); f.hand.dispose();
  assert.equal(f.off.length, 0);
  f.tick(5000);
  assert.deepEqual(f.off, [f.on[0]]);
  f.on[0][1](right);
  assert.deepEqual(f.sides, [true, false, true], 'detached callback ignores late events after offError');
  f.active(false); f.active(true);
  assert.equal(f.on.length, 1, 'disposed instance stays detached');
}

{
  // Background suspend releases an idle subscription immediately, while active subscribers keep it.
  const f = fixture();
  const secondSides = [];
  const second = new f.exports.ChatHoldingHand(v => secondSides.push(v));
  f.active(true); second.setActive(true);
  assert.equal(f.on.length, 1, 'two ChatHoldingHand instances share one motion.on');
  f.emit(left);
  assert.deepEqual(f.sides, [true]);
  assert.deepEqual(secondSides, [true]);
  f.hand.dispose();
  f.tick(10000);
  assert.equal(f.off.length, 0, 'active second subscriber prevents unsubscribe');
  f.suspend();
  assert.equal(f.off.length, 0, 'suspend keeps subscription while a subscriber is still active');
  second.dispose();
  assert.equal(f.off.length, 0);
  f.suspend();
  assert.deepEqual(f.off, [f.on[0]], 'suspend unsubscribes immediately once idle');
  assert.equal(f.on[0][1], f.off[0][1], 'fixed listener reference matches on/off');
}

{
  // Calling setActive(false) synchronously inside the callback must not call motion.off re-entrantly.
  const f = fixture({ initial: left, stopOnPublish: true });
  f.active(true);
  assert.deepEqual(f.sides, [true]);
  assert.equal(f.wasOffInsideCallback(), false, 'never calls motion.off inside callback');
  assert.equal(f.off.length, 0);
  f.tick(5000);
  assert.deepEqual(f.off, [f.on[0]]);
}

{
  const f = fixture({ initial: left, error: 31500002 });
  f.active(true);
  assert.deepEqual(f.sides, [], 'synchronous status is discarded if registration throws');
  assert.equal(f.off.length, 0);
}

{
  const f = fixture({ supported: false });
  f.active(true); f.active(false); f.active(true);
  assert.equal(f.caps.length, 1); assert.equal(f.on.length, 0);
}

for (const error of [801, 201, 31500001, 31500002]) {
  const options = { initial: left };
  const f = fixture(options);
  f.active(true); f.active(false);
  f.tick(5000);
  assert.equal(f.off.length, 1);
  options.error = error;
  f.active(true);
  assert.deepEqual(f.sides, [true, false], 'failed subscription falls back');
  options.error = 0;
  f.active(false); f.active(true);
  assert.equal(f.on.length, 2, 'cooldown or permanent unsupported blocks immediate retry');
  f.tick(10000);
  f.active(false); f.active(true);
  const permanent = error === 801 || error === 201;
  assert.equal(f.on.length, permanent ? 2 : 3);
  assert.deepEqual(f.sides, permanent ? [true, false] : [true, false, true]);
  f.hand.dispose();
  f.tick(5000);
  assert.deepEqual(f.off, permanent ? [f.on[0]] : [f.on[0], f.on[2]]);
}
console.log('PASS: chat holding hand singleton hub, deferred non-reentrant unsubscribe, cooldown and recovery.');
