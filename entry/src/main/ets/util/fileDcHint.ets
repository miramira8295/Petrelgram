import { TdObject } from '../tdkit/TdTypes';

// TDLib FileManager PERSISTENT_ID_VERSION (FileManager.h) 与每 DC 的最大数量。
const PERSISTENT_ID_VERSION: number = 4;
const MIN_DC_ID: number = 1;
const MAX_DC_ID: number = 5;
const FILE_DC_CACHE_CAP: number = 4096;

const BASE64_ALPHABET: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const BASE64_LUT: number[] = buildBase64Lut();

function buildBase64Lut(): number[] {
  const lut: number[] = new Array<number>(128).fill(-1);
  for (let i: number = 0; i < BASE64_ALPHABET.length; i++) {
    lut[BASE64_ALPHABET.charCodeAt(i)] = i;
  }
  lut['-'.charCodeAt(0)] = 62;
  lut['_'.charCodeAt(0)] = 63;
  return lut;
}

function decodeBase64Url(input: string): number[] | null {
  if (input.length === 0) {
    return null;
  }
  let end: number = input.length;
  while (end > 0 && input.charCodeAt(end - 1) === 61) { // '='
    end--;
  }
  if (end === 0 || (end % 4) === 1) {
    return null;
  }
  const out: number[] = [];
  let i: number = 0;
  while (i < end) {
    const c0: number = input.charCodeAt(i++);
    const c1: number = input.charCodeAt(i++);
    if (c0 >= 128 || c1 >= 128) { return null; }
    const v0: number = BASE64_LUT[c0];
    const v1: number = BASE64_LUT[c1];
    if (v0 < 0 || v1 < 0) { return null; }

    let v2: number = 0;
    let has2: boolean = false;
    if (i < end) {
      const c2: number = input.charCodeAt(i++);
      if (c2 >= 128) { return null; }
      v2 = BASE64_LUT[c2];
      if (v2 < 0) { return null; }
      has2 = true;
    }

    let v3: number = 0;
    let has3: boolean = false;
    if (i < end) {
      const c3: number = input.charCodeAt(i++);
      if (c3 >= 128) { return null; }
      v3 = BASE64_LUT[c3];
      if (v3 < 0) { return null; }
      has3 = true;
    }

    out.push(((v0 << 2) | (v1 >> 4)) & 0xff);
    if (has2) {
      out.push((((v1 & 0x0f) << 4) | (v2 >> 2)) & 0xff);
    }
    if (has3) {
      out.push((((v2 & 0x03) << 6) | v3) & 0xff);
    }
  }
  return out;
}

// 解析 TDLib FileNode::get_persistent_id (PERSISTENT_ID_VERSION = 4) 里的 dc_id。
// 格式：base64url(zero_encode(serialize(FullRemoteFileLocation)) + [subversion, version=4])，
// 还原后的前 8 字节为小端 [int32 key_type, int32 dc_id]。无法识别时安全回落为 0。
export function dcIdFromRemoteFileId(remoteId: string): number {
  const raw: number[] | null = decodeBase64Url(remoteId);
  if (raw === null || raw.length < 4 || raw[raw.length - 1] !== PERSISTENT_ID_VERSION) {
    return 0;
  }
  const bodyLen: number = raw.length - 2;
  const head: number[] = [];
  for (let i: number = 0; i < bodyLen && head.length < 8; i++) {
    const b: number = raw[i];
    if (b === 0 && i + 1 < bodyLen) {
      const count: number = raw[i + 1];
      for (let c: number = 0; c < count && head.length < 8; c++) {
        head.push(0);
      }
      i++;
      continue;
    }
    head.push(b);
  }
  if (head.length < 8) {
    return 0;
  }
  const dcId: number = (head[4] | (head[5] << 8) | (head[6] << 16) | (head[7] << 24)) >> 0;
  return dcId >= MIN_DC_ID && dcId <= MAX_DC_ID ? dcId : 0;
}

const fileDcCache: Map<number, number> = new Map<number, number>();

export function setFileDcHint(fileId: number, dcId: number): void {
  if (fileId <= 0 || dcId < MIN_DC_ID || dcId > MAX_DC_ID) {
    return;
  }
  fileDcCache.delete(fileId);
  fileDcCache.set(fileId, dcId);
  while (fileDcCache.size > FILE_DC_CACHE_CAP) {
    const oldest = fileDcCache.keys().next().value as number | undefined;
    if (oldest === undefined) {
      break;
    }
    fileDcCache.delete(oldest);
  }
}

export function recordFileDc(file: TdObject | undefined): number {
  if (file === undefined) {
    return 0;
  }
  const fileId: number = (file['id'] as number | undefined) ?? 0;
  if (fileId <= 0) {
    return 0;
  }
  const remote = file['remote'] as TdObject | undefined;
  const remoteId: string = remote !== undefined ? ((remote['id'] as string | undefined) ?? '') : '';
  if (remoteId !== '') {
    const decoded: number = dcIdFromRemoteFileId(remoteId);
    if (decoded > 0) {
      setFileDcHint(fileId, decoded);
      return decoded;
    }
  }
  return fileDcCache.get(fileId) ?? 0;
}

export function dcIdOfFile(fileId: number): number {
  if (fileId <= 0) {
    return 0;
  }
  return fileDcCache.get(fileId) ?? 0;
}

export function resetFileDcHints(): void {
  fileDcCache.clear();
}

// 弹性 Per-DC 挑选：优先取“所属 DC 尚未达到软上限（或 DC 未知=0）”的最高优队列项；
// 若队里所有项的 DC 都已满软上限（例如单群同 DC 场景），回落到队首索引 0 以打满全局并发。
export function pickNextFileForDc<T>(
  queue: T[],
  fileIdOf: (item: T) => number,
  activeDcCounts: Map<number, number>,
  maxPerDc: number
): number {
  if (queue.length === 0) {
    return -1;
  }
  if (maxPerDc <= 0) {
    return 0;
  }
  for (let i: number = 0; i < queue.length; i++) {
    const fileId: number = fileIdOf(queue[i]);
    const dcId: number = dcIdOfFile(fileId);
    if (dcId <= 0 || (activeDcCounts.get(dcId) ?? 0) < maxPerDc) {
      return i;
    }
  }
  return 0;
}
