import { describe, expect, it } from '@ohos/hypium';
import { Mp4ProbeResult, probeMp4FastStart } from '../main/ets/util/mp4FastStart';

function makeBox(type: string, payloadLen: number): Uint8Array {
  const size: number = 8 + payloadLen;
  const out: Uint8Array = new Uint8Array(size);
  out[0] = (size >>> 24) & 0xff;
  out[1] = (size >>> 16) & 0xff;
  out[2] = (size >>> 8) & 0xff;
  out[3] = size & 0xff;
  out[4] = type.charCodeAt(0);
  out[5] = type.charCodeAt(1);
  out[6] = type.charCodeAt(2);
  out[7] = type.charCodeAt(3);
  return out;
}

function concat(parts: Uint8Array[]): Uint8Array {
  let len: number = 0;
  for (const p of parts) { len += p.length; }
  const res: Uint8Array = new Uint8Array(len);
  let off: number = 0;
  for (const p of parts) {
    res.set(p, off);
    off += p.length;
  }
  return res;
}

export default function mp4FastStartTest() {
  describe('mp4FastStart', () => {
    it('detects faststart MP4 when moov precedes mdat and returns exact moovEnd', 0, () => {
      const ftyp: Uint8Array = makeBox('ftyp', 16);
      const moov: Uint8Array = makeBox('moov', 4096);
      const mdat: Uint8Array = makeBox('mdat', 1024);
      const r: Mp4ProbeResult = probeMp4FastStart(concat([ftyp, moov, mdat]));
      expect(r.kind).assertEqual('faststart');
      expect(r.moovEnd).assertEqual(ftyp.length + moov.length);
    });

    it('detects moov_at_end when mdat precedes moov', 0, () => {
      const ftyp: Uint8Array = makeBox('ftyp', 20);
      const free: Uint8Array = makeBox('free', 8);
      const mdat: Uint8Array = makeBox('mdat', 2048);
      const r: Mp4ProbeResult = probeMp4FastStart(concat([ftyp, free, mdat]));
      expect(r.kind).assertEqual('moov_at_end');
      expect(r.moovEnd).assertEqual(0);
      expect(r.mdatEnd).assertEqual(ftyp.length + free.length + mdat.length);
    });

    it('detects 64-bit largesize mdat and returns exact mdatEnd', 0, () => {
      const ftyp: Uint8Array = makeBox('ftyp', 16);
      const largeMdatHeader: Uint8Array = new Uint8Array(32);
      largeMdatHeader[3] = 1; // size32 == 1 -> 64-bit largesize follows
      largeMdatHeader[4] = 'm'.charCodeAt(0);
      largeMdatHeader[5] = 'd'.charCodeAt(0);
      largeMdatHeader[6] = 'a'.charCodeAt(0);
      largeMdatHeader[7] = 't'.charCodeAt(0);
      const mdatSize: number = 830 * 1024 * 1024;
      largeMdatHeader[12] = (mdatSize >>> 24) & 0xff;
      largeMdatHeader[13] = (mdatSize >>> 16) & 0xff;
      largeMdatHeader[14] = (mdatSize >>> 8) & 0xff;
      largeMdatHeader[15] = mdatSize & 0xff;
      const r: Mp4ProbeResult = probeMp4FastStart(concat([ftyp, largeMdatHeader]));
      expect(r.kind).assertEqual('moov_at_end');
      expect(r.mdatEnd).assertEqual(ftyp.length + mdatSize);
    });

    it('returns unknown for non-MP4 containers like MKV/WebM', 0, () => {
      const mkv: Uint8Array = new Uint8Array([0x1a, 0x45, 0xdf, 0xa3, 0x9f, 0x42, 0x86, 0x81, 0x01, 0x42, 0xf7, 0x81]);
      const r: Mp4ProbeResult = probeMp4FastStart(mkv);
      expect(r.kind).assertEqual('unknown');
    });

    it('returns need_more when buffer stops before moov or mdat is reached', 0, () => {
      const ftyp: Uint8Array = makeBox('ftyp', 16);
      const bigFree: Uint8Array = new Uint8Array(16);
      bigFree[0] = 0; bigFree[1] = 0x01; bigFree[2] = 0x00; bigFree[3] = 0x00; // 64KB free box
      bigFree[4] = 'f'.charCodeAt(0); bigFree[5] = 'r'.charCodeAt(0);
      bigFree[6] = 'e'.charCodeAt(0); bigFree[7] = 'e'.charCodeAt(0);
      const r: Mp4ProbeResult = probeMp4FastStart(concat([ftyp, bigFree]));
      expect(r.kind).assertEqual('need_more');
    });

    it('handles 64-bit largesize boxes safely', 0, () => {
      const ftyp: Uint8Array = makeBox('ftyp', 16);
      const largeFree: Uint8Array = new Uint8Array(24);
      largeFree[3] = 1; // size32 == 1 -> 64-bit size follows
      largeFree[4] = 'f'.charCodeAt(0); largeFree[5] = 'r'.charCodeAt(0);
      largeFree[6] = 'e'.charCodeAt(0); largeFree[7] = 'e'.charCodeAt(0);
      largeFree[15] = 24; // 64-bit size = 24 bytes
      const moov: Uint8Array = makeBox('moov', 100);
      const r: Mp4ProbeResult = probeMp4FastStart(concat([ftyp, largeFree, moov]));
      expect(r.kind).assertEqual('faststart');
      expect(r.moovEnd).assertEqual(ftyp.length + largeFree.length + moov.length);
    });
  });
}
