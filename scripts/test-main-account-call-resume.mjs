// Replay a foreground event while switching TDLib accounts, using the actual
// MainScreen lifecycle and CallSession close/subscribe/current implementations.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const noop = () => {};
const subscribe = () => noop;
let runtime, client, resolveMe, rejectNavigation;
const navigations = [], profiles = [];
const sandbox = vm.createContext({
  currentCallSession: () => runtime, getCallSession: () => runtime, getTdClient: () => client,
  getUnreadCountStore: () => ({ getUnread: () => 0, subscribe }), getChatStore: noop, getChatThemeStore: noop,
  navigationHaptics: { prepare: noop }, subscribeNowPlaying: subscribe, getVoicePlayback: () => ({ subscribe }),
  updateChecker: { check: async () => {} }, preloadDefaultChatBackground: noop, closeLeftPane: noop,
  callKeepAliveTask: { start: noop, stop: noop }, logE: noop, registerMainShortcutHandlers: subscribe,
  ProfileStore: class { constructor(owner, id) { profiles.push([owner, id]); } subscribe() { return noop; } open() {} close() {} }
});

function loadMethods(path, name, methods) {
  const source = fs.readFileSync('entry/src/main/ets/' + path + '.ets', 'utf8').replace(/\bstruct /g, 'class ');
  const ast = ts.createSourceFile(path + '.ts', source, ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(node => ts.isClassDeclaration(node) && node.name?.text === name);
  const selected = cls.members.filter(node => methods.includes(node.name?.getText(ast)));
  const body = selected.map(node => node.getText(ast)).join('\n');
  const js = ts.transpileModule('globalThis.' + name + '=class {' + body + '}', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInContext(js, sandbox, { filename: path });
}
loadMethods('services/CallSession', 'CallSession', ['close', 'subscribe', 'snapshot', 'current', 'publish']);
loadMethods('pages/main/MainScreen', 'MainScreen', ['aboutToAppear', 'aboutToDisappear', 'onAppForegroundChanged', 'showIncomingCall']);

function startRuntime(phase) {
  runtime = Object.assign(new sandbox.CallSession(), { phase, isOutgoing: false, users: { displayName: () => '' },
    unsubs: [], subs: [], mediaStarted: false });
  client = { send: () => new Promise(resolve => { resolveMe = resolve; }) };
}
function screen() {
  return Object.assign(new sandbox.MainScreen(), {
    tab: 0, appIsForeground: true, callPagePushed: false, store: null, unsubStore: null, unsubUnread: null,
    unsubNowPlaying: null, unsubVoice: null, unsubCall: null, offMainShortcuts: null, drawnWarmup: { cancel: noop }, miniBarHolder: { dispose: noop },
    syncWallpaperFlag: noop, syncDock: noop, syncExternalWidget: noop, getUIContext: () => ({ getRouter: () => ({
      pushUrl: ({ url }) => { navigations.push(url); return new Promise((_, reject) => { rejectNavigation = reject; }); }
    }) })
  });
}

const first = screen();
startRuntime('idle');
first.aboutToAppear();
const oldGetMe = resolveMe;
// Globals.stopRuntime closes and clears the call session before awaiting TDLib teardown.
// The old ArkUI view can still receive appIsForeground in that interval.
runtime.phase = 'ringing';
runtime.close();
runtime = undefined;
first.onAppForegroundChanged();
const unbound = screen();
unbound.onAppForegroundChanged();
unbound.aboutToAppear();
unbound.aboutToDisappear();
assert.equal(navigations.length, 0);

startRuntime('ringing');
first.onAppForegroundChanged();
first.aboutToDisappear();
first.onAppForegroundChanged();
assert.equal(navigations.length, 0, 'retired screen must not open the new account’s call');
const second = screen();
second.aboutToAppear();
second.onAppForegroundChanged();
assert.deepEqual(navigations, ['pages/call/CallPage']);
oldGetMe({ id: 11 });
resolveMe({ id: 22 });
await new Promise(resolve => setImmediate(resolve));
assert.deepEqual(profiles, [[client, 22]], 'late old account profile must not bind to the new client');

rejectNavigation(new Error('router temporarily busy'));
await new Promise(resolve => setImmediate(resolve));
second.onAppForegroundChanged();
second.onAppForegroundChanged();
assert.equal(navigations.length, 2, 'one retry for a ringing call');
runtime.phase = 'ended';
runtime.publish();
runtime.phase = 'ringing';
runtime.isOutgoing = true;
second.onAppForegroundChanged();
assert.equal(navigations.length, 2, 'outgoing call does not open incoming call UI');
console.log('PASS: account teardown + foreground, unbound/retired screens, ringing replay/retry, and late getMe isolation');
