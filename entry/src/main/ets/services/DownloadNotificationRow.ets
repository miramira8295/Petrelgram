import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';

const NOTIFICATION_NOT_FOUND: number = 1600007;

interface PendingPublication {
  request: notificationManager.NotificationRequest;
  result: Promise<boolean>;
}

// One instance per notification ID, from its first publication to its removal.
export class DownloadNotificationRow {
  readonly id: number;
  private readonly deliveryTime: number = Date.now();
  private published: boolean = false;
  private closed: boolean = false;
  private work: Promise<void> = Promise.resolve();
  private pending: PendingPublication | null = null;

  constructor(id: number) { this.id = id; }

  publish(request: notificationManager.NotificationRequest): Promise<boolean> {
    if (this.closed) { return Promise.resolve(false); }
    if (this.pending !== null) {
      this.pending.request = request;
      return this.pending.result;
    }
    // While the system is publishing one snapshot, all queued writers await the
    // result of the most recent snapshot. A skipped progress update is not a dismissal.
    const pending: PendingPublication = { request: request, result: Promise.resolve(false) };
    this.pending = pending;
    pending.result = this.work.then(async (): Promise<boolean> => {
      this.pending = null;
      if (this.closed) { return false; }
      const latest = pending.request;
      latest.id = this.id;
      latest.updateOnly = this.published;
      latest.deliveryTime = this.deliveryTime;
      try {
        await notificationManager.publish(latest);
        this.published = true;
        return true;
      } catch (e) {
        if (this.published && (e as BusinessError).code === NOTIFICATION_NOT_FOUND) {
          this.closed = true;
          return false;
        }
        throw e as Error;
      }
    });
    this.work = pending.result.then((): void => {}, (): void => {});
    return pending.result;
  }

  cancel(): Promise<void> {
    if (this.closed) { return this.work; }
    this.closed = true;
    this.work = this.work.then(async (): Promise<void> => {
      if (!this.published) { return; }
      try { await notificationManager.cancel(this.id); } catch (e) {
        if ((e as BusinessError).code !== NOTIFICATION_NOT_FOUND) { throw e as Error; }
      }
    });
    return this.work;
  }
}
