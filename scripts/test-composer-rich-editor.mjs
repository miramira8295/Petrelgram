import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;
const format = (text, entities = []) => ({ '@type': 'formattedText', text, entities });
const bold = { offset: 0, length: 1, type: { '@type': 'textEntityTypeBold' } };
const mention = id => ({ offset: 0, length: 1, type: { '@type': 'textEntityTypeMentionName', user_id: id } });
const timers = [];
const styled = (text, entities = []) => ({
  getString: () => text, getStyles: () => entities, length: text.length,
  equals: other => other.getString() === text && JSON.stringify(other.getStyles()) === JSON.stringify(entities)
});

class RichController {
  paints = 0;
  stopped = 0;
  setStyledString(value) { this.value = value; this.paints++; }
  getStyledString() { return this.value; }
  getCaretOffset() { return this.caret ?? 0; }
  getSelection() { return this.range; }
  getPreviewText() { return { value: '' }; }
  onContentChanged(listener) { this.listener = listener; }
  setCaretOffset(pos) { this.caret = pos; }
  setSelection(start, end) { this.range = { start, end }; }
  stopEditing() { this.stopped++; }
}
const context = vm.createContext({
  RichEditorStyledStringController: RichController,
  TextAreaController: class { caretPosition() {} setTextSelection() {} stopEditing() {} }, TextController: class {},
  Color: { Blue: 'blue' }, COLOR_BUBBLE_OUT: 'bubbleOut', MenuPolicy: { HIDE: 1 },
  $r: key => key,
  str: (key, ...args) => args.length > 0 ? key + ':' + args.join(',') : key,
  composerStyledText: styled,
  setTimeout: callback => (timers.push(callback), timers.length),
  clearTimeout() {}
});
const drainTimers = () => { while (timers.length) timers.shift()(); };
function load(source) {
  const code = source.replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport\s+/g, '')
    .replace(/@(?:ComponentV2|Local|Param|Event|Computed)\s*/g, '');
  vm.runInContext(ts.transpileModule(code, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText, context);
}
const root = 'entry/src/main/ets/';
load(fs.readFileSync(root + 'util/richText.ets', 'utf8'));
load(fs.readFileSync(root + 'util/composeMarkdown.ets', 'utf8'));
load(fs.readFileSync(root + 'util/composerFormatting.ets', 'utf8').replace(/^export \{[^}]*\} from [^;]+;/gm, ''));
const sheet = fs.readFileSync(root + 'pages/chat/ComposerRichEditorSheet.ets', 'utf8');
load(sheet.substring(0, sheet.indexOf('  @Builder')).replace('struct ComposerRichEditorSheet', 'class ComposerRichEditorSheet') +
  '}\nglobalThis.Sheet = ComposerRichEditorSheet;');

function open(params = {}) {
  const sheet = new context.Sheet();
  const drafts = [], sends = [];
  Object.assign(sheet, {
    onDraft: (...args) => drafts.push(args),
    onSend: async (...args) => { sends.push(args); return false; },
    onMakeSource: async (text, entities) => format(text, entities),
    onParseSource: async (text, entities) => format(text, entities),
    getUIContext: () => ({ getFocusController: () => ({ requestFocus() {} }) })
  }, params);
  sheet.aboutToAppear();
  assert.equal(drafts.length, 0, 'mount must never mutate the parent draft');
  return { sheet, drafts, sends };
}

{
  const { sheet } = open({ initialText: '__Italic__', initialSource: true,
    onParseSource: async () => format('Italic') });
  const firstSource = sheet.screenRevision;
  await sheet.changeMode(false, false);
  assert.equal(sheet.ownsEditor(firstSource, true, false), false, 'late Markdown callbacks cannot overwrite visual text');
  await sheet.changeMode(true, false);
  assert.equal(sheet.ownsEditor(firstSource, true, false), false, 'returning to source creates a fresh native input owner');
  assert.equal(sheet.ownsEditor(sheet.screenRevision, true, false), true);
}

{
  const { sheet, drafts, sends } = open({ initialText: '**literal**', initialEntities: [mention(7)] });
  await sheet.changeMode(true, false);
  await sheet.changeMode(true, true);
  await sheet.send();
  assert.equal(drafts.length, 0);
  assert.deepEqual(sends[0], ['**literal**', sheet.initialEntities, false, false]);
  await sheet.changeMode(true, false);
  sheet.acceptText('x**literal**', { start: 0, end: 0 }, { start: 0, end: 1 });
  assert.equal(drafts.at(-1)[1][0].offset, 1);
  await sheet.changeMode(false, false);
  await sheet.send();
  assert.equal(sends.at(-1)[3], true, 'view switches cannot replace the edited Markdown source');
  assert.equal(sends.at(-1)[0], 'x**literal**');
}

{
  const { sheet, drafts, sends } = open({
    initialText: '**x** and 🐶', initialSource: true, selectionStart: 2, selectionEnd: 3,
    onParseSource: async () => format('x and 🐶', [bold])
  });
  await sheet.changeMode(false, false);
  assert.deepEqual([sheet.start, sheet.end], [0, 1], 'selected label follows Markdown syntax removal');
  assert.equal(sheet.lengthShown, 7, 'user-visible count treats astral emoji as a single code point');
  await sheet.send();
  assert.deepEqual(sends[0], [sheet.initialText, sheet.initialEntities, false, true]);
  assert.equal(drafts.length, 0);
}

{
  const { sheet, drafts, sends } = open({ initialText: 'normal', initialPostDraft: '# saved', initialPost: true });
  assert.equal(sheet.text, '# saved');
  sheet.acceptText('# revised');
  assert.equal(drafts.at(-1)[3], true);
  await sheet.send();
  assert.equal(sends.at(-1)[0], '# revised');
  assert.equal(sends.at(-1)[3], false);
  await sheet.switchPost(false);
  assert.equal(sheet.text, 'normal');
  sheet.acceptText('revised normal');
  await sheet.switchPost(true);
  assert.equal(sheet.text, '# revised');
}

{
  for (const params of [
    { initialText: 'Italic', initialEntities: [{ offset: 0, length: 6, type: { '@type': 'textEntityTypeItalic' } }] },
    { initialText: '**A**', initialSource: true, initialEntities: [mention(19)] }
  ]) {
    const { sheet, drafts } = open({ ...params, onMakeSource: async () => { throw new Error('wrong markdown dialect'); } });
    await sheet.switchPost(true);
    assert.equal(sheet.post, true);
    assert.equal(sheet.text, '', 'visual Telegram styles and residual entities cannot seed CommonMark');
    await sheet.switchPost(false);
    assert.equal(sheet.text, params.initialText);
    assert.equal(sheet.entities, params.initialEntities);
    assert.equal(drafts.length, 0);
  }
  const { sheet } = open({ initialText: '# Article', initialSource: true });
  await sheet.switchPost(true);
  assert.equal(sheet.text, '# Article', 'entity-free author-provided source seeds an unsaved post');
  const plainVisual = open({ initialText: '今天去海边' });
  await plainVisual.sheet.switchPost(true);
  assert.equal(plainVisual.sheet.text, '今天去海边', 'entity-free plain text without delimiters seeds an unsaved post');
  const literalVisual = open({ initialText: '**literal**' });
  await literalVisual.sheet.switchPost(true);
  assert.equal(literalVisual.sheet.text, '', 'literal Markdown delimiters in visual text do not auto-seed CommonMark');
}

{
  const { sheet, sends } = open({ allowEmpty: true });
  await sheet.send();
  assert.equal(sends.length, 1, 'empty caption is sendable');
  await sheet.switchPost(true);
  await sheet.send();
  assert.equal(sends.length, 1, 'empty long post is not');
}

{
  const source = open({ initialText: '**abc**', initialSource: true, messageLimit: 2,
    onParseSource: async () => format('abc', []) });
  assert.equal(source.sheet.canSend, true, 'raw source is sent for TDLib parsing before enforcing its visible length');
  await source.sheet.changeMode(true, true);
  assert.equal(source.sheet.canSend, false, 'preview uses the actual formatted length');
  await source.sheet.send();
  assert.equal(source.sends.length, 0);
  await source.sheet.changeMode(false, false);
  assert.equal(source.sheet.canSend, false, 'over-limit visible text stays editable and cannot send');
  await source.sheet.switchPost(true);
  assert.equal(source.sheet.canSend, true, 'long post has its own send limit');
}

{
  let finish;
  const { sheet, drafts } = open({ initialText: 'abc', onMakeSource: () => new Promise(resolve => { finish = resolve; }) });
  const pending = sheet.changeMode(true, false);
  await sheet.send();
  sheet.aboutToDisappear();
  finish(format('stale'));
  await pending;
  assert.equal(sheet.text, 'abc');
  assert.equal(drafts.length, 0);
}

{
  const { sheet, drafts } = open({ initialText: 'xx', selectionStart: 0, selectionEnd: 1,
    initialEntities: [mention(1), { ...mention(2), offset: 1 }] });
  sheet.readyRich(sheet.screenRevision);
  drainTimers();
  assert.deepEqual(sheet.rich.range, { start: 0, end: 1 });
  const editor = sheet.rich;
  editor.listener.onWillChange({ range: { start: 0, end: 1 }, replacementString: styled(''), previewText: styled('拼') });
  editor.value = styled('拼x');
  editor.listener.onDidChange({ start: 0, end: 1 }, { start: 0, end: 1 });
  assert.equal(drafts.length, 0, 'uncommitted IME text does not replace mentions or reach cloud drafts');
  editor.listener.onWillChange({ range: { start: 0, end: 1 }, replacementString: styled('') });
  editor.value = styled('x');
  editor.listener.onDidChange({ start: 0, end: 1 }, { start: 0, end: 0 });
  assert.equal(drafts.at(-1)[1][0].type.user_id, 2, 'delete the actually selected repeated mention');
  assert.equal(drafts.at(-1)[1][0].offset, 0);
  assert.equal(editor.paints, 1, 'no reentrant setStyledString during native content callbacks');
  drainTimers();
  assert.equal(editor.paints, 2, 'deferred correction restores semantic styling after deletion');
}

{
  const { sheet, drafts } = open();
  sheet.readyRich(sheet.screenRevision);
  drainTimers();
  for (const character of '普通文字') {
    const before = sheet.text.length;
    sheet.rich.listener.onWillChange({ range: { start: before, end: before }, replacementString: styled(character) });
    sheet.rich.value = styled(sheet.text + character);
    sheet.rich.listener.onDidChange({ start: before, end: before }, { start: before, end: before + 1 });
    drainTimers();
  }
  assert.equal(sheet.rich.paints, 1, 'ordinary typing never rebuilds the native document');
  assert.equal(drafts.at(-1)[0], '普通文字');
}
console.log('PASS rich editor selection, IME, native incremental input, exact send payloads, independent post drafts and stale work');

{
  const member = mention(22);
  const {sheet, drafts} = open({initialSource: true, initialText: '林去海边', initialEntities: [member],
    selectionStart: 0, selectionEnd: 1});
  sheet.applyFormat('textEntityTypeItalic');
  assert.equal(sheet.text, '__林__去海边');
  assert.equal(drafts.at(-1)[1][0].offset, 2);
  sheet.applyFormat('textEntityTypeItalic');
  assert.equal(sheet.text, '林去海边');
  assert.equal(drafts.at(-1)[1][0].type.user_id, 22);
}
{
  const {sheet} = open({initialPost: true, initialPostDraft: '海边'});
  await Promise.resolve();
  sheet.start=0; sheet.end=2;
  sheet.applyFormat('textEntityTypeItalic');
  assert.equal(sheet.text, '*海边*');
  sheet.applyFormat('textEntityTypeTextUrl');
  sheet.applyFormat('textEntityTypeTextUrl', 'not a URL');
  assert.equal(sheet.text, '*海边*');
  sheet.applyFormat('textEntityTypeTextUrl', 'https://example.com');
  assert.equal(sheet.text, '*[海边](https://example.com)*');
}
{
  context.$r = key => key;
  const {sheet} = open();
  context.systemMaterialState = {isOff:true};
  assert.equal(sheet.toolsFill(), 'app.color.surface_alt');
  context.systemMaterialState.isOff = false;
  assert.equal(sheet.toolsFill(), 'app.color.tab_pill_glass');
  for (const mode of ['base','dark']) {
    const colors=JSON.parse(fs.readFileSync('entry/src/main/resources/'+mode+'/element/color.json')).color;
    const solid=colors.find(c=>c.name==='surface_alt').value;
    assert.match(solid,/^#(?:FF)?[0-9A-Fa-f]{6}$/);
  }
}
{
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const { sheet } = open({ initialText: 'hello' });
  assert.equal(sheet.isTabSelected('visual'), true);
  assert.equal(sheet.isTabSelected('markdown'), false);
  assert.equal(sheet.isTabSelected('preview'), false);
  sheet.composing = true;
  sheet.onTabClick('markdown');
  await flush();
  assert.equal(sheet.isTabSelected('visual'), false);
  assert.equal(sheet.isTabSelected('markdown'), true);
  assert.equal(sheet.plainText, 'hello');
  assert.equal(sheet.composing, false, 'stale composing cannot block tab switching');
  sheet.onTabClick('preview');
  await flush();
  assert.equal(sheet.isTabSelected('preview'), true);
  assert.equal(sheet.hasPreviewBody(), true);
  sheet.onTabClick('visual');
  await flush();
  assert.equal(sheet.isTabSelected('visual'), true);
  await sheet.switchPost(true);
  assert.equal(sheet.isTabSelected('markdown'), true, 'post mode highlights Markdown tab');
  assert.equal(sheet.hasPreviewBody(), false, 'empty post preview reports empty body');
}
{
  const { sheet } = open({ initialSource: true, initialText: '**海边**', selectionStart: 0, selectionEnd: 6 });
  assert.equal(sheet.isFormatActive('textEntityTypeBold'), true);
  sheet.applyFormat('textEntityTypeBold');
  assert.equal(sheet.text, '海边', 'selecting delimiters unwraps instead of doubling');
  assert.equal(sheet.plainText, '海边');
  assert.deepEqual([sheet.start, sheet.end], [0, 2]);
  sheet.start = 2; sheet.end = 2;
  sheet.applyFormat('textEntityTypeTextUrl');
  assert.equal(sheet.linkOpen, true, 'markdown mode allows inserting a link at a collapsed caret');
  sheet.applyFormat('textEntityTypeTextUrl', 'example.com/path');
  assert.equal(sheet.text, '海边[example.com/path](https://example.com/path)');
  assert.deepEqual([sheet.start, sheet.end], [3, 19]);
  assert.equal(sheet.isFormatActive('textEntityTypeTextUrl'), true);
  sheet.applyFormat('textEntityTypeTextUrl');
  assert.equal(sheet.linkExisting, true, 'opening link bar on Markdown link recognizes existing URL');
  assert.equal(sheet.linkUrl, 'https://example.com/path');
  sheet.applyFormat('textEntityTypeTextUrl', 't.me/petrel');
  assert.equal(sheet.text, '海边[example.com/path](https://t.me/petrel)', 'updating Markdown link replaces URL in place');
  sheet.applyFormat('textEntityTypeTextUrl');
  sheet.applyFormat('textEntityTypeTextUrl', '');
  assert.equal(sheet.text, '海边example.com/path', 'removing Markdown link leaves label intact');
}
{
  const linkEntity = { offset: 0, length: 4, type: { '@type': 'textEntityTypeTextUrl', url: 'https://t.me' } };
  const { sheet } = open({ initialText: 'link', initialEntities: [linkEntity], selectionStart: 0, selectionEnd: 4, bottomInset: 28 });
  assert.equal(sheet.isFormatActive('textEntityTypeTextUrl'), true);
  sheet.applyFormat('textEntityTypeTextUrl');
  assert.equal(sheet.linkExisting, true);
  assert.equal(sheet.linkUrl, 'https://t.me');
  sheet.applyFormat('textEntityTypeTextUrl', '');
  assert.equal(sheet.entities.length, 0, 'removing an existing rich link clears the entity');
  assert.equal(sheet.linkOpen, false);
  assert.equal(sheet.footerBottomPadding(), 28);
  sheet.applyFormat('textEntityTypeBlockQuote');
  assert.equal(sheet.isFormatActive('textEntityTypeBlockQuote'), true);
  sheet.applyFormat('textEntityTypeBlockQuote');
  assert.equal(sheet.entities.length, 0);
}
{
  const modes = [];
  const { sheet } = open({ initialPost: true, initialPostDraft: '第一行', onModeChange: (...args) => modes.push(args) });
  await new Promise(resolve => setImmediate(resolve));
  sheet.start = 0; sheet.end = 3;
  sheet.applyFormat('mdHeading');
  assert.equal(sheet.text, '## 第一行');
  assert.equal(sheet.isFormatActive('mdHeading'), true);
  sheet.applyFormat('mdTask');
  assert.equal(sheet.text, '- [ ] 第一行');
  sheet.applyFormat('textEntityTypeSpoiler');
  assert.equal(sheet.text, '- [ ] ||第一行||');
  sheet.applyFormat('');
  assert.equal(sheet.text, '- [ ] 第一行');
  sheet.applyFormat('textEntityTypePre');
  assert.match(sheet.text, /```\n第一行\n```/);
  // Caret inside tagged multi-line fence unwraps instead of nesting.
  sheet.acceptText('```ts\nconst a = 1;\n```');
  sheet.start = 10; sheet.end = 10;
  sheet.refreshActiveFormats();
  assert.equal(sheet.isFormatActive('textEntityTypePre'), true);
  sheet.applyFormat('textEntityTypePre');
  assert.equal(sheet.text, 'const a = 1;');
  // Undo / Redo restores code block and back again.
  assert.equal(sheet.canUndo, true);
  sheet.undo();
  assert.equal(sheet.text, '```ts\nconst a = 1;\n```');
  assert.equal(sheet.canRedo, true);
  sheet.redo();
  assert.equal(sheet.text, 'const a = 1;');
  // Ordered list, divider, table, and Enter auto-continue.
  sheet.start = 0; sheet.end = sheet.text.length;
  sheet.applyFormat('mdOrderedList');
  assert.equal(sheet.text, '1. const a = 1;');
  assert.equal(sheet.isFormatActive('mdOrderedList'), true);
  sheet.handlePlainChange('1. const a = 1;\n');
  assert.equal(sheet.text, '1. const a = 1;\n2. ');
  sheet.handlePlainChange('1. const a = 1;\n2. \n');
  assert.equal(sheet.text, '1. const a = 1;\n');
  sheet.applyFormat('mdDivider');
  assert.match(sheet.text, /---/);
  sheet.applyFormat('mdTable');
  assert.match(sheet.text, /\| md_table_col 1 \| md_table_col 2 \|/);
  await sheet.switchPost(false);
  assert.equal(sheet.canUndo, false, 'switching modes resets undo history');
  assert.ok(modes.some(entry => entry[1] === false), 'mode changes notify parent');
}
{
  // Switching to Preview dismisses keyboard even when not composing.
  let clearedFocus = 0;
  const { sheet } = open({
    initialText: '**hello**',
    initialSource: true,
    getUIContext: () => ({ getFocusController: () => ({ requestFocus() {}, clearFocus() { clearedFocus++; } }) })
  });
  let stoppedPlain = 0;
  sheet.plain.stopEditing = () => { stoppedPlain++; };
  await sheet.changeMode(true, true);
  assert.equal(stoppedPlain, 1, 'entering preview stops text editing');
  assert.equal(clearedFocus, 1, 'entering preview clears keyboard focus');
  // Caret jump-out on Bold closing delimiter.
  await sheet.changeMode(true, false);
  sheet.start = 7; sheet.end = 7;
  sheet.refreshActiveFormats();
  assert.equal(sheet.isFormatActive('textEntityTypeBold'), true);
  sheet.applyFormat('textEntityTypeBold');
  assert.equal(sheet.text, '**hello**');
  assert.deepEqual([sheet.start, sheet.end], [9, 9]);
  assert.equal(sheet.isFormatActive('textEntityTypeBold'), false);
}
{
  // Independent draft switch notices, silent mount, and clearing on edit.
  const mountedPost = open({ initialText: 'Styled', initialEntities: [bold], initialPost: true });
  assert.equal(mountedPost.sheet.notice, '', 'initial post mount must not flash a switch notice');
  const { sheet } = open({ initialText: 'Styled', initialEntities: [bold] });
  await sheet.switchPost(true);
  assert.equal(sheet.text, '');
  assert.equal(sheet.notice, 'md_editor_post_draft_separate');
  sheet.acceptText('# Long post');
  assert.equal(sheet.notice, '', 'editing clears switch notice');
  await sheet.switchPost(false);
  assert.equal(sheet.text, 'Styled');
  assert.equal(sheet.notice, 'md_editor_post_draft_saved');
}
{
  // Dialect status hints, hidden entity badge, and source length limit warning.
  const { sheet } = open({ initialText: 'hello' });
  assert.equal(sheet.statusHintText(), 'app.string.md_editor_draft');
  assert.equal(sheet.lengthLabel(), '5 / 4096');
  assert.equal(sheet.isLengthOverLimit(), false);
  const src = open({ initialText: '**abc**', initialSource: true, messageLimit: 2 });
  assert.equal(src.sheet.statusHintText(), 'app.string.md_editor_hint_telegram');
  assert.equal(src.sheet.lengthLabel(), 'md_editor_source_limit:7,2');
  assert.equal(src.sheet.isLengthOverLimit(), true);
  assert.equal(src.sheet.canSend, true, 'over-limit raw source warns visually without blocking TDLib parse');
  const withMention = open({ initialText: '**A**', initialSource: true, initialEntities: [mention(5)] });
  assert.equal(withMention.sheet.hiddenEntityCount, 1);
  assert.equal(withMention.sheet.statusHintText(), 'md_editor_hint_telegram_entities:1');
  const postSheet = open({ initialPost: true, initialPostDraft: '# hi' });
  assert.equal(postSheet.sheet.statusHintText(), 'app.string.md_editor_hint_post');
  assert.equal(postSheet.sheet.lengthLabel(), 'md_editor_source_length:4');
  assert.equal(postSheet.sheet.isLengthOverLimit(), false);
  const editingSheet = open({ initialText: 'edit me', editing: true });
  assert.equal(editingSheet.sheet.statusHintText(), 'app.string.cp_edit_message');
}
{
  // Preview bubble color fallback, structured segments (quote/code/spoiler), and spoiler toggle.
  const text = 'quote\ncode\nsecret';
  const entities = [
    { offset: 0, length: 5, type: { '@type': 'textEntityTypeBlockQuote' } },
    { offset: 6, length: 4, type: { '@type': 'textEntityTypePreCode', language: 'ts' } },
    { offset: 11, length: 6, type: { '@type': 'textEntityTypeSpoiler' } }
  ];
  const { sheet } = open({ initialText: text, initialEntities: entities, bubbleColor: '#D9FDD3' });
  assert.equal(sheet.previewBubbleFill(), '#D9FDD3');
  const fallback = open({ initialText: 'plain' });
  assert.equal(fallback.sheet.previewBubbleFill(), 'bubbleOut');
  await sheet.changeMode(false, true);
  assert.equal(sheet.previewSegments.some(seg => seg.kind === 'quote'), true);
  const preSeg = sheet.previewSegments.find(seg => seg.kind === 'pre');
  assert.ok(preSeg);
  assert.equal(sheet.previewCodeHeader(preSeg), 'code: ts');
  assert.equal(sheet.previewHasSpoilers, true);
  assert.equal(sheet.revealSpoilers, false);
  sheet.togglePreviewSpoilers();
  assert.equal(sheet.revealSpoilers, true);
  sheet.togglePreviewSpoilers();
  assert.equal(sheet.revealSpoilers, false);
  // Long-post block spoiler detection (direct, nested, table cell, and clean).
  assert.equal(sheet.blocksHaveSpoiler([{ spans: [{ text: 'hi', spoiler: false }], rows: [], children: [] }]), false);
  assert.equal(sheet.blocksHaveSpoiler([{ spans: [], rows: [], children: [{ spans: [{ text: 's', spoiler: true }], rows: [], children: [] }] }]), true);
  assert.equal(sheet.blocksHaveSpoiler([{ spans: [], rows: [[{ spans: [{ text: 's', spoiler: true }] }]], children: [] }]), true);
}
console.log('PASS native toolbar dialects, entity-preserving toggles, link validation, undo/redo, auto-continue, preview dismiss, status hints, structured preview and dark/light material fallbacks');
