// Replay production task requests, optional task IDs and API 20's single slot.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
function load(ctx, file, exports) {
  const src = fs.readFileSync('entry/src/main/ets/services/' + file + '.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/^export /gm, '');
  const script = ts.transpileModule('(() => {' + src + '\nObject.assign(globalThis, {' + exports + '});})();',
    { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;
  vm.runInContext(script, ctx, { filename: file });
}
const values = { MODE_DATA_TRANSFER: 1, MODE_AUDIO_PLAYBACK: 2, MODE_AUDIO_RECORDING: 3,
  MODE_LOCATION: 4, MODE_VOIP: 8, MODE_TASK_KEEPING: 9 };
const app = { abilityInfo: { bundleName: 'app', name: 'EntryAbility' } };
const turn = () => new Promise(done => setImmediate(done));
function fixture(version, missingId = false) {
  let serial = 0;
  const records = new Map(), stops = [], starts = [], updates = [];
  const manager = {
    BackgroundTaskMode: values, BackgroundTaskSubmode: { SUBMODE_NORMAL_NOTIFICATION: 2, SUBMODE_LIVE_VIEW_NOTIFICATION: 3 },
    ContinuousTaskRequest: class {},
    async startBackgroundRunning(_ctx, request, agent) {
      if (version === 20) {
        assert.ok(Array.isArray(request) && agent);
        if (records.size) throw Error('legacy slot is occupied');
      } else {
        assert.ok(request instanceof manager.ContinuousTaskRequest);
        assert.equal(request.continuousTaskId, -1);
        assert.equal(request.combinedTaskNotification, false);
        assert.ok(request.wantAgent);
        const expected = Array.from(request.backgroundTaskModes, mode => mode === 1 ? 3 : 2);
        assert.deepEqual(Array.from(request.backgroundTaskSubmodes), expected);
      }
      const id = ++serial;
      const info = { continuousTaskId: id, notificationId: 1000 + id };
      records.set(id, info); starts.push(request);
      return missingId ? { notificationId: info.notificationId } : info;
    },
    async stopBackgroundRunning(_ctx, id) {
      if (version === 20) { assert.equal(id, undefined); records.clear(); }
      else { assert.ok(Number.isInteger(id)); if (!records.delete(id)) throw Error('already gone'); }
      stops.push(id);
    },
    async updateBackgroundRunning(_ctx, request) {
      const id = version === 20 ? [...records.keys()][0] : request.continuousTaskId;
      assert.ok(records.has(id)); updates.push(request);
      return records.get(id);
    },
    async getAllContinuousTasks(_ctx, includeSuspended) {
      assert.equal(includeSuspended, true); return [...records.values()];
    }
  };
  const ctx = vm.createContext({ deviceInfo: { sdkApiVersion: version }, backgroundTaskManager: manager,
    wantAgent: { OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      async getWantAgent(info) { return info; } },
    AppStorage: { get() { return true; } }, KEY_BG_PLAY_LIVE: 'live',
    avSession: { async createAVSession() { return { on() {}, async setAVMetadata() {}, async setAVPlaybackState() {},
      async activate() {}, async deactivate() {}, async destroy() {} }; }, PlaybackState: { PLAYBACK_STATE_PLAY: 1 } },
    logE() {}, logI() {}, str: k => k, currentNowPlaying: () => null, subscribeNowPlaying: () => () => {},
    getTdClient: () => ({ onUpdate: () => () => {}, send: async () => ({}) }), setInterval: () => 1, clearInterval() {}
  });
  load(ctx, 'ContinuousTask', 'startContinuousTask,stopContinuousTask,updateContinuousTask,findContinuousTaskId');
  return { ctx, manager, starts, stops, updates, records };
}
for (const missingId of [false, true]) {
  const { ctx, starts, stops, updates, records } = fixture(21, missingId);
  for (const [file, name] of [['MediaPlaybackKeepAlive', 'mediaPlaybackKeepAlive'], ['LiveStreamBackgroundTask', 'liveStreamBackgroundTask'],
    ['CallKeepAliveTask', 'callKeepAliveTask'], ['LiveLocationService', 'liveLocation']]) load(ctx, file, name);
  const music = ctx.mediaPlaybackKeepAlive, room = ctx.liveStreamBackgroundTask, call = ctx.callKeepAliveTask;
  const token = music.acquire(app, 'music'); await turn();
  const download = await ctx.startContinuousTask(app, ['dataTransfer'], {});
  const keep = await ctx.startContinuousTask(app, ['taskKeeping'], {});
  assert.equal(records.size, 3);
  await ctx.stopContinuousTask(app, download); await ctx.stopContinuousTask(app, keep);
  assert.deepEqual([...records.keys()], [1], 'pausing download and disabling keepalive leave music running');
  room.start(app, false); await turn(); room.setRecording(true); await turn();
  assert.equal(updates[0].continuousTaskId, 4);
  assert.deepEqual(Array.from(updates[0].backgroundTaskModes), [2, 3]);
  assert.deepEqual(Array.from(updates[0].backgroundTaskSubmodes), [2, 2]);
  call.start(app); await turn();
  assert.deepEqual(Array.from(starts.at(-1).backgroundTaskModes), [8]);
  const live = ctx.liveLocation;
  live.context = app; live.start(9, 50, 120); await turn();
  assert.equal(records.size, 4);
  assert.equal(new Set(starts.slice(3).map(req => req.wantAgent.requestCode)).size, 3, 'room, call and location own distinct WantAgents');
  room.stop(); call.stop(); live.stopSharing(); await turn();
  assert.deepEqual([...records.keys()], [1]);
  music.release(token); await turn();
  assert.equal(records.size, 0);
  await ctx.stopContinuousTask(app, download);
  assert.equal(stops.length, 6, 'a late release of a canceled instance has no side effect');
}
{
  const { ctx, manager, records } = fixture(21);
  load(ctx, 'LiveLocationService', 'liveLocation');
  let unblock;
  const wait = new Promise(done => { unblock = done; });
  const start = manager.startBackgroundRunning.bind(manager);
  manager.startBackgroundRunning = async (...args) => { const task = await start(...args); await wait; return task; };
  const live = ctx.liveLocation;
  live.context = app; live.start(9, 50, 120); await turn(); assert.equal(records.size, 1);
  live.stopSharing(); unblock(); await turn();
  assert.equal(records.size, 0, 'stop during system start releases the task that eventually resolves');
}
{
  const { ctx, manager, stops, records } = fixture(20);
  delete manager.ContinuousTaskRequest;
  delete manager.BackgroundTaskMode;
  delete manager.BackgroundTaskSubmode;
  const first = await ctx.startContinuousTask(app, ['audioPlayback'], {});
  records.clear(); // OS cancels audio before the download takes the only available slot.
  const second = await ctx.startContinuousTask(app, ['dataTransfer'], {});
  await ctx.stopContinuousTask(app, first);
  assert.deepEqual([...records.keys()], [second.continuousTaskId]);
  await ctx.stopContinuousTask(app, second);
  assert.deepEqual(stops, [undefined]);
}
{
  const { ctx, records, stops } = fixture(21, true);
  const task = await ctx.startContinuousTask(app, ['location'], {});
  records.set(8, { continuousTaskId: 8, notificationId: task.notificationId });
  await assert.rejects(ctx.stopContinuousTask(app, task), /Ambiguous/);
  assert.equal(records.size, 2);
  assert.deepEqual(stops, [], 'ambiguous ownership cannot stop an unrelated task');
}
console.log('PASS: independent tasks, recording updates, missing IDs, late location stop and API 20 ownership.');
