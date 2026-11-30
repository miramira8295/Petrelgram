// Replay the profile Navigation visibility callback and the real title action handlers.
// ArkUI supplies the callback and hit testing on device; here each root has its own stack.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const readPage = name => fs.readFileSync(new URL('../entry/src/main/ets/pages/main/' + name + '.ets', import.meta.url), 'utf8');
const profile = readPage('MyProfilePage');
const editor = readPage('AccountEditPage');
const header = profile.slice(profile.indexOf('  headerActions() {'), profile.indexOf('  build() {', profile.indexOf('  headerActions() {')));
function expressionAfter(source, prefix) {
  const start = source.indexOf(prefix);
  assert.notEqual(start, -1, prefix);
  const parsed = ts.createSourceFile('callback.ts', 'const c = ' + source.slice(start + prefix.length), ts.ScriptTarget.Latest, true);
  return parsed.statements[0].declarationList.declarations[0].initializer.getText(parsed);
}
const callback = expressionAfter(profile, '.onNavBarStateChange(');
const show = /if\s*\(([^{};]+)\)\s*\{\s*this\.headerActions\(\)/.exec(profile)?.[1] || 'true';
const buttons = header.split('TopGlassAction(').slice(1).map(source => expressionAfter(source, ''));
assert.equal(buttons.length, 2);
const save = expressionAfter(editor.slice(editor.indexOf("actionLabel: $r('app.string.ae_save_profile')")), 'onAction: ');
const storage = new Map();
const ctx = vm.createContext({
  AppStorage: { setOrCreate: (key, value) => storage.set(key, value) },
  PROFILE_NAV_BAR_VISIBLE_KEY: 'profileTab', TOP_ACTION_SIZE: 42, COLOR_TEXT_PRIMARY: 'ink', $r: key => key
});
const probe = ts.transpileModule(`class Profile {
  nav() { return ${callback}; }
  headerShown() { return ${show}; }
  buttons() { return [${buttons.join(',')}]; }
  saveAction() { return ${save}; }
}
globalThis.Profile = Profile;`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } });
vm.runInContext(probe.outputText, ctx);
function create(paneMode) {
  const calls = [];
  const page = Object.assign(new ctx.Profile(), {
    depth: 0, calls, paneMode, profileLoading: false, openingEditor: false, switchingToSettings: false,
    openQr: () => calls.push('qr'), closeQr: () => calls.push('closeQr'),
    qrScanner: { start: () => calls.push('scan') }, getUIContext: () => ({ getHostContext: () => ({}) }),
    accent: () => '', save: () => calls.push('save')
  });
  page.profileStack = { size: () => page.depth };
  return page;
}
const tab = create(false), pane = create(true);
tab.nav()(true);
pane.nav()(true);
assert.equal(tab.headerShown(), true);
for (const button of tab.buttons()) {
  assert.equal(button.interactive, true);
  button.onTap();
}
assert.deepEqual(tab.calls, ['qr', 'scan']);

tab.depth = 1; // AccountEditPage is now on the tab stack.
tab.nav()(false);
assert.equal(tab.headerShown(), false, 'profile actions must leave the editor title bar');
assert.deepEqual(tab.calls, ['qr', 'scan', 'closeQr']);
tab.saveAction()();
assert.equal(tab.calls.at(-1), 'save');
assert.equal(pane.headerShown(), true, 'the side pane owns a separate root');
assert.equal(storage.get('profileTab'), false);
pane.nav()(true);
assert.equal(storage.get('profileTab'), false, 'the pane cannot publish tab visibility');
tab.depth = 2;
tab.nav()(true);
assert.equal(tab.headerShown(), false, 'an outstanding destination still owns the title bar');
tab.depth = 0;
tab.nav()(true);
assert.equal(tab.headerShown(), true);
tab.buttons()[0].onTap();
assert.equal(tab.calls.at(-1), 'qr');
assert.ok(profile.indexOf('this.headerActions()') > profile.indexOf('.onNavBarStateChange('), 'actions must render above HdsNavigation');
assert.match(header, /\.hitTestBehavior\(HitTestMode.None\)/, 'only the two buttons should take touches');
console.log('PASS: QR and scan, editor save, nested return, independent side pane and button-only hit area');
