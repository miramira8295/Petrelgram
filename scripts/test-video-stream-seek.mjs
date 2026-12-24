import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;

const mp4Code = ts.transpileModule(fs.readFileSync('entry/src/main/ets/util/mp4FastStart.ets', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
const sessionCode = ts.transpileModule(fs.readFileSync('entry/src/main/ets/services/VideoStreamSession.ets', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

const MB = 1024 * 1024;

function buildBox(type, payloadBytes) {
  const size = 8 + payloadBytes;
  const buf = new Uint8Array(size);
  buf[0] = (size >>> 24) & 0xff;
  buf[1] = (size >>> 16) & 0xff;
  buf[2] = (size >>> 8) & 0xff;
  buf[3] = size & 0xff;
  for (let i = 0; i < 4; i++) buf[4 + i] = type.charCodeAt(i);
  return buf;
}

function concatBytes(...chunks) {
  const total = chunks.reduce((acc, c) => acc + c.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.length;
  }
  return out;
}

function setup(mockFileBytes = null) {
  const requests = [];
  const logs = [];
  const forgot = [];
  const timers = new Map();
  let nextTimerId = 1;
  let nowMs = 1_000_000;
  let notifyFile = null;
  let notifyConn = null;

  const fakeFsApi = mockFileBytes ? {
    OpenMode: { READ_ONLY: 0 },
    openSync: () => ({ fd: 1 }),
    readSync: (_fd, buf, opts) => {
      const dst = new Uint8Array(buf);
      const start = opts?.offset ?? 0;
      const len = Math.min(opts?.length ?? dst.length, Math.max(0, mockFileBytes.length - start));
      dst.set(mockFileBytes.subarray(start, start + len), 0);
      return len;
    },
    closeSync: () => {}
  } : {};
  const fakeFs = { default: fakeFsApi, ...fakeFsApi };

  const mp4Ctx = vm.createContext({
    exports: {},
    require: name => {
      if (name.includes('file.fs')) return fakeFs;
      throw new Error('Unexpected mp4 dependency: ' + name);
    }
  });
  vm.runInContext(mp4Code, mp4Ctx);

  class FakeDate extends Date {
    static now() { return nowMs; }
  }

  const context = vm.createContext({
    exports: {},
    Date: FakeDate,
    require: name => {
      if (name.includes('/log')) return { logW(m) { logs.push(String(m)); }, logE(m) { logs.push(String(m)); } };
      if (name.includes('file.fs')) return fakeFs;
      if (name.includes('mp4FastStart')) return mp4Ctx.exports;
      if (name.includes('TransferCoordinator')) return { transferCoordinator: { downloadSpeed: { recordFileBytes() {}, forgetFile(id) { forgot.push(id); } } } };
      throw new Error('Unexpected dependency: ' + name);
    },
    setTimeout: (fn, ms) => {
      const id = nextTimerId++;
      timers.set(id, { fn, dueAt: nowMs + (ms ?? 0) });
      return id;
    },
    clearTimeout: id => {
      timers.delete(id);
    }
  });
  vm.runInContext(sessionCode, context);

  const client = {
    onUpdate(name, fn) {
      if (name === 'updateFile') {
        notifyFile = fn;
        return () => { notifyFile = null; };
      }
      if (name === 'updateConnectionState') {
        notifyConn = fn;
        return () => { notifyConn = null; };
      }
      return () => {};
    },
    send(req) {
      return new Promise((resolve, reject) => requests.push({ ...req, resolve, reject }));
    }
  };
  const session = new context.exports.VideoStreamSession(client, 7, 512 * MB);
  const file = (offset, length, active = true, completed = false) => ({
    id: 7,
    size: 512 * MB,
    local: {
      path: '/cache/video',
      download_offset: offset,
      downloaded_prefix_size: length,
      downloaded_size: length,
      is_downloading_active: active,
      is_downloading_completed: completed
    }
  });
  const advanceMs = delta => {
    nowMs += delta;
    for (const [id, entry] of [...timers.entries()]) {
      if (entry.dueAt <= nowMs) {
        timers.delete(id);
        entry.fn();
      }
    }
  };
  return {
    session,
    requests,
    logs,
    forgot,
    timers,
    file,
    advanceMs,
    update: (offset, length, active = true, completed = false) =>
      notifyFile?.({ file: file(offset, length, active, completed) }),
    emitRawFile: raw => notifyFile?.({ file: raw }),
    connection: type => notifyConn?.({ state: { '@type': type } })
  };
}

const flush = async () => { for (let i = 0; i < 6; i++) await Promise.resolve(); };

test('seek promotes an unbuffered target far ahead inside active window immediately', () => {
  const { session, requests } = setup();
  session.setReadAheadBytes(64 * MB);
  assert.equal(requests.length, 1);
  assert.equal(requests[0].synchronous, false);
  assert.equal(requests[0].limit, 64 * MB);
  session.noteReadHead(32 * MB, true);
  assert.equal(requests.length, 2);
  assert.equal(requests[1].offset, 32 * MB);
  assert.equal(requests[1].priority, 32);
  assert.equal(requests[1].synchronous, false);
  assert.ok(requests[1].limit >= 16 * MB);
});

test('repeated urgent reads near active frontier do not restart the download', () => {
  const { session, requests } = setup();
  session.start();
  session.noteReadHead(128 * MB, true);
  for (let i = 0; i < 1000; i++) session.noteReadHead(128 * MB + 700, true);
  assert.equal(requests.length, 2);
});

for (const failOld of [false, true]) {
  test(`A/B/A ignores late ${failOld ? 'failure' : 'success'} and preserves new A ownership`, async () => {
    const { session, requests, file } = setup();
    session.noteReadHead(32 * MB, true);
    const oldA = requests[0];
    session.noteReadHead(128 * MB, true);
    session.noteReadHead(32 * MB, true);
    assert.equal(requests.length, 3);
    if (failOld) oldA.reject({ message: 'old timeout' });
    else oldA.resolve(file(32 * MB, 0, false));
    await flush();
    session.noteReadHead(32 * MB, true);
    assert.equal(requests.length, 3);
    requests[2].resolve(file(32 * MB, 6 * MB, true));
    await flush();
    session.noteReadHead(128 * MB, true);
    assert.equal(requests.at(-1).offset, 128 * MB, 'old B cannot keep new B suppressed');
  });
}

test('continuous sliding window slides in-place as playback advances without draining', () => {
  const { session, requests, update } = setup();
  session.setReadAheadBytes(24 * MB);
  assert.equal(requests.length, 1);
  assert.equal(requests[0].offset, 0);
  assert.equal(requests[0].limit, 24 * MB);
  // First 8MB arrives and playback moves forward to 4MB -> desiredEnd (28MB) > activeEnd (24MB) by 4MB -> slides!
  update(0, 8 * MB, true);
  session.noteReadHead(4 * MB, false);
  assert.equal(requests.length, 2);
  assert.equal(requests[1].offset, 8 * MB);
  assert.equal(requests[1].limit, 20 * MB);
  assert.equal(requests[1].synchronous, false);
});

test('faststart MP4 skips tail fetch and becomes ready as soon as moov + padding land', async () => {
  const mp4 = concatBytes(buildBox('ftyp', 24), buildBox('moov', 32 * 1024), buildBox('mdat', 64 * 1024));
  const { session, requests, update } = setup(mp4);
  session.start();
  assert.equal(requests.length, 1);
  assert.equal(requests[0].offset, 0);
  const readyPromise = session.waitForReady(5000);
  update(0, 600 * 1024, true);
  assert.equal(await readyPromise, true, 'faststart MP4 should be ready with ~600KB without tail fetch');
  assert.equal(requests.length, 1, 'no tail downloadFile should be issued for faststart MP4');
});

test('non-faststart MP4 switches immediately to tail after first chunk then returns to head', () => {
  const mp4 = concatBytes(buildBox('ftyp', 24), buildBox('mdat', 128 * 1024));
  const { session, requests, update } = setup(mp4);
  session.start();
  assert.equal(requests.length, 1);
  assert.equal(requests[0].offset, 0);
  // Only 128KB downloaded (not 6MB!) -> immediately jumps to tail 511MB.
  update(0, 128 * 1024, true);
  assert.equal(requests.length, 2);
  assert.equal(requests[1].offset, 511 * MB);
  assert.equal(requests[1].limit, 1 * MB);
  // Tail arrives -> immediately resumes head continuous window.
  update(511 * MB, 1 * MB, true);
  assert.equal(requests.length, 3);
  assert.equal(requests[2].offset, 0);
  assert.ok(requests[2].limit >= 16 * MB);
});

test('retry timer from an obsolete playback window cannot displace seek download', async () => {
  const { session, requests, advanceMs, file } = setup();
  session.noteReadHead(32 * MB, true);
  requests[0].reject({ message: 'temporary error' });
  await flush();
  session.noteReadHead(128 * MB, true);
  const current = requests.at(-1);
  advanceMs(5000);
  current.resolve(file(128 * MB, 64 * MB, true));
  await flush();
  assert.equal(requests.at(-1), current);
});

test('close silences late updates and callbacks and issues no further requests', async () => {
  const { session, requests, advanceMs, file } = setup();
  let calls = 0;
  session.subscribeProgress(() => calls++);
  session.start();
  session.close();
  const before = calls;
  requests[0].resolve(file(0, 6 * MB, true));
  await flush();
  advanceMs(20000);
  assert.equal(requests.length, 1);
  assert.equal(calls, before);
});

test('cached seek retains real downloaded ranges and does not redownload them', () => {
  const { session, requests, update } = setup();
  update(128 * MB, 64 * MB, false);
  session.noteReadHead(128 * MB, true);
  assert.equal(requests.length, 0);
  assert.deepEqual(Array.from(session.bufferedRangesFlat()), [128 * MB, 192 * MB]);
});

test('a progress listener that seeks cannot have its new active request cleared by old completion', async () => {
  const { session, requests, file } = setup();
  let moved = false;
  session.subscribeProgress(buffered => {
    if (buffered > 0 && !moved) {
      moved = true;
      session.noteReadHead(128 * MB, true);
    }
  });
  session.start();
  requests[0].resolve(file(0, 6 * MB, false));
  await flush();
  assert.equal(requests.length, 2);
  assert.equal(requests[1].offset, 128 * MB);
});

test('inactive interruption schedules backoff retry and stall watchdog recovers wedged streams', async () => {
  const { session, requests, advanceMs, file } = setup();
  session.noteReadHead(64 * MB, true);
  assert.equal(requests.length, 1);
  requests[0].resolve(file(64 * MB, 0, false));
  await flush();
  advanceMs(350);
  assert.equal(requests.length, 2, 'interrupted 0-byte window must retry');
  assert.equal(requests[1].offset, 64 * MB);
  // Simulate active stream wedged with 0 byte progress for >12s -> watchdog kicks recovery!
  requests[1].resolve(file(64 * MB, 0, true));
  await flush();
  for (let i = 0; i < 10; i++) advanceMs(1500);
  assert.ok(requests.length >= 3, 'stall watchdog must re-issue download after 12s of 0-byte progress');
  assert.equal(requests.at(-1).offset, 64 * MB);
});

test('setReadAheadBytes returns effective sliding window floor and logs probe/ready/close telemetry', async () => {
  const faststartBytes = concatBytes(buildBox('ftyp', 24), buildBox('moov', 48 * 1024), buildBox('mdat', 128 * 1024));
  const { session, requests, logs, advanceMs, file, update } = setup(faststartBytes);
  session.start();
  assert.equal(session.setReadAheadBytes(6 * MB), 16 * MB, 'effective window must clamp up to 16MB floor');
  assert.equal(session.setReadAheadBytes(32 * MB), 32 * MB, 'larger read-ahead request must take effect');
  requests[0].resolve(file(0, 0, true));
  await flush();
  advanceMs(1200);
  update(0, 2 * MB, true);
  advanceMs(1200);
  update(0, 6 * MB, true);
  session.close();
  assert.ok(logs.some(l => l.includes('[VideoStream] probe') && l.includes('verdict=faststart')), 'must log faststart probe');
  assert.ok(logs.some(l => l.includes('[VideoStream] ready')), 'must log ready transition');
  assert.ok(logs.some(l => l.includes('[VideoStream] close') && l.includes('dl=6.00MB') && l.includes('win=32MB')),
    'must log session throughput and effective window on close');
});

test('64KB playback steps do not spam downloadFile and inactive pauses forget speed cursor', () => {
  const { session, requests, forgot, update } = setup();
  session.setReadAheadBytes(24 * MB);
  assert.equal(requests.length, 1);
  // Advance 100 steps of 64KB (6.4MB total) while buffer lands smoothly: must slide at most once after >=4MB extension.
  for (let i = 1; i <= 100; i++) {
    const pos = i * 64 * 1024;
    if (i % 16 === 0) {
      update(0, pos + 2 * MB, true);
    }
    session.noteReadHead(pos, false);
  }
  assert.ok(requests.length <= 3, `expected at most 3 downloadFile calls across 6.4MB playback, got ${requests.length}`);
  const beforeForget = forgot.length;
  update(0, 8 * MB, false);
  assert.ok(forgot.length > beforeForget && forgot.includes(7), 'inactive pause must forget speed cursor');
});

test('large moov_at_end MP4 fetches exact mdatEnd..EOF range and absorbs urgent moov seek', () => {
  const ftyp = buildBox('ftyp', 24);
  const mdatHeader = new Uint8Array(64);
  const targetMdatEnd = 506 * MB + 12345;
  const mdatSize = targetMdatEnd - ftyp.length;
  mdatHeader[0] = (mdatSize >>> 24) & 0xff;
  mdatHeader[1] = (mdatSize >>> 16) & 0xff;
  mdatHeader[2] = (mdatSize >>> 8) & 0xff;
  mdatHeader[3] = mdatSize & 0xff;
  mdatHeader[4] = 'm'.charCodeAt(0);
  mdatHeader[5] = 'd'.charCodeAt(0);
  mdatHeader[6] = 'a'.charCodeAt(0);
  mdatHeader[7] = 't'.charCodeAt(0);
  const mp4 = concatBytes(ftyp, mdatHeader);
  const { session, requests, update } = setup(mp4);
  session.start();
  assert.equal(requests.length, 1);
  // Probe after 64KB detects moov_at_end with exact mdatEnd -> fetches [506MB .. 512MB] (6MB), NOT 511MB..512MB.
  update(0, 64 * 1024, true);
  assert.equal(requests.length, 2);
  assert.equal(requests[1].offset, 506 * MB);
  assert.equal(requests[1].limit, 6 * MB);
  // Player seeks straight to moov at mdatEnd while tail fetch is active: must NOT cancel or re-issue downloadFile!
  session.noteReadHead(targetMdatEnd, true);
  assert.equal(requests.length, 2);
  // Full 6MB moov tail arrives -> resumes head streaming immediately.
  update(506 * MB, 6 * MB, true);
  assert.equal(requests.length, 3);
  assert.equal(requests[2].offset, 0);
  assert.ok(requests[2].limit >= 16 * MB);
});

test('non-contiguous downloaded_size with zero prefix never fabricates [0, downloaded) range', () => {
  const zeroSparseFile = new Uint8Array(256 * 1024);
  const { session, requests, emitRawFile } = setup(zeroSparseFile);
  session.start();
  assert.equal(requests.length, 1);
  // TDLib reports downloaded_size=2MB from scattered/tail chunks while offset 0 has downloaded_prefix_size=0.
  emitRawFile({
    id: 7,
    size: 512 * MB,
    local: {
      path: '/cache/video',
      download_offset: 0,
      downloaded_prefix_size: 0,
      downloaded_size: 2 * MB,
      is_downloading_active: true,
      is_downloading_completed: false
    }
  });
  assert.equal(session.bufferedRangesFlat().length, 0,
    'must not expose sparse zero hole [0, 2MB) to FFmpeg or MP4 probe');
  assert.equal(requests.length, 1, 'must not falsely probe zeroes as unknown and jump to tail');
});

test('StreamingVideoPlayer closes tdSource before player.release() and falls back to VideoRangeServer', () => {
  const playerSrc = fs.readFileSync('entry/src/main/ets/pages/chat/StreamingVideoPlayer.ets', 'utf8');
  const releaseIdx = playerSrc.indexOf('private release(): void');
  assert.ok(releaseIdx >= 0);
  const releaseBody = playerSrc.slice(releaseIdx, releaseIdx + 4000);
  const tdClosePos = releaseBody.indexOf('tdSource.close()');
  const enqueuePos = releaseBody.indexOf('enqueueNativeReleaseSync');
  assert.ok(tdClosePos > 0 && enqueuePos > 0 && tdClosePos < enqueuePos,
    'tdSource.close() must execute before player.release() clears ijkplayer_napi');
  assert.ok(playerSrc.includes('tdfile unavailable, falling back to VideoRangeServer'),
    'StreamingVideoPlayer must fall back to VideoRangeServer if tdStreamCreate returns 0');
});
