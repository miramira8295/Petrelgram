import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import fs from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { execFileSync } from 'node:child_process';
import { test } from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const raw = ['util/sharedContent','util/mediaPick','services/ShareInbox'].map(source).join('\n');
const compiled = ts.transpileModule(raw.replace(/^import [\s\S]*?;\n/gm, '').replace(/\bexport /g,'') +
  '\nparseShareWant', { compilerOptions:{target:ts.ScriptTarget.ES2020} }).outputText;
const python = process.platform === 'win32' ? 'python' : 'python3';
const zip = (mode, ...files) => execFileSync(python, ['-c', `
import os, sys, zipfile, json
mode, filename = sys.argv[1:3]
if mode=='write':
    base=sys.argv[3]
    with zipfile.ZipFile(filename,'w',zipfile.ZIP_DEFLATED) as archive:
        for folder, dirs, names in os.walk(base):
            for name in dirs+names:
                file=os.path.join(folder,name)
                archive.write(file,os.path.relpath(file,base))
else:
    with zipfile.ZipFile(filename) as archive:
        print(json.dumps({i.filename:archive.read(i).decode() for i in archive.infolist()}))
`,mode,...files], {encoding:'utf8'});
async function setup(t) {
  const temp = await fs.mkdtemp(path.join(tmpdir(), 'incoming-share-'));
  t.after(()=>fs.rm(temp,{recursive:true,force:true}));
  const cacheDir = path.join(temp,'cache'), shared = path.join(temp,'sender');
  await fs.mkdir(cacheDir); await fs.mkdir(shared);
  const denials = new Set(), refuseDirectoryFd = new Set(), handles = new Map();
  const sdk = { OpenMode:{READ_ONLY:0},
    async open(uri) {
      const filename = fileURLToPath(uri);
      if (denials.has(filename) || refuseDirectoryFd.has(filename)) throw Error('URI denied');
      const f = await fs.open(filename); handles.set(f.fd,f);
      return {fd:f.fd, path:filename};
    },
    stat: fd=>handles.get(fd).stat(),
    async close(f) { const file = handles.get(f.fd); handles.delete(f.fd); await file.close(); },
    async copyFile(from,to) {
      if (denials.has(from)) throw Error('read denied');
      if (typeof from==='number') { await fs.writeFile(to, await handles.get(from).readFile()); }
      else await fs.copyFile(from,to);
    },
    async listFile(dir) { if(denials.has(dir)) throw Error('read denied'); return fs.readdir(dir); },
    lstat: file => fs.lstat(file),
    async mkdir(dir) {
      try { await fs.mkdir(dir); } catch (e) { if(e.code==='EEXIST') e.code=13900015; throw e; }
    },
    mkdtemp: dir=>fs.mkdtemp(dir.replace(/XXXXXX$/,'')),
    rmdir: dir=>fs.rm(dir,{recursive:true,force:true})
  };
  const zlib = {
    compressFile: async (dir,file)=>{ zip('write',file,dir); },
    getOriginalSize: async file => Object.values(JSON.parse(zip('read',file))).reduce((n, v)=>n+Buffer.byteLength(v),0)
  };
  const parse = vm.runInNewContext(compiled, {fs:sdk,zlib,SHARE_STAGING_DIR:'share',sweepStaging(){},
    fileUri:{ FileUri:class{constructor(uri){this.path=fileURLToPath(uri);}}},logE(){},logI(){},
    systemShare:{getSharedData:async records=>({getRecords:()=>records})},utd:{getTypeDescriptor(){throw Error();}}});
  const record = (name,utd) => ({uri:pathToFileURL(path.join(shared,name)).href,utd});
  return {parse: records=>parse(records,cacheDir),shared,cacheDir,record,handles,denials,refuseDirectoryFd};
}

test('the system share target advertises both physical file/directory and logical UTD types', () => {
  const manifest=readFileSync(new URL('../entry/src/main/module.json5',import.meta.url),'utf8');
  const target = manifest.slice(manifest.indexOf('"ohos.want.action.sendData"')).split(']')[1];
  for (const key of ['general.directory','general.file','general.object']) assert.ok(target.includes('"' + key + '"'));
});

test('a real .app file remains byte-identical and a directory-style .app becomes a ZIP retaining its tree', async t => {
  const {parse,shared,record,handles,refuseDirectoryFd} = await setup(t);
  const bytes=Buffer.from([0x50,0x4b,0,0xfc,0x87]);
  await fs.writeFile(path.join(shared,'Mobile.app'),bytes);
  const bundle = path.join(shared,'Demo.app');
  await fs.mkdir(path.join(bundle,'Contents','empty'),{recursive:true});
  await fs.writeFile(path.join(bundle,'Contents','图片.txt'),'nested');
  await fs.writeFile(path.join(bundle,'.hidden'),'kept');
  refuseDirectoryFd.add(bundle);
  const payload = await parse([record('Mobile.app','openharmony.app'),record('Demo.app','openharmony.app')]);
  assert.equal(path.basename(payload.media[0].uri),'Mobile.app');
  assert.deepEqual(await fs.readFile(payload.media[0].uri),bytes);
  const archive = payload.media[1];
  assert.equal(archive.kind,'file'); assert.equal(path.basename(archive.uri),'Demo.app.zip');
  const members=JSON.parse(zip('read',archive.uri));
  assert.equal(members['Demo.app/Contents/图片.txt'],'nested');
  assert.equal(members['Demo.app/.hidden'],'kept');
  assert.ok(Object.hasOwn(members,'Demo.app/Contents/empty/'));
  assert.equal(handles.size,0);
});

test('a normal and an empty folder remain named, and simultaneous share batches have isolated output', async t => {
  const {parse,shared,record} = await setup(t);
  await fs.mkdir(path.join(shared,'空目录'));
  const results = await Promise.all([parse([record('空目录','general.folder')]),parse([record('空目录','general.directory')])]);
  const paths = results.map(p=>p.media[0].uri);
  assert.notEqual(paths[0],paths[1]);
  assert.deepEqual(Object.keys(JSON.parse(zip('read',paths[0]))),['空目录/']);
});

test('expired grants, denied children, unsafe basenames and unsupported entries fail atomically', async t => {
  const {parse,shared,cacheDir,record,handles,denials} = await setup(t);
  await fs.writeFile(path.join(shared,'first.app'),'good');
  const dir=path.join(shared,'Folder');
  await fs.mkdir(dir); await fs.writeFile(path.join(dir,'last'),'private');
  denials.add(path.join(dir,'last'));
  for (const bad of [record('gone','general.file'),record('Folder','general.folder'),
    {uri:pathToFileURL(cacheDir).href,utd:'general.folder'},
    {uri:pathToFileURL(dir).href+'/%2e%2e%2foutside',utd:'general.file'}]) {
    assert.equal(await parse([record('first.app','openharmony.app'),bad]),null);
    assert.deepEqual(await fs.readdir(path.join(cacheDir,'share')),[]);
  }
  if(process.platform!=='win32') {
    denials.clear(); await fs.symlink(path.join(shared,'first.app'),path.join(dir,'link'));
    assert.equal(await parse([record('Folder','general.folder')]),null);
    assert.deepEqual(await fs.readdir(path.join(cacheDir,'share')),[]);
  }
  assert.equal(handles.size,0);
});

test('failed share reports once after cold startup, immediately in a warm window, and an old slow request cannot publish over a new one', async () => {
  const text = source('entryability/EntryAbility');
  const methods = text.slice(text.indexOf('  private stashShare('),text.indexOf('  // 来路 B。'));
  const body = ts.transpileModule('class Entry {' + methods + '}\nEntry',
    {compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText;
  const toasts=[], pending=[], requests=[];
  let batchSeq = 0;
  let activeSlot = 'slotA';
  const Entry=vm.runInNewContext(body, {$r:key=>key,showToast:key=>toasts.push(key),isShareWant:()=>true,
    parseShareWant:()=>new Promise(done=>requests.push(done)),
    stashPendingShare:(payload, slot)=>{ pending.push({payload, slot}); return ++batchSeq; },
    readShareSendMode:()=>1,isAutoSend:m=>m===1});
  const entry=new Entry(), published=[];
  Object.assign(entry,{contentLoaded:false,shareReadFailed:false,shareRequest:0,context:{cacheDir:'/cache'},
    stashHandoffShare:()=>false,
    activeShareAccountSlot:()=>activeSlot,
    resolveShareContact:async want=>({ chatId: want.id, accountSlotId: want.slot ?? activeSlot }),
    publishShare:(chatId, autoSend, batchId, slot)=>published.push({chatId, autoSend, batchId, slot})});
  const settle=()=>new Promise(res=>setImmediate(res));
  entry.stashShare({id:1}); requests.shift()(null); await settle();
  assert.equal(toasts.length,0); entry.contentLoaded=true; entry.showShareReadFailure(); entry.showShareReadFailure();
  assert.deepEqual(toasts,['app.string.share_failed']);
  entry.stashShare({id:2}); requests.shift()(null); await settle();
  assert.equal(toasts.length,2);
  entry.stashShare({id:3}); entry.stashShare({id:4});
  const [old,fresh]=requests.splice(0, 2); fresh('fresh'); old('old'); await settle();
  assert.deepEqual(pending.map(p=>p.payload),['fresh']);
  assert.equal(published.length, 1);
  assert.equal(published[0].chatId, 4);
  assert.equal(published[0].autoSend, true);
  assert.equal(toasts.length,2);

  // §02: account switched while parsing must block auto-send and drop recommended chatId
  entry.stashShare({id:42, slot:'slotA'});
  activeSlot = 'slotB';
  requests.shift()('afterSwitch');
  await settle();
  assert.equal(published.length, 2);
  assert.equal(published[1].chatId, 0);
  assert.equal(published[1].autoSend, false);

  // §02: unverified contact owner (legacy empty slot) must not auto-send
  entry.stashShare({id:99, slot:''});
  requests.shift()('unverifiedContact');
  await settle();
  assert.equal(published.length, 3);
  assert.equal(published[2].chatId, 0);
  assert.equal(published[2].autoSend, false);
});
