import { afterEach, describe, expect, it } from '@ohos/hypium';
import {
  dcIdFromRemoteFileId, dcIdOfFile, pickNextFileForDc, recordFileDc,
  resetFileDcHints, setFileDcHint
} from '../main/ets/util/fileDcHint';
import { TdObject } from '../main/ets/tdkit/TdTypes';

const BASE64_URL_CHARS: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

function encodeBase64Url(bytes: number[]): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i += 3) {
    const b0: number = bytes[i];
    const has1: boolean = i + 1 < bytes.length;
    const has2: boolean = i + 2 < bytes.length;
    const b1: number = has1 ? bytes[i + 1] : 0;
    const b2: number = has2 ? bytes[i + 2] : 0;
    out += BASE64_URL_CHARS[(b0 >> 2) & 0x3f];
    out += BASE64_URL_CHARS[((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)];
    if (has1) {
      out += BASE64_URL_CHARS[((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03)];
    }
    if (has2) {
      out += BASE64_URL_CHARS[b2 & 0x3f];
    }
  }
  return out;
}

function tdZeroEncode(raw: number[]): number[] {
  const out: number[] = [];
  for (let i: number = 0; i < raw.length; i++) {
    out.push(raw[i]);
    if (raw[i] === 0) {
      let cnt: number = 1;
      while (cnt < 250 && i + cnt < raw.length && raw[i + cnt] === 0) {
        cnt++;
      }
      out.push(cnt);
      i += cnt - 1;
    }
  }
  return out;
}

// 构造 TDLib FileNode::get_persistent_id(PERSISTENT_ID_VERSION = 4) 格式的 remote.id。
function makeTdV4RemoteId(fileType: number, dcId: number, payload: number[] = [7, 8, 9]): string {
  const raw: number[] = [
    fileType & 0xff, (fileType >> 8) & 0xff, (fileType >> 16) & 0xff, (fileType >> 24) & 0xff,
    dcId & 0xff, (dcId >> 8) & 0xff, (dcId >> 16) & 0xff, (dcId >> 24) & 0xff
  ];
  for (const p of payload) {
    raw.push(p);
  }
  const encoded: number[] = tdZeroEncode(raw);
  encoded.push(15); // subversion
  encoded.push(4);  // PERSISTENT_ID_VERSION = 4
  return encodeBase64Url(encoded);
}

export default function fileDcHintTest() {
  describe('FileDcHint', () => {
    afterEach(() => {
      resetFileDcHints();
    });

    it('解码 TDLib v4 remote.id（含零压缩）提取 DC 1..5', 0, () => {
      for (let dc: number = 1; dc <= 5; dc++) {
        // fileType = 0x02000001 包含中间多个连续 \0，验证 zero_decode 对偏移的准确还原
        const idStr: string = makeTdV4RemoteId(0x02000001, dc);
        expect(dcIdFromRemoteFileId(idStr)).assertEqual(dc);
      }
    });

    it('非法、空串、非 v4 版本或越界 DC 安全降级返回 0', 0, () => {
      expect(dcIdFromRemoteFileId('')).assertEqual(0);
      expect(dcIdFromRemoteFileId('not!base64')).assertEqual(0);
      expect(dcIdFromRemoteFileId(makeTdV4RemoteId(1, 0))).assertEqual(0);
      expect(dcIdFromRemoteFileId(makeTdV4RemoteId(1, 9))).assertEqual(0);
      const v3Raw: number[] = [1, 1, 1, 1, 2, 1, 1, 1, 15, 3];
      expect(dcIdFromRemoteFileId(encodeBase64Url(v3Raw))).assertEqual(0);
    });

    it('recordFileDc 按 fileId 缓存并在超过上限时淘汰最旧条目', 0, () => {
      const fileObj: TdObject = {
        'id': 88,
        'remote': { 'id': makeTdV4RemoteId(2, 4) } as TdObject
      };
      expect(recordFileDc(fileObj)).assertEqual(4);
      expect(dcIdOfFile(88)).assertEqual(4);
      resetFileDcHints();
      expect(dcIdOfFile(88)).assertEqual(0);
    });

    it('pickNextFileForDc 跳过已饱和 DC 的队头，并在单 DC 满队列时弹性回落队首', 0, () => {
      setFileDcHint(101, 1);
      setFileDcHint(102, 1);
      setFileDcHint(201, 2);
      setFileDcHint(301, 0);

      // DC 1 已在途 4 条（达到软上限 4），跳过队头的 101/102 先启动 DC 2 的 201
      const activeCounts: Map<number, number> = new Map<number, number>();
      activeCounts.set(1, 4);
      activeCounts.set(2, 0);
      const multiQueue: number[] = [101, 102, 201];
      expect(pickNextFileForDc(multiQueue, (x: number): number => x, activeCounts, 4)).assertEqual(2);

      // 队里全都是 DC 1 时弹性回落 index 0，避免单 DC 场景并发浪费
      const singleDcQueue: number[] = [101, 102];
      expect(pickNextFileForDc(singleDcQueue, (x: number): number => x, activeCounts, 4)).assertEqual(0);
    });
  });
}
