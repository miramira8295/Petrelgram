import assert from 'node:assert/strict';
import fs from 'node:fs';
import zlib from 'node:zlib';
import {
  extractZipEntry,
  inspectPackageBuffer,
  parseApiCredentialsSource,
  readZipEntries,
  stripCommentsPreservingStrings,
  validateApiCredentials,
} from './verify-release-package.mjs';

function buildZip(entries) {
  const localParts = [];
  const cdParts = [];
  let offset = 0;

  for (const entry of entries) {
    const nameBuf = Buffer.from(entry.name, 'utf8');
    const rawData = Buffer.isBuffer(entry.data) ? entry.data : Buffer.from(entry.data, 'utf8');
    const method = entry.compress ? 8 : 0;
    const compData = entry.compress ? zlib.deflateRawSync(rawData) : rawData;

    const lfh = Buffer.alloc(30);
    lfh.writeUInt32LE(0x04034b50, 0);
    lfh.writeUInt16LE(20, 4);
    lfh.writeUInt16LE(0, 6);
    lfh.writeUInt16LE(method, 8);
    lfh.writeUInt16LE(0, 10);
    lfh.writeUInt16LE(0, 12);
    lfh.writeUInt32LE(0, 14); // CRC not verified by readZipEntries/extractZipEntry
    lfh.writeUInt32LE(compData.length, 18);
    lfh.writeUInt32LE(rawData.length, 22);
    lfh.writeUInt16LE(nameBuf.length, 26);
    lfh.writeUInt16LE(0, 28);

    localParts.push(lfh, nameBuf, compData);

    const cdh = Buffer.alloc(46);
    cdh.writeUInt32LE(0x02014b50, 0);
    cdh.writeUInt16LE(20, 4);
    cdh.writeUInt16LE(20, 6);
    cdh.writeUInt16LE(0, 8);
    cdh.writeUInt16LE(method, 10);
    cdh.writeUInt16LE(0, 12);
    cdh.writeUInt16LE(0, 14);
    cdh.writeUInt32LE(0, 16);
    cdh.writeUInt32LE(compData.length, 20);
    cdh.writeUInt32LE(rawData.length, 24);
    cdh.writeUInt16LE(nameBuf.length, 28);
    cdh.writeUInt16LE(0, 30);
    cdh.writeUInt16LE(0, 32);
    cdh.writeUInt16LE(0, 34);
    cdh.writeUInt16LE(0, 36);
    cdh.writeUInt32LE(0, 38);
    cdh.writeUInt32LE(offset, 42);

    cdParts.push(cdh, nameBuf);
    offset += lfh.length + nameBuf.length + compData.length;
  }

  const cdBuf = Buffer.concat(cdParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, cdBuf, eocd]);
}

// 1. Template credentials parse and fail with expected missing fields.
const templateSource = fs.readFileSync('entry/src/main/ets/tdkit/ApiCredentials.template.ets', 'utf8');
const templateParsed = parseApiCredentialsSource(templateSource);
const templateResult = validateApiCredentials(templateParsed);
assert.equal(templateResult.ok, false);
assert.ok(templateResult.errors.some((e) => e.includes('_n')));
assert.ok(templateResult.errors.some((e) => e.includes('_r')));
assert.ok(templateResult.errors.some((e) => e.includes('_s')));
assert.ok(templateResult.errors.some((e) => e.includes('pushRelayBase')));
assert.ok(templateResult.errors.some((e) => e.includes('pushRelayToken')));
assert.ok(templateResult.errors.some((e) => e.includes('crashReportBase')));
assert.ok(templateResult.errors.some((e) => e.includes('crashReportToken')));

// 2. Valid synthetic ApiCredentials.ets preserves `https://` inside quotes and resolves aliases.
const fakeSecret = 'synthetic-secret-token-value-123456';
const validSource = `
// Leading comment // still ignored
const _n: number = 123456; /* block comment */
const _r: number = 654321;
const _s: string = 'abcd1234efgh5678';
/* export const pushRelayBase: string = ''; */
export const pushRelayBase: string = 'https://relay.test.invalid'; // trailing comment
export const pushRelayToken: string = '${fakeSecret}';
export const crashReportBase: string = pushRelayBase;
export const crashReportToken: string = pushRelayToken;
`;
assert.ok(stripCommentsPreservingStrings(validSource).includes("'https://relay.test.invalid'"));
const validCreds = parseApiCredentialsSource(validSource);
assert.equal(validCreds.n, 123456);
assert.equal(validCreds.r, 654321);
assert.equal(validCreds.s, 'abcd1234efgh5678');
assert.equal(validCreds.pushRelayBase, 'https://relay.test.invalid');
assert.equal(validCreds.pushRelayToken, fakeSecret);
assert.equal(validCreds.crashReportBase, 'https://relay.test.invalid');
assert.equal(validCreds.crashReportToken, fakeSecret);

const validCheck = validateApiCredentials(validCreds);
assert.equal(validCheck.ok, true);
assert.deepEqual(validCheck.errors, []);
assert.equal(validCheck.summary.relayHost, 'relay.test.invalid');
assert.equal(validCheck.summary.relayTokenLen, fakeSecret.length);
assert.equal(validCheck.summary.crashHost, 'relay.test.invalid');
assert.equal(validCheck.summary.crashTokenLen, fakeSecret.length);
assert.equal(JSON.stringify(validCheck).includes(fakeSecret), false, 'raw token must never appear in summary');
assert.equal(JSON.stringify(validCheck).includes('abcd1234efgh5678'), false, '_s must never appear in summary');

// 3. Invalid relay / token variants all fail validation without leaking raw secrets.
const badVariants = [
  validSource.replace('https://relay.test.invalid', ''),
  validSource.replace('https://relay.test.invalid', 'http://relay.test.invalid'),
  validSource.replace(fakeSecret, ''),
  validSource.replace(fakeSecret, 'short-token'),
  validSource.replace(fakeSecret, 'MY_PLACEHOLDER_TOKEN_12345'),
];
for (const badSource of badVariants) {
  const res = validateApiCredentials(parseApiCredentialsSource(badSource));
  assert.equal(res.ok, false);
  assert.ok(res.errors.length > 0);
  assert.equal(JSON.stringify(res).includes('MY_PLACEHOLDER_TOKEN_12345'), false);
}

// 4. Synthetic standalone .hap (both stored=0 and deflated=8) pass/fail checks.
const abcPresent = Buffer.from(
  `header\0meowRelayEnabled\0${validCreds.pushRelayBase}\0${validCreds.pushRelayToken}\0footer`,
  'utf8'
);
const abcMissingRelay = Buffer.from(
  'header\0meowRelayEnabled\0\0\0footer',
  'utf8'
);

for (const compress of [false, true]) {
  const goodHap = buildZip([
    { name: 'module.json', data: '{}', compress: false },
    { name: 'ets/modules.abc', data: abcPresent, compress },
  ]);
  const entries = readZipEntries(goodHap);
  assert.equal(entries.length, 2);
  assert.deepEqual(extractZipEntry(goodHap, entries[1]), abcPresent);

  const okRes = inspectPackageBuffer(goodHap, validCreds, 'synthetic.hap');
  assert.equal(okRes.ok, true);
  assert.deepEqual(okRes.checkedModules, ['synthetic.hap -> ets/modules.abc']);

  const badHap = buildZip([
    { name: 'ets/modules.abc', data: abcMissingRelay, compress },
  ]);
  const badRes = inspectPackageBuffer(badHap, validCreds, 'broken.hap');
  assert.equal(badRes.ok, false);
  assert.ok(badRes.errors.some((e) => e.includes('pushRelayBase')));
  assert.ok(badRes.errors.some((e) => e.includes('pushRelayToken')));
}

// 5. Synthetic nested .app.hap (outer ZIP containing entry-default.hap -> deflated ets/modules.abc).
const innerGoodHap = buildZip([{ name: 'ets/modules.abc', data: abcPresent, compress: true }]);
const outerGoodApp = buildZip([{ name: 'entry-default.hap', data: innerGoodHap, compress: false }]);
const outerGoodRes = inspectPackageBuffer(outerGoodApp, validCreds, 'synthetic.app.hap');
assert.equal(outerGoodRes.ok, true);
assert.deepEqual(outerGoodRes.checkedModules, ['synthetic.app.hap -> entry-default.hap -> ets/modules.abc']);

const innerBadHap = buildZip([{ name: 'ets/modules.abc', data: abcMissingRelay, compress: true }]);
const outerBadApp = buildZip([{ name: 'entry-default.hap', data: innerBadHap, compress: false }]);
const outerBadRes = inspectPackageBuffer(outerBadApp, validCreds, 'broken.app.hap');
assert.equal(outerBadRes.ok, false);
assert.ok(outerBadRes.errors.some((e) => e.includes('broken.app.hap -> entry-default.hap -> ets/modules.abc')));

console.log('test-verify-release-package: PASS');
