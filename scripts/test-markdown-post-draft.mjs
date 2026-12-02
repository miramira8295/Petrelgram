import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import vm from 'node:vm';
const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'pg-md-draft-'));
let shortWrite = false;
let failedReplace = false;
let readFail = false;
let renameConflict = false;
let missingThrows = false;
function ioCode(code) { return Object.assign(new Error(String(code)), {code}); }
const fileIo = {
  OpenMode: { WRITE_ONLY: fs.constants.O_WRONLY, CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC },
  openSync: (file, flags) => ({fd: fs.openSync(file, flags)}),
  closeSync: file => fs.closeSync(file.fd),
  accessSync: path => {
    if (missingThrows && !fs.existsSync(path)) throw ioCode(13900002);
    return fs.existsSync(path);
  },
  readTextSync: file => {
    if (readFail) throw Error('read failure');
    return fs.readFileSync(file, 'utf8');
  },
  mkdirSync: path => {
    try { fs.mkdirSync(path); } catch (error) { throw error.code === 'EEXIST' ? ioCode(13900015) : error; }
  },
  writeSync: (fd, data) => {
    const bytes = Buffer.from(data);
    return fs.writeSync(fd, bytes, 0, shortWrite ? Math.floor(bytes.length / 2) : bytes.length);
  },
  fsyncSync: fs.fsyncSync,
  unlinkSync: path => {
    try { fs.unlinkSync(path); } catch (error) { throw error.code === 'ENOENT' ? ioCode(13900002) : error; }
  },
  renameSync: (temp, dest) => {
    if (failedReplace) throw Error('rename failure');
    if (renameConflict) throw ioCode(13900015);
    fs.renameSync(temp, dest);
  },
  moveFileSync: (temp, dest, mode) => { assert.equal(mode, 0); fs.renameSync(temp, dest); }
};
const util = { generateRandomUUID: () => randomUUID(), TextEncoder: class { encodeInto(s) { return new TextEncoder().encode(s); } } };
const ctx = vm.createContext({ fileIo, util });
const raw = fs.readFileSync('entry/src/main/ets/services/MarkdownPostDraft.ets', 'utf8')
  .replace(/^import [^\n]+\n/gm, '').replace(/\bexport /g, '');
const js = ts.transpileModule(raw, {compilerOptions: {target:ts.ScriptTarget.ES2020}}).outputText;
vm.runInContext(js, ctx);
const read = ctx.loadMarkdownPostDraft, save = ctx.saveMarkdownPostDraft;
try {
  const a = path.join(root, 'acct1'), b = path.join(root, 'acct2');
  fs.mkdirSync(a); fs.mkdirSync(b);
  assert.equal(read(a, -1, 'chat'), '');
  missingThrows = true; assert.equal(read(a, -1, 'chat'), ''); missingThrows = false;
  save(a, -1, 'chat', '');
  const large = '草稿😀\n'.repeat(2500);
  save(a, -1, 'chat', large);
  assert.equal(read(a, -1, 'chat'), large);
  for (const scope of ['forum:12', 'thread:12', 'direct:12']) save(a, -1, scope, scope);
  save(a, -2, 'chat', 'another chat');
  save(b, -1, 'chat', 'another account');
  for (const fail of ['write', 'replace']) {
    shortWrite = fail === 'write'; failedReplace = fail === 'replace';
    assert.throws(() => save(a, -1, 'chat', 'replacement'));
    assert.equal(read(a, -1, 'chat'), large);
    assert.ok(fs.readdirSync(path.join(a, 'markdown_post_drafts')).every(name => name.endsWith('.md')));
    shortWrite = false; failedReplace = false;
  }
  renameConflict = true; save(a, -1, 'chat', 'updated'); renameConflict = false;
  readFail = true; assert.throws(() => read(a, -1, 'chat'), /read failure/); readFail = false;
  assert.equal(read(a, -1, 'chat'), 'updated');
  save(a, -1, 'chat', '');
  assert.equal(read(a, -1, 'chat'), '');
  for (const scope of ['forum:12', 'thread:12', 'direct:12']) assert.equal(read(a, -1, scope), scope);
  assert.equal(read(a, -2, 'chat'), 'another chat');
  assert.equal(read(b, -1, 'chat'), 'another account');
  assert.throws(() => save(a, -1, '../x', 'oops'));
  fs.rmSync(a, {recursive:true});
  assert.throws(() => save(a, -1, 'chat', 'late write'));
  assert.ok(!fs.existsSync(a));
} finally { fs.rmSync(root, {recursive:true, force:true}); }
console.log('PASS: long Unicode post drafts, account/chat/topic isolation, overwrite/clear, read and failed-write recovery, account removal.');
