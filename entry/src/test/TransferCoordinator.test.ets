import { describe, expect, it } from '@ohos/hypium';
import { TransferSpeedEstimator, transferCoordinator } from '../main/ets/services/TransferCoordinator';
import { PreliminaryUploadController } from '../main/ets/services/PreliminaryUploadService';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';

class FakeUploadBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  requests(type: string): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === type);
  }

  replyPreUpload(index: number, fileId: number): void {
    const req: TdObject = this.requests('preliminaryUploadFile')[index];
    const reply: TdObject = { '@type': 'file', 'id': fileId };
    reply['@extra'] = req['@extra'];
    this.onReceive(JSON.stringify(reply));
  }
}

function tick(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
}

export default function transferCoordinatorTest() {
  describe('TransferCoordinator & PreliminaryUpload', () => {
    it('speed estimator computes EWMA throughput and slow-network classification', 0, () => {
      const est: TransferSpeedEstimator = new TransferSpeedEstimator();
      est.recordFileBytes(1, 0, 1000);
      est.recordFileBytes(1, 200 * 1024, 1500); // 400 KB/s
      expect(est.bytesPerSecond(1600) > 350 * 1024).assertTrue();
      expect(est.isSlowNetwork(1600)).assertTrue();
      // Jump to high throughput -> no longer slow
      est.recordFileBytes(1, 4 * 1024 * 1024, 2000);
      est.recordFileBytes(1, 8 * 1024 * 1024, 2500);
      expect(est.isSlowNetwork(2600)).assertFalse();
      // Decays back to 0 when idle
      expect(est.bytesPerSecond(20000)).assertEqual(0);
    });

    it('playback preemption suspends registered consumers and resumes when all playbacks end', 0, () => {
      transferCoordinator.reset();
      const events: string[] = [];
      const unsub = transferCoordinator.registerPreemptable({
        suspendForPlayback: (id: number): void => { events.push(`suspend:${id}`); },
        resumeAfterPlayback: (): void => { events.push('resume'); }
      });
      transferCoordinator.beginPlayback(42);
      transferCoordinator.beginPlayback(43);
      expect(transferCoordinator.isPlaybackActive()).assertTrue();
      transferCoordinator.endPlayback(42);
      expect(transferCoordinator.isPlaybackActive()).assertTrue();
      transferCoordinator.endPlayback(43);
      expect(transferCoordinator.isPlaybackActive()).assertFalse();
      expect(events).assertDeepEquals(['suspend:42', 'suspend:43', 'resume']);
      unsub();
    });

    it('preliminary upload starts on pending media, skips cancel on consume, cancels on remove', 0, async () => {
      const bridge: FakeUploadBridge = new FakeUploadBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      const ctrl: PreliminaryUploadController = new PreliminaryUploadController();
      ctrl.startBatch(client, [
        { path: '/cache/a.mp4', isVideo: true },
        { path: '/cache/b.jpg', isVideo: false }
      ]);
      expect(bridge.requests('preliminaryUploadFile').length).assertEqual(2);
      expect((bridge.requests('preliminaryUploadFile')[0]['file_type'] as TdObject)['@type']).assertEqual('fileTypeVideo');
      expect((bridge.requests('preliminaryUploadFile')[1]['file_type'] as TdObject)['@type']).assertEqual('fileTypePhoto');
      bridge.replyPreUpload(0, 101);
      bridge.replyPreUpload(1, 102);
      await tick();

      // Remove b.jpg -> must cancelPreliminaryUploadFile(102)
      ctrl.cancel('/cache/b.jpg');
      expect(bridge.requests('cancelPreliminaryUploadFile').length).assertEqual(1);
      expect(bridge.requests('cancelPreliminaryUploadFile')[0]['file_id']).assertEqual(102);

      // Consume a.mp4 on send -> must NOT cancel 101
      ctrl.consume(['/cache/a.mp4']);
      ctrl.cancelAll();
      expect(bridge.requests('cancelPreliminaryUploadFile').length).assertEqual(1);
      expect(ctrl.trackedCount()).assertEqual(0);
    });

    it('preliminary upload cancelled before reply still cancels once file_id arrives', 0, async () => {
      const bridge: FakeUploadBridge = new FakeUploadBridge();
      const client: TdClient = new TdClient(bridge);
      client.start();
      const ctrl: PreliminaryUploadController = new PreliminaryUploadController();
      ctrl.startOne(client, { path: '/cache/early.mp4', isVideo: true });
      ctrl.cancel('/cache/early.mp4');
      expect(bridge.requests('cancelPreliminaryUploadFile').length).assertEqual(0);
      bridge.replyPreUpload(0, 205);
      await tick();
      expect(bridge.requests('cancelPreliminaryUploadFile').length).assertEqual(1);
      expect(bridge.requests('cancelPreliminaryUploadFile')[0]['file_id']).assertEqual(205);
    });

    it('viewport busy state tracks multiple owners, notifies on edge transitions, and resets cleanly', 0, () => {
      transferCoordinator.reset();
      const seen: boolean[] = [];
      const unsub = transferCoordinator.subscribeViewportBusy((busy: boolean): void => {
        seen.push(busy);
      });
      transferCoordinator.setViewportBusy('a', true);
      transferCoordinator.setViewportBusy('b', true);
      expect(transferCoordinator.isViewportBusy()).assertTrue();
      transferCoordinator.setViewportBusy('a', false);
      expect(transferCoordinator.isViewportBusy()).assertTrue();
      transferCoordinator.setViewportBusy('b', false);
      expect(transferCoordinator.isViewportBusy()).assertFalse();
      transferCoordinator.setViewportBusy('a', true);
      transferCoordinator.reset();
      expect(transferCoordinator.isViewportBusy()).assertFalse();
      expect(seen).assertDeepEquals([true, false, true, false]);
      unsub();
    });

    it('慢网判定采用 512/768 KB/s 迟滞带防抖动，切网立即清零旧样本并通知订阅者', 0, () => {
      transferCoordinator.reset();
      const slowEvents: boolean[] = [];
      const unsub = transferCoordinator.subscribeSlowNetwork((slow: boolean): void => {
        slowEvents.push(slow);
      });
      // 400 KB/s (< 512 KB/s) -> enters slow
      transferCoordinator.downloadSpeed.recordFileBytes(1, 0, 1000);
      transferCoordinator.downloadSpeed.recordFileBytes(1, 200 * 1024, 1500);
      expect(transferCoordinator.downloadSpeed.isSlowNetwork(1600)).assertTrue();
      // 600 KB/s (between 512 and 768 KB/s) -> EWMA ~500-600 KB/s stays slow inside hysteresis band
      transferCoordinator.downloadSpeed.recordFileBytes(2, 0, 2000);
      transferCoordinator.downloadSpeed.recordFileBytes(2, 600 * 1024, 3000);
      expect(transferCoordinator.downloadSpeed.isSlowNetwork(3100)).assertTrue();
      // 3 MB/s pushes EWMA >= 768 KB/s -> exits slow
      transferCoordinator.downloadSpeed.recordFileBytes(3, 0, 3500);
      transferCoordinator.downloadSpeed.recordFileBytes(3, 3 * 1024 * 1024, 4500);
      expect(transferCoordinator.downloadSpeed.isSlowNetwork(4600)).assertFalse();

      // 3 consecutive 50 KB/s samples pull EWMA < 512 KB/s -> re-enter slow; network switch clears speed immediately
      transferCoordinator.downloadSpeed.recordFileBytes(4, 0, 5000);
      transferCoordinator.downloadSpeed.recordFileBytes(4, 50 * 1024, 6000);
      transferCoordinator.downloadSpeed.recordFileBytes(4, 100 * 1024, 7000);
      transferCoordinator.downloadSpeed.recordFileBytes(4, 150 * 1024, 8000);
      expect(transferCoordinator.downloadSpeed.isSlowNetwork(8100)).assertTrue();
      transferCoordinator.onNetworkChanged('wifi');
      expect(transferCoordinator.networkType()).assertEqual('wifi');
      expect(transferCoordinator.downloadSpeed.bytesPerSecond(8200)).assertEqual(0);
      expect(transferCoordinator.downloadSpeed.isSlowNetwork(8200)).assertFalse();
      expect(slowEvents).assertDeepEquals([true, false, true, false]);
      unsub();
      transferCoordinator.reset();
    });

    it('全屏预览引用计数抢占底层预取与后台缓存，播放与预览叠加仅在全部退出后恢复', 0, () => {
      transferCoordinator.reset();
      const events: string[] = [];
      const unsubPreempt = transferCoordinator.registerPreemptable({
        suspendForPlayback: (activeFileId: number): void => { events.push(`suspend:${activeFileId}`); },
        resumeAfterPlayback: (): void => { events.push('resume'); }
      });
      const focusEvents: boolean[] = [];
      const unsubFocus = transferCoordinator.subscribeFullscreenFocus((active: boolean): void => {
        focusEvents.push(active);
      });

      // Fullscreen photo viewer opens (activeFileId = 0): suspends preemptables and marks focus active.
      transferCoordinator.beginFullscreenFocus('viewer-1', 0);
      expect(transferCoordinator.isFullscreenFocus()).assertTrue();
      expect(transferCoordinator.primaryFocusFileId()).assertEqual(0);
      expect(events).assertDeepEquals(['suspend:0']);
      expect(focusEvents).assertDeepEquals([true]);

      // User swipes to another photo (fileId = 88) -> updateFullscreenFocusFile propagates 88.
      transferCoordinator.updateFullscreenFocusFile('viewer-1', 88);
      expect(transferCoordinator.primaryFocusFileId()).assertEqual(88);
      expect(events.includes('suspend:88')).assertTrue();

      // Nested playback starts while viewer is still open -> ending playback alone must NOT resume yet.
      transferCoordinator.beginPlayback(99);
      expect(transferCoordinator.primaryFocusFileId()).assertEqual(99);
      transferCoordinator.endPlayback(99);
      expect(events.includes('resume')).assertFalse();

      // Closing viewer exits fullscreen focus and finally resumes preemptables.
      transferCoordinator.endFullscreenFocus('viewer-1');
      expect(transferCoordinator.isFullscreenFocus()).assertFalse();
      expect(focusEvents).assertDeepEquals([true, false]);
      expect(events[events.length - 1]).assertEqual('resume');

      unsubFocus();
      unsubPreempt();
      transferCoordinator.reset();
    });
  });
}
