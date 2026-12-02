// ArkUI can ask an existing child's paramsGenerator for props after its parent has been reused.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const path = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/search/SearchResultRows.ts';
const source = ts.createSourceFile(path, fs.readFileSync(path, 'utf8'), ts.ScriptTarget.Latest, true);
function childCallback(row, matches) {
  let callback;
  function visit(node) {
    if (ts.isCallExpression(node) && node.expression.getText(source) === 'this.observeComponentCreation2' &&
      matches(node.arguments[1]?.getText(source), node.arguments[0]?.getText(source))) {
      callback = node.arguments[0];
      return;
    }
    ts.forEachChild(node, visit);
  }
  visit(row.members.find(member => member.name?.getText(source) === 'initialRender'));
  assert.ok(callback, 'compiled child callback');
  return callback.getText(source);
}

for (const name of ['SearchChatRow', 'SearchAppRow']) {
  test(name + ' refreshes username text and highlighted query after its identity changes', () => {
    const row = source.statements.find(node => ts.isClassDeclaration(node) && node.name.text === name);
    const updates = [];
    let child;
    class SearchHitText {
      constructor(_parent, params) { this.params = params; }
    }
    const usernameChild = childCallback(row, (type, fn) => type?.includes('"SearchHitText"') && fn?.includes('this.identity'));
    const invocation = 'function capture() { return ' + usernameChild + ' } capture';
    const code = ts.transpileModule(invocation, { compilerOptions: {target: ts.ScriptTarget.ES2020} }).outputText;
    const capture = vm.runInNewContext(code, {
      SearchHitText, ViewPU: { create(instance) { child = instance; } }, COLOR_TEXT_SECONDARY: 0
    });
    const parent = { identity: { usernames: ['one', 'two'] }, query: 'one',
      updateStateVarsOfChildByElmtId(_id, params) { updates.push(params); } };
    const refresh = capture.call(parent);
    refresh(1, true);
    assert.equal(child.params.text, '@one · @two');
    assert.equal(child.params.query, 'one');
    for (const [names, query, text] of [[undefined, 'empty', ''], [[], 'no aliases', ''], [['new'], 'new', '@new']]) {
      parent.identity = names && { usernames: names };
      parent.query = query;
      const props = child.paramsGenerator_();
      refresh(1, false);
      assert.equal(props.text, text);
      assert.equal(props.query, query);
      assert.equal(updates.at(-1).text, text);
      assert.equal(updates.at(-1).query, query);
    }

    const membershipText = childCallback(row, (type, fn) => type === 'Text' && fn?.includes('this.identity') && fn?.includes('joined'));
    const membershipLabel = source.statements.find(node => ts.isFunctionDeclaration(node) && node.name?.text === 'membershipLabel');
    const labelCode = ts.transpileModule(membershipLabel.getText(source) +
      '\nfunction capture() { return ' + membershipText + ' } capture', { compilerOptions: {target: ts.ScriptTarget.ES2020} }).outputText;
    let label;
    const renderMembership = vm.runInNewContext(labelCode, {
      str: key => key, COLOR_TEXT_SECONDARY: 0, Text: { create(value) { label = value; }, fontColor() {}, fontSize() {} }
    }).call(parent);
    for (const [joined, expected] of [[true, 'gs_member_joined'], [undefined, ''], [false, 'gs_member_not_joined']]) {
      parent.identity = joined === undefined ? undefined : { joined };
      renderMembership(1, false);
      assert.equal(label, expected);
    }
  });
}
