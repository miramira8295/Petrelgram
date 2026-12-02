// Replay intrinsic Stack measurements and inspect the geometry emitted by the ArkUI compiler.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { test } from 'node:test';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = process.env.CHAT_GEOMETRY_BUILD ||
  'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/chat';

function component(name) {
  const file = path.join(compiled, name + '.ts');
  const ast = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(node => ts.isClassDeclaration(node) && node.name.text === name);
  const method = key => cls.members.find(member => member.name?.getText(ast) === key);
  return { ast, method };
}

test('read-only glass follows the current label when checking, mute and unmute widths alternate', () => {
  const { ast, method } = component('SystemGlassSurface');
  const source = 'class Surface {' + ['initialRender', 'glassOn', 'w', 'h'].map(key => method(key).getText(ast)).join('\n') + '}globalThis.Surface = Surface;';
  let parents = [], root;
  const current = () => parents.at(-1);
  const append = child => current() ? current().children.push(child) : root = child;
  const stack = {
    create() { const node = { children: [] }; append(node); parents.push(node); },
    pop() { parents.pop(); },
    width(value) { current().declaredWidth = value; },
    height() {}, borderRadius() {}, border() {}, backgroundColor() {},
    onAreaChange(fn) { current().report = fn; }
  };
  const ctx = vm.createContext({
    Stack: stack, Alignment: { TopStart: 1 }, Color: { Transparent: 0 }, If: { create() {}, pop() {} },
    ViewV2: { create() {} }, NativeGlassHost: class { constructor(_owner, p) { append({ width: p.hostWidth }); } }
  });
  vm.runInContext(ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText, ctx);
  const surface = Object.assign(new ctx.Surface(), {
    effectsEnabled: true, showBackdrop: true, fixedWidth: 0, fixedHeight: 0, mw: 0, mh: 0,
    observeComponentCreation2(fn) { fn(0, true); }, ifElseBranchUpdateFunction(_index, fn) { fn(); }
  });
  function measure(node) {
    if (!node.children) return node.width;
    const width = typeof node.declaredWidth === 'number' ? node.declaredWidth : Math.max(0, ...node.children.map(measure));
    node.report?.({}, { width, height: 48 });
    return width;
  }
  for (const contentWidth of [184, 121, 89, 121, 185, 89]) {
    // Both content width and symmetric padding belong to the foreground; an old glass canvas may still be mounted.
    surface.content = () => append({ width: contentWidth });
    for (let frame = 0; frame < 2; frame++) {
      parents = [];
      surface.initialRender();
      const width = measure(root);
      if (frame === 1) assert.equal(width, contentWidth, 'old glass left an asymmetric trailing gap');
    }
    assert.equal(surface.mw, contentWidth);
  }
});

test('emoji, command, bot keyboard and mini app share a 20vp outline and identical last-line alignment', () => {
  const { ast, method } = component('ChatComposerInput');
  const constants = Object.fromEntries(ast.statements.filter(ts.isVariableStatement)
    .flatMap(stmt => [...stmt.declarationList.declarations])
    .filter(d => d.initializer && ts.isNumericLiteral(d.initializer))
    .map(d => [d.name.getText(ast), Number(d.initializer.text)]));
  const val = expr => constants[expr.getText(ast)] ?? Number(expr.getText(ast));
  const ids = ['onOpenMiniApp', 'onToggleReplyKeyboard', 'onToggleBotMenu', 'onEmojiButtonTap'];
  const found = new Set();
  function visit(node) {
    if (ts.isBlock(node)) {
      for (const [i, stmt] of node.statements.entries()) {
        if (!ts.isExpressionStatement(stmt) || !ts.isCallExpression(stmt.expression)) continue;
        const call = stmt.expression;
        if (call.expression.getText(ast) !== 'this.observeComponentCreation2') continue;
        const body = call.arguments[0].body;
        if (!ts.isBlock(body)) continue;
        const attrs = new Map(body.statements.filter(ts.isExpressionStatement).map(s => s.expression)
          .filter(ts.isCallExpression).map(c => [c.expression.getText(ast), c.arguments[0]]));
        const click = attrs.get('Row.onClick')?.getText(ast) || '';
        const id = ids.find(key => click.includes('this.' + key + '()'));
        if (!id) continue;
        assert.equal(val(attrs.get('Row.width')), 32, id);
        assert.equal(val(attrs.get('Row.height')), 32, id);
        assert.match(attrs.get('Row.margin').getText(ast), /bottom:\s*this\.trailingInset\(\)/, id);
        const after = node.statements.slice(i + 1);
        const stop = after.findIndex(s => s.getText(ast) === 'Row.pop();');
        assert.ok(stop >= 0, id);
        const region = after.slice(0, stop).map(s => s.getText(ast)).join('\n');
        if (id === 'onEmojiButtonTap') {
          const states = body.statements.map(s => s.getText(ast))
            .filter(s => /^(?:ViewStackProcessor\.visualState|Row\.backgroundColor)\(/.test(s));
          assert.deepEqual(states, [
            'ViewStackProcessor.visualState("normal");', 'Row.backgroundColor(Color.Transparent);',
            'ViewStackProcessor.visualState("pressed");', 'Row.backgroundColor(Color.Transparent);',
            'ViewStackProcessor.visualState();'
          ]);
          assert.match(region, /Image\.fillColor\(this\.chromeIconColor\)/);
          assert.match(region, /SymbolGlyph\.fontColor\(\[this\.accentColor\]\)/);
        }
        const shape = id === 'onEmojiButtonTap' ? 'Image' : id === 'onOpenMiniApp' ? 'Stack' : id === 'onToggleReplyKeyboard' ? 'Column' : 'Row';
        for (const axis of ['width', 'height']) {
          const values = [...region.matchAll(new RegExp('\\b' + shape + '\\.' + axis + '\\((\\w+)\\)', 'g'))];
          assert.ok(values.some(m => (constants[m[1]] ?? Number(m[1])) === 20), id + ' ' + axis);
        }
        found.add(id);
      }
    }
    ts.forEachChild(node, visit);
  }
  visit(method('initialRender'));
  assert.equal(found.size, ids.length);
  assert.equal(constants.COMPOSER_TAIL_SIZE, 32, 'baseline uses the actual 32vp hit box');
});

test('the complete 20vp smiley keeps its hollow ring when every shape is filled by Image.fillColor', () => {
  const svg = fs.readFileSync(process.env.COMPOSER_EMOJI_SVG || 'entry/src/main/resources/base/media/ic_composer_emoji.svg', 'utf8');
  assert.match(svg, /viewBox="0 0 20 20"/);
  assert.doesNotMatch(svg, /\b(?:stroke(?:-width)?=|fill="none")/, 'a tinted closed outline would become a filled disk');
  const paths = [...svg.matchAll(/<path\b[^>]*\bd="([^"]+)"/g)].map(match => match[1]);
  const ring = paths.find(d => d.split('M').length === 3);
  assert.ok(ring, 'the ring must have outer and inner contours in the same path');
  const contours = ring.match(/M[^M]+/g).map(contour => {
    const commands = contour.trim().match(/^M([^A]+)A([^A]+)A([^Z]+)Z$/);
    assert.ok(commands, 'each contour consists of two semicircles');
    const [start, out, back] = commands.slice(1).map(values => values.trim().split(/[\s,]+/).map(Number));
    const [cx, y] = start;
    const [r, , , , sweep] = out;
    assert.deepEqual(out, [r, r, 0, 1, sweep, cx, 20 - y]);
    assert.deepEqual(back, [r, r, 0, 1, sweep, cx, y]);
    assert.equal(cx, 10);
    assert.equal(r, Math.abs(10 - y));
    assert.ok(sweep === 0 || sweep === 1);
    return { radius: r, direction: sweep ? 1 : -1 };
  });
  assert.deepEqual(contours.map(c => c.radius).sort((a, b) => b - a), [10, 8.6]);
  assert.equal(contours[0].direction + contours[1].direction, 0, 'nonzero winding must leave a transparent center');
  const eyes = [...svg.matchAll(/<circle cx="([\d.]+)" cy="([\d.]+)" r="([\d.]+)"/g)].map(m => m.slice(1).map(Number));
  assert.deepEqual(eyes, [[6.8, 7.6, 1], [13.2, 7.6, 1]]);
  const mouth = paths.find(d => d !== ring);
  assert.ok(mouth && /C[\s\S]+C[\s\S]+Z\s*$/.test(mouth), 'the smile is a closed band that accepts the same tint as the eyes');
});
