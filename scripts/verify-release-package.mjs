// Verify that ApiCredentials.ets and built HarmonyOS packages (.hap / .app / .app.hap)
// contain valid MeoW push relay and crash-report configuration (never exposing secrets).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const EOCD_SIG = 0x06054b50;
const CD_SIG = 0x02014b50;
const LFH_SIG = 0x04034b50;
const MIN_TOKEN_LEN = 16;

/**
 * Strip `//` and block comments while preserving string literals untouched so URLs
 * such as `https://...` inside quotes are never truncated.
 */
export function stripCommentsPreservingStrings(source) {
  let out = '';
  let quote = '';
  let inLineComment = false;
  let inBlockComment = false;

  for (let i = 0; i < source.length; i++) {
    const ch = source[i];
    const next = i + 1 < source.length ? source[i + 1] : '';

    if (inLineComment) {
      if (ch === '\n' || ch === '\r') {
        inLineComment = false;
        out += ch;
      }
      continue;
    }

    if (inBlockComment) {
      if (ch === '*' && next === '/') {
        inBlockComment = false;
        i++;
      } else if (ch === '\n' || ch === '\r') {
        out += ch;
      }
      continue;
    }

    if (quote !== '') {
      out += ch;
      if (ch === '\\' && next !== '') {
        out += next;
        i++;
        continue;
      }
      if (ch === quote) {
        quote = '';
      }
      continue;
    }

    if (ch === "'" || ch === '"' || ch === '`') {
      quote = ch;
      out += ch;
      continue;
    }

    if (ch === '/' && next === '/') {
      inLineComment = true;
      i++;
      continue;
    }

    if (ch === '/' && next === '*') {
      inBlockComment = true;
      i++;
      continue;
    }

    out += ch;
  }

  return out;
}

function unescapeQuoted(quote, rawBody) {
  let out = '';
  for (let i = 0; i < rawBody.length; i++) {
    const ch = rawBody[i];
    if (ch === '\\' && i + 1 < rawBody.length) {
      const esc = rawBody[++i];
      if (esc === 'n') out += '\n';
      else if (esc === 'r') out += '\r';
      else if (esc === 't') out += '\t';
      else if (esc === '\\' || esc === quote) out += esc;
      else out += esc;
    } else {
      out += ch;
    }
  }
  return out;
}

function extractNumberConst(cleaned, name) {
  const re = new RegExp(`(?:^|[^\\w$])(?:export\\s+)?const\\s+${name}(?:\\s*:\\s*[^=;]+)?\\s*=\\s*([^;\\r\\n]+)`);
  const m = re.exec(cleaned);
  if (!m) {
    return NaN;
  }
  const rhs = m[1].trim().replace(/_/g, '');
  const val = Number(rhs);
  return Number.isFinite(val) ? val : NaN;
}

function extractStringOrAliasConst(cleaned, name, env = {}) {
  const re = new RegExp(`(?:^|[^\\w$])(?:export\\s+)?const\\s+${name}(?:\\s*:\\s*[^=;]+)?\\s*=\\s*([^;\\r\\n]+)`);
  const m = re.exec(cleaned);
  if (!m) {
    return '';
  }
  const rhs = m[1].trim();
  const strMatch = /^(['"`])([\s\S]*)\1$/.exec(rhs);
  if (strMatch) {
    return unescapeQuoted(strMatch[1], strMatch[2]);
  }
  if (/^[A-Za-z_$][\w$]*$/.test(rhs) && Object.prototype.hasOwnProperty.call(env, rhs)) {
    return env[rhs];
  }
  return '';
}

/**
 * Parse credential constants out of an `ApiCredentials.ets` source string.
 */
export function parseApiCredentialsSource(source) {
  const cleaned = stripCommentsPreservingStrings(source);
  const n = extractNumberConst(cleaned, '_n');
  const r = extractNumberConst(cleaned, '_r');
  const s = extractStringOrAliasConst(cleaned, '_s');
  const pushRelayBase = extractStringOrAliasConst(cleaned, 'pushRelayBase');
  const pushRelayToken = extractStringOrAliasConst(cleaned, 'pushRelayToken');
  const aliasEnv = { pushRelayBase, pushRelayToken };
  const crashReportBase = extractStringOrAliasConst(cleaned, 'crashReportBase', aliasEnv);
  const crashReportToken = extractStringOrAliasConst(cleaned, 'crashReportToken', aliasEnv);
  return { n, r, s, pushRelayBase, pushRelayToken, crashReportBase, crashReportToken };
}

function validateHttpsUrl(raw, fieldName, errors) {
  const trimmed = (raw || '').trim();
  if (trimmed === '') {
    errors.push(`${fieldName} is empty`);
    return '';
  }
  if (!trimmed.startsWith('https://')) {
    errors.push(`${fieldName} must start with https://`);
    return '';
  }
  try {
    const parsed = new URL(trimmed);
    const host = parsed.hostname.trim().toLowerCase();
    if (host === '' || host === 'example.com') {
      errors.push(`${fieldName} hostname is invalid (${host || 'empty'})`);
      return '';
    }
    return host;
  } catch (_err) {
    errors.push(`${fieldName} is not a valid URL`);
    return '';
  }
}

function validateSecretToken(raw, fieldName, errors) {
  const trimmed = (raw || '').trim();
  if (trimmed === '') {
    errors.push(`${fieldName} is empty`);
    return 0;
  }
  if (trimmed.length < MIN_TOKEN_LEN) {
    errors.push(`${fieldName} length (${trimmed.length}) is shorter than ${MIN_TOKEN_LEN}`);
  }
  if (trimmed.toLowerCase().includes('placeholder')) {
    errors.push(`${fieldName} still contains placeholder text`);
  }
  return trimmed.length;
}

/**
 * Validate parsed `ApiCredentials.ets` fields without exposing any raw secret values.
 */
export function validateApiCredentials(creds) {
  const errors = [];

  if (!Number.isFinite(creds.n) || creds.n === 0) {
    errors.push('_n is missing or zero');
  }
  if (!Number.isFinite(creds.r) || creds.r === 0) {
    errors.push('_r is missing or zero');
  }
  if (!creds.s || creds.s.trim() === '') {
    errors.push('_s is empty');
  }

  const relayHost = validateHttpsUrl(creds.pushRelayBase, 'pushRelayBase', errors);
  const relayTokenLen = validateSecretToken(creds.pushRelayToken, 'pushRelayToken', errors);
  const crashHost = validateHttpsUrl(creds.crashReportBase, 'crashReportBase', errors);
  const crashTokenLen = validateSecretToken(creds.crashReportToken, 'crashReportToken', errors);

  return {
    ok: errors.length === 0,
    errors,
    summary: {
      relayHost,
      relayTokenLen,
      crashHost,
      crashTokenLen,
    },
  };
}

/**
 * Read central-directory ZIP entries from a Buffer using pure Node APIs.
 */
export function readZipEntries(buffer) {
  if (!Buffer.isBuffer(buffer) || buffer.length < 22) {
    throw new Error('Invalid ZIP buffer: too small');
  }

  const minOffset = Math.max(0, buffer.length - 22 - 0xffff);
  let eocdOffset = -1;
  for (let i = buffer.length - 22; i >= minOffset; i--) {
    if (buffer.readUInt32LE(i) === EOCD_SIG) {
      const commentLen = buffer.readUInt16LE(i + 20);
      if (i + 22 + commentLen === buffer.length) {
        eocdOffset = i;
        break;
      }
    }
  }

  if (eocdOffset < 0) {
    throw new Error('Invalid ZIP buffer: EOCD record not found');
  }

  const totalEntries = buffer.readUInt16LE(eocdOffset + 10);
  const cdSize = buffer.readUInt32LE(eocdOffset + 12);
  const cdOffset = buffer.readUInt32LE(eocdOffset + 16);

  if (cdOffset + cdSize > eocdOffset) {
    throw new Error('Invalid ZIP buffer: central directory out of bounds');
  }

  const entries = [];
  let cursor = cdOffset;
  for (let idx = 0; idx < totalEntries; idx++) {
    if (cursor + 46 > cdOffset + cdSize || buffer.readUInt32LE(cursor) !== CD_SIG) {
      throw new Error(`Invalid ZIP central directory header at offset ${cursor}`);
    }
    const compressionMethod = buffer.readUInt16LE(cursor + 10);
    const compressedSize = buffer.readUInt32LE(cursor + 20);
    const uncompressedSize = buffer.readUInt32LE(cursor + 24);
    const nameLen = buffer.readUInt16LE(cursor + 28);
    const extraLen = buffer.readUInt16LE(cursor + 30);
    const commentLen = buffer.readUInt16LE(cursor + 32);
    const localHeaderOffset = buffer.readUInt32LE(cursor + 42);
    const name = buffer.toString('utf8', cursor + 46, cursor + 46 + nameLen);

    entries.push({
      name,
      compressionMethod,
      compressedSize,
      uncompressedSize,
      localHeaderOffset,
    });
    cursor += 46 + nameLen + extraLen + commentLen;
  }

  return entries;
}

/**
 * Extract an entry's uncompressed bytes from a ZIP buffer (supports stored=0 and deflate=8).
 */
export function extractZipEntry(buffer, entry) {
  const off = entry.localHeaderOffset;
  if (off + 30 > buffer.length || buffer.readUInt32LE(off) !== LFH_SIG) {
    throw new Error(`Invalid ZIP local file header for ${entry.name}`);
  }
  const nameLen = buffer.readUInt16LE(off + 26);
  const extraLen = buffer.readUInt16LE(off + 28);
  const dataStart = off + 30 + nameLen + extraLen;
  const dataEnd = dataStart + entry.compressedSize;
  if (dataEnd > buffer.length) {
    throw new Error(`Truncated ZIP entry data for ${entry.name}`);
  }
  const compressed = buffer.subarray(dataStart, dataEnd);
  if (entry.compressionMethod === 0) {
    return compressed;
  }
  if (entry.compressionMethod === 8) {
    return zlib.inflateRawSync(compressed);
  }
  throw new Error(`Unsupported ZIP compression method ${entry.compressionMethod} for ${entry.name}`);
}

function checkAbcModule(abcBuffer, expected, moduleLabel, errors) {
  if (!abcBuffer.includes(Buffer.from('meowRelayEnabled', 'utf8'))) {
    errors.push(`${moduleLabel}: missing meowRelayEnabled symbol`);
  }
  if (!abcBuffer.includes(Buffer.from(expected.pushRelayBase, 'utf8'))) {
    errors.push(`${moduleLabel}: missing compiled pushRelayBase`);
  }
  if (!abcBuffer.includes(Buffer.from(expected.pushRelayToken, 'utf8'))) {
    errors.push(`${moduleLabel}: missing compiled pushRelayToken`);
  }
  if (expected.crashReportBase && expected.crashReportBase !== expected.pushRelayBase) {
    if (!abcBuffer.includes(Buffer.from(expected.crashReportBase, 'utf8'))) {
      errors.push(`${moduleLabel}: missing compiled crashReportBase`);
    }
  }
  if (expected.crashReportToken && expected.crashReportToken !== expected.pushRelayToken) {
    if (!abcBuffer.includes(Buffer.from(expected.crashReportToken, 'utf8'))) {
      errors.push(`${moduleLabel}: missing compiled crashReportToken`);
    }
  }
}

/**
 * Inspect a built `.hap`, `.app`, or `.app.hap` buffer to ensure `ets/modules.abc`
 * contains the expected push relay and crash-report configuration.
 */
export function inspectPackageBuffer(buffer, expected, label = '<package>') {
  const errors = [];
  const checkedModules = [];

  let entries;
  try {
    entries = readZipEntries(buffer);
  } catch (err) {
    return {
      ok: false,
      errors: [`${label}: ${err instanceof Error ? err.message : String(err)}`],
      checkedModules,
    };
  }

  const directAbc = entries.find((e) => e.name === 'ets/modules.abc');
  if (directAbc) {
    const modLabel = `${label} -> ets/modules.abc`;
    try {
      const abcBuf = extractZipEntry(buffer, directAbc);
      checkedModules.push(modLabel);
      checkAbcModule(abcBuf, expected, modLabel, errors);
    } catch (err) {
      errors.push(`${modLabel}: ${err instanceof Error ? err.message : String(err)}`);
    }
    return { ok: errors.length === 0, errors, checkedModules };
  }

  const nestedHaps = entries.filter((e) => e.name.toLowerCase().endsWith('.hap'));
  for (const hapEntry of nestedHaps) {
    const hapLabel = `${label} -> ${hapEntry.name}`;
    try {
      const hapBuf = extractZipEntry(buffer, hapEntry);
      const innerEntries = readZipEntries(hapBuf);
      const innerAbc = innerEntries.find((e) => e.name === 'ets/modules.abc');
      if (!innerAbc) {
        continue;
      }
      const modLabel = `${hapLabel} -> ets/modules.abc`;
      const abcBuf = extractZipEntry(hapBuf, innerAbc);
      checkedModules.push(modLabel);
      checkAbcModule(abcBuf, expected, modLabel, errors);
    } catch (err) {
      errors.push(`${hapLabel}: ${err instanceof Error ? err.message : String(err)}`);
    }
  }

  if (checkedModules.length === 0 && errors.length === 0) {
    errors.push(`${label}: no ets/modules.abc found`);
  }

  return {
    ok: errors.length === 0,
    errors,
    checkedModules,
  };
}

function discoverBuiltPackages(rootDir) {
  const candidates = [];
  const dirs = [
    { dir: path.join(rootDir, 'build', 'outputs', 'default'), ext: '.app' },
    { dir: path.join(rootDir, 'entry', 'build', 'default', 'outputs', 'default'), ext: '.hap' },
  ];
  for (const item of dirs) {
    if (!fs.existsSync(item.dir)) {
      continue;
    }
    for (const name of fs.readdirSync(item.dir).sort()) {
      if (name.endsWith(item.ext)) {
        candidates.push(path.join(item.dir, name));
      }
    }
  }
  return candidates;
}

function parseCliArgs(argv) {
  let credsPath = '';
  let sourceOnly = false;
  const packages = [];

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--source-only') {
      sourceOnly = true;
    } else if (arg === '--creds') {
      if (i + 1 >= argv.length) {
        throw new Error('--creds requires a file path argument');
      }
      credsPath = argv[++i];
    } else if (arg.startsWith('--creds=')) {
      credsPath = arg.slice('--creds='.length);
    } else if (arg.startsWith('-')) {
      throw new Error(`Unknown option: ${arg}`);
    } else {
      packages.push(arg);
    }
  }

  return { credsPath, sourceOnly, packages };
}

function runCli() {
  const rootDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  let parsedArgs;
  try {
    parsedArgs = parseCliArgs(process.argv.slice(2));
  } catch (err) {
    console.error(`RELEASE RELAY CHECK: FAIL (${err instanceof Error ? err.message : String(err)})`);
    process.exit(1);
  }

  const credsFile = parsedArgs.credsPath
    ? path.resolve(process.cwd(), parsedArgs.credsPath)
    : path.join(rootDir, 'entry', 'src', 'main', 'ets', 'tdkit', 'ApiCredentials.ets');

  if (!fs.existsSync(credsFile)) {
    console.error(`RELEASE RELAY CHECK: FAIL (missing credentials file: ${credsFile})`);
    process.exit(1);
  }

  const source = fs.readFileSync(credsFile, 'utf8');
  const creds = parseApiCredentialsSource(source);
  const validation = validateApiCredentials(creds);
  if (!validation.ok) {
    console.error('RELEASE RELAY CHECK: FAIL (invalid ApiCredentials.ets)');
    for (const err of validation.errors) {
      console.error(`  - ${err}`);
    }
    process.exit(1);
  }

  if (parsedArgs.sourceOnly) {
    console.log(
      `RELEASE RELAY CHECK: PASS (source-only, relay=${validation.summary.relayHost}, ` +
      `tokenLen=${validation.summary.relayTokenLen}, crash=${validation.summary.crashHost}, ` +
      `crashTokenLen=${validation.summary.crashTokenLen})`
    );
    return;
  }

  const targets = parsedArgs.packages.length > 0
    ? parsedArgs.packages.map((p) => path.resolve(process.cwd(), p))
    : discoverBuiltPackages(rootDir);

  if (targets.length === 0) {
    console.error(
      'RELEASE RELAY CHECK: FAIL (no built .app/.hap packages found in build/outputs/default or ' +
      'entry/build/default/outputs/default; build first, pass explicit package path(s), or use --source-only)'
    );
    process.exit(1);
  }

  const allErrors = [];
  const verifiedModules = [];
  for (const pkgPath of targets) {
    if (!fs.existsSync(pkgPath)) {
      allErrors.push(`package not found: ${pkgPath}`);
      continue;
    }
    const label = path.relative(rootDir, pkgPath) || pkgPath;
    const result = inspectPackageBuffer(fs.readFileSync(pkgPath), creds, label);
    verifiedModules.push(...result.checkedModules);
    allErrors.push(...result.errors);
  }

  if (allErrors.length > 0) {
    console.error('RELEASE RELAY CHECK: FAIL');
    for (const err of allErrors) {
      console.error(`  - ${err}`);
    }
    process.exit(1);
  }

  console.log(
    `RELEASE RELAY CHECK: PASS (relay=${validation.summary.relayHost}, ` +
    `tokenLen=${validation.summary.relayTokenLen}, packages=${verifiedModules.join(', ')})`
  );
}

const isEntrypoint = (() => {
  if (!process.argv[1]) {
    return false;
  }
  try {
    return fs.realpathSync(fileURLToPath(import.meta.url)) === fs.realpathSync(process.argv[1]);
  } catch (_err) {
    return path.resolve(fileURLToPath(import.meta.url)) === path.resolve(process.argv[1]);
  }
})();

if (isEntrypoint) {
  runCli();
}
