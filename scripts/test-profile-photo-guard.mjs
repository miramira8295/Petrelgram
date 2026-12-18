import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;

const guardSource = fs.readFileSync('entry/src/main/ets/util/profilePhotoGuard.ets', 'utf8')
  .replace(/\bexport /g, '');
const compiledProfilePath =
  'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/main/MyProfilePage.ts';
const profileAst = ts.createSourceFile(
  compiledProfilePath,
  fs.readFileSync(compiledProfilePath, 'utf8'),
  ts.ScriptTarget.Latest,
  true
);
const profileClass = profileAst.statements.find(
  (node) => ts.isClassDeclaration(node) && node.name?.text === 'MyProfilePage'
);
assert.ok(profileClass, 'compiled MyProfilePage class should exist');

const methodNames = [
  'isPhotoTicketActive',
  'photoFromCamera',
  'photoFromGallery',
  'onStickerPicked',
  'uploadPhotoScaled',
  'uploadPhoto'
];
const extractedMethods = methodNames.map((name) => {
  const member = profileClass.members.find(
    (node) => ts.isMethodDeclaration(node) && node.name?.getText(profileAst) === name
  );
  assert.ok(member, `MyProfilePage.${name} should exist`);
  return member.getText(profileAst);
}).join('\n');

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function flushMicrotasks() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

function createHarness() {
  const clientA = { name: 'A', calls: [] };
  const clientB = { name: 'B', calls: [] };
  let currentClient = clientA;
  const toasts = [];
  const cameraQueue = [];
  const galleryQueue = [];
  const downloadQueue = [];
  const upscaleQueue = [];
  const setPhotoQueue = [];

  for (const client of [clientA, clientB]) {
    client.send = (req) => {
      client.calls.push(req);
      if (req['@type'] === 'downloadFile') {
        const d = deferred();
        downloadQueue.push({ client, req, d });
        return d.promise;
      }
      if (req['@type'] === 'setProfilePhoto') {
        const d = deferred();
        setPhotoQueue.push({ client, req, d });
        return d.promise;
      }
      return Promise.resolve({});
    };
  }

  const ctx = vm.createContext({
    Promise,
    camera: { CameraPosition: { CAMERA_POSITION_FRONT: 1 } },
    cameraPicker: {
      PickerMediaType: { PHOTO: 1 },
      pick: () => {
        const d = deferred();
        cameraQueue.push(d);
        return d.promise;
      }
    },
    photoAccessHelper: {
      PhotoViewMIMETypes: { IMAGE_TYPE: 'image' },
      PhotoSelectOptions: class {},
      PhotoViewPicker: class {
        select() {
          const d = deferred();
          galleryQueue.push(d);
          return d.promise;
        }
      }
    },
    getTdClient: () => currentClient,
    showToast: (msg) => toasts.push(msg),
    $r: (key) => key,
    logE: () => {}
  });

  const code = ts.transpileModule(
    `${guardSource}\nglobalThis.ProfilePhotoTaskGuard = ProfilePhotoTaskGuard;\n` +
    `class ProfilePhotoProbe {\n${extractedMethods}\n}\nglobalThis.ProfilePhotoProbe = ProfilePhotoProbe;`,
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
  ).outputText;
  vm.runInContext(code, ctx);

  function mountPage(userId, client) {
    currentClient = client;
    const reloads = [];
    const page = Object.assign(new ctx.ProfilePhotoProbe(), {
      myId: userId,
      disposed: false,
      photoUploading: false,
      store: { reload: () => reloads.push(userId) },
      photoGuard: new ctx.ProfilePhotoTaskGuard(),
      stickerCtrl: { close() {} },
      getUIContext: () => ({ getHostContext: () => ({ cacheDir: '/tmp' }) }),
      copyUriToCache: (uri) => uri.replace('file://', ''),
      upscaleForAvatar: (path) => {
        const d = deferred();
        upscaleQueue.push({ path, d });
        return d.promise;
      },
      reloads
    });
    return page;
  }

  return {
    clientA,
    clientB,
    toasts,
    cameraQueue,
    galleryQueue,
    downloadQueue,
    upscaleQueue,
    setPhotoQueue,
    setActiveClient: (c) => { currentClient = c; },
    mountPage
  };
}

test('same-account sticker avatar upload completes normally on originating client', async () => {
  const h = createHarness();
  const page = h.mountPage(101, h.clientA);

  page.onStickerPicked({ format: 'webp', fileId: 77, thumbPath: '', thumbFileId: 0 });
  assert.equal(h.downloadQueue.length, 1);
  assert.equal(h.downloadQueue[0].client, h.clientA);
  h.downloadQueue[0].d.resolve({ local: { path: '/tmp/sticker.webp' } });
  await flushMicrotasks();

  assert.equal(h.upscaleQueue.length, 1);
  h.upscaleQueue[0].d.resolve('/tmp/sticker_640.jpg');
  await flushMicrotasks();

  assert.equal(h.setPhotoQueue.length, 1);
  assert.equal(h.setPhotoQueue[0].client, h.clientA);
  assert.equal(h.setPhotoQueue[0].req.photo.photo.path, '/tmp/sticker_640.jpg');
  h.setPhotoQueue[0].d.resolve({});
  await flushMicrotasks();

  assert.equal(page.photoUploading, false);
  assert.deepEqual(page.reloads, [101]);
  assert.equal(h.toasts.length, 1);
  assert.equal(h.toasts[0]?.type, 10003);
});

test('leaving MyProfilePage mid-upscale drops stale sticker upload', async () => {
  const h = createHarness();
  const page = h.mountPage(101, h.clientA);

  page.onStickerPicked({ format: 'tgs', fileId: 0, thumbPath: '/tmp/thumb.png', thumbFileId: 0 });
  await flushMicrotasks();
  assert.equal(h.upscaleQueue.length, 1);

  // User navigates away cleanly (aboutToDisappear behavior).
  page.disposed = true;
  page.photoGuard.invalidate();
  h.upscaleQueue[0].d.resolve('/tmp/thumb_640.jpg');
  await flushMicrotasks();

  assert.equal(h.setPhotoQueue.length, 0);
  assert.equal(h.clientA.calls.filter((c) => c['@type'] === 'setProfilePhoto').length, 0);
});

test('switching to account B drops account A sticker, camera, and gallery uploads', async () => {
  const h = createHarness();
  const pageA = h.mountPage(101, h.clientA);

  pageA.onStickerPicked({ format: 'webp', fileId: 88, thumbPath: '', thumbFileId: 0 });
  pageA.photoFromCamera();
  pageA.photoFromGallery();

  // Switch active client to B (even if pageA reference still settles later).
  h.setActiveClient(h.clientB);
  const pageB = h.mountPage(202, h.clientB);

  h.downloadQueue[0].d.resolve({ local: { path: '/tmp/a_sticker.webp' } });
  h.cameraQueue[0].resolve({ resultCode: 0, resultUri: 'file:///tmp/a_cam.jpg' });
  h.galleryQueue[0].resolve({ photoUris: ['file:///tmp/a_gal.jpg'] });
  await flushMicrotasks();

  assert.equal(h.upscaleQueue.length, 0);
  assert.equal(h.setPhotoQueue.length, 0);
  assert.equal(h.clientB.calls.length, 0);
  assert.equal(pageB.reloads.length, 0);
});

test('A -> B -> A round-trip drops stale ticket from the first A session', async () => {
  const h = createHarness();
  const pageA1 = h.mountPage(101, h.clientA);

  pageA1.onStickerPicked({ format: 'tgs', fileId: 0, thumbPath: '/tmp/first_a.png', thumbFileId: 0 });
  await flushMicrotasks();
  assert.equal(h.upscaleQueue.length, 1);

  // Leave A -> B -> return to A (fresh page/load sequence invalidates old ticket).
  pageA1.disposed = true;
  pageA1.photoGuard.invalidate();
  h.setActiveClient(h.clientB);
  h.setActiveClient(h.clientA);
  const pageA2 = h.mountPage(101, h.clientA);

  h.upscaleQueue[0].d.resolve('/tmp/first_a_640.jpg');
  await flushMicrotasks();

  assert.equal(h.setPhotoQueue.length, 0);
  assert.equal(pageA2.reloads.length, 0);
});

test('two consecutive avatar selections drop the superseded selection and apply only the latest', async () => {
  const h = createHarness();
  const page = h.mountPage(101, h.clientA);

  page.onStickerPicked({ format: 'tgs', fileId: 0, thumbPath: '/tmp/first.png', thumbFileId: 0 });
  page.onStickerPicked({ format: 'tgs', fileId: 0, thumbPath: '/tmp/second.png', thumbFileId: 0 });
  await flushMicrotasks();

  assert.equal(h.upscaleQueue.length, 2);
  // Second finishes first or after first: first must always be ignored.
  h.upscaleQueue[0].d.resolve('/tmp/first_640.jpg');
  await flushMicrotasks();
  assert.equal(h.setPhotoQueue.length, 0);

  h.upscaleQueue[1].d.resolve('/tmp/second_640.jpg');
  await flushMicrotasks();
  assert.equal(h.setPhotoQueue.length, 1);
  assert.equal(h.setPhotoQueue[0].req.photo.photo.path, '/tmp/second_640.jpg');
  h.setPhotoQueue[0].d.resolve({});
  await flushMicrotasks();

  assert.deepEqual(page.reloads, [101]);
  assert.equal(h.toasts.length, 1);
  assert.equal(h.toasts[0]?.type, 10003);
});
