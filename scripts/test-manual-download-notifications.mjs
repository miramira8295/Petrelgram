// Run the compiled chat tap, TDLib task tracking and OS notification renderer. The
// transport, notification tray, WantAgent and clock are controlled test boundaries.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const source = name => fs.readFileSync(compiled + name + '.ts', 'utf8');
function moduleCode(name, names) {
  const ast = ts.createSourceFile(name, source(name), ts.ScriptTarget.Latest, true);
  const content = ast.statements.filter(n => !ts.isImportDeclaration(n))
    .map(n => n.getText(ast).replace(/^export /, '')).join('\n');
  return '{' + content + '\nObject.assign(globalThis, {' + names.join(',') + '});}';
}
function methods(name, className, names) {
  const ast = ts.createSourceFile(name, source(name), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(s => ts.isClassDeclaration(s) && s.name?.text === className);
  assert.ok(cls, className);
  return 'globalThis.' + className + ' = class {' + names.map(key => {
    const method = cls.members.find(m => m.name?.text === key);
    assert.ok(method, className + '.' + key);
    return method.getText(ast);
  }).join('\n') + '}';
}
function stateSubscription() {
  const name = 'store/MessageStore';
  const ast = ts.createSourceFile(name, source(name), ts.ScriptTarget.Latest, true);
  function find(node) {
    if (ts.isCallExpression(node) && node.expression.getText(ast) === 'manualDownloadNotifications.onState') {
      return node.getText(ast);
    }
    return ts.forEachChild(node, find);
  }
  const expression = find(ast);
  assert.ok(expression, 'the message store subscribes to manual transfer state');
  return 'globalThis.bindMessageState = function() {return ' + expression + ';};';
}
const transpile = input => ts.transpileModule(input, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
const program = transpile([
  moduleCode('util/downloadNotify', ['NOTIFICATION_ID_START', 'NOTIFICATION_ID_END', 'nextNotificationIdAfter', 'DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS']),
  moduleCode('util/downloadCenterModel', ['progressPercent', 'DC_SOURCE_MANAGER', 'DC_STATE_COMPLETE', 'DC_STATE_FAILED', 'DC_STATE_PAUSED', 'DC_STATE_QUEUED', 'DC_STATE_PARTIAL', 'DC_STATE_WAITING_NETWORK', 'DC_STATE_WAITING_WIFI', 'kindOfTdContentType', 'refineKindByName', 'copyDownloadCenterItem', 'DC_STATE_DOWNLOADING', 'SPEED_MIN_INTERVAL_MS', 'nextSpeed']),
  moduleCode('util/downloadCenterWant', ['DOWNLOAD_CENTER_WANT_KEY', 'stashDownloadCenterWant']),
  moduleCode('util/deferredRemoval', ['DeferredRemoval']),
  moduleCode('util/recentValues', ['RecentValues']),
  moduleCode('util/mediaProgressChannel', ['progressForOr', 'publishProgress', 'progressFor']),
  moduleCode('util/uploadProgress', ['uploadPercentOf']),
  moduleCode('util/downloadPriority', ['mediaDownloadPriority', 'MEDIA_USER_PRIORITY']),
  moduleCode('store/DownloadApi', ['setDownloadPaused', 'setAllDownloadsPaused', 'removeDownload', 'downloadFileName', 'parseDownloadEntry']),
  moduleCode('util/fileMessage', ['displayFileName']),
  moduleCode('store/StorageApi', ['formatBytes']),
  moduleCode('services/ContinuousTask', ['findContinuousTaskId', 'startContinuousTask', 'stopContinuousTask']),
  moduleCode('services/DownloadNotificationRow', ['DownloadNotificationRow']),
  moduleCode('services/DownloadNotificationAction', ['downloadActionAgent', 'MANUAL_DOWNLOAD_EVENT_SUFFIX']),
  '(() => ' + moduleCode('services/DownloadSaveNotification', ['DownloadTransferKeepAlive']) + ')();',
  'const ACTION_EVENT_SUFFIX = globalThis.MANUAL_DOWNLOAD_EVENT_SUFFIX;',
  moduleCode('services/ManualDownloadNotifier', ['manualDownloadNotifier', 'manualDownloadProgressText', 'MANUAL_DOWNLOAD_EVENT_SUFFIX']),
  moduleCode('services/ManualDownloadNotifications', ['manualDownloadNotifications']),
  methods('entryability/EntryAbility', 'EntryAbility', ['subscribeDownloadActions']),
  methods('pages/chat/MediaSaveState', 'MediaSaveState', ['onFileTap', 'leavePendingFileInDownloads', 'onSnapshot']),
  methods('pages/chat/ChatPage', 'ChatPage', ['handleWillHide', 'onAppForegroundChanged']),
  moduleCode('store/DownloadCenterStore', ['DownloadCenterStore']),
  stateSubscription(),
  methods('store/MessageStore', 'MessageStore', ['requestManualDownload', 'requestVideoDownload', 'requestVideoForPlayback', 'startVideoDownload', 'pauseFileDownload', 'onFile', 'applyFile', 'downloadPercent', 'isSendingFile'])
].join('\n'));
const noop = () => { };
const nextTurn = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}
const app = { abilityInfo: { bundleName: 'org.test.petrelgram', name: 'EntryAbility', moduleName: 'entry' } };
const resource = (key, ...args) => [key, ...args].join(' ');
function doc(messageId, fileId) {
  return {
    id: messageId, chatId: -5, contentType: 'file', videoFileId: fileId, videoPath: '',
    videoFileName: 'sample-' + fileId + '.pdf', videoFileSize: 1024,
    videoProgress: 0, videoFailed: false, mediaDownloadActive: false
  };
}
function file(id, bytes, complete = false) {
  return {
    '@type': 'file', id, size: 1024, expected_size: 1024,
    local: {
      downloaded_size: bytes, downloaded_prefix_size: bytes, is_downloading_active: !complete,
      is_downloading_completed: complete, path: complete ? '/test/' + id : ''
    }
  };
}
// Match the observed basic card: the same common event on body and button expands
// the card on first tap. Tapping its expanded title dispatches the body event.
function tapNotification(request, expanded = false) {
  const buttons = request.template ? [] : request.actionButtons ?? [];
  if (!expanded && buttons.length && request.wantAgent?.info.actionType === 'event') return { buttons };
  return { destination: request.wantAgent?.info, buttons: [] };
}
function createFixture({ beforePublish = null, interceptRequest = null } = {}) {
  let time = 1_000_000, nextId = 1800000000, timerId = 0, uuid = 0, keepAliveId = 0;
  const timers = new Map(), tray = new Map(), posted = [], canceled = [], live = new Set(), storage = new Map();
  const files = new Map(), subscriptions = new Map(), sent = [], leases = new Set();
  const clearedBackground = [], clearedExports = [];
  const exportRows = new Map();
  const transport = {
    onUpdate(type, listener) {
      if (!subscriptions.has(type)) subscriptions.set(type, new Set());
      subscriptions.get(type).add(listener);
      return () => subscriptions.get(type).delete(listener);
    },
    async send(req) {
      sent.push({ ...req });
      const intercepted = interceptRequest?.(req);
      if (intercepted !== undefined) return intercepted;
      if (['addFileToDownloads', 'downloadFile', 'getFile'].includes(req['@type'])) return files.get(req.file_id) ?? file(req.file_id, 0);
      return { '@type': 'ok' };
    }
  };
  const agents = {
    OperationType: { START_ABILITY: 'start', SEND_COMMON_EVENT: 'event' },
    WantAgentFlags: { UPDATE_PRESENT_FLAG: 1, CONSTANT_FLAG: 2 },
    async getWantAgent(info) { return { info }; }
  };
  const notifications = {
    SlotType: { OTHER_TYPES: 1, SOCIAL_COMMUNICATION: 2 }, ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 },
    async publish(req) {
      if (beforePublish) await beforePublish(req);
      if (req.updateOnly && !tray.has(req.id)) throw Object.assign(new Error('notification no longer exists'), { code: 1600007 });
      const snapshot = structuredClone(req);
      tray.set(req.id, snapshot); posted.push(snapshot);
    },
    async cancel(id) { tray.delete(id); canceled.push(id); }
  };
  const registrations = new Map();
  const events = {
    createSubscriberSync(info) {
      assert.equal(info.publisherBundleName, app.abilityInfo.bundleName);
      return { info };
    },
    subscribe(sub, callback) { for (const name of sub.info.events) registrations.set(name, callback); },
    unsubscribe: noop
  };
  const context = vm.createContext({
    getTdClient: () => transport, getUiAbilityContext: () => app, Monitor: () => noop,
    isBackgroundCaching: () => false, afterBackgroundCacheRemoval: id => () => clearedBackground.push(id),
    downloadSaveService: {
      afterFileRemoval: (_client, id) => () => clearedExports.push(id), action: async () => {},
      handlesTransfer: (client, id) => client === transport && exportRows.has(id),
      afterManagerPause(client, id, paused) {
        const matches = [...exportRows.values()].filter(row => client === transport && (id === null || row.id === id));
        return () => { for (const row of matches) row.paused = paused; };
      }
    },
    deviceInfo: { sdkApiVersion: 20 }, hideNoticeChat: noop,
    autosaveEnabled: () => false, cancelClearChatDetailHiding: noop, cancelClearChatDetailDockHiding: noop,
    scheduleClearChatDetailDockHiding: noop, parkSenderAnimations: noop,
    coordinateChatPageWillHide: noop, getVoicePlayback: () => ({ pauseForBackground: noop }),
    util: { generateRandomUUID: () => 'task-' + (++uuid) }, acquireTransferKeepAlive: () => {
      leases.add(++keepAliveId);
      return keepAliveId;
    }, releaseTransferKeepAlive: id => leases.delete(id),
    notificationManager: notifications, wantAgent: agents, commonEventManager: events,
    allocateDownloadNotificationId: () => nextId++, markDownloadNotificationLive: (id, on) => on ? live.add(id) : live.delete(id),
    downloadProgressTemplateSupported: async () => true, DOWNLOAD_PROGRESS_TEMPLATE: 'downloadTemplate',
    AppStorage: { setOrCreate: (k, v) => storage.set(k, v), get: k => storage.get(k) },
    Date: class extends Date { static now() { return time; } },
    setTimeout(fn, ms) { const id = ++timerId; timers.set(id, { fn, at: time + ms }); return id; }, clearTimeout: id => timers.delete(id),
    forgetCachedMedia: noop, cacheRecordFor: () => undefined, pruneUnprotectedCacheRecords: noop,
    canDestructiveCacheActionProceed: () => true, ensureProtectedChats: async () => true,
    isCacheFileProtected: () => false, otherProtectedSourceForFile: () => 0,
    protectedChatIdSet: () => new Set(), protectedChatIds: () => [], protectedChatsState: () => 'ready',
    subscribeProtectedChats: () => noop, collectSourceChatIds: (id, arr) => arr ?? (id ? [id] : []),
    formatPreview: () => 'Document', str: resource, $r: resource, logE: noop, logI: noop, logW: noop, showToast: noop,
    isVideoPath: p => p.endsWith('.mp4'), publishThumbPath: noop, recordFileDc: noop
  });
  vm.runInContext(program, context);
  context.manualDownloadNotifier.bind(app);
  Object.assign(new context.EntryAbility(), { context: app }).subscribeDownloadActions();
  const messages = [doc(501, 81), doc(502, 82), doc(503, 83)];
  const store = Object.assign(new context.MessageStore(), {
    chatId: -5, client: transport, messages, managedFiles: new Set(), videoFileToMsg: new Map(), userRequestedFiles: new Set(),
    completedFilePaths: new Map(), refreshedFiles: new Set(), videoPendingRefresh: new Map(),
    indexOf: id => messages.findIndex(m => m.id === id),
    patchVideoEntries(id, fn) { for (const m of messages) if (m.videoFileId === id) fn(m); },
    applyFile: noop, raiseFilePriority: noop, consumeLiveIncomingMediaIds: () => []
  });
  const offChat = context.bindMessageState.call(store);
  const center = new context.DownloadCenterStore(noop);
  center.scheduleCacheStatsRefresh = noop;
  const opened = [];
  const media = Object.assign(new context.MediaSaveState(), {
    host: { context: () => app, store: () => store, findMsg: id => messages.find(m => m.id === id) },
    openDownloadedFile: m => opened.push(m.id), pendingGallerySaveId: 0, processAutomaticGallerySave: noop
  });
  const page = Object.assign(new context.ChatPage(), {
    cancelImeFollow: noop, mediaSave: media, remoteDelete: { flush: noop }, inputSwitch: { cancel: noop },
    dropReceiver: { cancel: noop }, timeline: { captureHiddenAnchor: noop }, captureScrollResume: noop,
    isSplitChatLayout: () => false, drainMessageReuseBucketsOnHide: noop,
    appIsForeground: false, exitViewerLandscape: noop, cancelImeFollow: noop
  });
  async function tick(ms = 0) {
    const end = time + ms;
    await nextTurn();
    for (; ;) {
      const due = [...timers].filter(([, t]) => t.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      const [id, t] = due; timers.delete(id); time = t.at; t.fn(); await nextTurn();
    }
    time = end; await nextTurn();
  }
  function emit(type, data) {
    if (type === 'updateFile') files.set(data.file.id, data.file);
    for (const cb of subscriptions.get(type) ?? []) cb({ '@type': type, ...data });
  }
  function row(fileId) {
    return [...tray.values()].find(r => JSON.stringify(r.content).includes('sample-' + fileId + '.pdf'));
  }
  function actionWant(row) {
    assert.equal(row.content.notificationContentType, notifications.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT);
    assert.equal(row.template, undefined, 'ordinary notifications keep actions available on expansion');
    assert.equal(row.tapDismissed, false, 'the row must remain after a pause or resume');
    const { buttons } = tapNotification(row);
    assert.equal(buttons.length, 1);
    const info = buttons[0].wantAgent.info;
    assert.equal(row.wantAgent, buttons[0].wantAgent, 'the title and visible button have the identical action');
    assert.equal(tapNotification(row, true).destination, info);
    assert.equal(info.actionType, 'event');
    const target = info.wants[0];
    assert.equal(buttons[0].title, target.parameters.action === 'pause' ? 'dc_action_pause' : 'dc_action_resume');
    assert.ok(row.content.normal.text.startsWith('dc_notify_tap_for_controls ' + buttons[0].title),
      'the first text in a collapsed card describes the available action');
    return target;
  }
  return { clearedBackground, clearedExports, exportRows, context, media, page, opened, store, center, transport, sent, offChat, leases, tray, posted, canceled, storage, messages, live, emit, tick, row, actionWant, registrations, scheduledTimers: () => timerId };
}

{
  const f = createFixture();
  f.media.onFileTap(501); f.media.onFileTap(502); await f.tick(800);
  const a = f.row(81), b = f.row(82);
  assert.ok(a && b, 'both manual taps post a named notification');
  assert.notEqual(a.id, b.id); assert.equal(f.tray.size, 2); assert.equal(f.leases.size, 2);
  assert.deepEqual(f.sent.filter(r => r['@type'] === 'addFileToDownloads').map(r => [r.file_id, r.message_id]), [[81, 501], [82, 502]]);
  assert.match(a.content.normal.text, /downloading.*0 B \/ 1\.0 KB.*\b0%/);
  const staleButton = f.actionWant(a);
  assert.equal(staleButton.parameters.fileId, 81); assert.equal(staleButton.parameters.action, 'pause');
  assert.ok(staleButton.parameters.token);
  assert.equal(staleButton.bundleName, app.abilityInfo.bundleName);
  assert.notEqual(staleButton.parameters.token, f.actionWant(b).parameters.token);
  assert.notEqual(a.actionButtons[0].wantAgent.info.requestCode, b.actionButtons[0].wantAgent.info.requestCode);
  f.emit('updateFile', { file: file(81, 256) }); f.emit('updateFile', { file: file(82, 768) }); await f.tick(5000);
  assert.equal(f.row(81).id, a.id); assert.equal(f.row(82).id, b.id);
  assert.match(f.row(81).content.normal.text, /downloading.*256 B \/ 1\.0 KB.*25%/);
  assert.match(f.row(82).content.normal.text, /downloading.*768 B \/ 1\.0 KB.*75%/);
  const masked = { ...f.row(81), template: { name: 'downloadTemplate' } };
  assert.equal(masked.actionButtons.length, 1);
  assert.equal(tapNotification(masked).buttons.length, 0, 'template acceptance alone cannot establish a visible action');
  assert.equal(f.actionWant(f.row(81)).parameters.action, 'pause', 'progress updates keep the action available');
  function dispatch(action) {
    const handler = f.registrations.get(action.action);
    assert.ok(handler, 'the application listens to the same action as its button');
    handler({ code: 0 }, { event: action.action, parameters: action.parameters });
  }
  dispatch(staleButton); await f.tick(800);
  assert.equal(f.sent.filter(r => r['@type'] === 'toggleDownloadIsPaused').at(-1).is_paused, true);
  assert.equal(f.actionWant(f.row(81)).parameters.action, 'resume');
  assert.equal(f.actionWant(f.row(82)).parameters.action, 'pause');
  assert.match(f.row(81).content.normal.text, /gs_paused.*256 B \/ 1\.0 KB.*25%/);
  assert.equal(f.messages[0].mediaDownloadActive, false);
  assert.equal(f.messages[1].mediaDownloadActive, true);
  assert.equal(f.leases.size, 1);
  dispatch(tapNotification(f.row(81), true).destination.wants[0]); await f.tick(800);
  assert.equal(f.sent.filter(r => r['@type'] === 'toggleDownloadIsPaused').at(-1).is_paused, false);
  assert.equal(f.actionWant(f.row(81)).parameters.action, 'pause');
  f.emit('updateFileRemovedFromDownloads', { file_id: 81 }); await f.tick(600);
  assert.equal(f.row(81), undefined); assert.ok(f.row(82));
  assert.equal(f.messages[0].mediaDownloadActive, false);
  f.media.onFileTap(501); await f.tick(800);
  const renewed = f.actionWant(f.row(81));
  assert.notEqual(renewed.parameters.token, staleButton.parameters.token);
  const before = f.sent.length; dispatch(staleButton); await f.tick(100);
  assert.equal(f.sent.length, before, 'a stale button cannot pause the new transfer');
  f.offChat();
  f.emit('updateFile', { file: file(82, 1024, true) }); await f.tick(1000);
  const completed = f.row(82);
  assert.match(completed.content.normal.text, /music_downloaded.*1\.0 KB \/ 1\.0 KB.*100%/);
  assert.equal(completed.actionButtons?.length ?? 0, 0);
  assert.equal(completed.tapDismissed, true);
  const { destination } = tapNotification(completed);
  assert.equal(destination.actionType, 'start');
  assert.equal(destination.wants[0].parameters.openDownloadCenter, true);
  assert.equal(f.storage.get('pendingOpenDownloadCenter'), undefined);
  f.context.stashDownloadCenterWant(destination.wants[0]);
  assert.ok(f.storage.get('pendingOpenDownloadCenter') > 0);
  await f.tick(5100);
  assert.equal(f.row(82), undefined); assert.ok(f.row(81), 'other active notification survives');
  const countBefore = f.posted.length;
  f.store.requestVideoForPlayback(503); f.emit('updateFile', { file: file(83, 512) });
  f.emit('updateFileAddedToDownloads', { file_download: { file_id: 991, complete_date: 0, is_paused: false } });
  await f.tick(1000);
  assert.equal(f.sent.filter(r => r['@type'] === 'downloadFile').at(-1).file_id, 83);
  assert.equal(f.row(83), undefined); assert.equal(f.posted.length, countBefore, 'ordinary playback and unowned manager events stay silent');
  f.context.manualDownloadNotifications.reset(); await f.tick(100);
  assert.equal(f.tray.size, 0); assert.equal(f.leases.size, 0);
}

// Completing a document opens its picker only while its originating chat stays visible.
for (const leave of [null, 'handleWillHide', 'onAppForegroundChanged']) {
  const f = createFixture();
  f.media.onFileTap(501);
  await f.tick();
  if (leave) f.page[leave]();
  f.emit('updateFile', { file: file(81, 512) });
  await f.tick(5000);
  assert.match(f.row(81).content.normal.text, /512 B \/ 1\.0 KB.*50%/);
  f.emit('updateFile', { file: file(81, 1024, true) });
  f.messages[0].videoPath = '/test/81';
  f.media.onSnapshot(f.messages, f.store, 'channel');
  await f.tick(800);
  assert.deepEqual(f.opened, leave ? [] : [501]);
  assert.equal(f.row(81).actionButtons?.length ?? 0, 0);
}

// A resume from the download center creates an independent row and uses the manager controls.
{
  const f = createFixture();
  const raw = {
    file_id: 91, complete_date: 0, add_date: 10, is_paused: true,
    message: { id: 510, chat_id: -5, content: { '@type': 'messageDocument', document: { file_name: 'sample-91.pdf' } } }
  };
  const item = f.center.managerItem(f.context.parseDownloadEntry(raw));
  item.downloaded = 256; item.size = 1024;
  f.center.managerActive.push(item);
  await f.center.resume(app, item);
  await f.tick();
  assert.equal(f.row(91).content.normal.title, item.name);
  assert.match(f.row(91).content.normal.text, /256 B \/ 1\.0 KB.*25%/);
  await f.center.pause(item);
  await f.tick();
  assert.equal(f.actionWant(f.row(91)).parameters.action, 'resume');
  await f.center.cancel(item);
  assert.deepEqual(f.sent.filter(r => r['@type'] === 'removeFileFromDownloads')
    .map(r => [r.file_id, r.delete_from_cache]), [[91, true]]);
  await f.tick();
  assert.equal(f.row(91), undefined, 'successful removal retracts the row even without a manager update');
  assert.deepEqual(f.clearedBackground, [91]);
  assert.deepEqual(f.clearedExports, [91]);
}

// A pending export already owns a notification for this file. The center controls that transfer.
{
  const f = createFixture();
  const item = {fileId: 91, source: 'manager', state: 'paused', name: 'sample-91.pdf', size: 1024, downloaded: 256};
  const exportRow = {id: 91, paused: true};
  f.exportRows.set(91, exportRow);
  f.center.managerActive.push(item);
  await f.center.resume(app, item);
  await f.tick();
  assert.equal(exportRow.paused, false);
  assert.equal(f.context.manualDownloadNotifications.paused(f.transport, 91), undefined);
  assert.equal(f.posted.length, 0, 'resuming an export must not also publish a manual download row');
  await f.center.pause(item);
  assert.equal(exportRow.paused, true);
  assert.deepEqual(f.sent.filter(req => req['@type'] === 'toggleDownloadIsPaused')
    .map(req => [req.file_id, req.is_paused]), [[91, false], [91, true]]);
  f.center.items = () => [];
  f.center.loadManagerActive = async () => {};
  await f.center.toggleAll(app, false);
  assert.equal(exportRow.paused, false);
  await f.center.toggleAll(app, true);
  assert.equal(exportRow.paused, true);
  await f.tick();
  assert.equal(f.exportRows.size, 1);
  assert.equal(f.posted.length, 0);
}

// A manager re-registration sends Removed, then Added before the local getFile response.
{
  const barrier = deferred();
  const f = createFixture({interceptRequest: req => req['@type'] === 'getFile' ? barrier.promise : undefined});
  f.media.onFileTap(501);
  await f.tick();
  const initial = f.row(81), token = f.actionWant(initial).parameters.token;
  f.emit('updateFileRemovedFromDownloads', {file_id: 81});
  f.emit('updateFile', {file: file(81, 1024, true)});
  assert.equal(f.opened.length, 0);
  f.emit('updateFileAddedToDownloads', {file_download: {file_id: 81, is_paused: false, complete_date: 0}});
  barrier.resolve(file(81, 512));
  await f.tick();
  assert.equal(f.row(81).id, initial.id);
  assert.equal(f.actionWant(f.row(81)).parameters.token, token);
  assert.equal(f.leases.size, 1);
}

// A failed batch member still has its active notification; only acknowledged deletions release owners.
{
  const f = createFixture({interceptRequest: req => {
    if (req['@type'] === 'removeFileFromDownloads' && req.file_id === 82) return Promise.reject(Error('delete failed'));
  }});
  f.media.onFileTap(501); f.media.onFileTap(502);
  await f.tick();
  const selection = [81, 82].map(fileId => ({fileId, state: 'downloading', source: 'manager'}));
  assert.equal(await f.center.deleteBatch(selection), 1);
  await f.tick();
  assert.equal(f.row(81), undefined); assert.ok(f.row(82));
  assert.equal(f.leases.size, 1);
  assert.deepEqual(f.clearedExports, [81]); assert.deepEqual(f.clearedBackground, [81]);
}

// After an actual removal a new transfer can enroll the same file before the old delete ACK arrives.
{
  const ack = deferred();
  const f = createFixture({interceptRequest: req => req['@type'] === 'removeFileFromDownloads' ? ack.promise : undefined});
  f.media.onFileTap(501);
  await f.tick();
  const old = f.actionWant(f.row(81)).parameters.token;
  const deleting = f.center.cancel({fileId: 81, source: 'manager'});
  f.emit('updateFileRemovedFromDownloads', {file_id: 81});
  await f.tick();
  f.media.onFileTap(501);
  await f.tick();
  const next = f.actionWant(f.row(81)).parameters.token;
  assert.notEqual(next, old);
  ack.resolve({'@type': 'ok'});
  await deleting; await f.tick();
  assert.equal(f.actionWant(f.row(81)).parameters.token, next);
}

// An old page can leave its undo window after account selection has already switched.
for (const changedAccount of [false, true]) {
  const f = createFixture();
  const item = {fileId: 81, source: 'manager', state: 'downloading'};
  const removal = new f.context.DeferredRemoval(noop);
  let committed;
  removal.schedule({ids: ['81'], message: 'delete', commit: () => { committed = f.center.deleteBatch([item]); }});
  const otherCalls = [];
  const other = { send: async req => { otherCalls.push(req); return {}; } };
  if (changedAccount) {
    f.context.getTdClient = () => other;
  }
  removal.flush();
  assert.equal(await committed, changedAccount ? 0 : 1);
  assert.equal(f.sent.filter(req => req['@type'] === 'removeFileFromDownloads').length, changedAccount ? 0 : 1);
  assert.deepEqual(otherCalls, [], 'a deferred delete must never address the next account');
}

// Two files embedded in the same rich message share a message ID. Their manager
// rows and notifications resolve the individual file name by TDLib file ID.
{
  const f = createFixture();
  const message = {
    id: 700, chat_id: -5,
    content: {
      '@type': 'messageRichMessage', message: {
        blocks: [
          {
            '@type': 'pageBlockDetails', blocks: [
              { '@type': 'pageBlockDocument', document: { file_name: 'guide.pdf', document: { id: 91 } } },
              { '@type': 'pageBlockDocument', document: { file_name: 'invoice.pdf', document: { id: 92 } } }
            ]
          }
        ]
      }
    }
  };
  for (const [fileId, expected] of [[91, 'guide.pdf'], [92, 'invoice.pdf']]) {
    const raw = { file_id: fileId, message, complete_date: 0, add_date: 10, is_paused: true };
    const item = f.center.managerItem(f.context.parseDownloadEntry(raw));
    assert.equal(item.messageId, 700);
    assert.equal(item.name, expected);
    await f.center.resume(app, item);
    f.emit('updateFileAddedToDownloads', { file_download: { ...raw, is_paused: false } });
  }
  await f.tick(800);
  assert.deepEqual([...f.tray.values()].map(row => row.content.normal.title).sort(), ['guide.pdf', 'invoice.pdf']);
}

// The button offered after TDLib's pause update must still resume when pause's own ACK is late.
{
  const pause = deferred(), resume = deferred();
  let holdResume = false;
  const f = createFixture({
    interceptRequest: req => {
      if (req['@type'] !== 'toggleDownloadIsPaused') return;
      if (req.is_paused) return pause.promise;
      if (holdResume) return resume.promise;
    }
  });
  f.media.onFileTap(501);
  await f.tick();
  const controller = f.context.manualDownloadNotifications;
  const first = f.actionWant(f.row(81)).parameters;
  const beforeControl = f.sent.length;
  const pausing = controller.action(81, first.token, true);
  f.emit('updateFileDownload', { file_id: 81, complete_date: 0, is_paused: true });
  await f.tick();
  holdResume = true;
  const next = f.actionWant(f.row(81)).parameters;
  assert.equal(next.action, 'resume');
  const continuing = controller.action(81, next.token, false);
  const controls = () => f.sent.slice(beforeControl).map(r =>
    [r['@type'], r.file_id, r.is_paused ?? r.only_if_pending]);
  const expected = [
    ['toggleDownloadIsPaused', 81, true],
    ['cancelDownloadFile', 81, false],
    ['toggleDownloadIsPaused', 81, false]
  ];
  assert.deepEqual(controls(), expected, 'the direct prefetch is canceled before resume');
  pause.resolve({ '@type': 'ok' });
  await pausing; await f.tick();
  assert.deepEqual(f.sent.filter(r => r['@type'] === 'toggleDownloadIsPaused')
    .slice(-2).map(r => r.is_paused), [true, false]);
  resume.resolve({ '@type': 'ok' });
  await continuing; await f.tick();
  assert.deepEqual(controls(), expected, 'the late pause ACK cannot stop the resumed file');
  assert.equal(f.actionWant(f.row(81)).parameters.action, 'pause');
}

// addFileToDownloads may return only after the user has pressed Pause.
{
  const add = deferred(), pause = deferred();
  const f = createFixture({
    interceptRequest: req => {
      if (req['@type'] === 'addFileToDownloads') return add.promise;
      if (req['@type'] === 'toggleDownloadIsPaused' && req.is_paused) return pause.promise;
    }
  });
  f.media.onFileTap(501);
  await f.tick();
  const token = f.actionWant(f.row(81)).parameters.token;
  const pausing = f.context.manualDownloadNotifications.action(81, token, true);
  add.resolve(file(81, 10));
  await f.tick();
  pause.resolve({ '@type': 'ok' });
  await pausing; await f.tick();
  assert.equal(f.actionWant(f.row(81)).parameters.action, 'resume');
}

// OS may finish publishing an old row after the transfer was canceled and restarted.
{
  let release;
  let blocked = false;
  const gate = new Promise(resolve => { release = resolve; });
  const f = createFixture({
    beforePublish: req => {
      if (!blocked && req.content.normal.title === 'sample-81.pdf' && req.content.normal.text.includes('25%')) {
        blocked = true;
        return gate;
      }
    }
  });
  f.media.onFileTap(501);
  await f.tick(1000);
  const oldId = f.row(81).id;
  f.emit('updateFile', { file: file(81, 256) });
  await f.tick(5000);
  assert.ok(blocked);
  f.emit('updateFileRemovedFromDownloads', { file_id: 81 });
  await f.tick();
  assert.equal(f.messages[0].mediaDownloadActive, false);
  f.media.onFileTap(501);
  await f.tick(800);
  release();
  await f.tick(800);
  assert.equal(f.tray.size, 1);
  assert.notEqual(f.row(81).id, oldId);
  assert.ok(f.canceled.includes(oldId));
}

// Unknown-size transfers still show actionable byte progress; percentages need an actual denominator.
{
  const f = createFixture();
  const id = 81, ctrl = f.context.manualDownloadNotifications;
  const start = ctrl.start(app, f.transport, id, 'sample-81.pdf', 0);
  await f.tick();
  const initial = f.row(id);
  assert.match(initial.content.normal.text, /downloading.*0 B \/ file_unknown_size/);
  assert.doesNotMatch(initial.content.normal.text, /%/);
  assert.equal(f.actionWant(initial).parameters.action, 'pause');
  const unknown = file(id, 73);
  unknown.size = 0; unknown.expected_size = 0;
  ctrl.accepted(f.transport, id, start, unknown);
  await f.tick(15000);
  const active = f.row(id);
  assert.match(active.content.normal.text, /downloading.*73 B \/ file_unknown_size/);
  assert.doesNotMatch(active.content.normal.text, /%/);
  const button = f.actionWant(active);
  await ctrl.action(id, button.parameters.token, true);
  await f.tick(800);
  assert.match(f.row(id).content.normal.text, /gs_paused.*73 B/);
  assert.equal(f.actionWant(f.row(id)).parameters.action, 'resume');
}

// Pace raw TDLib events against what the card actually displays. Include the
// first post and flush the final deadline after the stream goes quiet.
const MiB = 1024 * 1024;
for (const stream of [
  { label: 'known fast', size: 100 * MiB, initial: 0, steps: 200, bytes: MiB / 4, ms: 50, posts: 3, final: /50\.0 MB.*50%/ },
  { label: 'known slow', size: 100 * MiB, initial: 0, steps: 20, bytes: 1024, ms: 1000, posts: 3, final: /20\.0 KB.*0%/ },
  { label: 'unknown fast', size: 0, initial: 0, steps: 100, bytes: MiB / 16, ms: 100, posts: 3, final: /6\.3 MB \/ file_unknown_size$/ },
  { label: 'same display', size: 100 * MiB, initial: 8 * MiB, steps: 20, bytes: 1, ms: 600, posts: 1, final: /8\.0 MB.*8%/ }
]) {
  const f = createFixture(), ctrl = f.context.manualDownloadNotifications;
  const attempt = ctrl.start(app, f.transport, 81, 'sample-81.pdf', stream.size, stream.initial);
  ctrl.accepted(f.transport, 81, attempt); await f.tick();
  for (let i = 1; i <= stream.steps; i++) {
    const update = file(81, stream.initial + i * stream.bytes);
    update.size = stream.size; update.expected_size = stream.size;
    f.emit('updateFile', { file: update });
    await f.tick(stream.ms);
  }
  await f.tick(15000);
  assert.equal(f.posted.length, stream.posts, stream.label);
  assert.equal(new Set(f.posted.map(r => r.content.normal.text)).size, stream.posts, stream.label);
  assert.match(f.row(81).content.normal.text, stream.final, stream.label);
  assert.ok(f.scheduledTimers() <= (stream.posts - 1) * 2, stream.label + ' coalesces timer wakeups');
}

// Pending progress is folded into the latest pause, resume or completion immediately.
{
  const f = createFixture();
  f.media.onFileTap(501); await f.tick();
  f.emit('updateFile', { file: file(81, 128) }); await f.tick(50);
  assert.equal(f.posted.length, 1);
  f.emit('updateFileDownload', { file_id: 81, is_paused: true }); await f.tick();
  assert.match(f.row(81).content.normal.text, /gs_paused.*128 B.*12%/);
  f.emit('updateFileDownload', { file_id: 81, is_paused: false }); await f.tick();
  assert.match(f.row(81).content.normal.text, /downloading.*128 B.*12%/);
  f.emit('updateFile', { file: file(81, 1024, true) }); await f.tick();
  assert.match(f.row(81).content.normal.text, /music_downloaded.*100%/);
  await f.tick(15000);
  assert.equal(f.posted.length, 4);
  assert.equal(f.tray.size, 0);
}

// The local getFile read separates deletion from manager re-registration. A
// pending progress timer cannot refresh during the read or recreate a deleted row.
for (const readded of [false, true]) {
  const read = deferred();
  const f = createFixture({ interceptRequest: req => req['@type'] === 'getFile' ? read.promise : undefined });
  f.media.onFileTap(501); await f.tick();
  f.emit('updateFile', { file: file(81, 512) });
  f.emit('updateFileRemovedFromDownloads', { file_id: 81 });
  await f.tick(5000);
  assert.equal(f.posted.length, 1);
  if (readded) f.emit('updateFileAddedToDownloads', { file_download: { file_id: 81, is_paused: false } });
  read.resolve(file(81, 512)); await f.tick(15000);
  assert.equal(f.posted.length, readded ? 2 : 1);
  if (readded) assert.match(f.row(81).content.normal.text, /512 B.*50%/);
  else assert.equal(f.tray.size, 0);
}

// Removing a card from the system tray keeps it hidden for the rest of that
// task. Later progress, pause and completion can't create it a second time.
{
  const attempts = [];
  const f = createFixture({ beforePublish: req => { attempts.push([req.id, req.updateOnly]); } });
  f.media.onFileTap(501); f.media.onFileTap(502); await f.tick(800);
  const initial = f.row(81), other = f.row(82);
  assert.deepEqual(attempts.filter(a => a[0] === initial.id)[0], [initial.id, false]);
  f.emit('updateFile', { file: file(81, 256) }); await f.tick(5000);
  assert.equal(f.row(81).updateOnly, true);
  f.tray.delete(initial.id);
  f.emit('updateFile', { file: file(81, 512) }); await f.tick(5000);
  const afterSwipe = attempts.filter(a => a[0] === initial.id).length;
  f.emit('updateFileDownload', { file_id: 81, is_paused: true, complete_date: 0 });
  f.emit('updateFile', { file: file(81, 1024, true) }); await f.tick(6000);
  assert.equal(f.row(81), undefined);
  assert.equal(attempts.filter(a => a[0] === initial.id).length, afterSwipe);
  assert.ok(attempts.filter(a => a[0] === initial.id).slice(1).every(a => a[1]));
  assert.equal(f.row(82).id, other.id);
  f.context.manualDownloadNotifications.start(app, f.transport, 81, 'sample-81.pdf', 1024);
  await f.tick(800);
  assert.notEqual(f.row(81).id, initial.id);
  assert.equal(f.row(81).updateOnly, false);
}

// A failing initial submission can retry as a creation. Updates are serialized
// behind the successful initial submission, including a dismissal during I/O.
{
  const gate = deferred(), flags = [];
  const f = createFixture({ beforePublish: async req => {
    flags.push(req.updateOnly);
    if (flags.length === 1) throw Object.assign(new Error('service unavailable'), { code: 1600003 });
    if (flags.length === 2) await gate.promise;
  } });
  const row = new f.context.DownloadNotificationRow(991);
  await assert.rejects(row.publish({}), e => e.code === 1600003);
  const posting = row.publish({});
  await nextTurn(); // The first creation is already in the OS call.
  const updating = row.publish({});
  await nextTurn();
  assert.deepEqual(flags, [false, false]);
  gate.resolve();
  assert.deepEqual(await Promise.all([posting, updating]), [true, true]);
  assert.deepEqual(flags, [false, false, true]);
  f.tray.delete(991);
  assert.equal(await row.publish({}), false);
  assert.equal(await row.publish({}), false);
  assert.deepEqual(flags, [false, false, true, true]);
  await row.cancel();
}

// The system transfer notice and individual file notices have separate IDs.
// Only the next explicit acquisition may restart a canceled system task.
for (const withTaskId of [true, false]) {
  const f = createFixture(), hooks = new Set(), records = new Map();
  const pendingStart = deferred();
  let starts = 0, stops = 0, queries = 0;
  f.context.backgroundTaskManager = {
    on(type, cb) { assert.equal(type, 'continuousTaskCancel'); hooks.add(cb); },
    off(type, cb) { assert.equal(type, 'continuousTaskCancel'); hooks.delete(cb); },
    async startBackgroundRunning(_context, modes) {
      assert.deepEqual([...modes], ['dataTransfer']);
      const id = ++starts;
      const record = { continuousTaskId: id, notificationId: 8100 + id };
      records.set(id, record);
      if (id === 3) await pendingStart.promise;
      return withTaskId ? record : { notificationId: record.notificationId };
    },
    async stopBackgroundRunning() { stops++; records.clear(); },
    async getAllContinuousTasks(_context, includeSuspended) {
      assert.equal(includeSuspended, true); queries++;
      return [...records.values()];
    }
  };
  const keep = new f.context.DownloadTransferKeepAlive();
  const notifyCancel = id => { for (const cb of hooks) cb({ id, reason: 1 }); };
  const first = keep.acquire(app); await nextTurn();
  notifyCancel(900); // another service, e.g. audio playback
  const second = keep.acquire(app); await nextTurn();
  assert.equal(starts, 1);
  records.delete(1); notifyCancel(1); await nextTurn();
  assert.equal(starts, 1, 'a swipe never immediately respawns a system row');
  const third = keep.acquire(app); await nextTurn();
  assert.equal(starts, 2, 'the first later acquisition replaces the lost system lease');
  notifyCancel(1); // late duplicate must not discard the replacement
  const fourth = keep.acquire(app); await nextTurn();
  assert.equal(starts, 2);
  assert.equal(queries > 0, !withTaskId, 'the fallback is needed only when no task ID was returned');
  for (const token of [first, second, third, fourth]) keep.release(token);
  await nextTurn(); assert.equal(stops, 1); assert.equal(hooks.size, 0);
  const fifth = keep.acquire(app); await nextTurn();
  records.delete(3); notifyCancel(3);
  pendingStart.resolve(); await nextTurn();
  assert.equal(starts, 3, 'a system cancel during start must not republish autonomously');
  const sixth = keep.acquire(app); await nextTurn();
  assert.equal(starts, 4, 'a cancel received before the OS returns its task ID still takes effect');
  keep.release(fifth); keep.release(sixth); await nextTurn();
  assert.equal(stops, 2); assert.equal(hooks.size, 0);
}

// Interrupted manual download (is_downloading_active=false while not paused) can be
// re-triggered from chat, and Download Center recovers when toggleDownloadIsPaused fails
// or when retrying a failed/queued manager download.
{
  let rejectToggle = false;
  const f = createFixture({
    interceptRequest: req => {
      if (req['@type'] === 'toggleDownloadIsPaused' && rejectToggle) {
        return Promise.reject(Object.assign(new Error('File is not being downloaded'), { code: 400 }));
      }
      if (req['@type'] === 'getMessage') {
        return { content: { '@type': 'messageVideo', video: { video: { '@type': 'file', id: req.message_id === 510 ? 91 : 81 } } } };
      }
    }
  });
  f.store.requestManualDownload(501);
  await f.tick();
  assert.equal(f.sent.filter(r => r['@type'] === 'addFileToDownloads').length, 1);
  // TDLib stops transfer without setting is_paused=true.
  const interrupted = file(81, 256, false);
  interrupted.local.is_downloading_active = false;
  f.emit('updateFile', { file: interrupted });
  await f.tick();
  // Returning and tapping download again must re-issue addFileToDownloads instead of no-op.
  f.store.requestManualDownload(501);
  await f.tick();
  assert.equal(f.sent.filter(r => r['@type'] === 'addFileToDownloads').length, 2,
    're-tapping an interrupted non-paused manual download re-issues addFileToDownloads');

  // Download Center resume falls back to getMessage + addFileToDownloads when toggleDownloadIsPaused throws 400.
  const raw = {
    file_id: 91, complete_date: 0, add_date: 10, is_paused: true,
    message: { id: 510, chat_id: -5, content: { '@type': 'messageVideo', video: { file_name: 'clip-91.mp4' } } }
  };
  const item = f.center.managerItem(f.context.parseDownloadEntry(raw));
  item.downloaded = 256; item.size = 1024;
  f.center.managerActive.push(item);
  rejectToggle = true;
  await f.center.resume(app, item);
  await f.tick();
  assert.ok(f.sent.some(r => r['@type'] === 'getMessage' && r.message_id === 510), 'refreshes source message on 400');
  assert.ok(f.sent.some(r => r['@type'] === 'addFileToDownloads' && r.file_id === 91), 're-adds to downloads on 400');
  assert.equal(f.center.failedIds.has(91), false, 'recovered download is not marked failed');
  assert.equal(f.center.managerActive.find(it => it.fileId === 91)?.state, 'downloading', 'recovered download resumes downloading');

  // Retrying a failed or non-paused queued manager item restarts via addFileToDownloads instead of no-op toggle.
  const before = f.sent.length;
  const failedItem = { ...item, state: 'failed' };
  await f.center.resume(app, failedItem);
  await f.tick();
  const after = f.sent.slice(before).map(r => r['@type']);
  assert.ok(after.includes('getMessage') && after.includes('addFileToDownloads'),
    'retrying a failed manager item refreshes and re-adds');
}

// First-time manual file download and external Save-to-Downloads keep live bubble progress
// when TDLib's synchronous addFileToDownloads reply reports is_downloading_active=false.
{
  const f = createFixture({
    interceptRequest: req => {
      if (req['@type'] === 'addFileToDownloads') {
        return {
          '@type': 'file', id: req.file_id, size: 1024, expected_size: 1024,
          local: { downloaded_size: 0, downloaded_prefix_size: 0, is_downloading_active: false, is_downloading_completed: false, path: '' }
        };
      }
    }
  });
  Object.assign(f.store, {
    deferredOutgoing: [], localVideoPosters: new Map(), applyDiceLayerPath: noop,
    inlineCustomEmojiFileToId: new Map(), avatarFileToContact: new Map(),
    stickerFileToMsg: new Map(), linkFileToMsg: new Map(), fullPhotoFileToMsg: new Map(), fileToMsg: new Map(),
    thumbInFlight: new Map(), settleThumb: noop,
    applyFile: f.context.MessageStore.prototype.applyFile,
    patchVideoEntries(id, fn) {
      for (const m of f.messages) {
        if (m.videoFileId === id) {
          fn(m);
          f.context.publishProgress(m.videoFileId, m.videoProgress);
        }
      }
    }
  });
  const offUpdates = f.transport.onUpdate('updateFile', u => f.store.onFile(u));

  f.media.onFileTap(501);
  await f.tick();
  assert.equal(f.sent.some(r => r['@type'] === 'toggleDownloadIsPaused' && r.file_id === 81), false,
    'first-time download must not send toggleDownloadIsPaused before addFileToDownloads');
  assert.equal(f.messages[0].mediaDownloadActive, true,
    'queued addFileToDownloads reply (is_downloading_active=false) must not clear mediaDownloadActive');
  assert.equal(f.context.manualDownloadNotifications.isActive(f.transport, 81), true,
    'queued addFileToDownloads reply must keep manual notification task active');

  f.emit('updateFile', { file: file(81, 256, false) });
  await f.tick();
  assert.equal(f.messages[0].mediaDownloadActive, true);
  assert.equal(f.context.progressFor(81), 25, 'first-time download publishes 25% progress without re-entering chat');

  f.emit('updateFile', { file: file(81, 1024, true) });
  await f.tick();
  assert.equal(f.messages[0].mediaDownloadActive, false);
  assert.equal(f.messages[0].videoPath, '/test/81');
  assert.equal(f.context.progressFor(81), 100);

  // External Save-to-Downloads (handlesTransfer=true) also attaches live bubble progress.
  f.exportRows.set(82, { id: 82, paused: false });
  f.emit('updateFile', { file: file(82, 512, false) });
  await f.tick();
  assert.equal(f.messages[1].mediaDownloadActive, true, 'external save activates file bubble progress');
  assert.equal(f.context.progressFor(82), 50);

  offUpdates();
  f.offChat();
}

console.log('PASS: manual notification lifecycle, update-only after dismissal, title/button actions, pause/resume, interruption recovery, shared transfer lease recovery, independent files, stale actions, completion/removal and silent playback.');
