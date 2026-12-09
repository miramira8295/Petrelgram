import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { isAnimationPath } from '../util/mediaPick';
import { logW } from '../util/log';

// 选图/选视频进入输入框暂存区（pendingMedia）后的后台预上传控制器：
// - 用户编辑配文期间即调用 TDLib preliminaryUploadFile 提前按 512KB 大分片 + 8 连接把文件传上服务器；
// - 点击发送时，sendMessage / sendMessageAlbum 使用相同 inputFileLocal(path)，TDLib 自动命中同一个
//   FileNode 复用已上传分片（若已传完则消息瞬时发出）；
// - 移除附件、清空暂存、切换会话或离开页面时调用 cancelPreliminaryUploadFile 立即释放带宽。

const PREUPLOAD_PRIORITY: number = 16;

export interface PreliminaryUploadCandidate {
  path: string;
  isVideo: boolean;
}

interface TrackedPreUpload {
  client: TdClient;
  fileId: number;
  cancelled: boolean;
}

function fileTypeFor(item: PreliminaryUploadCandidate): TdObject {
  if (item.isVideo) {
    return { '@type': 'fileTypeVideo' };
  }
  if (isAnimationPath(item.path)) {
    return { '@type': 'fileTypeAnimation' };
  }
  return { '@type': 'fileTypePhoto' };
}

export class PreliminaryUploadController {
  private entries: Map<string, TrackedPreUpload> = new Map();

  startBatch(client: TdClient, items: PreliminaryUploadCandidate[]): void {
    for (const item of items) {
      this.startOne(client, item);
    }
  }

  startOne(client: TdClient, item: PreliminaryUploadCandidate): void {
    const path: string = item.path;
    if (path === '' || this.entries.has(path)) {
      return;
    }
    const entry: TrackedPreUpload = { client: client, fileId: 0, cancelled: false };
    this.entries.set(path, entry);

    const inputFile: TdObject = { '@type': 'inputFileLocal' };
    inputFile['path'] = path;
    const req: TdRequest = { '@type': 'preliminaryUploadFile' };
    req['file'] = inputFile;
    req['file_type'] = fileTypeFor(item);
    req['priority'] = PREUPLOAD_PRIORITY;

    client.send(req, 15000).then((file: TdObject): void => {
      const id: number = (file['id'] as number | undefined) ?? 0;
      if (id <= 0) {
        if (this.entries.get(path) === entry) {
          this.entries.delete(path);
        }
        return;
      }
      entry.fileId = id;
      if (entry.cancelled) {
        this.sendCancel(entry.client, id);
        if (this.entries.get(path) === entry) {
          this.entries.delete(path);
        }
      }
    }).catch((e: TdError): void => {
      if (this.entries.get(path) === entry) {
        this.entries.delete(path);
      }
      logW(`PreliminaryUpload(${path}) skipped: ${e.message}`);
    });
  }

  // 用户成功点击发送后调用：交出所有权给 sendMessage/sendMessageAlbum，不取消上传。
  consume(paths: string[]): void {
    for (const path of paths) {
      this.entries.delete(path);
    }
  }

  // 用户移除单条未发送附件时调用：取消对应的预上传。
  cancel(path: string): void {
    const entry: TrackedPreUpload | undefined = this.entries.get(path);
    if (entry === undefined) {
      return;
    }
    entry.cancelled = true;
    this.entries.delete(path);
    if (entry.fileId > 0) {
      this.sendCancel(entry.client, entry.fileId);
    }
  }

  // 清空暂存、切会话或离开页面时调用：取消所有尚未发送的预上传。
  cancelAll(): void {
    const all: TrackedPreUpload[] = Array.from(this.entries.values());
    this.entries.clear();
    for (const entry of all) {
      entry.cancelled = true;
      if (entry.fileId > 0) {
        this.sendCancel(entry.client, entry.fileId);
      }
    }
  }

  trackedCount(): number {
    return this.entries.size;
  }

  private sendCancel(client: TdClient, fileId: number): void {
    const req: TdRequest = { '@type': 'cancelPreliminaryUploadFile' };
    req['file_id'] = fileId;
    client.send(req).catch((e: TdError): void => {
      logW(`cancelPreliminaryUploadFile(${fileId}) failed: ${e.message}`);
    });
  }
}
