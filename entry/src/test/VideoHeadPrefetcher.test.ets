import { describe, it, expect, beforeEach, afterEach } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';
import { VideoHeadPrefetcher, VideoPrefetchHost, VideoRef } from '../main/ets/services/VideoHeadPrefetcher';
import {
  MAX_CONCURRENT_VIDEO_PREFETCH, VIDEO_PREFETCH_BOOTSTRAP_BYTES, VIDEO_PREFETCH_HEAD_BYTES
} from '../main/ets/util/videoPrefetchPolicy';
import { THUMBNAIL_PRIORITY, VIDEO_HEAD_PREFETCH_PRIORITY } from '../main/ets/util/downloadPriority';
import { transferCoordinator } from '../main/ets/services/TransferCoordinator';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }

  requests(type: string): TdObject[] {
    return this.sent
      .map((j: string): TdObject => JSON.parse(j) as TdObject)
      .filter((r: TdObject): boolean => r['@type'] === type);
  }

  // 给最近一条 type 请求回一个成功应答（按 @extra 配对）。
  replyLast(type: string): void {
    const all: TdObject[] = this.requests(type);
    const last: TdObject = all[all.length - 1];
    const reply: TdObject = { '@type': 'file' };
    reply['@extra'] = last['@extra'];
    this.onReceive(JSON.stringify(reply));
  }

  replyFile(fileId: number, failed: boolean = false): void {
    const all: TdObject[] = this.requests('downloadFile').filter((r: TdObject): boolean => r['file_id'] === fileId);
    const reply: TdObject = { '@type': failed ? 'error' : 'file' };
    if (failed) { reply['code'] = 500; reply['message'] = 'test download failure'; }
    reply['@extra'] = all[all.length - 1]['@extra'];
    this.onReceive(JSON.stringify(reply));
  }
}

class FakeHost implements VideoPrefetchHost {
  bridge: FakeBridge;
  tdClient: TdClient;
  videos: Map<number, VideoRef> = new Map();
  claimed: Set<number> = new Set();
  networkValue: string = 'wifi';
  saving: boolean = false;
  networkListener: ((network: string) => void) | null = null;
  centerYValue: number | undefined = undefined;
  viewportCenterY?: () => number;

  // 字段初始化器里不能引用 this（ArkTS 报成"不支持结构类型"），照 ChatStore.test
  // 的样板在构造函数里装配。
  constructor() {
    this.bridge = new FakeBridge();
    this.tdClient = new TdClient(this.bridge);
    this.tdClient.start();
  }

  client: () => TdClient = (): TdClient => this.tdClient;
  videoAt: (messageId: number, albumIndex: number) => VideoRef | null =
    (messageId: number, _albumIndex: number): VideoRef | null => this.videos.get(messageId) ?? null;
  fileClaimed: (fileId: number) => boolean = (fileId: number): boolean => this.claimed.has(fileId);
  network: () => string = (): string => this.networkValue;
  powerSaving: () => boolean = (): boolean => this.saving;
  subscribeNetwork: (listener: (network: string) => void) => () => void =
    (listener: (network: string) => void): (() => void) => {
      this.networkListener = listener;
      return (): void => { this.networkListener = null; };
    };

  changeNetwork(network: string): void {
    this.networkValue = network;
    this.networkListener?.(network);
  }

  // 默认 200MB：要明显大于头块（20MB），才走"头 + 尾"两块的路径。
  video(messageId: number, fileId: number, size: number = 200 * 1024 * 1024, local: boolean = false): void {
    this.videos.set(messageId, { fileId: fileId, fileSize: size, local: local });
  }
}

// 单测里驻留取 0：同步起下载，断言不用等计时器。驻留本身单独有一条用例。
const createdPrefetchers: VideoHeadPrefetcher[] = [];
function prefetcherOn(host: FakeHost, dwellMs: number = 0): VideoHeadPrefetcher {
  const p: VideoHeadPrefetcher = new VideoHeadPrefetcher();
  createdPrefetchers.push(p);
  p.bind(host, dwellMs);
  return p;
}

function tick(ms: number = 0): Promise<void> {
  return new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), ms));
}

const MB: number = 1024 * 1024;

export default function videoHeadPrefetcherTest() {
  describe('VideoHeadPrefetcher', () => {
    beforeEach(() => {
      transferCoordinator.reset();
    });
    afterEach(() => {
      while (createdPrefetchers.length > 0) {
        createdPrefetchers.pop()!.dispose();
      }
      transferCoordinator.reset();
    });

    it('completed head and tail immediately free a slot for the next visible video', 0, async () => {
      const h = new FakeHost(); const p = prefetcherOn(h);
      for (let id = 1; id <= 4; id++) { h.video(id, id + 10); p.reportMedia(id, -1, 1); }
      // Stage 1 bootstrap lands -> issues tail
      h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(4); // 三个 bootstrap + 第一个 tail
      expect(p.activeCount()).assertEqual(3);
      // Stage 2 tail lands -> issues extend (2MB..20MB)
      h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(5);
      expect(p.activeCount()).assertEqual(3);
      // Stage 3 extend lands -> frees slot for 4th video
      h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile')[5]['file_id']).assertEqual(14);
      expect(p.activeCount()).assertEqual(3);
      p.dispose();
    });
    it('completed small video is not requested again on network events or resume', 0, async () => {
      const h = new FakeHost(); h.video(1, 11, MB); const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); h.bridge.replyFile(11); await tick();
      expect(p.activeCount()).assertEqual(0);
      h.changeNetwork('mobile'); p.suspend(); p.resume();
      p.setEnabled(false); p.setEnabled(true); p.reportMedia(1, -1, 1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      p.dispose();
    });
    it('completed shared file is remembered until its last visible holder leaves', 0, async () => {
      const h = new FakeHost(); h.video(1, 11, MB); h.video(2, 11, MB);
      const p = prefetcherOn(h); p.reportMedia(1, -1, 1); p.reportMedia(2, -1, 1);
      h.bridge.replyFile(11); await tick(); p.dropMedia(1, -1); h.changeNetwork('mobile');
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      p.dropMedia(2, -1); p.reportMedia(1, -1, 1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(2);
      p.dispose();
    });
    it('failed download frees its slot and lets queued work start', 0, async () => {
      const h = new FakeHost(); const p = prefetcherOn(h);
      for (let id = 1; id <= 4; id++) { h.video(id, id + 10); p.reportMedia(id, -1, 1); }
      h.bridge.replyFile(11, true); await tick();
      expect(h.bridge.requests('downloadFile')[3]['file_id']).assertEqual(14);
      expect(h.bridge.requests('cancelDownloadFile')[0]['file_id']).assertEqual(11);
      expect(p.activeCount()).assertEqual(3);
      p.dispose();
    });
    it('stale failed request cannot release a newer prefetch chain', 0, async () => {
      const h = new FakeHost(); h.video(1, 11); const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); p.suspend(); h.bridge.replyFile(11, true); p.resume(); await tick();
      expect(p.activeCount()).assertEqual(1);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      p.dispose();
    });
    it('failed visible download retries on network recovery without cancelling playback', 0, async () => {
      const h = new FakeHost(); h.video(1, 11); const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); h.claimed.add(11); h.bridge.replyFile(11, true); await tick();
      expect(p.activeCount()).assertEqual(0);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      h.changeNetwork('mobile'); expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      h.claimed.delete(11); h.changeNetwork('wifi');
      expect(h.bridge.requests('downloadFile').length).assertEqual(2);
      p.dispose();
    });
    it('late completed tail cannot release the slot of a resumed chain', 0, async () => {
      const h = new FakeHost(); h.video(1, 11); const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); h.bridge.replyFile(11); await tick();
      p.suspend(); h.bridge.replyFile(11); p.resume(); await tick();
      expect(p.activeCount()).assertEqual(1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(3);
      p.dispose();
    });
    it('tail request is skipped if playback claims the file while the head loads', 0, async () => {
      const h = new FakeHost(); h.video(1, 11); const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); h.claimed.add(11); h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      expect(p.activeCount()).assertEqual(0);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      p.dispose();
    });
    it('queued video claimed by playback is skipped when a slot opens', 0, async () => {
      const h = new FakeHost(); const p = prefetcherOn(h);
      for (let id = 1; id <= 5; id++) { h.video(id, id + 10, MB); p.reportMedia(id, -1, 1); }
      h.claimed.add(14); h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile')[3]['file_id']).assertEqual(15);
      expect(p.activeCount()).assertEqual(3);
      p.dispose();
    });
    it('network recovery retries a stationary visible video without another ratio report', 0, () => {
      const h = new FakeHost(); h.video(1, 11); h.networkValue = 'other'; const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      h.changeNetwork('wifi'); h.changeNetwork('mobile');
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      p.dispose();
    });
    it('queued video rechecks network and starts after connectivity recovers', 0, async () => {
      const h = new FakeHost(); const p = prefetcherOn(h);
      for (let id = 1; id <= 4; id++) { h.video(id, id + 10, MB); p.reportMedia(id, -1, 1); }
      h.changeNetwork('none'); h.bridge.replyFile(11); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(3);
      h.changeNetwork('wifi');
      expect(h.bridge.requests('downloadFile')[3]['file_id']).assertEqual(14);
      p.dispose();
    });
    it('network notification respects the remaining dwell time', 0, async () => {
      const h = new FakeHost(); h.video(1, 11); const p = prefetcherOn(h, 30);
      p.reportMedia(1, -1, 1); h.changeNetwork('mobile');
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      await tick(50); expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      p.dispose();
    });
    it('network recovery obeys disabled suspended gone and disposed lifecycle', 0, () => {
      const h = new FakeHost(); h.video(1, 11); h.networkValue = 'none'; const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); p.suspend(); h.changeNetwork('wifi');
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.setEnabled(false); p.resume(); h.changeNetwork('mobile');
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.dropMedia(1, -1); p.setEnabled(true); h.changeNetwork('wifi');
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.dispose(); expect(h.networkListener === null).assertTrue();
      h.changeNetwork('mobile'); p.reportMedia(1, -1, 1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
    });
    it('network retry tracks the freshly selected quality file for cancellation', 0, () => {
      const h = new FakeHost(); h.video(1, 11); h.networkValue = 'none'; const p = prefetcherOn(h);
      p.reportMedia(1, -1, 1); h.video(1, 12); h.changeNetwork('wifi');
      expect(h.bridge.requests('downloadFile')[0]['file_id']).assertEqual(12);
      p.dropMedia(1, -1);
      expect(h.bridge.requests('cancelDownloadFile')[0]['file_id']).assertEqual(12);
      expect(p.activeCount()).assertEqual(0); p.dispose();
    });
    it('disabled preload sends no request for visible videos', 0, () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h); p.setEnabled(false);
      p.reportMedia(1, -1, 1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.dispose();
    });
    it('reenabling preload resumes visible videos', 0, () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h); p.setEnabled(false);
      p.reportMedia(1, -1, 1); p.setEnabled(true);
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      p.dispose();
    });
    it('disabling cancels owned downloads and rejects late tail chaining', 0, async () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h); p.reportMedia(1, -1, 1);
      p.setEnabled(false);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(1);
      h.bridge.replyLast('downloadFile'); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      expect(p.activeCount()).assertEqual(0);
      p.dispose();
    });
    it('disabling retains user claimed downloads', 0, () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h); p.reportMedia(1, -1, 1);
      h.claimed.add(11); p.setEnabled(false);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      p.dispose();
    });
    it('disabling also cancels prefetch retained while page suspended', 0, () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h); p.reportMedia(1, -1, 1); p.suspend();
      p.setEnabled(false); p.setEnabled(true);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      p.resume();
      expect(h.bridge.requests('downloadFile').length).assertEqual(2);
      p.dispose();
    });
    it('disabling clears dwell and queued prefetch requests', 0, async () => {
      const h = new FakeHost(); h.video(1, 11);
      const p = prefetcherOn(h, 20); p.reportMedia(1, -1, 1); p.setEnabled(false);
      await tick(30);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.dispose();
      const q = prefetcherOn(h);
      for (let id = 1; id <= 5; id++) { h.video(id, id + 10); q.reportMedia(id, -1, 1); }
      q.setEnabled(false); q.dropMedia(1, -1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(MAX_CONCURRENT_VIDEO_PREFETCH);
      q.dispose();
    });
    it('bind receives persisted disabled setting and dispose removes listener', 0, () => {
      const h = new FakeHost(); h.video(1, 11);
      let detached = false;
      const host: VideoPrefetchHost = {
        client: h.client, videoAt: h.videoAt, fileClaimed: h.fileClaimed,
        network: h.network, powerSaving: h.powerSaving,
        subscribeEnabled: (listener: (enabled: boolean) => void): (() => void) => {
          listener(false);
          return (): void => { detached = true; };
        }
      };
      const p = new VideoHeadPrefetcher(); p.bind(host, 0); p.reportMedia(1, -1, 1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      p.dispose(); expect(detached).assertTrue();
    });
    // 视频气泡一出现，先要 2MB 起播头块，落地后拉 1MB 尾块，再扩充到 20MB。
    it('visible_video_requests_head_first_then_tail_after_it_lands', 0, async () => {
      const h = new FakeHost();
      h.video(100, 7, 200 * MB);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);

      let dl: TdObject[] = h.bridge.requests('downloadFile');
      expect(dl.length).assertEqual(1);
      expect(dl[0]['file_id']).assertEqual(7);
      expect(dl[0]['offset']).assertEqual(0);
      expect(dl[0]['limit']).assertEqual(VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      // 低于可见缩略图 16，高于静默预取 8
      expect(dl[0]['priority']).assertEqual(VIDEO_HEAD_PREFETCH_PRIORITY);
      expect(VIDEO_HEAD_PREFETCH_PRIORITY < THUMBNAIL_PRIORITY).assertTrue();
      expect(dl[0]['synchronous']).assertEqual(true);

      h.bridge.replyLast('downloadFile');
      await tick();
      dl = h.bridge.requests('downloadFile');
      expect(dl.length).assertEqual(2);
      expect(dl[1]['offset']).assertEqual(199 * MB);
      expect(dl[1]['limit']).assertEqual(1 * MB);

      h.bridge.replyLast('downloadFile');
      await tick();
      dl = h.bridge.requests('downloadFile');
      expect(dl.length).assertEqual(3);
      expect(dl[2]['offset']).assertEqual(VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      expect(dl[2]['limit']).assertEqual(VIDEO_PREFETCH_HEAD_BYTES - VIDEO_PREFETCH_BOOTSTRAP_BYTES);
    });

    it('suspendForPlayback cancels other videos while keeping the playing file intact', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      h.video(101, 8);
      h.video(102, 9);
      const p = prefetcherOn(h);
      p.reportMedia(100, -1, 0.6);
      p.reportMedia(101, -1, 0.6);
      p.reportMedia(102, -1, 0.6);
      p.suspendForPlayback(7);
      const cancelledIds: number[] = h.bridge.requests('cancelDownloadFile')
        .map((r: TdObject): number => r['file_id'] as number);
      expect(cancelledIds.indexOf(7)).assertEqual(-1);
      expect(cancelledIds.indexOf(8) >= 0).assertTrue();
      expect(cancelledIds.indexOf(9) >= 0).assertTrue();
      expect(p.activeCount()).assertEqual(0);
      p.resumeFromPlayback();
      expect(p.activeCount()).assertEqual(3);
      p.dispose();
    });

    // 头块还没回来就划走了：取消，且头块之后回来也不再发尾块。
    it('leaving_before_the_head_lands_pauses_and_skips_the_tail', 0, async () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.dropMedia(100, -1);

      const cancels: TdObject[] = h.bridge.requests('cancelDownloadFile');
      expect(cancels.length).assertEqual(1);
      expect(cancels[0]['file_id']).assertEqual(7);
      expect(cancels[0]['only_if_pending']).assertEqual(false);
      expect(p.activeCount()).assertEqual(0);

      h.bridge.replyLast('downloadFile');
      await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
    });

    // 同一格反复上报 ratio（滚动时每帧都可能来）只发一次。
    it('repeated_ratio_reports_send_once', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.2);
      p.reportMedia(100, -1, 0.5);
      p.reportMedia(100, -1, 1.0);

      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
    });

    // ratio 归零等同划走。
    it('zero_ratio_counts_as_gone', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.reportMedia(100, -1, 0);

      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(1);
    });

    // **被认领的文件既不发也不取消。** 发了会把播放器的整份下载夹成 20MB；
    // 取消了会把用户正在看的东西掐断。
    it('claimed_files_are_neither_requested_nor_cancelled', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      h.claimed.add(7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.dropMedia(100, -1);

      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
    });

    // 预取期间被播放器认领（用户点了播放）：划走时也不能取消。
    it('a_file_claimed_after_prefetch_started_is_not_cancelled_on_leave', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      h.claimed.add(7);
      p.dropMedia(100, -1);

      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
    });

    it('local_files_are_skipped', 0, () => {
      const h = new FakeHost();
      h.video(100, 7, 200 * MB, true);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);

      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
    });

    it('non_video_rows_are_ignored', 0, () => {
      const h = new FakeHost();
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.dropMedia(100, -1);

      expect(h.bridge.sent.length).assertEqual(0);
    });

    it('roaming_does_not_prefetch', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      h.networkValue = 'roaming';
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);

      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
    });

    // 相册：每一格是不同的消息 / 不同的文件，各自预取；超过并发上限的排队，
    // 前面的划走后补位。
    it('album_videos_queue_past_the_concurrency_cap', 0, () => {
      const h = new FakeHost();
      const total: number = MAX_CONCURRENT_VIDEO_PREFETCH + 1;
      for (let i = 0; i < total; i++) {
        h.video(100 + i, 7 + i);
      }
      const p = prefetcherOn(h);

      for (let i = 0; i < total; i++) {
        p.reportMedia(100 + i, i, 0.6);
      }
      expect(p.activeCount()).assertEqual(MAX_CONCURRENT_VIDEO_PREFETCH);
      // 每个文件先只发头块，所以请求数 = 并发数
      expect(h.bridge.requests('downloadFile').length).assertEqual(MAX_CONCURRENT_VIDEO_PREFETCH);

      // 第一个划走 → 排队的那个补上来
      p.dropMedia(100, 0);
      expect(p.activeCount()).assertEqual(MAX_CONCURRENT_VIDEO_PREFETCH);
      const ids: number[] = h.bridge.requests('downloadFile').map((r: TdObject): number => r['file_id'] as number);
      expect(ids.indexOf(7 + total - 1) >= 0).assertTrue();
    });

    // 页面隐藏 / 查看器打开：**不取消**在途预取（查看器自己的流下载不经过归属集合，
    // 取消会把用户刚点开的那条掐断），只是不再开新的；回来按可见表重发。
    it('suspend_does_not_cancel_and_resume_restarts_visible_ones', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      h.video(101, 8);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.reportMedia(101, -1, 0.6);
      p.suspend();
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);
      expect(p.activeCount()).assertEqual(0);

      p.resume();
      expect(p.activeCount()).assertEqual(2);
      expect(h.bridge.requests('downloadFile').length).assertEqual(2 + 2);
    });

    // suspend 之后旧的头块应答回来了：那条链已换代，不发尾块。
    it('a_head_landing_after_suspend_does_not_issue_a_tail', 0, async () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.suspend();
      h.bridge.replyLast('downloadFile');
      await tick();

      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
    });

    // 页面销毁：没被认领的在途预取取消掉，且之后的上报一律忽略。
    it('dispose_cancels_and_ignores_later_reports', 0, () => {
      const h = new FakeHost();
      h.video(100, 7);
      const p = prefetcherOn(h);

      p.reportMedia(100, -1, 0.6);
      p.dispose();
      const before: number = h.bridge.sent.length;
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(1);

      p.reportMedia(100, -1, 0.6);
      expect(h.bridge.sent.length).assertEqual(before);
    });

    // 驻留：快速滑过的气泡不开下载；停够了才开。
    it('dwell_skips_bubbles_that_leave_quickly', 0, async () => {
      const h = new FakeHost();
      h.video(100, 7);
      h.video(101, 8);
      const p = prefetcherOn(h, 30);

      p.reportMedia(100, -1, 0.6);
      p.dropMedia(100, -1);
      await tick(50);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      expect(h.bridge.requests('cancelDownloadFile').length).assertEqual(0);

      p.reportMedia(101, -1, 0.6);
      expect(h.bridge.requests('downloadFile').length).assertEqual(0);
      await tick(50);
      expect(h.bridge.requests('downloadFile').length).assertEqual(1);
      expect(h.bridge.requests('downloadFile')[0]['file_id']).assertEqual(8);
    });

    it('视口缩略图忙碌时暂缓 20MB 扩充，空闲后恢复且弱网跳过扩充并限流 1 并发', 0, async () => {
      transferCoordinator.reset();
      const h = new FakeHost();
      h.video(100, 7, 200 * MB);
      h.video(101, 8, 200 * MB);
      const p = prefetcherOn(h);
      transferCoordinator.setViewportBusy('test', true);
      p.reportMedia(100, -1, 0.8);
      // 2MB bootstrap lands -> tail starts
      h.bridge.replyFile(7); await tick();
      // 1MB tail lands -> extend is deferred because viewport thumbnails are busy
      h.bridge.replyFile(7); await tick();
      expect(h.bridge.requests('downloadFile').length).assertEqual(2);
      expect(p.activeCount()).assertEqual(0);
      // Viewport finishes -> deferred extend resumes automatically
      transferCoordinator.setViewportBusy('test', false);
      expect(h.bridge.requests('downloadFile').length).assertEqual(3);
      expect(h.bridge.requests('downloadFile')[2]['offset']).assertEqual(VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      p.dispose();

      // Slow network caps concurrency at 1 and skips 18MB extend after bootstrap + tail
      transferCoordinator.reset();
      const now: number = Date.now();
      transferCoordinator.downloadSpeed.recordFileBytes(999, 0, now - 1000);
      transferCoordinator.downloadSpeed.recordFileBytes(999, 100 * 1024, now); // 100 KB/s < 512 KB/s
      const hSlow = new FakeHost();
      hSlow.video(200, 20, 200 * MB);
      hSlow.video(201, 21, 200 * MB);
      const pSlow = prefetcherOn(hSlow);
      pSlow.reportMedia(200, -1, 0.8);
      pSlow.reportMedia(201, -1, 0.8);
      expect(pSlow.activeCount()).assertEqual(1);
      expect(hSlow.bridge.requests('downloadFile').length).assertEqual(1);
      hSlow.bridge.replyFile(20); await tick(); // bootstrap -> tail
      hSlow.bridge.replyFile(20); await tick(); // tail -> skip extend on slow network, start queued 21
      expect(hSlow.bridge.requests('downloadFile').length).assertEqual(3);
      expect(hSlow.bridge.requests('downloadFile')[2]['file_id']).assertEqual(21);
      pSlow.dispose();
      transferCoordinator.reset();
    });

    it('排队的可见视频按距视口中心从近到远优先预取', 0, async () => {
      transferCoordinator.reset();
      const h = new FakeHost();
      h.viewportCenterY = (): number => 400;
      for (let i = 0; i < 6; i++) {
        h.video(300 + i, 30 + i, 200 * MB);
      }
      const p = prefetcherOn(h);
      // Occupy 3 active slots first
      p.reportMedia(300, -1, 1, 100);
      p.reportMedia(301, -1, 1, 200);
      p.reportMedia(302, -1, 1, 300);
      // Queue 303 (far, y=900), 304 (center, y=405), 305 (mid, y=600)
      p.reportMedia(303, -1, 1, 900);
      p.reportMedia(304, -1, 1, 405);
      p.reportMedia(305, -1, 1, 600);
      expect(h.bridge.requests('downloadFile').length).assertEqual(3);
      // Dropping 300 frees 1 slot -> must pick 304 (closest to centerY=400), not FIFO 303
      p.dropMedia(300, -1);
      expect(h.bridge.requests('downloadFile').length).assertEqual(4);
      expect(h.bridge.requests('downloadFile')[3]['file_id']).assertEqual(34);
      p.dispose();
    });

    it('蜂窝网络限制视频预取为 2 并发且同时最多 1 路 20MB 扩充', 0, async () => {
      transferCoordinator.reset();
      const h = new FakeHost();
      h.networkValue = 'mobile';
      h.video(400, 40, 200 * MB);
      h.video(401, 41, 200 * MB);
      h.video(402, 42, 200 * MB);
      const p = prefetcherOn(h);
      p.reportMedia(400, -1, 1);
      p.reportMedia(401, -1, 1);
      p.reportMedia(402, -1, 1);
      expect(p.activeCount()).assertEqual(2);
      expect(h.bridge.requests('downloadFile').length).assertEqual(2);

      // Advance 40 and 41 through bootstrap + tail into extend: only 40 enters extend, 41 is deferred until 40 finishes extend
      h.bridge.replyFile(40); await tick(); // 40 -> tail
      h.bridge.replyFile(40); await tick(); // 40 -> extend #1
      h.bridge.replyFile(41); await tick(); // 41 -> tail
      h.bridge.replyFile(41); await tick(); // 41 -> extend deferred under mobile cap=1, slot starts 42
      const extend40 = h.bridge.requests('downloadFile')
        .filter((r: TdObject): boolean => r['file_id'] === 40 && r['offset'] === VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      const extend41 = h.bridge.requests('downloadFile')
        .filter((r: TdObject): boolean => r['file_id'] === 41 && r['offset'] === VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      expect(extend40.length).assertEqual(1);
      expect(extend41.length).assertEqual(0);
      expect(h.bridge.requests('downloadFile').some((r: TdObject): boolean => r['file_id'] === 42)).assertTrue();

      // When 40 finishes extend, deferred 41 extend resumes automatically
      h.bridge.replyFile(40); await tick();
      const extend41After = h.bridge.requests('downloadFile')
        .filter((r: TdObject): boolean => r['file_id'] === 41 && r['offset'] === VIDEO_PREFETCH_BOOTSTRAP_BYTES);
      expect(extend41After.length).assertEqual(1);
      p.dispose();
    });

    it('弱网期间延后的 20MB 扩充在网速恢复后自动续上', 0, async () => {
      transferCoordinator.reset();
      const now: number = Date.now();
      transferCoordinator.downloadSpeed.recordFileBytes(888, 0, now - 1000);
      transferCoordinator.downloadSpeed.recordFileBytes(888, 100 * 1024, now);
      const h = new FakeHost();
      h.video(500, 50, 200 * MB);
      const p = prefetcherOn(h);
      try {
        p.reportMedia(500, -1, 1);
        h.bridge.replyFile(50); await tick(); // bootstrap -> tail
        h.bridge.replyFile(50); await tick(); // tail -> extend deferred due to slow network
        expect(h.bridge.requests('downloadFile').length).assertEqual(2);

        transferCoordinator.onNetworkChanged('wifi');
        const extendReqs = h.bridge.requests('downloadFile')
          .filter((r: TdObject): boolean => r['file_id'] === 50 && r['offset'] === VIDEO_PREFETCH_BOOTSTRAP_BYTES);
        expect(extendReqs.length).assertEqual(1);
      } finally {
        p.dispose();
        transferCoordinator.reset();
      }
    });
  });
}
