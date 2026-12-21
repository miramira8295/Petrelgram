// Regression suite for Search-Review-20261218 fixes (Sections I & II).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import test from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const cacheRoot = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/search/';

function loadAst(name) {
  const filePath = cacheRoot + name + '.ts';
  const text = fs.readFileSync(filePath, 'utf8');
  return { text, ast: ts.createSourceFile(filePath, text, ts.ScriptTarget.Latest, true) };
}

function classNode(ast, name) {
  const node = ast.statements.find(n => ts.isClassDeclaration(n) && n.name.text === name);
  assert.ok(node, 'missing class ' + name);
  return node;
}

function methodText(ast, cls, name) {
  const member = cls.members.find(m => ts.isMethodDeclaration(m) && m.name.getText(ast) === name);
  assert.ok(member, 'missing method ' + name);
  return member.getText(ast);
}

function compile(code, ctx) {
  const out = ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  return vm.runInContext(out, ctx);
}

test('postsPrompt and empty tabBody bind reactive SearchStateCard props and postsPrompt calls submitSearch', () => {
  const { ast } = loadAst('GlobalSearchPage');
  const cls = classNode(ast, 'GlobalSearchPage');
  const postsPrompt = methodText(ast, cls, 'postsPrompt');
  const tabBody = methodText(ast, cls, 'tabBody');
  const created = [];
  const updates = [];
  let submitCalls = 0;

  class SearchStateCard {
    constructor(_parent, params) {
      this.params = params;
      created.push(this);
    }
    static layoutWeight() {}
  }

  const ctx = vm.createContext({
    SearchStateCard,
    __Common__: { create() {}, pop() {}, layoutWeight() {} },
    ViewPU: { create(inst) { inst.__created = true; } },
    If: { create() {}, pop() {} },
    SEARCH_TAB_RECENT: -1, TAB_APPS: 2, TAB_DOWNLOADS: 9, TAB_POSTS: 3, TAB_MEDIA: 4, TAB_MESSAGES: 1,
    filterTypeForTab: () => '',
    str: (k, v) => v !== undefined ? `${k}:${v}` : k,
    homeCardBottomMarginVp: () => 12,
  });

  compile(`class PageProbe {
    ${postsPrompt}
    ${tabBody}
    ${methodText(ast, cls, 'submitSearch')}
  }
  globalThis.PageProbe = PageProbe;`, ctx);

  const page = new ctx.PageProbe();
  Object.assign(page, {
    query: '', tab: 3, postsQuota: '', loading: false, searchedOnce: false,
    debounceTimer: 42, searchPending: true,
    observeComponentCreation2(fn) { fn(1, true); },
    ifElseBranchUpdateFunction(_i, fn) { fn(); },
    updateStateVarsOfChildByElmtId(_id, params) { updates.push(params); },
    listBottomOffset: () => 32,
    tabLabel: t => `tab:${t}`,
    searchMessages() { submitCalls++; },
    runSearch() {},
  });

  page.postsPrompt();
  assert.equal(created.length, 1);
  assert.equal(created[0].params.primaryLabel, '');
  assert.equal(created[0].params.footnote, '');

  // Simulate dynamic state updates without leaving the same branch
  page.query = '设计';
  page.postsQuota = '剩余 3 次';
  const refreshed = created[0].paramsGenerator_();
  assert.equal(refreshed.primaryLabel, 'gs_search_for:设计');
  assert.equal(refreshed.footnote, '剩余 3 次');
  assert.equal(refreshed.hasPrimaryIcon, true);
  assert.equal(refreshed.primaryChevron, true);

  // Clicking the primary button clears debounce timer and calls searchMessages via submitSearch
  const origClear = ctx.clearTimeout;
  let cleared = null;
  ctx.clearTimeout = id => { cleared = id; };
  try {
    created[0].params.onPrimary();
  } finally {
    ctx.clearTimeout = origClear;
  }
  assert.equal(cleared, 42);
  assert.equal(page.debounceTimer, -1);
  assert.equal(page.searchPending, false);
  assert.equal(submitCalls, 1);

  // Empty-query tabBody updates title when switching tab
  created.length = 0;
  page.query = '';
  page.tab = 1;
  page.tabBody();
  assert.equal(created.length, 1);
  assert.equal(created[0].params.title, 'tab:1');
  page.tab = 6;
  assert.equal(created[0].paramsGenerator_().title, 'tab:6');
});

test('leaving GlobalSearchPage cancels in-flight search, blocks maybeAutoPage, and ignores late openApp', async () => {
  const { ast } = loadAst('GlobalSearchPage');
  const cls = classNode(ast, 'GlobalSearchPage');
  let deferredResolve;
  const navigated = [];
  const searched = [];
  const ctx = vm.createContext({
    SEARCH_PAGE_FETCH: 'fetch',
    TAB_MESSAGES: 1,
    releaseKeyboardAvoidNone() {},
    markChatDestHidden() {},
    forgetSearchSession() {},
    setTimeout: () => 1,
    clearTimeout() {},
    logE() {},
    getTdClient: () => ({
      send: () => new Promise(resolve => { deferredResolve = resolve; }),
    }),
  });

  compile(`class PageProbe {
    ${methodText(ast, cls, 'aboutToDisappear')}
    ${methodText(ast, cls, 'closeSearch')}
    ${methodText(ast, cls, 'maybeAutoPage')}
    ${methodText(ast, cls, 'beginResultOpening')}
    ${methodText(ast, cls, 'resetResultOpening')}
    ${methodText(ast, cls, 'openApp')}
    ${methodText(ast, cls, 'cancelInFlight')}
  }
  globalThis.PageProbe = PageProbe;`, ctx);

  const page = new ctx.PageProbe();
  Object.assign(page, {
    disposed: false, pageVisible: true, pageTransitionExiting: false, closingSearch: false,
    openActionSeq: 0, openingGuardKey: '', resultOpeningKey: '', resultOpeningTimer: -1,
    seq: 1, loading: true, pagingBusy: false, messageError: '', pagingError: false,
    failedPagingOffset: '', loadedPageCount: 0, nextOffset: 'next', autoPages: 0,
    tab: 1, debounceTimer: -1, searchHeaderTimer: -1, closeSearchTimer: -1,
    hashtagSearchSeq: 0, postsQuotaSeq: 0, searchPending: false, searchFocused: false,
    clearingRecent: false, clearRecentDialogOpen: false, clearOpenedDialogOpen: false,
    searchHeaderVisible: true, deletingRecentKey: '', unsub: null, store: null,
    rawKeyboardH: 0, chatDestToken: 1,
    getUIContext: () => ({}),
    traceMessageState() {},
    traceMessageSearch() {},
    finishRecentDeleteEffect() {},
    isFilterTab: () => false,
    emptyPageAction: () => 'fetch',
    searchMessages(off) { searched.push(off); },
    openChatAndClose(p) { navigated.push(p); },
    closeSelf() {},
  });

  // Trigger openApp then cancel via closeSearch -> late createPrivateChat must NOT navigate
  page.openApp(100);
  page.closeSearch();
  deferredResolve({ id: 999 });
  await Promise.resolve();
  assert.equal(navigated.length, 0);

  // aboutToDisappear cancels in-flight seq and prevents maybeAutoPage
  page.closingSearch = false;
  page.loading = true;
  page.seq = 5;
  page.aboutToDisappear();
  assert.equal(page.disposed, true);
  assert.ok(page.seq > 5);
  assert.equal(page.loading, false);
  page.maybeAutoPage();
  assert.equal(searched.length, 0);
});

test('full-bleed bottom margin and keyboard offset avoid 6vp deficit and list-card double padding', () => {
  const { ast } = loadAst('GlobalSearchPage');
  const cls = classNode(ast, 'GlobalSearchPage');
  const ctx = vm.createContext({
    homeCardBottomMarginVp: (_bp, safe) => Math.max(6, safe - 8),
  });
  compile(`class PageProbe {
    ${methodText(ast, cls, 'panelBottomMarginVp')}
    ${methodText(ast, cls, 'listBottomOffset')}
  }
  globalThis.PageProbe = PageProbe;`, ctx);

  const page = new ctx.PageProbe();
  Object.assign(page, { widthBp: 0, bottomSafe: 24, listKeyboardInsetVp: 0, physicalEnvelope: () => true });
  assert.equal(page.panelBottomMarginVp(), 0);
  assert.equal(page.listBottomOffset(8), 32);
  page.listKeyboardInsetVp = 320;
  assert.equal(page.listBottomOffset(8), 328);

  // Check list-embedded empty states use fillParent: false and fixed bottomPaddingVp: 32
  for (const name of ['landingEmptyState', 'landingErrorState', 'catalogErrorState', 'catalogEmptyState', 'nameResults']) {
    const body = methodText(ast, cls, name);
    assert.ok(body.includes('fillParent: false'), `${name} should use fillParent: false`);
    assert.ok(body.includes('bottomPaddingVp: 32'), `${name} should use fixed bottomPaddingVp: 32`);
    if (name !== 'nameResults') {
      assert.ok(!body.includes('listBottomOffset'), `${name} must not double-add listBottomOffset`);
    }
  }
});

test('SearchResultRows uses static speaker_wave_2 without megaphone and SearchHitText uses search_hit_text', () => {
  const rowsText = loadAst('SearchResultRows').text;
  assert.doesNotMatch(rowsText, /megaphone/);
  assert.doesNotMatch(rowsText, /"id":\s*-1/);
  assert.match(rowsText, /125831509/); // sys.symbol.speaker_wave_2 resource id

  const hitText = loadAst('SearchHitText').text;
  const hitSrc = fs.readFileSync('entry/src/main/ets/pages/search/SearchHitText.ets', 'utf8');
  assert.match(hitSrc, /app\.color\.search_hit_text/);
  assert.match(hitSrc, /searchExcerpt/);
  assert.match(hitText, /searchExcerpt/);
});

test('TAB_DOWNLOADS uses gs_search_downloads placeholder', () => {
  const { ast } = loadAst('GlobalSearchPage');
  const cls = classNode(ast, 'GlobalSearchPage');
  const ctx = vm.createContext({
    SEARCH_TAB_RECENT: -1, TAB_MEDIA: 4, TAB_LINKS: 5, TAB_FILES: 6,
    TAB_AUDIO: 7, TAB_VOICE: 8, TAB_POSTS: 3, TAB_MESSAGES: 1,
    TAB_APPS: 2, TAB_DOWNLOADS: 9,
    str: k => k,
  });
  compile(`class PageProbe { ${methodText(ast, cls, 'searchPlaceholder')} } globalThis.PageProbe = PageProbe;`, ctx);
  const page = new ctx.PageProbe();
  page.tab = 9;
  assert.equal(page.searchPlaceholder(), 'gs_search_downloads');
});

test('SearchChannelPicker stays busy during debounce and does not render gs_no_channels on failure', () => {
  const { ast } = loadAst('SearchChannelPicker');
  const cls = classNode(ast, 'SearchChannelPicker');
  const timers = [];
  const ctx = vm.createContext({
    setTimeout(fn, ms) { timers.push({ fn, ms }); return timers.length; },
    clearTimeout() {},
  });
  compile(`class PickerProbe { ${methodText(ast, cls, 'search')} } globalThis.PickerProbe = PickerProbe;`, ctx);
  const picker = new ctx.PickerProbe();
  const sent = [];
  Object.assign(picker, {
    query: '', rows: [], busy: false, failed: false, timer: -1, pendingSearch: false,
    store: { searchChats: (q, t) => sent.push([q, t]) },
  });
  picker.search('design');
  assert.equal(picker.pendingSearch, true);
  assert.equal(picker.busy, true);
  assert.equal(picker.failed, false);
  assert.equal(timers.length, 1);
  assert.equal(timers[0].ms, 300);
  timers[0].fn();
  assert.equal(picker.pendingSearch, false);
  assert.deepEqual(sent.at(-1), ['design', 'channel']);

  const src = fs.readFileSync('entry/src/main/ets/pages/search/SearchChannelPicker.ets', 'utf8');
  assert.match(src, /!this\.failed && !this\.busy && this\.rows\.length === 0/);
});

test('pinned channel session restore derives initials and triggers resolveTitle', () => {
  const src = fs.readFileSync('entry/src/main/ets/pages/search/GlobalSearchPage.ets', 'utf8');
  assert.match(src, /this\.channelInitials = trimmedTitle\.length > 0 \? trimmedTitle\.substring\(0, 1\)\.toUpperCase\(\) : ''/);
  assert.match(src, /if \(this\.channelId !== 0\) \{\s*this\.resolveTitle\(this\.channelId\);\s*\}/);
});

test('gs_tab_names exists in all 20 locale string.json files', () => {
  const resDir = 'entry/src/main/resources';
  const locales = fs.readdirSync(resDir)
    .filter(name => fs.existsSync(path.join(resDir, name, 'element', 'string.json')));
  assert.equal(locales.length, 20);
  for (const loc of locales) {
    const json = JSON.parse(fs.readFileSync(path.join(resDir, loc, 'element', 'string.json'), 'utf8'));
    const hits = json.string.filter(item => item.name === 'gs_tab_names');
    assert.equal(hits.length, 1, `expected gs_tab_names in ${loc}`);
    assert.ok(hits[0].value.trim() !== '', `empty gs_tab_names in ${loc}`);
  }
});
