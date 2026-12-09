import { afterEach, describe, expect, it } from '@ohos/hypium';
import {
  ensureSenderStatusAsset, resetSenderStatusFetch, setSenderStatusClientProvider
} from '../main/ets/services/SenderStatusFetch';
import { resetSenderStatusChannel } from '../main/ets/util/senderStatusChannel';
import { transferCoordinator } from '../main/ets/services/TransferCoordinator';
import { CHAT_AVATAR_PRIORITY, MEDIA_PREFETCH_PRIORITY } from '../main/ets/util/downloadPriority';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';

class StatusFakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  requests(method: string): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === method);
  }

  replyCustomEmojis(ids: string[]): void {
    const req: TdObject = this.requests('getCustomEmojiStickers').pop()!;
    const stickers: TdObject[] = ids.map((id: string, idx: number): TdObject => {
      const thumbId: number = 5000 + idx;
      const animId: number = 6000 + idx;
      return {
        '@type': 'sticker',
        'full_type': { '@type': 'stickerFullTypeCustomEmoji', 'custom_emoji_id': id } as TdObject,
        'format': { '@type': 'stickerFormatTgs' } as TdObject,
        'emoji': '✨',
        'thumbnail': {
          '@type': 'thumbnail',
          'format': { '@type': 'thumbnailFormatWebp' } as TdObject,
          'file': {
            '@type': 'file', 'id': thumbId,
            'local': { 'is_downloading_completed': false, 'is_downloading_active': false, 'path': '' } as TdObject
          } as TdObject
        } as TdObject,
        'sticker': {
          '@type': 'file', 'id': animId,
          'local': { 'is_downloading_completed': false, 'is_downloading_active': false, 'path': '' } as TdObject
        } as TdObject
      };
    });
    const res: TdObject = { '@type': 'stickers', 'stickers': stickers, '@extra': req['@extra'] };
    this.onReceive(JSON.stringify(res));
  }

  completeDownload(fileId: number, path: string): void {
    for (const json of this.sent) {
      const req: TdObject = JSON.parse(json) as TdObject;
      if (req['@type'] === 'downloadFile' && req['file_id'] === fileId) {
        const res: TdObject = {
          '@type': 'file', 'id': fileId,
          'local': { 'is_downloading_completed': true, 'is_downloading_active': false, 'path': path } as TdObject,
          '@extra': req['@extra']
        };
        this.onReceive(JSON.stringify(res));
      }
    }
  }
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, ms); });
}

export default function senderStatusFetchTest() {
  describe('SenderStatusFetch', () => {
    afterEach(() => {
      resetSenderStatusFetch();
      resetSenderStatusChannel();
      setSenderStatusClientProvider(null);
      transferCoordinator.reset();
    });

    it('静态缩略图先于动画且限流 4 并发，视口忙碌时延后动画直到空闲', 0, async () => {
      transferCoordinator.reset();
      resetSenderStatusFetch();
      const bridge: StatusFakeBridge = new StatusFakeBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      setSenderStatusClientProvider((): TdClient => client);
      transferCoordinator.setViewportBusy('testChat', true);

      const ids: string[] = ['101', '102', '103', '104', '105'];
      for (const id of ids) {
        ensureSenderStatusAsset(id);
      }
      await delay(30);
      expect(bridge.requests('getCustomEmojiStickers').length).assertEqual(1);
      bridge.replyCustomEmojis(ids);
      await delay(0);

      // 5 static thumbs (priority 10) + 5 animations (priority 8):
      // Bounded cap=4 + viewportBusy=true means ONLY 4 static thumbs start; animations stay deferred.
      const dls: TdObject[] = bridge.requests('downloadFile');
      expect(dls.length).assertEqual(4);
      for (const req of dls) {
        expect(req['priority']).assertEqual(CHAT_AVATAR_PRIORITY);
        expect((req['file_id'] as number) >= 5000 && (req['file_id'] as number) < 6000).assertTrue();
      }

      // Complete all 5 static thumbs while viewport is still busy -> 5th static starts, still 0 animations
      for (let i: number = 0; i < 4; i++) {
        bridge.completeDownload(5000 + i, `/t${i}.webp`);
      }
      await delay(0);
      expect(bridge.requests('downloadFile').length).assertEqual(5);
      expect(bridge.requests('downloadFile')[4]['file_id']).assertEqual(5004);
      bridge.completeDownload(5004, '/t4.webp');
      await delay(0);
      expect(bridge.requests('downloadFile').length).assertEqual(5);

      // Viewport becomes idle -> deferred animations resume with MEDIA_PREFETCH_PRIORITY (up to cap 4)
      transferCoordinator.setViewportBusy('testChat', false);
      const afterIdle: TdObject[] = bridge.requests('downloadFile');
      expect(afterIdle.length).assertEqual(9);
      for (let i: number = 5; i < 9; i++) {
        expect(afterIdle[i]['priority']).assertEqual(MEDIA_PREFETCH_PRIORITY);
        expect((afterIdle[i]['file_id'] as number) >= 6000).assertTrue();
      }
    });
  });
}
