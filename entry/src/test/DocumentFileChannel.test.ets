import { afterEach, describe, expect, it } from '@ohos/hypium';
import {
  cancelDocumentFile, requestDocumentFile, setDocumentClientProvider,
  setDocumentThumbConcurrencyProvider, watchDocumentFile
} from '../main/ets/util/documentFileChannel';
import { transferCoordinator } from '../main/ets/services/TransferCoordinator';
import { THUMBNAIL_PRIORITY, MEDIA_USER_PRIORITY, CHAT_AVATAR_PRIORITY } from '../main/ets/util/downloadPriority';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';

class DocFakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  requests(method: string): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === method);
  }

  ackDownload(fileId: number, active: boolean, path: string = ''): void {
    for (const json of this.sent) {
      const req: TdObject = JSON.parse(json) as TdObject;
      if (req['@type'] === 'downloadFile' && req['file_id'] === fileId) {
        const res: TdObject = {
          '@type': 'file', 'id': fileId, 'size': 100,
          'local': {
            'is_downloading_active': active,
            'is_downloading_completed': path !== '',
            'downloaded_size': path !== '' ? 100 : 0,
            'path': path
          } as TdObject,
          '@extra': req['@extra']
        };
        this.onReceive(JSON.stringify(res));
      }
    }
  }
}

function docFile(id: number): TdObject {
  return {
    '@type': 'file',
    'id': id,
    'size': 100,
    'local': { 'is_downloading_completed': false, 'is_downloading_active': false, 'downloaded_size': 0, 'path': '' } as TdObject
  };
}

function tick(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
}

export default function documentFileChannelTest() {
  describe('DocumentFileChannel', () => {
    afterEach(() => {
      setDocumentClientProvider(null);
      transferCoordinator.reset();
      setDocumentThumbConcurrencyProvider((): number => transferCoordinator.downloadSpeed.isSlowNetwork() ? 2 : 4);
    });

    it('自动缩略图限流 4 并发且离屏取消，手动用户下载直接直通不排队', 0, async () => {
      const bridge: DocFakeBridge = new DocFakeBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      setDocumentClientProvider((): TdClient => client);
      setDocumentThumbConcurrencyProvider((): number => 4);

      const unsubs: Array<() => void> = [];
      for (let id: number = 1; id <= 6; id++) {
        const f: TdObject = docFile(id);
        unsubs.push(watchDocumentFile(f, (): void => {}));
        requestDocumentFile(f, id <= 2 ? CHAT_AVATAR_PRIORITY : THUMBNAIL_PRIORITY);
      }
      // Only 4 dispatched immediately (4 active thumbs), items 5 & 6 stay queued.
      expect(bridge.requests('downloadFile').length).assertEqual(4);
      // Mark active ones as active downloads so slots remain occupied
      for (let id: number = 1; id <= 4; id++) {
        bridge.ackDownload(id, true);
      }
      await tick();

      // Manual user request (MEDIA_USER_PRIORITY = 24) bypasses queue immediately
      const manualFile: TdObject = docFile(99);
      unsubs.push(watchDocumentFile(manualFile, (): void => {}));
      requestDocumentFile(manualFile, MEDIA_USER_PRIORITY);
      expect(bridge.requests('downloadFile').length).assertEqual(5);
      expect(bridge.requests('downloadFile')[4]['file_id']).assertEqual(99);

      // Detaching watcher of active auto thumb #3 sends cancelDownloadFile and frees a slot for queued #6 (LIFO)
      unsubs[2]();
      expect(bridge.requests('cancelDownloadFile').length).assertEqual(1);
      expect(bridge.requests('cancelDownloadFile')[0]['file_id']).assertEqual(3);
      expect(bridge.requests('downloadFile').length).assertEqual(6);
      expect(bridge.requests('downloadFile')[5]['file_id']).assertEqual(6);

      for (const off of unsubs) { off(); }
      cancelDocumentFile(manualFile);
    });
  });
}
