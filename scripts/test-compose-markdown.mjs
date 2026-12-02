import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const imported=await import(process.env.TYPESCRIPT_MODULE||'typescript'),ts=imported.default||imported;
const source=fs.readFileSync('entry/src/main/ets/util/composeMarkdown.ets','utf8').replace(/^import\s[\s\S]*?;\r?\n/gm,'').replace(/\bexport /g,'');
const ctx=vm.createContext({});vm.runInContext(ts.transpileModule(source+'\nglobalThis.api={composeFormattedText,hasComposeMarkdown,checkedComposeFormattedText,parseComposeMarkdown,markdownForEditing,remapComposeEntities};',{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);const api=ctx.api;
const ft=(text,entities=[])=>({'@type':'formattedText',text,entities}),entity=(offset,length,type='textEntityTypeBold')=>({offset,length,type:{'@type':type}});
const calls=[];let response;
const client={send:async request=>{calls.push(request);return response??request.text;}};
for(const text of ['hello 😀','/help','2 * 3','a_b','https://example.test','single ~ literal']){const result=await api.parseComposeMarkdown(client,text);assert.equal(result.text,text);assert.equal(result.entities.length,0);}assert.equal(calls.length,0,'ordinary text requires no parse request');
const input='**bold** 🙂 @User',mentions=[{offset:12,length:5,type:{'@type':'textEntityTypeMentionName',user_id:42}}];response=ft('bold 🙂 @User',[entity(0,4),{offset:8,length:5,type:mentions[0].type}]);
assert.equal(await api.parseComposeMarkdown(client,input,mentions),response);assert.equal(calls.at(-1)['@type'],'parseMarkdown');assert.equal(calls.at(-1).text.entities,mentions,'native parser owns mention UTF-16 remapping');
for(const text of ['**unmatched','[broken]( link','`unclosed','\\**literal\\**','```ts\n**literal code**\n```','[link](https://a.test/a_(b))','~~s~~ ||spoiler||']){response=ft(text);const result=await api.parseComposeMarkdown(client,text);assert.equal(result.text,text,'helper never drops malformed/code/link raw characters or rewrites matching itself');}
const nativeEdit=ft('**bold** @User',[{offset:9,length:5,type:mentions[0].type}]);response=nativeEdit;assert.equal(await api.markdownForEditing(client,'bold @User',[entity(0,4),{offset:5,length:5,type:mentions[0].type}]),nativeEdit);assert.equal(calls.at(-1)['@type'],'getMarkdownText');assert.equal(nativeEdit.entities.length,1,'non-Markdown entity remains available to editor');
const count=calls.length;await api.markdownForEditing(client,'**literal**');assert.equal(calls.length,count);
response=ft('\\*\\*literal\\*\\*',[]);const escaped=await api.markdownForEditing(client,'**literal**',[],true);assert.equal(calls.length,count+1,'rich-to-markdown escapes literal delimiters');assert.equal(escaped.text,'\\*\\*literal\\*\\*');
await api.markdownForEditing(client,'plain text',[],true);assert.equal(calls.length,count+1,'plain text without delimiters still skips RPC');
for(const bad of [{'@type':'text',text:'x',entities:[]},ft('x',[entity(0,2)]),ft('😀',[entity(1,1)]),ft('x',[entity(0,0)]),ft('x',[entity(-1,1)]),{'@type':'formattedText',text:'x',entities:{}}]){response=bad;await assert.rejects(api.parseComposeMarkdown(client,'**x**'));}
response=undefined;await assert.rejects(api.parseComposeMarkdown({send:async()=>{throw new Error('native failure');}},'**raw draft**'),/native failure/);
const name=entity(2,2,'textEntityTypeMentionName');assert.deepEqual(JSON.parse(JSON.stringify(api.remapComposeEntities('x @A','++x @A',[name]))),[entity(4,2,'textEntityTypeMentionName')]);
assert.equal(api.remapComposeEntities('@Name','@Nxxame',[entity(0,5,'textEntityTypeMentionName')]).length,0);
assert.deepEqual(JSON.parse(JSON.stringify(api.remapComposeEntities('bold','boXXld',[entity(0,4)]))),[entity(0,6)]);
assert.equal(api.remapComposeEntities('bold','',[entity(0,4)]).length,0);
assert.equal(api.remapComposeEntities('A😀B','A😃B',[entity(1,2,'textEntityTypeCustomEmoji')]).length,0);
const stable=[entity(0,1)];assert.equal(api.remapComposeEntities('x','x',stable),stable);
let reads=0;const fake={length:20000,charAt(i){reads++;return i<this.length?'a':'';}};assert.equal(api.hasComposeMarkdown(fake),false);assert.ok(reads<=20000,'one character scan, no substring/indexOf-per-position');
assert.ok(calls.every(r=>r['@type']==='parseMarkdown'||r['@type']==='getMarkdownText'),'helper never sends or edits a real message');
console.log('PASS: native composer Markdown boundary, protected entities and UTF-16 validation, literal/malformed/code/link passthrough, edit entity retention, failure propagation, O(T+E) entity remapping and one-scan admission.');

const formatting = fs.readFileSync('entry/src/main/ets/util/composerFormatting.ets','utf8')
  .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/^export \{[^;]+;$/gm, '').replace(/\bexport /g, '');
vm.runInContext(ts.transpileModule(formatting + '\nglobalThis.toggle=toggleComposerFormat; globalThis.edit=remapComposerEdit; globalThis.normLink=normalizeComposerLink; globalThis.validLink=isValidComposerLink; globalThis.richMask=activeRichFormatMask; globalThis.mdMask=activeMarkdownFormatMask; globalThis.linePrefix=toggleMarkdownLinePrefix; globalThis.orderedList=toggleMarkdownOrderedList; globalThis.divider=insertMarkdownDivider; globalThis.table=insertMarkdownTable; globalThis.codeFence=toggleMarkdownCodeBlock; globalThis.inlineWrap=toggleMarkdownInlineWrap; globalThis.findLink=findMarkdownLinkAt; globalThis.applyLink=applyMarkdownLink; globalThis.clearMd=clearMarkdownSelectionFormat; globalThis.autoContinue=autoContinueMarkdownList; globalThis.UndoStack=ComposerUndoStack; globalThis.FMT={B:FMT_BOLD,I:FMT_ITALIC,U:FMT_UNDERLINE,S:FMT_STRIKE,P:FMT_SPOILER,C:FMT_CODE,L:FMT_LINK,Q:FMT_QUOTE,CB:FMT_CODE_BLOCK,H:FMT_HEADING,LI:FMT_LIST,OL:FMT_ORDERED_LIST,T:FMT_TASK};',
  {compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText, ctx);
const manual = (s, e, kind, old=[], url='') => Array.from(ctx.toggle('0123456789', old, s, e,
  kind ? 'textEntityType'+kind : '', url));
const shapes = list => Array.from(list, item => [item.offset, item.length, item.type['@type'].slice(14)]);
const bold = manual(0, 5, 'Bold');
assert.deepEqual(shapes(manual(1, 3, 'Bold', bold)), [[0,1,'Bold'], [3,2,'Bold']]);
assert.deepEqual(shapes(manual(2, 6, 'Bold', bold)), [[0,6,'Bold']]);
const italic = manual(2, 7, 'Italic', bold);
assert.deepEqual(shapes(italic), [[0,5,'Bold'], [2,3,'Italic'], [5,2,'Italic']]);
const linked = manual(1, 5, 'TextUrl', [], 'https://example.test/path');
const nested = manual(0, 2, 'Bold', linked);
assert.equal(nested.find(e => e.type.url).type.url, 'https://example.test/path');
assert.deepEqual(shapes(nested), [[0,1,'Bold'], [1,4,'TextUrl'], [1,1,'Bold']]);
assert.deepEqual(shapes(manual(2,4,'TextUrl',linked)), [[1,1,'TextUrl'],[4,1,'TextUrl']]);
assert.throws(() => manual(2,4,'TextUrl',[],'javascript:alert(1)'));
const named = { offset:2,length:3,type:{'@type':'textEntityTypeMentionName',user_id:999} };
assert.throws(() => manual(1, 5, 'Code', [named]));
assert.throws(() => manual(1, 5, 'TextUrl', [named], 'https://test'));
assert.equal(manual(0,10,'',[...bold,named])[0], named);
const coded = manual(2, 3, 'Code', bold);
assert.deepEqual(shapes(coded), [[0,2,'Bold'], [2,1,'Code'], [3,2,'Bold']]);
assert.deepEqual(shapes(manual(1,4,'Italic', coded)),
  [[0,2,'Bold'],[1,1,'Italic'],[2,1,'Code'],[3,2,'Bold'],[3,1,'Italic']]);
const protectedWhole = [named];
assert.equal(ctx.toggle('a😁b', protectedWhole, 1, 2, 'textEntityTypeBold'), protectedWhole);
const firstName = { offset:0,length:1,type:{'@type':'textEntityTypeMentionName',user_id:1} };
const secondName = { offset:1,length:1,type:{'@type':'textEntityTypeMentionName',user_id:2} };
assert.equal(ctx.edit('aa', [firstName,secondName], 0, 1, '')[0].type.user_id, 2,
  'actual RichEditor interval disambiguates identical adjacent mention labels');
assert.equal(ctx.edit('aa', [firstName,secondName], 1, 2, '')[0].type.user_id, 1);
const styleKinds = ['Bold','Italic','Underline','Spoiler','Strikethrough'];
let seed = 48;
function pick(limit) { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return seed % limit; }
const masks = styleKinds.map(() => Array(10).fill(false));
let runs = [named];
for (let step = 0; step < 600; step++) {
  const i = pick(styleKinds.length), a = pick(10), b = a + 1 + pick(10 - a);
  const state = !masks[i].slice(a,b).every(Boolean);
  masks[i].fill(state, a, b);
  runs = manual(a, b, styleKinds[i], runs);
  assert.ok(runs.includes(named));
  for (const item of runs) {
    const x = item.offset, y = x + item.length;
    for (const next of runs) {
      assert.ok(!(x < next.offset && next.offset < y && y < next.offset + next.length), 'crossing entities');
    }
  }
  styleKinds.forEach((kind, index) => {
    const actual = Array(10).fill(false);
    for (const item of runs) if (item.type['@type'] === 'textEntityType' + kind) {
      actual.fill(true, item.offset, item.offset + item.length);
    }
    assert.deepEqual(actual, masks[index], 'selected characters retain their exact style set');
  });
}
const emoji = entity(0,2,'textEntityTypeCustomEmoji');
assert.ok(ctx.edit('😀', [emoji], 1, 2, '😃'.substring(1)).length === 0,
  'a native replacement that names only the low surrogate safely recomputes the entire emoji edit');
assert.equal(ctx.normLink(' example.com/a '), 'https://example.com/a');
assert.equal(ctx.normLink('t.me/petrelgram'), 'https://t.me/petrelgram');
assert.equal(ctx.normLink('javascript:alert(1)'), 'javascript:alert(1)');
assert.equal(ctx.validLink(ctx.normLink('javascript:alert(1)')), false);
assert.equal(ctx.validLink(ctx.normLink('not a url')), false);
assert.equal(ctx.richMask(bold, 0, 5), ctx.FMT.B);
assert.equal(ctx.richMask(bold, 2, 2), ctx.FMT.B);
assert.equal(ctx.richMask(bold, 5, 5), 0);
assert.equal(ctx.mdMask('**hi**', 2, 4, true), ctx.FMT.B);
assert.equal(ctx.mdMask('*hi*', 1, 3, true), ctx.FMT.I);
assert.equal(ctx.mdMask('***hi***', 3, 5, true), ctx.FMT.B | ctx.FMT.I);
assert.equal(ctx.mdMask('__hi__', 0, 6, false), ctx.FMT.I);
assert.equal(ctx.mdMask('||hi||', 2, 4, true), ctx.FMT.P);
assert.equal(ctx.mdMask('## title', 4, 4, true), ctx.FMT.H);
assert.equal(ctx.mdMask('- item', 2, 2, true), ctx.FMT.LI);
assert.equal(ctx.mdMask('- [ ] todo', 6, 6, true), ctx.FMT.T);
assert.equal(ctx.mdMask('> quote', 2, 2, true), ctx.FMT.Q);
const quoted = manual(0, 8, 'BlockQuote', [named]);
assert.equal(ctx.richMask(quoted, 0, 8), ctx.FMT.Q);
assert.equal(manual(0, 8, 'BlockQuote', quoted).length, 1, 'toggling blockquote off keeps inner mention');
assert.throws(() => manual(0, 4, 'BlockQuote', [named]), 'blockquote cannot cross mention');
const pre = manual(0, 5, 'Pre', bold);
assert.deepEqual(shapes(pre), [[0, 5, 'Pre']]);
assert.equal(ctx.richMask(pre, 1, 3), ctx.FMT.CB);
const h1 = ctx.linePrefix('alpha\nbeta', [], 0, 10, '## ');
assert.equal(h1.text, '## alpha\n## beta');
const h2 = ctx.linePrefix(h1.text, [], h1.start, h1.end, '- [ ] ');
assert.equal(h2.text, '- [ ] alpha\n- [ ] beta');
const h3 = ctx.linePrefix(h2.text, [], h2.start, h2.end, '- [ ] ');
assert.equal(h3.text, 'alpha\nbeta');
const f1 = ctx.codeFence('x', [], 0, 1);
assert.equal(f1.text, '```\nx\n```');
const f2 = ctx.codeFence(f1.text, [], f1.start, f1.end);
assert.equal(f2.text, 'x');
const uResidual = { offset: 2, length: 2, type: { '@type': 'textEntityTypeUnderline' } };
const mResidual = { offset: 2, length: 2, type: { '@type': 'textEntityTypeMentionName', user_id: 9 } };
const cleared = ctx.clearMd('**hi**', [uResidual, mResidual], 2, 4, false);
assert.equal(cleared.text, 'hi');
assert.equal(cleared.entities.length, 1, 'clear strips residual underline and delimiters while keeping mention');
assert.equal(cleared.entities[0].offset, 0);

// Batch 1 upgrades: fenced code internal unwrap (with lang tag), caret jump-out, links, ordered list, divider, table, auto-continue & undo.
const langFence = '```ts\nconst a = 1;\nconst b = 2;\n```';
assert.equal(ctx.mdMask(langFence, 12, 12, true) & ctx.FMT.CB, ctx.FMT.CB);
const unwrappedFence = ctx.codeFence(langFence, [], 12, 12);
assert.equal(unwrappedFence.text, 'const a = 1;\nconst b = 2;', 'clicking code block inside multi-line tagged fence unwraps it');
assert.equal(unwrappedFence.start, 6);

assert.equal(ctx.mdMask('**hello**', 7, 7, true) & ctx.FMT.B, ctx.FMT.B, 'typing at closing edge keeps bold highlighted');
const jumpOut = ctx.inlineWrap('**hello**', [], 7, 7, '**');
assert.equal(jumpOut.text, '**hello**');
assert.deepEqual([jumpOut.start, jumpOut.end], [9, 9], 'tapping Bold at **hello|** jumps caret past closing delimiter');
const unwrapMid = ctx.inlineWrap('**hello**', [], 4, 4, '**');
assert.equal(unwrapMid.text, 'hello');
assert.deepEqual([unwrapMid.start, unwrapMid.end], [2, 2], 'tapping Bold inside **he|llo** unwraps bold');

const linkDoc = 'see [Petrel](https://t.me/a\\(1\\)) now';
const foundLink = ctx.findLink(linkDoc, 6, 10);
assert.ok(foundLink !== null);
assert.equal(foundLink.url, 'https://t.me/a\\(1)');
assert.equal(ctx.mdMask(linkDoc, 6, 10, true) & ctx.FMT.L, ctx.FMT.L);
const editedLink = ctx.applyLink(linkDoc, [], 6, 10, 'https://example.org');
assert.equal(editedLink.text, 'see [Petrel](https://example.org) now', 'editing link updates URL in place without double wrapping');
const removedLink = ctx.applyLink(editedLink.text, [], 6, 10, '');
assert.equal(removedLink.text, 'see Petrel now', 'removing Markdown link keeps label text');
const insertedLink = ctx.applyLink('hi ', [], 3, 3, 'https://example.com/docs');
assert.equal(insertedLink.text, 'hi [example.com/docs](https://example.com/docs)');
assert.deepEqual([insertedLink.start, insertedLink.end], [4, 20], 'collapsed-caret link selects smart default label');

const ol1 = ctx.orderedList('first\nsecond', [], 0, 12);
assert.equal(ol1.text, '1. first\n2. second');
assert.equal(ctx.mdMask(ol1.text, 4, 4, true) & ctx.FMT.OL, ctx.FMT.OL);
const ol2 = ctx.orderedList(ol1.text, [], 0, ol1.text.length);
assert.equal(ol2.text, 'first\nsecond');
const div = ctx.divider('para', [], 4, 4);
assert.equal(div.text, 'para\n\n---\n\n');
const tbl = ctx.table('', [], 0, 0, '列');
assert.equal(tbl.text, '| 列 1 | 列 2 |\n| --- | --- |\n|  |  |');
assert.equal(tbl.text.slice(tbl.start, tbl.end), '列 1');

const rawHeading = '## 标题\n- 列表\n[链](https://a.com)';
const clearedHeading = ctx.clearMd(rawHeading, [], 0, rawHeading.length, true);
assert.equal(clearedHeading.text, '标题\n列表\n链', 'T× clears headings, lists, and Markdown links');
const clearedCollapsed = ctx.clearMd('## 标题', [], 4, 4, true);
assert.equal(clearedCollapsed.text, '标题', 'T× at collapsed caret clears current line block prefix');

const acTask = ctx.autoContinue('- [x] buy milk', '- [x] buy milk\n', [], 14);
assert.equal(acTask.text, '- [x] buy milk\n- [ ] ');
const acTaskExit = ctx.autoContinue('- [ ] ', '- [ ] \n', [], 6);
assert.equal(acTaskExit.text, '', 'Enter on empty task item exits task list');
const acOrdered = ctx.autoContinue('2. step two', '2. step two\n', [], 11);
assert.equal(acOrdered.text, '2. step two\n3. ');
const acQuote = ctx.autoContinue('> line 1', '> line 1\n', [], 8);
assert.equal(acQuote.text, '> line 1\n> ');
const acInCode = ctx.autoContinue('```\n- keep\n```', '```\n- keep\n\n```', [], 10);
assert.equal(acInCode, null, 'never auto-continue list inside fenced code block');

const undo = new ctx.UndoStack();
undo.record({ text: 'a', entities: [], start: 1, end: 1 }, 'typing', 1000);
undo.record({ text: 'ab', entities: [], start: 2, end: 2 }, 'typing', 1200);
undo.record({ text: 'abc', entities: [], start: 3, end: 3 }, 'format', 1300);
assert.equal(undo.canUndo(), true);
const s1 = undo.undo({ text: '**abc**', entities: [], start: 2, end: 5 });
assert.equal(s1.text, 'abc');
const s2 = undo.undo(s1);
assert.equal(s2.text, 'a', 'typing burst within 800ms coalesces into one undo step');
assert.equal(undo.canUndo(), false);
const r1 = undo.redo(s2);
assert.equal(r1.text, 'abc');
const r2 = undo.redo(r1);
assert.equal(r2.text, '**abc**');

console.log('PASS: editor toolbar apply/remove/clear, 600 overlapping selections, explicit links, exclusive code, protected identities, fenced unwrap, jump-out, auto-continue and undo/redo.');
