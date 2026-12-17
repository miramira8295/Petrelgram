import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import { ctx } from './test-drawn-text-row.mjs';

vm.runInContext('globalThis.DrawnStructuredSource=DrawnStructuredSource;globalThis.richSpansOf=richSpansOf', ctx);
ctx.Date = Date;
ctx.fullDate = (date) => 'date-' + date.getUTCFullYear();
const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;
const root = 'entry/src/main/ets/';
const metricsSource = fs.readFileSync(root + 'util/drawnStageMetrics.ets', 'utf8')
  .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
const painterSource = fs.readFileSync(root + 'pages/chat/DrawnBubblePainter.ets', 'utf8')
  .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');

const tlPath = process.env.TD_API_TL || 'scripts/fixtures/td-api-rich-schema.tl';
const tlLines = fs.readFileSync(tlPath, 'utf8').split(/\r?\n/);
const pageBlocks = [];
const richTexts = [];
for (const raw of tlLines) {
  const line = raw.trim();
  const pbMatch = /^([a-zA-Z0-9_]+)\s*(.*?)\s*=\s*PageBlock;$/.exec(line);
  if (pbMatch) { pageBlocks.push({ name: pbMatch[1], fields: pbMatch[2] }); continue; }
  const rtMatch = /^([a-zA-Z0-9_]+)\s*(.*?)\s*=\s*RichText;$/.exec(line);
  if (rtMatch) { richTexts.push({ name: rtMatch[1], fields: rtMatch[2] }); }
}
assert.ok(pageBlocks.length >= 30, `expected >=30 PageBlock types in td_api.tl, got ${pageBlocks.length}`);
assert.ok(richTexts.length >= 25, `expected >=25 RichText types in td_api.tl, got ${richTexts.length}`);

const plain = (t) => ({ '@type': 'richTextPlain', text: t });
const validFile = (id) => ({ id, size: 128, expected_size: 128, local: { path: '', can_be_downloaded: true, can_be_deleted: false, is_downloading_active: false, is_downloading_completed: false, downloaded_prefix_size: 0, downloaded_size: 0 }, remote: { id: `r_${id}`, unique_id: `u_${id}`, is_uploading_active: false, is_uploading_completed: true, uploaded_size: 128 } });
const validPhoto = { '@type': 'photo', has_stickers: false, sizes: [{ type: 'x', photo: validFile(10), width: 320, height: 240 }] };
const validVideo = { '@type': 'video', duration: 3, width: 320, height: 240, file_name: 'v.mp4', mime_type: 'video/mp4', supports_streaming: true, video: validFile(11) };
const validAnimation = { '@type': 'animation', duration: 2, width: 200, height: 200, file_name: 'a.mp4', mime_type: 'video/mp4', animation: validFile(12) };
const validAudio = { '@type': 'audio', duration: 10, title: 'Song', performer: 'Artist', file_name: 's.mp3', mime_type: 'audio/mpeg', audio: validFile(13) };
const validVoice = { '@type': 'voiceNote', duration: 4, waveform: '', mime_type: 'audio/ogg', voice: validFile(14) };
const validDoc = { '@type': 'document', file_name: 'doc.pdf', mime_type: 'application/pdf', document: validFile(15) };
const validCaption = { '@type': 'pageBlockCaption', text: plain('cap'), credit: plain('') };

function sampleBlock(def) {
  const obj = { '@type': def.name };
  const fields = def.fields ? def.fields.split(/\s+/).filter(Boolean) : [];
  for (const f of fields) {
    const [fname, ftype] = f.split(':');
    if (ftype === 'RichText') {
      obj[fname] = plain(def.name);
    } else if (ftype === 'int32') {
      obj[fname] = fname === 'date' || fname === 'publish_date' ? 1700000000 : fname === 'zoom' ? 12 : fname === 'size' ? 2 : 300;
    } else if (ftype === 'Bool') {
      obj[fname] = false;
    } else if (ftype === 'string') {
      obj[fname] = fname === 'url' ? 'https://t.me/test' : fname === 'expression' ? 'x^2' : fname === 'title' ? 'Chat' : fname === 'author' ? 'Author' : fname === 'name' ? 'anchor1' : 'sample';
    } else if (ftype === 'photo') {
      obj[fname] = validPhoto;
    } else if (ftype === 'video') {
      obj[fname] = validVideo;
    } else if (ftype === 'animation') {
      obj[fname] = validAnimation;
    } else if (ftype === 'audio') {
      obj[fname] = validAudio;
    } else if (ftype === 'voiceNote') {
      obj[fname] = validVoice;
    } else if (ftype === 'document') {
      obj[fname] = validDoc;
    } else if (ftype === 'vector<inlineButton>') {
      obj[fname] = [{ '@type': 'inlineButton', text: plain('Go'), type: { '@type': 'inlineKeyboardButtonTypeUrl', url: 'https://t.me' } }];
    } else if (ftype === 'pageBlockCaption') {
      obj[fname] = validCaption;
    } else if (ftype === 'location') {
      obj[fname] = { '@type': 'location', latitude: 39.9, longitude: 116.4 };
    } else if (ftype === 'chatPhotoInfo') {
      obj[fname] = { small: validFile(16) };
    } else if (ftype === 'PageBlock') {
      obj[fname] = { '@type': 'pageBlockParagraph', text: plain('inner') };
    } else if (ftype === 'vector<PageBlock>') {
      obj[fname] = def.name === 'pageBlockCollage' || def.name === 'pageBlockSlideshow'
        ? [{ '@type': 'pageBlockPhoto', photo: validPhoto, caption: validCaption, url: '', has_spoiler: false }]
        : [{ '@type': 'pageBlockParagraph', text: plain('nested') }];
    } else if (ftype === 'vector<pageBlockListItem>') {
      obj[fname] = [{ '@type': 'pageBlockListItem', label: '1.', blocks: [{ '@type': 'pageBlockParagraph', text: plain('li') }] }];
    } else if (ftype === 'vector<vector<pageBlockTableCell>>') {
      obj[fname] = [[{ '@type': 'pageBlockTableCell', text: plain('cell'), is_header: false, align: { '@type': 'pageBlockHorizontalAlignmentLeft' }, valign: { '@type': 'pageBlockVerticalAlignmentTop' }, colspan: 1, rowspan: 1 }]];
    } else if (ftype === 'vector<pageBlockRelatedArticle>') {
      obj[fname] = [{ '@type': 'pageBlockRelatedArticle', url: 'https://t.me/a', title: 'Art', description: 'Desc', photo: validPhoto, author: 'Auth', publish_date: 1700000000 }];
    }
  }
  return obj;
}

const sources = new ctx.DrawnStructuredSource();
for (const def of pageBlocks) {
  const node = sampleBlock(def);
  const res = sources.prepare([node]);
  assert.ok(res, `PageBlock ${def.name} returned null: reason=${sources.reason}`);
  if (def.name === 'pageBlockUnsupported') {
    assert.equal(res.degradedCount, 1, 'pageBlockUnsupported must record degradation count 1');
    assert.equal(res.degradedReason, 'structured-kind:pageBlockUnsupported');
    continue;
  }
  assert.ok(!String(res.degradedReason || '').startsWith('structured-kind:'),
    `PageBlock ${def.name} fell through as unknown structured-kind: ${res.degradedReason}`);
  assert.equal(res.degradedCount, undefined,
    `PageBlock ${def.name} unexpectedly degraded: ${res.degradedReason}`);
  if (def.fields.includes('blocks:vector<PageBlock>')) {
    assert.ok(Object.hasOwn(node, 'blocks'), `TL field blocks must be accepted on ${def.name}`);
  }
}

for (const def of richTexts) {
  let node;
  if (def.name === 'richTexts') {
    node = { '@type': 'richTexts', texts: [plain('a'), plain('b')] };
  } else if (def.name === 'richTextIcon') {
    node = { '@type': 'richTextIcon', document: { ...validDoc, thumbnail: { format: { '@type': 'thumbnailFormatPng' }, width: 16, height: 16, file: validFile(20) } }, width: 16, height: 16 };
  } else if (def.name === 'richTextCustomEmoji') {
    node = { '@type': 'richTextCustomEmoji', custom_emoji_id: '123456', alternative_text: '😀' };
  } else if (def.name === 'richTextAnchor') {
    node = { '@type': 'richTextAnchor', name: 'anc' };
  } else if (def.name === 'richTextReference') {
    node = { '@type': 'richTextReference', name: 'ref', text: plain('refText') };
  } else if (def.name === 'richTextReferenceLink') {
    node = { '@type': 'richTextReferenceLink', text: plain('rl'), reference_name: 'ref', url: 'https://t.me' };
  } else if (def.name === 'richTextAnchorLink') {
    node = { '@type': 'richTextAnchorLink', text: plain('al'), anchor_name: 'anc', url: 'https://t.me' };
  } else if (def.name === 'richTextMathematicalExpression') {
    node = { '@type': 'richTextMathematicalExpression', expression: 'a+b' };
  } else if (def.name === 'richTextButton') {
    node = { '@type': 'richTextButton', button: { '@type': 'inlineButton', text: plain('Btn'), type: { '@type': 'inlineKeyboardButtonTypeUrl', url: 'https://t.me' } } };
  } else if (def.name === 'richTextPlain') {
    node = plain('hello');
  } else {
    node = { '@type': def.name, text: plain('x'), old_text: plain('old'), address: 'EQCtest', url: 'https://t.me', username: 'user', hashtag: 'tag', cashtag: 'TON', bot_command: 'start', user_id: 42, email_address: 'a@b.c', bank_card_number: '1234', phone_number: '+100', unix_time: 1700000000 };
  }
  const para = { '@type': 'pageBlockParagraph', text: node };
  const res = sources.prepare([para]);
  assert.ok(res, `RichText ${def.name} returned null`);
  assert.equal(res.degradedCount, undefined, `RichText ${def.name} degraded: ${res.degradedReason}`);
}

// Verify DrawnBubbleForeground paints amber (!) with zero native allocations during warm draws.
const cmds = [];
let allocs = 0;
let muts = 0;
const pen = {
  setAntiAlias() { muts++; },
  setColor(c) { cmds.push({ op: 'penColor', c }); },
  setStrokeWidth() { muts++; },
  setCapStyle() { muts++; }
};
const paintCtx = vm.createContext({
  DrawContext: class {},
  DrawModifier: class { invalidate() {} },
  DrawnInvalidation: { BackgroundPlan: 0, Shadow: 1, ForegroundPlan: 2, Status: 3, Footer: 4, AvatarPlan: 5, Press: 6 },
  DrawnStage: { Background: 0, BackgroundPaint: 1, Avatar: 2, AvatarPaint: 3, Foreground: 4, ForegroundPaint: 5 },
  common2D: {},
  drawing: {
    Pen: class { constructor() { allocs++; return pen; } },
    Brush: class { constructor() { allocs++; return { setAntiAlias() { muts++; }, setColor() {} }; } },
    CapStyle: { ROUND_CAP: 1 }
  },
  DrawnChromePainter: class { bind() {} paint() {} },
  DrawnAlbumGridSelection: class {},
  DrawnPlainTextPainter: class {},
  DrawnContentOutline: class {}
});
vm.runInContext(ts.transpileModule(metricsSource + '\nglobalThis.drawnStageMetrics=drawnStageMetrics;', { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, paintCtx);
vm.runInContext(ts.transpileModule(painterSource + '\nglobalThis.DrawnBubbleForeground=DrawnBubbleForeground;', { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, paintCtx);

const fg = new paintCtx.DrawnBubbleForeground();
const ink = { alpha: 255, red: 50, green: 60, blue: 70 };
const plan = {
  density: 2, statusSize: 12, statusX: 120, statusY: 70,
  fill: ink, accent: ink, secondary: ink, onMedia: false, outgoing: false,
  header: null, quote: null, caption: null,
  footer: { paragraph: { paint() {} }, widthPx: 40, heightPx: 12 },
  footerX: 60, footerY: 70, footerTextOffset: 27, footerBackdrop: null,
  views: true, footerEye: { left: 148, top: 146, right: 168, bottom: 158 },
  degradedCount: 2, degradedReason: 'structured-kind:pageBlockFuture',
  footerWarningRect: { x: 60, y: 70, width: 12, height: 12 },
  tiles: [], chrome: null
};
const canvas = {
  attachPen() {}, detachPen() {}, attachBrush() {}, detachBrush() {},
  drawCircle(x, y, r) { cmds.push({ op: 'circle', x, y, r }); },
  drawLine(x1, y1, x2, y2) { cmds.push({ op: 'line', x1, y1, x2, y2 }); },
  drawOval() { cmds.push({ op: 'oval' }); }
};
fg.bind(plan, 'none', 'views');
allocs = 0; muts = 0; cmds.length = 0;
fg.drawBehind({ canvas });
assert.equal(allocs, 0, 'warm paint must allocate zero native objects');
assert.equal(muts, 0, 'warm paint must not mutate AA/strokeWidth/cap');
assert.ok(cmds.some((e) => e.op === 'penColor' && e.c.red === 217 && e.c.green === 130 && e.c.blue === 43), 'amber warning pen color must be used');
assert.ok(cmds.some((e) => e.op === 'circle' && e.x === 132 && e.y === 152), 'warning circle must draw inside footerWarningRect');

console.log(`PASS: TDLib schema coverage (${pageBlocks.length} PageBlocks, ${richTexts.length} RichTexts) + warm amber badge paint.`);
