import { describe, expect, it } from '@ohos/hypium';
import { BoundedDownloadEntry, BoundedDownloadQueue } from '../main/ets/util/boundedDownloadQueue';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';

class QueueFakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  requests(method: string): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === method);
  }

  completeDownload(fileId: number, path: string): void {
    for (const json of this.sent) {
      const req: TdObject = JSON.parse(json) as TdObject;
      if (req['@type'] === 'downloadFile' && req['file_id'] === fileId) {
        const res: TdObject = {
          '@type': 'file',
          'id': fileId,
          'local': { 'is_downloading_completed': true, 'is_downloading_active': false, 'path': path } as TdObject,
          '@extra': req['@extra']
        };
        this.onReceive(JSON.stringify(res));
      }
    }
  }
}

function tick(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
}

export default function boundedDownloadQueueTest() {
  describe('BoundedDownloadQueue', () => {
    it('按并发上限流控并按距离重排剩余队列', 0, async () => {
      const bridge: QueueFakeBridge = new QueueFakeBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      let limit: number = 2;
      const done: number[] = [];
      const queue: BoundedDownloadQueue = new BoundedDownloadQueue({
        client: (): TdClient => client,
        maxActive: (): number => limit
      });
      queue.enqueue({ fileId: 1, priority: 2, tag: 'g', distance: 5, onSuccess: (): void => { done.push(1); } });
      queue.enqueue({ fileId: 2, priority: 2, tag: 'g', distance: 6, onSuccess: (): void => { done.push(2); } });
      queue.enqueue({ fileId: 3, priority: 2, tag: 'g', distance: 10, onSuccess: (): void => { done.push(3); } });
      queue.enqueue({ fileId: 4, priority: 2, tag: 'g', distance: 1, onSuccess: (): void => { done.push(4); } });

      // 1 and 2 dispatched synchronously up to cap=2; 3 and 4 remain queued
      expect(bridge.requests('downloadFile').length).assertEqual(2);
      expect(queue.activeCount()).assertEqual(2);
      expect(queue.pendingCount()).assertEqual(2);

      // Re-prioritize with shorter distance on 4 -> 4 must start next when 1 finishes
      queue.reprioritize((e: BoundedDownloadEntry): number => e.fileId === 4 ? 0 : 20);
      bridge.completeDownload(1, '/1.jpg');
      await tick();
      expect(bridge.requests('downloadFile').length).assertEqual(3);
      expect(bridge.requests('downloadFile')[2]['file_id']).assertEqual(4);
      expect(done).assertDeepEquals([1]);

      // Dynamic cap shrink (2 -> 1) holds 3 until both 2 and 4 finish
      limit = 1;
      bridge.completeDownload(2, '/2.jpg');
      await tick();
      expect(bridge.requests('downloadFile').length).assertEqual(3);
      bridge.completeDownload(4, '/4.jpg');
      await tick();
      expect(bridge.requests('downloadFile').length).assertEqual(4);
      queue.clear(false);
    });

    it('cancelByTag 取消对应在途请求、触发 onCancel 并补位其余标签任务', 0, async () => {
      const bridge: QueueFakeBridge = new QueueFakeBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      const cancelled: number[] = [];
      const queue: BoundedDownloadQueue = new BoundedDownloadQueue({
        client: (): TdClient => client,
        maxActive: (): number => 1
      });
      queue.enqueue({
        fileId: 10,
        priority: 2,
        tag: 'old',
        onCancel: (): void => { cancelled.push(10); }
      });
      queue.enqueue({
        fileId: 11,
        priority: 2,
        tag: 'old',
        onCancel: (): void => { cancelled.push(11); }
      });
      queue.enqueue({
        fileId: 12,
        priority: 2,
        tag: 'keep'
      });

      expect(bridge.requests('downloadFile').length).assertEqual(1);
      expect(bridge.requests('downloadFile')[0]['file_id']).assertEqual(10);

      queue.cancelByTag('old');
      expect(cancelled).assertDeepEquals([10, 11]);
      expect(bridge.requests('cancelDownloadFile').length).assertEqual(1);
      expect(bridge.requests('cancelDownloadFile')[0]['file_id']).assertEqual(10);
      expect(bridge.requests('downloadFile').length).assertEqual(2);
      expect(bridge.requests('downloadFile')[1]['file_id']).assertEqual(12);
      queue.clear(false);
    });
  });
}
