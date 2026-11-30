// Replay state transitions with controllable platform responses and Ability lifetimes.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = fs.readFileSync('entry/src/main/ets/services/BackgroundKeepAlive.ets', 'utf8')
  .replace(/^import [\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
const settings = ts.createSourceFile('AppSettings.ts',
  fs.readFileSync('entry/src/main/ets/store/AppSettings.ets', 'utf8'), ts.ScriptTarget.Latest, true);
const savePreference = settings.statements.find(node =>
  ts.isFunctionDeclaration(node) && node.name?.text === 'saveBackgroundKeepAliveMode');
assert.ok(savePreference);
const program = ts.transpileModule(savePreference.getText(settings).replace('export ', '') + '\n' +
  source + '\nglobalThis.service = backgroundKeepAlive;', {
  compilerOptions: { target: ts.ScriptTarget.ES2020 }
}).outputText;

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

function fixture(saved = 'off') {
  const prefs = new Map([['mode', saved]]);
  const disk = new Map(prefs), working = new Map(prefs);
  const tasks = new Map();
  const listeners = new Set();
  const locations = new Set();
  let serial = 0;
  const system = { supports: true, location: true, failLocation: false, permission: true, type: 'phone',
    omitId: false, onStart: undefined, onStop: undefined };
  const mock = vm.createContext({
    logE() {},
    deviceInfo: { get deviceType() { return system.type; }, DeviceTypes: { TYPE_2IN1: '2in1' } },
    abilityAccessCtrl: { GrantStatus: { PERMISSION_GRANTED: 0 },
      createAtManager: () => ({ checkAccessTokenSync: () => system.permission ? 0 : -1 }) },
    KEY_BACKGROUND_KEEP_ALIVE: 'legacy', KEY_BACKGROUND_KEEP_ALIVE_MODE: 'mode',
    KEEP_ALIVE_LOCATION: 'location', KEEP_ALIVE_OFF: 'off', KEEP_ALIVE_TASK_KEEPING: 'taskKeeping',
    normalizeKeepAliveMode: mode => mode === 'location' || mode === 'taskKeeping' ? mode : 'off',
    store: { getSync: (k, v) => working.get(k) ?? v, putSync: (k, v) => working.set(k, v),
      flushSync: () => { for (const [k, v] of working) { disk.set(k, v); } } },
    AppStorage: { get: key => prefs.get(key), setOrCreate: (k, v) => prefs.set(k, v) },
    backgroundTaskManager: {
      on: (_type, callback) => listeners.add(callback),
      off: (_type, callback) => listeners.delete(callback)
    },
    geoLocationManager: {
      LocationRequestPriority: { LOW_POWER: 1 }, LocationRequestScenario: { NO_POWER: 1 },
      isLocationEnabled: () => system.location,
      on: (_type, _request, cb) => {
        if (system.failLocation) { throw Object.assign(new Error('permission'), { code: 201 }); }
        locations.add(cb);
      },
      off: (_type, cb) => { assert.ok(locations.delete(cb)); }
    },
    wantAgent: {
      OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      getWantAgent: async () => ({})
    },
    supportsIndependentContinuousTasks: () => system.supports,
    startContinuousTask: async (owner, modes) => {
      if (system.onStart) { await system.onStart(); }
      const id = ++serial;
      tasks.set(id, { owner, mode: modes[0] });
      return { continuousTaskId: system.omitId ? undefined : id, notificationId: 100 + id };
    },
    findContinuousTaskId: async (_owner, task) => {
      const id = task.notificationId - 100;
      return tasks.has(id) ? id : -1;
    },
    stopContinuousTask: async (owner, task) => {
      if (system.onStop) { await system.onStop(); }
      const id = task.notificationId - 100;
      if (tasks.has(id)) { assert.equal(tasks.get(id).owner, owner); tasks.delete(id); }
    }
  });
  vm.runInContext(program, mock);
  return { service: mock.service, prefs, disk, tasks, listeners, locations, system,
    attach(ready = Promise.resolve()) { return mock.service.attach({ abilityInfo: { bundleName: 'test', name: 'entry' }, applicationInfo: { accessTokenId: 19 } }, ready); },
    cancel(id) { tasks.delete(id); for (const cb of listeners) { cb({ id }); } }
  };
}
const turn = () => new Promise(resolve => setImmediate(resolve));

{
  const f = fixture('taskKeeping');
  const detach = f.attach();
  await turn();
  assert.equal(f.tasks.size, 1, 'cold restore');
  detach(); await turn();
  assert.equal(f.prefs.get('mode'), 'taskKeeping');
  assert.equal(f.tasks.size, 0); assert.equal(f.listeners.size, 0);
  const detachNext = f.attach(); await turn();
  detach(); await turn();
  assert.equal(f.tasks.size, 1, 'late teardown of old Ability cannot cancel new Ability');
  await f.service.setMode('off'); detachNext(); f.attach(); await turn();
  assert.equal(f.prefs.get('mode'), 'off'); assert.equal(f.disk.get('mode'), 'off');
  assert.equal(f.disk.get('legacy'), false); assert.equal(f.tasks.size, 0);
}
{
  const f = fixture('taskKeeping');
  const ready = deferred(), detach = f.attach(ready.promise);
  detach();
  const detachNext = f.attach(); await turn();
  assert.equal(f.tasks.size, 1, 'old initialization cannot block replacement Ability');
  await f.service.setMode('off');
  ready.resolve(); await turn();
  assert.equal(f.tasks.size, 0, 'old initialization cannot restore after manual off');
  assert.equal(f.prefs.get('mode'), 'off');
  detachNext();
}
{
  const f = fixture();
  const detach = f.attach(); await turn();
  const start = deferred(), entered = deferred();
  f.system.onStart = () => { entered.resolve(); return start.promise; };
  const pending = f.service.setMode('location'); await entered.promise;
  detach(); f.attach(); start.resolve();
  await pending; await turn();
  assert.equal(f.prefs.get('mode'), 'off', 'a late grant does not restore an obsolete choice');
  assert.equal(f.tasks.size, 0); assert.equal(f.locations.size, 0);
}
{
  const f = fixture();
  f.attach(); await turn();
  await f.service.setMode('location');
  f.system.onStop = async () => { throw Object.assign(new Error('try again'), { code: 123 }); };
  assert.equal((await f.service.setMode('off')).code, 123);
  assert.equal(f.prefs.get('mode'), 'location');
  assert.equal(f.locations.size, 1, 'failed stop keeps ownership for retry');
  f.system.onStop = undefined;
  await Promise.all([f.service.setMode('off'), f.service.setMode('taskKeeping')]);
  assert.equal(f.prefs.get('mode'), 'taskKeeping'); assert.equal(f.tasks.size, 1);
  assert.equal(f.locations.size, 0);
  f.system.location = false;
  assert.equal((await f.service.setMode('location')).reason, 'locationOff');
  assert.equal(f.prefs.get('mode'), 'taskKeeping', 'disabled location leaves existing mode active');
}
{
  const f = fixture();
  f.system.omitId = true;
  f.attach(); await turn();
  f.system.failLocation = true;
  assert.equal((await f.service.setMode('location')).reason, 'permission');
  assert.equal(f.locations.size, 0); assert.equal(f.tasks.size, 0);
  f.system.failLocation = false;
  await f.service.setMode('location');
  f.cancel(48); await turn();
  assert.equal(f.prefs.get('mode'), 'location', 'unrelated task cancelled');
  f.cancel(1); await turn();
  assert.equal(f.prefs.get('mode'), 'off'); assert.equal(f.locations.size, 0);
}
{
  const f = fixture('location');
  f.system.supports = false; f.attach(); await turn();
  assert.equal(f.prefs.get('mode'), 'off');
  assert.equal((await f.service.setMode('taskKeeping')).reason, 'unsupported');
  assert.equal(f.listeners.size, 0); assert.equal(f.tasks.size, 0);
}
{
  const f = fixture(); f.system.permission = false;
  f.attach(); await turn();
  assert.equal(f.service.canUseTaskKeeping(), false);
  await f.service.setMode('location');
  assert.equal((await f.service.setMode('taskKeeping')).reason, 'unsupported');
  assert.equal(f.prefs.get('mode'), 'location'); assert.equal(f.locations.size, 1);
  f.system.type = '2in1'; assert.equal(f.service.canUseTaskKeeping(), true);
  await f.service.setMode('taskKeeping'); assert.equal(f.prefs.get('mode'), 'taskKeeping');
}
console.log('PASS: background keepalive lifecycle, permissions, version gating and cancellation');
