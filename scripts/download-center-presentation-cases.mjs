import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const build = 'entry/build/default/';
const filename = build + 'cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/main/DownloadCenterList.ts';

export function testDownloadCenterPresentation() {
  const ast = ts.createSourceFile(filename, fs.readFileSync(filename, 'utf8'), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(n => n.name?.text === 'DownloadCenterList');
  const methods = ['initialRender', 'emptyState'].map(name => cls.members.find(m => m.name?.text === name).getText(ast));
  const program = ts.transpileModule('globalThis.ListView = class {' + methods.join('\n') + '}', {
    compilerOptions: {target: ts.ScriptTarget.ES2020}
  }).outputText;
  const names = new Map();
  for (const line of fs.readFileSync(build + 'intermediates/res/default/ResourceTable.txt', 'utf8').split('\n')) {
    const [type, name, id] = line.split(' ');
    if (type === 'string') names.set(Number(id), name);
  }
  const noop = () => {};
  const widget = overrides => new Proxy(overrides, {get: (target, key) => target[key] ?? noop});
  function render(props) {
    const labels = [];
    let buttonClick, rowClick, retries = 0, storageOpens = 0, inItem = false;
    const label = res => labels.push(names.get(res.id));
    const context = vm.createContext({
      List: widget({}), Column: widget({}), Row: widget({onClick: fn => { rowClick = fn; }}),
      If: widget({}), LazyForEach: widget({}),
      ListItem: widget({create(renderCell) {
        if (inItem) return;
        inItem = true;
        renderCell(1, true);
        inItem = false;
      }}),
      Text: widget({create: label}), Button: widget({createWithLabel: label, onClick: fn => { buttonClick = fn; }}),
      SymbolGlyph: widget({}), LoadingProgress: widget({}), ViewStackProcessor: widget({}), Color: {},
      BarState: {}, EdgeEffect: {}, FlexAlign: {}, FontWeight: {}, HoverEffect: {}, NestedScrollMode: {}, TextAlign: {},
      accentSoft: () => 0, COLOR_TEXT_SECONDARY: 0, COLOR_TEXT_PRIMARY: 0, COLOR_PRIMARY: 0
    });
    vm.runInContext(program, context);
    Object.assign(new context.ListView(), {empty: true, query: '', listIndex: 0, loading: false, loadingMore: false,
      offline: false, onRetry: () => { retries++; }, onOpenStorageUsage: () => { storageOpens++; },
      onClearSearch: noop, onShowAllTab: noop,
      ifElseBranchUpdateFunction: (_, fn) => fn(), observeComponentCreation2: fn => fn(1, true), ...props
    }).initialRender();
    if (buttonClick) buttonClick();
    if (rowClick) rowClick();
    return {labels, retries, storageOpens};
  }
  const cacheEmpty = render({hasCache:true});
  assert.deepEqual(cacheEmpty.labels, ['gs_no_downloads','dc_cache_without_downloads','storage_title']);
  assert.equal(cacheEmpty.storageOpens, 1);
  assert.deepEqual(render({hasCache:false}).labels, ['gs_no_downloads']);
  assert.deepEqual(render({query:'video', hasCache:true}).labels, ['dc_empty_title','dc_empty_sub','dc_clear_search']);
  assert.deepEqual(render({listIndex:3, hasCache:true}).labels, ['dc_empty_title','dc_empty_sub','dc_view_all_types']);
  for (const empty of [true,false]) {
    const failed = render({empty,hasCache:true,loadFailed:true});
    assert.deepEqual(failed.labels, ['load_failed','dc_action_retry']);
    assert.equal(failed.retries, 1);
  }
  assert.deepEqual(render({loading:true,loadFailed:true}).labels, ['dc_loading']);
}
