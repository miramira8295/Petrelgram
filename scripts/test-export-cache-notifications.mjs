// Replay the compiled export service and background-cache notifications against a controlled TDLib and notification tray.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
function compiledModule(path, names) {
  const ast = ts.createSourceFile(path, fs.readFileSync(compiled + path + '.ts', 'utf8'), ts.ScriptTarget.Latest, true);
  const statements = ast.statements.filter(node => !ts.isImportDeclaration(node))
    .map(node => node.getText(ast).replace(/^export /, ''));
  return '{' + statements.join('\n') + '\nObject.assign(globalThis, {' + names + '});}';
}
const program = ts.transpileModule([
  compiledModule('util/downloadNotify', 'DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS,NOTIFICATION_ID_START,NOTIFICATION_ID_END,nextNotificationIdAfter,isDownloadNotificationId,isTerminalPhase'),
  compiledModule('util/backgroundCacheModel', 'aggregateCachePercent,BG_WAIT_NETWORK,BG_WAIT_WIFI'),
  compiledModule('services/ContinuousTask', 'findContinuousTaskId,startContinuousTask,stopContinuousTask'),
  compiledModule('services/DownloadNotificationRow', 'DownloadNotificationRow'),
  compiledModule('services/DownloadNotificationAction', 'downloadActionAgent'),
  compiledModule('store/DownloadApi', 'setDownloadPaused'),
  compiledModule('services/DownloadSaveNotification', 'DownloadSaveNotification,downloadSaveService,allocateDownloadNotificationId,downloadProgressTemplateSupported,markDownloadNotificationLive,DOWNLOAD_PROGRESS_TEMPLATE'),
  compiledModule('services/BackgroundCacheNotifier', 'backgroundCacheNotifier')
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;

const turn = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { resolve, promise };
}
const file = (id, bytes = 0, done = false) => ({
  id, size: 100, local: { downloaded_size: bytes, is_downloading_completed: done, path: done ? '/test/sample' : '' }
});
const app = { abilityInfo: { bundleName: 'test', name: 'EntryAbility' } };
function fixture({ firstPublish, directory, intercept } = {}) {
  const tray = new Map(), pushes = [], copies = [], commands = [], handlers = new Map(), timers = new Map();
  const events = [];
  let sequence = 0, time = 100_000, lease = 0;
  const client = {
    onUpdate(type, cb) {
      if (!handlers.has(type)) handlers.set(type, new Set());
      handlers.get(type).add(cb);
      return () => handlers.get(type).delete(cb);
    },
    async send(request) {
      commands.push(request);
      const response = intercept?.(request);
      if (response !== undefined) return response;
      return ['addFileToDownloads', 'getFile'].includes(request['@type']) ? file(request.file_id) : { '@type': 'ok' };
    }
  };
  function save(kind, path, label, progress) { copies.push({ kind, path, label }); progress.onSaved('test'); }
  const ctx = vm.createContext({
    util: { generateRandomUUID: () => 'uuid-' + (++sequence) }, Date: class extends Date { static now() { return time; } },
    setTimeout(fn, ms) { const id = ++sequence; timers.set(id, { fn, at: time + ms }); return id; },
    clearTimeout: key => timers.delete(key),
    notificationManager: {
      async publish(req) {
        pushes.push(req);
        if (firstPublish && pushes.length === 1) await firstPublish.promise;
        if (req.updateOnly && !tray.has(req.id)) throw Object.assign(new Error('not found'), { code: 1600007 });
        tray.set(req.id, req);
      },
      async cancel(id) { tray.delete(id); }, async getActiveNotifications() { return [...tray.values()]; },
      SlotType: { OTHER_TYPES: 1 }, ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 }, async isSupportTemplate() { return true; }
    },
    wantAgent: {
      OperationType: { START_ABILITY: 1, SEND_COMMON_EVENT: 2 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      async getWantAgent(info) { return info; }
    },
    DOWNLOAD_CENTER_WANT_KEY: 'open', commonEventManager: {
      createSubscriberSync(info) { return info; }, subscribe(info, cb) { events.push({ info, cb }); }, unsubscribe() {}
    },
    accountRegistry: { activeSlotId: () => 'A' }, getTdClient: () => client, str: (...args) => args.join(' '),
    logE: console.error, logI() {}, publishProgress() {}, prepareDownloadDirectory: () => directory?.promise ?? Promise.resolve(true),
    saveFileToDownloads: (context, path, name, progress) => save('document', path, name, progress),
    saveMediaToGallery: (context, path, video, progress) => save('gallery', path, video, progress),
    deviceInfo: { sdkApiVersion: 20 },
    backgroundTaskManager: {
      async getAllContinuousTasks() { return lease > 0 ? [{ notificationId: 71, continuousTaskId: 72 }] : []; },
      on() {}, off() {},
      async startBackgroundRunning() { lease++; return { notificationId: 71, continuousTaskId: 72 }; },
      async stopBackgroundRunning() { lease--; }
    }
  });
  vm.runInContext(program, ctx);
  function emit(type, payload) { for (const cb of handlers.get(type) || []) cb(payload); }
  async function advance(ms = 0) {
    const end = time + ms;
    await turn();
    for (;;) {
      const due = [...timers].filter(([, t]) => t.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      const [id, t] = due;
      timers.delete(id); time = t.at; t.fn(); await turn();
    }
    time = end; await turn();
  }
  return { ctx, client, tray, pushes, copies, commands, events, lease: () => lease, emit, advance,
    service: ctx.downloadSaveService, background: ctx.backgroundCacheNotifier, row: () => [...tray.values()][0] };
}

for (const settle of ['cancel', 'saved']) {
  const gate = deferred();
  const f = fixture({ firstPublish: gate });
  const progress = new f.ctx.DownloadSaveNotification('sample.bin');
  progress.onSaving(20); await turn();
  if (settle === 'cancel') progress.onCancelled(); else progress.onSaved('public');
  await f.advance(5500);
  gate.resolve(); await f.advance(5500);
  assert.equal(f.tray.size, 0, settle + ' cannot leave a stale progress notification');
}
{
  const f = fixture();
  const progress = new f.ctx.DownloadSaveNotification('local.bin');
  progress.onSaving(20); await turn();
  f.tray.clear();
  progress.onSaving(55); await f.advance(500);
  progress.onSaved('public'); await turn();
  assert.equal(f.tray.size, 0, 'deleting a visible local export notice suppresses later progress and completion');
}
{
  const f = fixture();
  f.service.saveRemoteFile(app, 51, -1, 10, 'export.bin'); await turn();
  const original = f.row(), action = original.actionButtons[0].wantAgent;
  assert.equal(f.lease(), 1);
  assert.deepEqual(original.wantAgent, action);
  const params = action.wants[0].parameters;
  await f.service.action(params.fileId, params.token, true); await turn();
  assert.equal(f.row().actionButtons[0].wantAgent.wants[0].parameters.action, 'resume');
  assert.equal(f.lease(), 0);
  await f.service.action(params.fileId, params.token, false); await turn();
  assert.equal(f.lease(), 1);
  assert.deepEqual(f.commands.filter(c => c['@type'] === 'toggleDownloadIsPaused').map(c => c.is_paused), [true, false]);
  f.emit('updateFileRemovedFromDownloads', { file_id: 51 }); await turn();
  assert.equal(f.tray.size, 0);
  assert.equal(f.lease(), 0);
  f.emit('updateFile', { file: file(51, 100, true) }); await f.advance(1000);
  assert.equal(f.copies.length, 0);
}
{
  const directory = deferred();
  const f = fixture({ directory });
  f.service.saveRemoteFile(app, 51, -1, 10, 'preparing.bin');
  const remove = f.service.afterFileRemoval(f.client, 51);
  remove();
  directory.resolve(true); await turn();
  assert.equal(f.commands.length, 0, 'a deleted transfer cannot reappear when directory authorization finishes');
  f.service.saveRemoteFile(app, 51, -1, 11, 'replacement.bin'); await turn();
  remove(); await turn();
  assert.equal(f.row().content.normal.title, 'replacement.bin');
}
{
  const f = fixture();
  f.service.saveRemoteToGallery(app, 52, -1, 10, 'movie.mp4', true); await turn();
  f.emit('updateFileRemovedFromDownloads', { file_id: 52 });
  f.emit('updateFileAddedToDownloads', { file_download: { file_id: 52, is_paused: false } });
  await turn();
  f.emit('updateFile', { file: file(52, 100, true) }); await turn();
  assert.deepEqual(f.copies, [{ kind: 'gallery', path: '/test/sample', label: true }], 'replacing a TDLib manager entry preserves the export intent');
  const remove = f.service.afterFileRemoval(f.client, 52); remove(); await turn();
  assert.equal(f.tray.size, 0, 'deleting the completed file hides its lingering terminal notice');
}
{
  const f = fixture();
  const leave = f.service.saveRemoteToGallery(app, 52, -1, 10, 'photo.jpg', false);
  await turn();
  leave(); f.emit('updateFile', { file: file(52, 100, true) }); await turn();
  assert.equal(f.copies.length, 0);
  assert.equal(f.lease(), 0);
}
{
  const f = fixture();
  const s = f.service;
  s.saveRemoteFile(app, 61, -1, 21, 'a.bin');
  s.saveRemoteFile(app, 62, -1, 22, 'b.bin');
  await turn();
  assert.equal(s.handlesTransfer(f.client, 61), true);
  assert.equal(s.handlesTransfer({}, 61), false);
  const buttonFor = name => [...f.tray.values()].find(n => n.content.normal.title === name).actionButtons[0].title;
  const pauseAll = s.afterManagerPause(f.client, null, true);
  f.emit('updateFileDownload', { file_id: 61, is_paused: false });
  pauseAll(); await turn();
  assert.equal(buttonFor('a.bin'), 'dc_action_pause', 'a newer manager update wins over the old bulk pause');
  assert.equal(buttonFor('b.bin'), 'dc_action_resume', 'an ACK without a push updates the matching export');
  const resumeOld = s.afterManagerPause(f.client, 62, false);
  s.afterFileRemoval(f.client, 62)(); await turn();
  assert.equal(s.handlesTransfer(f.client, 62), false);
  s.saveRemoteFile(app, 62, -1, 23, 'new-b.bin'); await turn();
  s.afterManagerPause(f.client, 62, true)(); await turn();
  resumeOld(); await turn();
  assert.equal(buttonFor('new-b.bin'), 'dc_action_resume', 'the old resume cannot change a new task');
  s.afterManagerPause(f.client, null, true)(); await turn(); assert.equal(f.lease(), 0);
  s.afterManagerPause(f.client, null, false)(); await turn(); assert.equal(f.lease(), 1);
}
const sample = percent => ({ title: 'background', waiting: '', downloaded: percent, size: 100 });
{
  const gate = deferred(), f = fixture({ firstPublish: gate });
  const b = f.background;
  let resumed = [];
  b.bind(app, () => b.paused(1), ids => { resumed = [...ids]; b.update(1, sample(50)); });
  b.update(1, sample(20)); await turn(); await f.advance(510); b.update(1, sample(50)); await f.advance(4490);
  gate.resolve(); await turn();
  assert.match(f.row().content.normal.text, /50/);
  const action = () => f.row().actionButtons[0].wantAgent.wants[0];
  function press() {
    const want = action();
    f.events[0].cb({ code: 0 }, { event: want.action, parameters: want.parameters });
  }
  assert.deepEqual(f.row().wantAgent, f.row().actionButtons[0].wantAgent);
  press(); await f.advance(510);
  assert.equal(action().parameters.op, 'resumeAll');
  press(); await f.advance(510); assert.deepEqual(resumed, [1]);
  assert.equal(action().parameters.op, 'pauseAll');
  b.update(2, sample(30)); await f.advance(510);
  f.tray.clear();
  b.completed(2, 'second.bin', -1, 11); await f.advance(510);
  assert.equal(f.tray.size, 0, 'the first of two completions must not create a separate row after a swipe');
  b.update(1, sample(70)); await f.advance(510);
  b.completed(1, 'background', -1, 10); await turn(); assert.equal(f.tray.size, 0);
}
{
  const f = fixture(); const b = f.background;
  b.bind(app, () => {}, () => {}); b.update(1, sample(80)); await turn();
  b.completed(1, 'background', -1, 10); await turn(); assert.equal(f.tray.size, 1);
  const remove = b.afterFileRemoval(1); remove(); await turn();
  assert.equal(f.tray.size, 0);
}
// File bytes may arrive several times within one display percentage or far ahead of a system write.
{
  const f = fixture(), b = f.background;
  b.bind(app, () => {}, () => {});
  const update = (id, bytes) => b.update(id, { title: 'file-' + id, downloaded: bytes, size: 10000, waiting: '' });
  update(1, 1000); await turn();
  for (let i = 1; i <= 20; i++) {
    update(1, 1000 + i); await f.advance(500);
  }
  assert.equal(f.pushes.length, 1, 'ten seconds with unchanged visible progress publish once');
  update(2, 5000); await turn();
  const group = f.row();
  assert.equal(group.content.normal.title, 'dc_notify_title 2');
  for (let i = 1; i <= 20; i++) {
    update(1, 1000 + i * 100); await f.advance(500);
  }
  assert.equal(f.pushes.length, 4, 'group membership publishes immediately, then progress at most twice in ten seconds');
  assert.match(f.row().content.normal.text, /dc_notify_caching 40/);
  update(1, 1100); update(2, 4000); await f.advance(5000);
  assert.equal(f.pushes.length, 4, 'older byte counts from either file cannot regress the group');
  assert.equal(f.row().deliveryTime, group.deliveryTime);
  b.paused(1); b.paused(2); await turn();
  assert.equal(f.row().actionButtons[0].title, 'gs_action_resume_all', 'pause bypasses the progress timer');
  for (const id of [1, 2]) {
    b.update(id, { title: 'file-' + id, downloaded: 0, size: 10000, waiting: f.ctx.BG_WAIT_WIFI });
  }
  await turn();
  assert.match(f.row().content.normal.text, /dc_status_waiting_wifi/, 'waiting for Wi-Fi is immediate');
  b.completed(1, 'file-1', -1, 10); await turn();
  assert.equal(f.row().content.normal.title, 'file-2', 'removing a member updates the visible group immediately');
  b.completed(2, 'file-2', -1, 11); await turn();
  assert.equal(f.row().template.data.progressValue, 100);
  await f.advance(5001); assert.equal(f.tray.size, 0);
}
{
  const f = fixture();
  f.service.saveRemoteFile(app, 41, -1, 10, 'a.bin');
  f.service.saveRemoteFile(app, 42, -1, 11, 'b.bin');
  await turn();
  const snapshots = name => f.pushes.filter(r => r.content.normal.title === name);
  for (let i = 1; i <= 20; i++) {
    f.emit('updateFile', { file: file(41, i) });
    f.emit('updateFile', { file: file(42, 2 * i) });
    await f.advance(500);
  }
  assert.equal(snapshots('a.bin').length, 3);
  assert.equal(snapshots('b.bin').length, 3);
  assert.match(snapshots('a.bin').at(-1).content.normal.text, /transfer_downloading 20/);
  assert.match(snapshots('b.bin').at(-1).content.normal.text, /transfer_downloading 40/);
  f.emit('updateFile', { file: file(41, 2) }); await f.advance(5000);
  assert.equal(snapshots('a.bin').length, 3, 'an older file snapshot cannot publish a lower percentage');
  const pause = f.service.afterManagerPause(f.client, 41, true); pause(); await turn();
  assert.equal(snapshots('a.bin').at(-1).actionButtons[0].title, 'dc_action_resume');
  f.emit('updateFile', { file: file(41, 25) }); await f.advance(5000);
  assert.equal(snapshots('a.bin').length, 4, 'late bytes while paused do not flash an unchanged control');
  f.service.afterManagerPause(f.client, 41, false)(); await turn();
  assert.match(snapshots('a.bin').at(-1).content.normal.text, /transfer_downloading 25/);
}
{
  const gate = deferred(), f = fixture({ firstPublish: gate });
  const row = new f.ctx.DownloadNotificationRow(44);
  const publish = value => row.publish({ content: { normal: { title: 'test', text: value } } });
  const first = publish('start'); await turn();
  const waiters = [publish('10'), publish('20'), publish('30'), publish('paused')];
  await f.advance(100);
  gate.resolve();
  assert.deepEqual(await Promise.all([first, ...waiters]), Array(5).fill(true));
  assert.deepEqual(f.pushes.map(r => r.content.normal.text), ['start', 'paused']);
  assert.equal(f.pushes[0].deliveryTime, f.pushes[1].deliveryTime);
  f.tray.clear(); assert.equal(await publish('late'), false);
}
{
  const gate = deferred(), f = fixture({ firstPublish: gate });
  const row = new f.ctx.DownloadNotificationRow(45);
  const start = row.publish({ content: { normal: { title: 'test', text: 'start' } } }); await turn();
  const progress = row.publish({ content: { normal: { title: 'test', text: 'progress' } } });
  const done = row.publish({ content: { normal: { title: 'test', text: 'done' } } });
  const closed = row.cancel();
  gate.resolve();
  assert.deepEqual(await Promise.all([start, progress, done]), [true, false, false]);
  await closed;
  assert.equal(f.tray.size, 0);
}
{
  const gate = deferred(), f = fixture({ firstPublish: gate });
  const save = new f.ctx.DownloadSaveNotification('terminal.bin');
  save.onSaving(10); await turn();
  await f.advance(5000); save.onSaving(45); await turn();
  save.onSaved('public'); await turn();
  save.onSaving(49);
  gate.resolve(); await turn();
  assert.deepEqual(f.pushes.map(r => r.content.normal.text), ['transfer_saving 10', 'transfer_saved_to public']);
  await f.advance(5000); assert.equal(f.tray.size, 0, 'terminal cleanup starts once the last snapshot reaches the OS');
}
// Interrupted or paused remote save can be restarted by tapping Save again or on TDLib reconnect,
// and refreshes source message once on a 400 file reference error.
{
  let staleOnce = true;
  const f = fixture({
    intercept: req => {
      if (req['@type'] === 'addFileToDownloads' && req.file_id === 71 && staleOnce) {
        staleOnce = false;
        return Promise.reject(Object.assign(new Error('FILE_REFERENCE_EXPIRED'), { code: 400 }));
      }
      if (req['@type'] === 'getMessage') {
        return { content: { '@type': 'messageVideo', video: { video: { '@type': 'file', id: 71 } } } };
      }
    }
  });
  f.service.saveRemoteFile(app, 71, -1, 30, 'clip.mp4');
  await turn();
  assert.deepEqual(f.commands.filter(c => ['addFileToDownloads', 'getMessage'].includes(c['@type'])).map(c => c['@type']),
    ['addFileToDownloads', 'getMessage', 'addFileToDownloads'], 'refreshes expired file reference on initial save');
  // Simulate interruption (is_downloading_active=false) while still tracked in DownloadSaveService.
  f.emit('updateFile', { file: { id: 71, size: 100, local: { downloaded_size: 40, is_downloading_active: false, is_downloading_completed: false, path: '' } } });
  await turn();
  // Tapping Save again must re-kick addFileToDownloads instead of returning no-op.
  f.service.saveRemoteFile(app, 71, -1, 30, 'clip.mp4');
  await turn();
  assert.equal(f.commands.filter(c => c['@type'] === 'addFileToDownloads').length, 3,
    're-tapping Save after interruption restarts download');
  // Interruption followed by TDLib connectionStateReady automatically re-kicks.
  f.emit('updateFile', { file: { id: 71, size: 100, local: { downloaded_size: 40, is_downloading_active: false, is_downloading_completed: false, path: '' } } });
  f.emit('updateConnectionState', { state: { '@type': 'connectionStateReady' } });
  await turn();
  assert.equal(f.commands.filter(c => c['@type'] === 'addFileToDownloads').length, 4,
    'TDLib reconnect restarts stalled remote save');
  // Pausing then tapping Save again unpauses and re-kicks.
  f.emit('updateFileDownload', { file_id: 71, is_paused: true });
  await turn();
  assert.equal(f.lease(), 0);
  f.service.saveRemoteFile(app, 71, -1, 30, 'clip.mp4');
  await turn();
  assert.equal(f.lease(), 1);
  assert.equal(f.commands.filter(c => c['@type'] === 'addFileToDownloads').length, 5,
    'tapping Save on a paused export resumes and re-kicks it');
}
console.log('PASS: export and cache notification lifetime, removal, controls, interruption recovery, gallery and system dismissal.');
