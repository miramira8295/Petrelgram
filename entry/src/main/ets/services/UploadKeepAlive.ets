import { common } from '@kit.AbilityKit';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { acquireTransferKeepAlive, releaseTransferKeepAlive } from './DownloadSaveNotification';
import { logI, logW } from '../util/log';

// 活跃上传后台保活（DATA_TRANSFER 长时任务）：
// 监听当前 TdClient 的 updateFile，只要存在任意 remote.is_uploading_active === true 的出站上传，
// 即自动持有与下载共用的数据传输长时任务引用；全部上传结束、失败或停滞超时验证已停止后立即释放，
// 确保切后台/锁屏期间大视频、大文件上传不被鸿蒙系统冻结中断。

const STALE_SWEEP_INTERVAL_MS: number = 30_000;
const STALE_UPLOAD_CHECK_MS: number = 120_000;
const MB_BYTES: number = 1024 * 1024;

interface ActiveUploadStats {
  startedAt: number;
  lastMs: number;
  startBytes: number;
  lastBytes: number;
  size: number;
  sampleAt: number;
  sampleBytes: number;
  peakBytesPerSec: number;
}

export class UploadKeepAliveService {
  private context: common.UIAbilityContext | null = null;
  private client: TdClient | null = null;
  private unsubFile: (() => void) | null = null;
  private activeUploads: Map<number, ActiveUploadStats> = new Map();
  private keepAliveToken: number = 0;
  private sweepTimer: number = -1;

  bind(context: common.UIAbilityContext, client: TdClient): void {
    this.context = context;
    if (this.client === client && this.unsubFile !== null) {
      if (this.activeUploads.size > 0 && this.keepAliveToken === 0) {
        this.acquireLease();
      }
      return;
    }
    this.detachClient();
    this.client = client;
    this.unsubFile = client.onUpdate('updateFile', (u: TdObject): void => {
      if (this.client !== client) {
        return;
      }
      const file = u['file'] as TdObject | undefined;
      if (file !== undefined) {
        this.onFile(file);
      }
    });
    this.logTurboProfile(client);
  }

  private logTurboProfile(client: TdClient): void {
    const premReq: TdRequest = { '@type': 'getOption' };
    premReq['name'] = 'is_premium';
    const sessReq: TdRequest = { '@type': 'getOption' };
    sessReq['name'] = 'session_count';
    Promise.all([
      client.send(premReq, 5000).catch((): TdObject => ({})),
      client.send(sessReq, 5000).catch((): TdObject => ({}))
    ]).then((res: TdObject[]): void => {
      if (this.client !== client) {
        return;
      }
      const isPremium: boolean = res[0]['value'] === true;
      const rawSess: Object | undefined = res[1]['value'];
      const sessions: number = typeof rawSess === 'number'
        ? rawSess
        : (typeof rawSess === 'string' ? Number(rawSess) || 1 : 1);
      const turbo: boolean = isPremium || sessions > 1;
      logI(`[Transfer] tdlib turbo profile is_premium=${isPremium} sessions=${sessions}` +
        ` dl=${turbo ? '24+6' : '2+2'}MB ul=${turbo ? '24' : '8'}MB`);
    }).catch((): void => {});
  }

  onFile(file: TdObject): void {
    const id: number = (file['id'] as number | undefined) ?? 0;
    if (id <= 0) {
      return;
    }
    const remote = file['remote'] as TdObject | undefined;
    if (remote === undefined) {
      return;
    }
    const uploading: boolean = remote['is_uploading_active'] === true;
    const completed: boolean = remote['is_uploading_completed'] === true;
    const uploaded: number = (remote['uploaded_size'] as number | undefined) ?? 0;
    const size: number = Math.max((file['size'] as number | undefined) ?? 0,
      (file['expected_size'] as number | undefined) ?? 0);
    const now: number = Date.now();
    if (uploading && !completed) {
      const wasEmpty: boolean = this.activeUploads.size === 0;
      const existing: ActiveUploadStats | undefined = this.activeUploads.get(id);
      if (existing === undefined) {
        this.activeUploads.set(id, {
          startedAt: now, lastMs: now, startBytes: uploaded, lastBytes: uploaded,
          size: size, sampleAt: now, sampleBytes: uploaded, peakBytesPerSec: 0
        });
      } else {
        existing.lastMs = now;
        existing.lastBytes = Math.max(existing.lastBytes, uploaded);
        if (size > 0) {
          existing.size = size;
        }
        const sampleElapsed: number = now - existing.sampleAt;
        if (sampleElapsed >= 1000) {
          const sampleDelta: number = existing.lastBytes - existing.sampleBytes;
          if (sampleDelta > 0) {
            const bps: number = (sampleDelta * 1000) / sampleElapsed;
            if (bps > existing.peakBytesPerSec) {
              existing.peakBytesPerSec = bps;
            }
          }
          existing.sampleBytes = existing.lastBytes;
          existing.sampleAt = now;
        }
      }
      if (wasEmpty) {
        this.acquireLease();
        this.armSweep();
      }
    } else if (this.activeUploads.has(id)) {
      const stats: ActiveUploadStats | undefined = this.activeUploads.get(id);
      this.activeUploads.delete(id);
      if (stats !== undefined) {
        const finalBytes: number = completed ? Math.max(stats.size, uploaded, stats.lastBytes) : Math.max(uploaded, stats.lastBytes);
        const totalSize: number = Math.max(stats.size, size, finalBytes);
        const sentBytes: number = Math.max(0, finalBytes - stats.startBytes);
        const elapsedSec: number = Math.max(0.05, (now - stats.startedAt) / 1000);
        const sentMb: number = sentBytes / MB_BYTES;
        const avgMbps: number = sentMb / elapsedSec;
        const peakMbps: number = stats.peakBytesPerSec / MB_BYTES;
        logI(`[Upload] ${completed ? 'done' : 'stop'} file=${id} sent=${sentMb.toFixed(2)}MB` +
          ` total=${(finalBytes / MB_BYTES).toFixed(1)}/${(totalSize / MB_BYTES).toFixed(1)}MB` +
          ` in ${elapsedSec.toFixed(1)}s avg=${avgMbps.toFixed(2)}MB/s peak=${peakMbps.toFixed(2)}MB/s`);
      }
      if (this.activeUploads.size === 0) {
        this.releaseLease();
        this.clearSweep();
      }
    }
  }

  activeCount(): number {
    return this.activeUploads.size;
  }

  reset(): void {
    this.detachClient();
    this.activeUploads.clear();
    this.releaseLease();
    this.clearSweep();
  }

  private detachClient(): void {
    if (this.unsubFile !== null) {
      this.unsubFile();
      this.unsubFile = null;
    }
    this.client = null;
  }

  private acquireLease(): void {
    if (this.keepAliveToken !== 0 || this.context === null) {
      return;
    }
    this.keepAliveToken = acquireTransferKeepAlive(this.context);
    logI(`[UploadKeepAlive] acquired lease active=${this.activeUploads.size}`);
  }

  private releaseLease(): void {
    if (this.keepAliveToken === 0) {
      return;
    }
    const token: number = this.keepAliveToken;
    this.keepAliveToken = 0;
    releaseTransferKeepAlive(token);
    logI('[UploadKeepAlive] released lease');
  }

  private armSweep(): void {
    if (this.sweepTimer !== -1) {
      return;
    }
    this.sweepTimer = setTimeout((): void => {
      this.sweepTimer = -1;
      this.sweepStaleUploads();
      if (this.activeUploads.size > 0) {
        this.armSweep();
      }
    }, STALE_SWEEP_INTERVAL_MS);
  }

  private clearSweep(): void {
    if (this.sweepTimer !== -1) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = -1;
    }
  }

  private sweepStaleUploads(): void {
    const client: TdClient | null = this.client;
    if (client === null || this.activeUploads.size === 0) {
      return;
    }
    const now: number = Date.now();
    this.activeUploads.forEach((stats: ActiveUploadStats, fileId: number): void => {
      if (now - stats.lastMs < STALE_UPLOAD_CHECK_MS) {
        return;
      }
      const req: TdRequest = { '@type': 'getFile' };
      req['file_id'] = fileId;
      client.send(req, 10000).then((file: TdObject): void => {
        if (this.client === client) {
          this.onFile(file);
        }
      }).catch((e: Error): void => {
        logW(`[UploadKeepAlive] getFile(${fileId}) check failed: ${e.message}`);
        if (this.client === client && this.activeUploads.delete(fileId) && this.activeUploads.size === 0) {
          this.releaseLease();
          this.clearSweep();
        }
      });
    });
  }
}

export const uploadKeepAlive: UploadKeepAliveService = new UploadKeepAliveService();
