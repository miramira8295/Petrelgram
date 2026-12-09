import { describe, expect, it } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';
import { UserStore } from '../main/ets/store/UserStore';
import { ChatStore } from '../main/ets/store/ChatStore';

class FolderFakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  loadChatsRequests(): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === 'loadChats');
  }

  replyLoadChatsOk(index: number): void {
    const req: TdObject = this.loadChatsRequests()[index];
    this.onReceive(JSON.stringify({ '@type': 'ok', '@extra': req['@extra'] } as TdObject));
  }

  replyLoadChatsExhausted(index: number): void {
    const req: TdObject = this.loadChatsRequests()[index];
    this.onReceive(JSON.stringify({ '@type': 'error', 'code': 404, 'message': 'Not Found', '@extra': req['@extra'] } as TdObject));
  }
}

export default function chatStoreFolderLoadTest() {
  describe('ChatStoreFolderLoad', () => {
    it('ensureFullyLoaded 使用 100 条大页、支持让路暂停并从断点续翻到底', 0, async () => {
      const bridge: FolderFakeBridge = new FolderFakeBridge();
      const client: TdClient = new TdClient(bridge);
      const users: UserStore = new UserStore(client);
      const store: ChatStore = new ChatStore(client, users);
      client.start();

      let yieldAfterPage: boolean = false;
      const firstRun: Promise<boolean> = store.ensureFullyLoaded('folder:7', (): boolean => yieldAfterPage);
      expect(bridge.loadChatsRequests().length).assertEqual(1);
      expect(bridge.loadChatsRequests()[0]['limit']).assertEqual(100);
      yieldAfterPage = true;
      bridge.replyLoadChatsOk(0);
      const firstDone: boolean = await firstRun;
      expect(firstDone).assertFalse();
      expect(bridge.loadChatsRequests().length).assertEqual(1);

      // Resume -> continues from second page with limit=100 and completes on 404
      yieldAfterPage = false;
      const secondRun: Promise<boolean> = store.ensureFullyLoaded('folder:7', (): boolean => yieldAfterPage);
      expect(bridge.loadChatsRequests().length).assertEqual(2);
      expect(bridge.loadChatsRequests()[1]['limit']).assertEqual(100);
      bridge.replyLoadChatsExhausted(1);
      const secondDone: boolean = await secondRun;
      expect(secondDone).assertTrue();
    });
  });
}
