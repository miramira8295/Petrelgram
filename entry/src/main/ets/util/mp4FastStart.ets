import fileIo from '@ohos.file.fs';

// Lightweight ISO BMFF (MP4/MOV) top-level box scanner used by streaming
// playback and video prefetching to decide whether the `moov` atom is already
// at the front of the file (`faststart`) or placed after `mdat` at the tail.
//
// Most Telegram-transcoded MP4s are faststart (`ftyp` -> `moov` -> `mdat`),
// so skipping the unconditional 1 MiB tail fetch cuts time-to-first-frame
// dramatically while still fetching the tail immediately for non-faststart
// MP4s and non-MP4 containers (MKV/AVI/MOV with trailing metadata).
export type Mp4LayoutKind = 'faststart' | 'moov_at_end' | 'need_more' | 'unknown';

export interface Mp4ProbeResult {
  kind: Mp4LayoutKind;
  moovEnd: number;
  mdatEnd: number;
}

const MAX_SCAN_BOXES: number = 32;
const MAX_PROBE_READ_BYTES: number = 256 * 1024;
const TWO_POW_32: number = 4294967296;

function readUint32BE(bytes: Uint8Array, offset: number): number {
  return (((bytes[offset] << 24) >>> 0) +
    ((bytes[offset + 1] << 16) >>> 0) +
    ((bytes[offset + 2] << 8) >>> 0) +
    (bytes[offset + 3] >>> 0));
}

function readFourCC(bytes: Uint8Array, offset: number): string {
  return String.fromCharCode(
    bytes[offset],
    bytes[offset + 1],
    bytes[offset + 2],
    bytes[offset + 3]
  );
}

function isIsoBmffRootType(fourcc: string): boolean {
  return fourcc === 'ftyp' || fourcc === 'styp';
}

export function probeMp4FastStart(bytes: Uint8Array): Mp4ProbeResult {
  if (bytes.length < 12) {
    return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
  }
  const firstType: string = readFourCC(bytes, 4);
  if (!isIsoBmffRootType(firstType)) {
    return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
  }

  let pos: number = 0;
  for (let i: number = 0; i < MAX_SCAN_BOXES; i++) {
    if (pos + 8 > bytes.length) {
      return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
    }
    const size32: number = readUint32BE(bytes, pos);
    const boxType: string = readFourCC(bytes, pos + 4);
    let boxSize: number = size32;
    if (size32 === 1) {
      if (pos + 16 > bytes.length) {
        return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
      }
      const hi: number = readUint32BE(bytes, pos + 8);
      const lo: number = readUint32BE(bytes, pos + 12);
      boxSize = hi * TWO_POW_32 + lo;
      if (boxSize < 16 || !Number.isSafeInteger(boxSize)) {
        return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
      }
    } else if (size32 === 0) {
      if (boxType === 'mdat') {
        return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
      }
      return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
    } else if (size32 < 8) {
      return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
    }

    if (boxType === 'moov') {
      return { kind: 'faststart', moovEnd: pos + boxSize, mdatEnd: 0 };
    }
    if (boxType === 'mdat') {
      // `mdat` appeared before `moov`, so metadata sits after the media payload.
      const endPos: number = pos + boxSize;
      const mdatEnd: number = endPos > pos && Number.isSafeInteger(endPos) ? endPos : 0;
      return { kind: 'moov_at_end', moovEnd: 0, mdatEnd: mdatEnd };
    }

    const nextPos: number = pos + boxSize;
    if (nextPos <= pos || !Number.isSafeInteger(nextPos)) {
      return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
    }
    pos = nextPos;
    if (pos >= bytes.length) {
      return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
    }
  }
  return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
}

export function probeMp4FastStartFromFile(path: string, availableBytes: number): Mp4ProbeResult {
  if (path === '' || availableBytes < 12) {
    return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
  }
  const toRead: number = Math.min(availableBytes, MAX_PROBE_READ_BYTES);
  let fd: number = -1;
  try {
    if (typeof fileIo.openSync !== 'function' || typeof fileIo.readSync !== 'function') {
      return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
    }
    fd = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY).fd;
    const buf: ArrayBuffer = new ArrayBuffer(toRead);
    const readLen: number = fileIo.readSync(fd, buf, { offset: 0, length: toRead });
    if (readLen < 12) {
      return { kind: 'need_more', moovEnd: 0, mdatEnd: 0 };
    }
    return probeMp4FastStart(new Uint8Array(buf, 0, readLen));
  } catch (_e) {
    return { kind: 'unknown', moovEnd: 0, mdatEnd: 0 };
  } finally {
    if (fd >= 0) {
      try {
        fileIo.closeSync(fd);
      } catch (_closeErr) {
      }
    }
  }
}
