import { notificationManager } from '@kit.NotificationKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { findContinuousTaskId, startContinuousTask, stopContinuousTask } from './ContinuousTask';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { util } from '@kit.ArkTS';
import { DownloadNotificationRow } from './DownloadNotificationRow';
import { downloadActionAgent } from './DownloadNotificationAction';
import { TdClient } from '../tdkit/TdClient';
import { setDownloadPaused } from '../store/DownloadApi';
import { getTdClient } from '../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { logE, logI } from '../util/log';
import {
  FileSaveProgress, prepareDownloadDirectory, saveFileToDownloads, saveMediaToGallery
} from '../util/mediaSaver';
import { publishProgress } from '../util/mediaProgressChannel';
import { str } from '../util/strings';
import {
  DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS, NOTIFICATION_ID_START, isDownloadNotificationId, isTerminalPhase,
  nextNotificationIdAfter
} from '../util/downloadNotify';

const PROGRESS_TEMPLATE: string = 'downloadTemplate';
// 终态那一行在通知栏里停留多久。
//
// 之前是**不撤**：下载完成后 publish 一条「已保存到 X」就撒手，那一行永远留在
// 通知栏等用户自己划掉（用户："通知栏下载不会回收"）。5 秒够读完文件名，再长
// 就成了常驻行；失败那条走同一个时长，失败在应用内另有 toast，不靠通知栏留存。
const TERMINAL_CLEAR_DELAY_MS: number = 5000;
const DOWNLOAD_PRIORITY: number = 24;
const TRANSFER_WANT_REQUEST_CODE: number = 8301;

let nextNotificationId: number = NOTIFICATION_ID_START;
let progressTemplateSupport: Promise<boolean> | null = null;
// 本次进程里还"活着"的下载通知 id。启动时的清扫（clearStaleDownloadNotifications）
// 要靠它避开正在更新的那几行——UIAbility 被销毁重建但进程还在时，模块状态是
// 留着的，任务可能还在跑。
const liveNotificationIds: Set<number> = new Set<number>();

function allocateNotificationId(): number {
  const id: number = nextNotificationId;
  nextNotificationId = nextNotificationIdAfter(nextNotificationId);
  return id;
}

// 给同一号段里的其它通知用（services/BackgroundCacheNotifier）：分配 id、登记「本进程还活着」——
// 启动清扫与 ability 销毁时的撤销据此处理它们。
export function allocateDownloadNotificationId(): number {
  return allocateNotificationId();
}

export function markDownloadNotificationLive(id: number, live: boolean): void {
  if (live) {
    liveNotificationIds.add(id);
  } else {
    liveNotificationIds.delete(id);
  }
}

export function downloadProgressTemplateSupported(): Promise<boolean> {
  return supportsProgressTemplate();
}

export const DOWNLOAD_PROGRESS_TEMPLATE: string = PROGRESS_TEMPLATE;

// 清掉上一次运行残留的下载通知。**启动时调一次**。
//
// 为什么非有不可：进度行靠"重复 publish 同一个 id"原地更新，终态行由实例自己
// 延时撤掉——两条路都要求进程还活着。进程被杀（用户划掉后台卡片、系统回收、
// 崩溃）时没有任何一方来收尾，那一行就永远停在 42% 上，重启应用也不会消失，
// 因为通知是系统托管的。启动是唯一还能认领它们的时机。
export async function clearStaleDownloadNotifications(): Promise<void> {
  try {
    const active: notificationManager.NotificationRequest[] =
      await notificationManager.getActiveNotifications();
    for (let i = 0; i < active.length; i++) {
      const id: number = active[i].id ?? -1;
      // 本进程正在用的那几个不能撤：任务还在跑，撤了就是把进度条抹掉。
      if (isDownloadNotificationId(id) && !liveNotificationIds.has(id)) {
        await notificationManager.cancel(id);
        logI(`[DownloadNotify] cleared stale ${id}`);
      }
    }
  } catch (e) {
    const error = e as Error;
    logE(`clearStaleDownloadNotifications failed: ${error.message}`);
  }
}

// 撤掉本进程还挂着的下载通知。**Ability 被销毁时调**（用户从多任务里划掉
// 应用卡片走的就是这条）。
//
// 为什么这时候就能撤：整套保存都吊在这个 UIAbility 的 context 上（后台任务、
// 公共目录写入都要它），ability 一没，那几个任务就都是死的了——通知再留在那儿
// 就是一条永远不会动的进度条。进程被硬杀时这里跑不到，那种由启动清扫兜底。
export function cancelLiveDownloadNotifications(): void {
  for (const notice of Array.from(exportNotices.values())) { notice.hide(); }
  liveNotificationIds.forEach((id: number): void => {
    notificationManager.cancel(id).catch((e: Error): void => {
      logE(`cancelLiveDownloadNotifications(${id}) failed: ${e.message}`);
    });
  });
  liveNotificationIds.clear();
}

function supportsProgressTemplate(): Promise<boolean> {
  if (progressTemplateSupport === null) {
    progressTemplateSupport = notificationManager.isSupportTemplate(PROGRESS_TEMPLATE)
      .catch((e: Error): boolean => {
        logE(`DownloadSaveNotification template check failed: ${e.message}`);
        return false;
      });
  }
  return progressTemplateSupport;
}

function displayFileName(fileName: string): string {
  const clean: string = fileName.trim();
  const slash: number = Math.max(clean.lastIndexOf('/'), clean.lastIndexOf('\\'));
  const name: string = slash >= 0 ? clean.substring(slash + 1) : clean;
  return name !== '' ? name : str('media_kind_file');
}

// One instance follows one explicit user save from the TDLib download through
// the public-directory copy. Re-publishing the same notification id updates the
// existing row instead of filling the notification center with every percent.
interface ExportAction {
  client: TdClient;
  context: common.UIAbilityContext;
  fileId: number;
  token: string;
}

const exportNotices: Set<DownloadSaveNotification> = new Set<DownloadSaveNotification>();

export class DownloadSaveNotification implements FileSaveProgress {
  private readonly id: number = allocateNotificationId();
  private readonly fileName: string;
  private row: DownloadNotificationRow = new DownloadNotificationRow(this.id);
  private controls: ExportAction | null = null;
  private buttons: Map<boolean, WantAgent> = new Map<boolean, WantAgent>();
  private paused: boolean = false;
  private savedText: string = '';
  private phase: string = '';
  private percent: number = -1;
  private lastPublishAt: number = 0;
  private publishTimer: number = -1;
  private publishSeq: number = 0;
  private clearTimer: number = -1;
  private terminal: boolean = false;
  private cancelled: boolean = false;
  private onTerminal: (() => void) | null;

  constructor(fileName: string, onTerminal: (() => void) | null = null) {
    this.fileName = displayFileName(fileName);
    this.onTerminal = onTerminal;
    liveNotificationIds.add(this.id);
    exportNotices.add(this);
  }

  enableControls(controls: ExportAction): void { this.controls = controls; }

  belongs(client: TdClient, fileId: number): boolean {
    return this.controls?.client === client && this.controls.fileId === fileId;
  }

  setPaused(value: boolean): void {
    if (this.paused === value || this.phase !== 'downloading' || this.terminal || this.cancelled) { return; }
    this.paused = value;
    this.update(this.phase, this.percent, true);
  }

  hide(): void {
    this.cancelClearTimer();
    exportNotices.delete(this);
    liveNotificationIds.delete(this.id);
    this.row.cancel().catch((e: Error): void => { logE('Download notification removal: ' + e.message); });
  }

  onDownload(percent: number): void {
    this.update('downloading', percent, this.phase !== 'downloading');
  }

  private notifyTerminal(): void {
    const callback: (() => void) | null = this.onTerminal;
    this.onTerminal = null;
    callback?.();
  }

  private update(phase: string, percent: number, force: boolean): void {
    if (this.terminal || this.cancelled) {
      return;
    }
    const bounded: number = Math.max(0, Math.min(100, Math.floor(percent)));
    const phaseChanged: boolean = phase !== this.phase;
    if (!force && !phaseChanged && bounded <= this.percent) {
      return;
    }
    this.phase = phase;
    this.percent = bounded;
    if (this.paused && phase === 'downloading' && !force) { return; }
    const elapsed: number = Date.now() - this.lastPublishAt;
    if (force || phaseChanged || elapsed >= DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS) {
      this.clearPublishTimer();
      this.publishNow();
      return;
    }
    if (this.publishTimer === -1) {
      this.publishTimer = setTimeout((): void => {
        this.publishTimer = -1;
        this.publishNow();
      }, DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS - elapsed);
    }
  }

  // 终态行发出去之后定时撤掉。**只在 publish 真的落地之后才排这个定时器**
  // （见两处调用点都挂在 publish 的 then 上），否则撤销可能跑到发布前面。
  private scheduleClear(): void {
    if (this.clearTimer !== -1) {
      clearTimeout(this.clearTimer);
    }
    this.clearTimer = setTimeout((): void => {
      this.clearTimer = -1;
      this.hide();
    }, TERMINAL_CLEAR_DELAY_MS);
  }

  private cancelClearTimer(): void {
    if (this.clearTimer !== -1) {
      clearTimeout(this.clearTimer);
      this.clearTimer = -1;
    }
  }

  private clearPublishTimer(): void {
    if (this.publishTimer !== -1) {
      clearTimeout(this.publishTimer);
      this.publishTimer = -1;
    }
  }

  private statusText(): string {
    if (this.phase === 'downloading') {
      if (this.controls !== null) {
        const label = this.paused ? str('gs_paused') + ' · ' + this.percent + '%' : str('transfer_downloading', this.percent);
        return str('dc_notify_tap_for_controls', str(this.paused ? 'dc_action_resume' : 'dc_action_pause')) + ' · ' + label;
      }
      return str('transfer_downloading', this.percent);
    }
    if (this.phase === 'saving') {
      return str('transfer_saving', this.percent);
    }
    if (this.phase === 'saved') {
      return this.savedText;
    }
    if (this.phase === 'downloadFailed') {
      return str('transfer_download_failed');
    }
    return str('transfer_save_failed');
  }

  private publishNow(): void {
    if (this.cancelled || this.phase === '') {
      return;
    }
    this.lastPublishAt = Date.now();
    const seq: number = ++this.publishSeq;
    const phase: string = this.phase;
    const percent: number = this.percent;
    const text: string = this.statusText();
    this.publish(phase, percent, text, seq).catch((e: Error): void => {
      logE(`DownloadSaveNotification.publish(${this.id}) failed: ${e.message}`);
      if (isTerminalPhase(phase) && this.publishSeq === seq) { this.hide(); }
    });
  }

  private async publish(phase: string, percent: number, text: string, seq: number): Promise<void> {
    const controls = this.controls;
    const request: notificationManager.NotificationRequest = {
      id: this.id, notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      isAlertOnce: true, tapDismissed: false,
      content: { notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: this.fileName, text: text } }
    };
    if (phase === 'downloading') {
      if (controls === null) { return; }
      const paused = this.paused;
      let agent = this.buttons.get(paused);
      if (agent === undefined) {
        agent = await downloadActionAgent(controls.context, this.id, controls.fileId, controls.token, paused);
        this.buttons.set(paused, agent);
      }
      request.actionButtons = [{ title: str(paused ? 'dc_action_resume' : 'dc_action_pause'), wantAgent: agent }];
      request.wantAgent = agent;
    } else if ((phase === 'saving' || phase === 'saved') && await supportsProgressTemplate()) {
      request.template = { name: PROGRESS_TEMPLATE, data: { title: text, fileName: this.fileName, progressValue: percent } };
    }
    if (this.cancelled || seq !== this.publishSeq) { return; }
    const visible = await this.row.publish(request);
    if (seq === this.publishSeq && isTerminalPhase(phase)) {
      if (visible) { this.scheduleClear(); } else { this.hide(); }
    }
  }

  onSaving(percent: number): void {
    const phaseChanged: boolean = this.phase !== 'saving';
    this.update('saving', percent, phaseChanged);
  }

  onSaved(destination: string): void {
    this.finishWith('saved', str('transfer_saved_to', destination));
  }

  // 成功终态：100% 发一次，落地之后定时撤掉。
  private finishWith(phase: string, savedText: string): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.clearPublishTimer();
    this.phase = phase;
    this.percent = 100;
    this.terminal = true;
    this.savedText = savedText;
    this.publishNow();
    this.notifyTerminal();
  }

  downloadFailed(): void {
    this.failAs('downloadFailed');
  }

  onFailed(): void {
    this.failAs('saveFailed');
  }

  private failAs(phase: string): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.clearPublishTimer();
    this.phase = phase;
    this.percent = 0;
    this.publishNow();
    this.terminal = true;
    this.notifyTerminal();
  }

  onCancelled(): void {
    if (this.terminal || this.cancelled) {
      return;
    }
    this.cancelled = true;
    this.clearPublishTimer();
    this.cancelClearTimer();
    this.publishSeq++;
    this.hide();
    this.notifyTerminal();
  }

  dispose(): void {
    if (!this.terminal) {
      this.onCancelled();
    }
  }
}

// A single application-level data-transfer task keeps all explicit exports
// alive after their originating ChatPage disappears. The reference count also
// avoids starting one continuous-task notification per file.
class DownloadTransferKeepAlive {
  private context: common.UIAbilityContext | null = null;
  private activeTokens: Set<number> = new Set<number>();
  private nextToken: number = 1;
  private task: backgroundTaskManager.ContinuousTaskNotification | null = null;
  private watching: boolean = false;
  private verifyTask: boolean = false;
  private operation: Promise<void> = Promise.resolve();
  private onCancel = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    // Serialize with start: cancellation can arrive before its task ID is returned.
    this.enqueue(async (): Promise<void> => {
      if (this.task === null) { return; }
      if (this.task.continuousTaskId === info.id) { this.task = null; }
      else if ((this.task.continuousTaskId ?? -1) < 0) { this.verifyTask = true; }
    });
  };

  acquire(context: common.UIAbilityContext): number {
    const token: number = this.nextToken++;
    this.activeTokens.add(token);
    this.enqueue(async (): Promise<void> => {
      if (!this.activeTokens.has(token) || await this.isRunning()) { return; }
      if (!this.watching) {
        try {
          backgroundTaskManager.on('continuousTaskCancel', this.onCancel);
          this.watching = true;
        } catch (e) { logE(`[DownloadTransfer] cancel subscription failed: ${e.message}`); }
      }
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: context.abilityInfo.bundleName,
          abilityName: context.abilityInfo.name
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: TRANSFER_WANT_REQUEST_CODE,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      if (!this.activeTokens.has(token)) { return; }
      this.task = await startContinuousTask(context, ['dataTransfer'], agent);
      this.context = context;
      this.verifyTask = false;
      logI(`[DownloadTransfer] background task started active=${this.activeTokens.size}`);
      if (this.activeTokens.size === 0) {
        await this.stopCurrent();
      }
    });
    return token;
  }

  release(token: number): void {
    this.activeTokens.delete(token);
    this.enqueue(async (): Promise<void> => {
      if (this.activeTokens.size === 0) {
        await this.stopCurrent();
      }
    });
  }

  private async stopCurrent(): Promise<void> {
    if (this.context !== null && this.task !== null) {
      await stopContinuousTask(this.context, this.task);
      logI('[DownloadTransfer] background task stopped');
    }
    this.task = null;
    this.context = null;
    if (this.watching) {
      backgroundTaskManager.off('continuousTaskCancel', this.onCancel);
      this.watching = false;
    }
  }

  private async isRunning(): Promise<boolean> {
    const task = this.task;
    if (task === null || this.context === null) { return false; }
    if (this.watching && !this.verifyTask) { return true; }
    // Some responses omit continuousTaskId. Match the OS notification so a
    // cancellation for another background service can't invalidate this lease.
    if (await findContinuousTaskId(this.context, task) < 0) {
      this.task = null;
    }
    this.verifyTask = false;
    return this.task !== null;
  }

  private enqueue(action: () => Promise<void>): void {
    this.operation = this.operation.then(action).catch((error: Error): void => {
      logE(`[DownloadTransfer] background task failed: ${error.message}`);
    });
  }
}

// 全应用只有一个数据传输长时任务：显式保存（DownloadSaveService）和后台缓存（services/BackgroundCache）共用这一份
// 引用计数；一个来源暂停时，另一个来源仍可持有数据传输任务。
const transferKeepAlive: DownloadTransferKeepAlive = new DownloadTransferKeepAlive();

export function acquireTransferKeepAlive(context: common.UIAbilityContext): number {
  return transferKeepAlive.acquire(context);
}

export function releaseTransferKeepAlive(token: number): void {
  transferKeepAlive.release(token);
}

interface PendingDownloadSave {
  client: TdClient;
  fileId: number;
  chatId: number;
  messageId: number;
  context: common.UIAbilityContext;
  name: string;
  destination: string;
  token: string;
  lease: number;
  progress: DownloadSaveNotification | null;
  copying: boolean;
  paused: boolean;
  active: boolean;
  removal: number;
  checkingRemoval: boolean;
  control: number;
}

class DownloadSaveService {
  private tasks: Map<number, Set<PendingDownloadSave>> = new Map<number, Set<PendingDownloadSave>>();
  private client: TdClient | null = null;
  private subscriptions: Array<() => void> = [];
  private session: number = 0;

  saveDownloadedFile(context: common.UIAbilityContext, path: string, fileName: string): void {
    this.beginLocalSave(context, path, fileName).catch((error: Error): void => {
      logE(`[DownloadSaveService] local save failed: ${error.message}`);
    });
  }

  private async beginLocalSave(context: common.UIAbilityContext, path: string, name: string): Promise<void> {
    const current = this.session;
    if (!await prepareDownloadDirectory(context) || this.session !== current) { return; }
    const token = acquireTransferKeepAlive(context);
    const progress = new DownloadSaveNotification(name, (): void => { releaseTransferKeepAlive(token); });
    saveFileToDownloads(context, path, name, progress);
  }

  saveRemoteFile(context: common.UIAbilityContext, fileId: number, chatId: number, messageId: number, name: string): void {
    this.start(context, fileId, chatId, messageId, name, 'files');
  }

  saveRemoteToGallery(context: common.UIAbilityContext, fileId: number, chatId: number,
    messageId: number, name: string, isVideo: boolean): () => void {
    return this.start(context, fileId, chatId, messageId, name, isVideo ? 'video' : 'photo');
  }

  private start(context: common.UIAbilityContext, fileId: number, chatId: number,
    messageId: number, name: string, destination: string): () => void {
    const client = getTdClient();
    if (this.client !== null && this.client !== client) { this.reset(); }
    if (fileId <= 0) { return (): void => {}; }
    const bucket = this.tasks.get(fileId) ?? new Set<PendingDownloadSave>();
    for (const existing of bucket) {
      if (existing.destination === destination) {
        if (!existing.copying && (existing.paused || !existing.active)) {
          existing.context = context;
          if (chatId !== 0) { existing.chatId = chatId; }
          if (messageId > 0) { existing.messageId = messageId; }
          this.rekick(existing);
        }
        return (): void => { if (!existing.copying) { this.cancel(existing); } };
      }
    }
    const task: PendingDownloadSave = {
      client: client, fileId: fileId, chatId: chatId, messageId: messageId, context: context, name: name,
      destination: destination, token: util.generateRandomUUID(true), progress: null, lease: 0, copying: false,
      paused: false, active: true, removal: 0, checkingRemoval: false, control: 0
    };
    bucket.add(task);
    this.tasks.set(fileId, bucket);
    this.subscribe(client);
    this.begin(task, chatId, messageId).catch((e: Error): void => {
      if (this.tasks.get(task.fileId)?.has(task)) {
        logE(`[DownloadSaveService] add ${fileId}: ${e.message}`);
        if (task.progress !== null) { task.progress.downloadFailed(); } else { this.finish(task); }
      }
    });
    return (): void => { if (!task.copying) { this.cancel(task); } };
  }

  private isRefreshableError(e: Object): boolean {
    const td = e as TdError;
    if (td.code === 400) { return true; }
    const msg: string = td.message ?? '';
    return /FILE_REFERENCE|FILE_ID_INVALID|Invalid file identifier|File can't be downloaded|FILE_DOWNLOAD_ID_INVALID|File is not being downloaded/i.test(msg);
  }

  private async sendAddWithRefresh(task: PendingDownloadSave, chatId: number, messageId: number): Promise<TdObject> {
    const buildReq = (): TdRequest => {
      const req: TdRequest = { '@type': 'addFileToDownloads' };
      req['file_id'] = task.fileId;
      req['chat_id'] = chatId;
      req['message_id'] = messageId;
      req['priority'] = DOWNLOAD_PRIORITY;
      return req;
    };
    try {
      return await task.client.send(buildReq(), 30000);
    } catch (e) {
      if (!this.isRefreshableError(e as Object) || chatId === 0 || messageId <= 0 ||
        !this.tasks.get(task.fileId)?.has(task) || getTdClient() !== task.client) {
        throw e as Error;
      }
      const refreshReq: TdRequest = { '@type': 'getMessage' };
      refreshReq['chat_id'] = chatId;
      refreshReq['message_id'] = messageId;
      try {
        await task.client.send(refreshReq);
      } catch (_refreshErr) {
        throw e as Error;
      }
      if (!this.tasks.get(task.fileId)?.has(task) || getTdClient() !== task.client) {
        throw e as Error;
      }
      return await task.client.send(buildReq(), 30000);
    }
  }

  private rekick(task: PendingDownloadSave): void {
    if (!this.tasks.get(task.fileId)?.has(task) || task.copying || getTdClient() !== task.client) { return; }
    const wasPaused: boolean = task.paused;
    if (wasPaused) {
      task.control++;
      this.applyPaused(task, false);
    }
    task.active = true;
    if (task.chatId !== 0 && task.messageId > 0) {
      this.sendAddWithRefresh(task, task.chatId, task.messageId).then((added: TdObject): void => {
        this.applyFile(task, added);
      }).catch((e: Error): void => {
        if (this.tasks.get(task.fileId)?.has(task)) {
          task.active = false;
          logE(`[DownloadSaveService] rekick ${task.fileId}: ${e.message}`);
        }
      });
      return;
    }
    setDownloadPaused(task.client, task.fileId, false).catch((e: Error): void => {
      if (this.tasks.get(task.fileId)?.has(task)) {
        task.active = false;
        logE(`[DownloadSaveService] resume ${task.fileId}: ${e.message}`);
      }
    });
  }

  private async begin(task: PendingDownloadSave, chatId: number, messageId: number): Promise<void> {
    if (task.destination === 'files' && !await prepareDownloadDirectory(task.context)) { this.finish(task); return; }
    if (!this.tasks.get(task.fileId)?.has(task) || getTdClient() !== task.client) { return; }
    task.lease = acquireTransferKeepAlive(task.context);
    task.progress = new DownloadSaveNotification(task.name, (): void => { this.finish(task); });
    task.progress.enableControls({ client: task.client, context: task.context, fileId: task.fileId, token: task.token });
    task.progress.onDownload(0);
    const added = await this.sendAddWithRefresh(task, chatId, messageId);
    this.applyFile(task, added);
    if (!this.tasks.get(task.fileId)?.has(task) || task.copying) { return; }
    const query: TdRequest = { '@type': 'getFile' };
    query['file_id'] = task.fileId;
    try { this.applyFile(task, await task.client.send(query)); }
    catch (e) { logI(`[DownloadSaveService] getFile(${task.fileId}): ${e}`); }
  }

  private subscribe(client: TdClient): void {
    if (this.client === client) { return; }
    this.client = client;
    this.subscriptions.push(client.onUpdate('updateFile', (u: TdObject): void => {
      const file = u['file'] as TdObject | undefined;
      if (file !== undefined) { this.tasks.get(file['id'] as number)?.forEach((task: PendingDownloadSave): void => { this.applyFile(task, file, true); }); }
    }));
    this.subscriptions.push(client.onUpdate('updateFileDownload', (u: TdObject): void => { this.managerUpdate(client, u); }));
    this.subscriptions.push(client.onUpdate('updateFileAddedToDownloads', (u: TdObject): void => {
      const file = u['file_download'] as TdObject | undefined;
      if (file === undefined) { return; }
      this.tasks.get(file['file_id'] as number)?.forEach((task: PendingDownloadSave): void => {
        if (task.client === client) {
          task.removal++;
          task.checkingRemoval = false;
        }
      });
      this.managerUpdate(client, file);
    }));
    this.subscriptions.push(client.onUpdate('updateFileRemovedFromDownloads', (u: TdObject): void => {
      const id = u['file_id'] as number;
      const matching = Array.from(this.tasks.get(id) ?? new Set<PendingDownloadSave>()).filter((t: PendingDownloadSave): boolean => t.client === client);
      if (matching.length === 0) { return; }
      const revisions = matching.map((t: PendingDownloadSave): number => { t.checkingRemoval = true; return ++t.removal; });
      // TDLib replaces an existing entry by emitting Removed then Added before replying to a later query.
      const query: TdRequest = { '@type': 'getFile' };
      query['file_id'] = id;
      const reconcile = (): void => {
        matching.forEach((t: PendingDownloadSave, i: number): void => {
          if (this.tasks.get(t.fileId)?.has(t) && t.removal === revisions[i]) { this.cancel(t); }
        });
      };
      client.send(query).then((file: TdObject): void => {
        reconcile();
        matching.forEach((t: PendingDownloadSave): void => { this.applyFile(t, file); });
      }).catch(reconcile);
    }));
    this.subscriptions.push(client.onUpdate('updateConnectionState', (u: TdObject): void => {
      const state = u['state'] as TdObject | undefined;
      if (this.client !== client || state?.['@type'] !== 'connectionStateReady') { return; }
      this.tasks.forEach((bucket: Set<PendingDownloadSave>): void => {
        bucket.forEach((task: PendingDownloadSave): void => {
          if (task.client === client && !task.copying && !task.paused && !task.active && !task.checkingRemoval) {
            this.rekick(task);
          }
        });
      });
    }));
  }

  private managerUpdate(client: TdClient, file: TdObject): void {
    const paused = file['is_paused'];
    if (typeof paused !== 'boolean') { return; }
    this.tasks.get(file['file_id'] as number)?.forEach((task: PendingDownloadSave): void => {
      if (task.client === client && !task.copying) {
        task.control++;
        this.applyPaused(task, paused);
      }
    });
  }

  private applyPaused(task: PendingDownloadSave, paused: boolean): void {
    if (task.progress === null || task.paused === paused) { return; }
    task.paused = paused;
    task.active = !paused;
    if (paused) { this.release(task); }
    else if (task.lease === 0) { task.lease = acquireTransferKeepAlive(task.context); }
    task.progress.setPaused(paused);
  }

  handlesTransfer(client: TdClient, fileId: number): boolean {
    if (this.client !== client) { return false; }
    const bucket = this.tasks.get(fileId);
    if (bucket === undefined) { return false; }
    for (const task of bucket) {
      if (!task.copying && task.progress !== null) { return true; }
    }
    return false;
  }

  afterManagerPause(client: TdClient, fileId: number | null, paused: boolean): () => void {
    const revisions: Map<PendingDownloadSave, number> = new Map<PendingDownloadSave, number>();
    const capture = (task: PendingDownloadSave): void => {
      if (task.client === client && task.progress !== null && !task.copying) {
        revisions.set(task, ++task.control);
      }
    };
    if (fileId === null) {
      this.tasks.forEach((bucket: Set<PendingDownloadSave>): void => { bucket.forEach(capture); });
    } else { this.tasks.get(fileId)?.forEach(capture); }
    return (): void => {
      revisions.forEach((revision: number, task: PendingDownloadSave): void => {
        if (this.tasks.get(task.fileId)?.has(task) && !task.copying && task.control === revision) {
          this.applyPaused(task, paused);
        }
      });
    };
  }

  async action(fileId: number, token: string, paused: boolean): Promise<void> {
    const client = this.client;
    if (client === null) { return; }
    const task = Array.from(this.tasks.get(fileId) ?? new Set<PendingDownloadSave>()).find((t: PendingDownloadSave): boolean =>
      t.client === client && t.token === token && !t.copying);
    if (task === undefined || task.paused === paused || task.checkingRemoval) { return; }
    const acknowledge = this.afterManagerPause(client, fileId, paused);
    const command = setDownloadPaused(client, fileId, paused);
    if (paused) {
      const req: TdRequest = { '@type': 'cancelDownloadFile' };
      req['file_id'] = fileId;
      req['only_if_pending'] = false;
      client.send(req).catch((e: Error): void => { logI(`[DownloadSaveService] pause: ${e.message}`); });
    }
    await command;
    acknowledge();
  }

  private applyFile(task: PendingDownloadSave, file: TdObject, fromUpdate: boolean = false): void {
    if (task.fileId !== file['id'] || !this.tasks.get(task.fileId)?.has(task) || task.checkingRemoval || task.copying || task.progress === null) { return; }
    const local = file['local'] as TdObject | undefined;
    if (local === undefined) { return; }
    const done = local['is_downloading_completed'] === true;
    const rawActive = local['is_downloading_active'];
    if (done) {
      task.active = false;
    } else if (typeof rawActive === 'boolean' && (fromUpdate || (rawActive as boolean))) {
      task.active = rawActive as boolean;
    }
    const path = (local['path'] as string | undefined) ?? '';
    const bytes = (local['downloaded_size'] as number | undefined) ?? 0;
    const size = (file['size'] as number | undefined) || (file['expected_size'] as number | undefined) || 0;
    const percent = done && path !== '' ? 100 : (size > 0 ? Math.min(99, Math.floor(bytes * 100 / size)) : 0);
    task.progress.onDownload(percent);
    publishProgress(task.fileId, percent);
    if (!done || path === '') { return; }
    task.copying = true;
    if (task.lease === 0) { task.lease = acquireTransferKeepAlive(task.context); }
    task.progress.onSaving(0);
    if (task.destination === 'files') { saveFileToDownloads(task.context, path, task.name, task.progress); }
    else { saveMediaToGallery(task.context, path, task.destination === 'video', task.progress); }
  }

  afterFileRemoval(client: TdClient, fileId: number): () => void {
    const matching = Array.from(this.tasks.get(fileId) ?? new Set<PendingDownloadSave>()).filter((t: PendingDownloadSave): boolean => t.client === client);
    const notices = Array.from(exportNotices).filter((n: DownloadSaveNotification): boolean => n.belongs(client, fileId));
    return (): void => {
      matching.forEach((t: PendingDownloadSave): void => { this.cancel(t); });
      notices.forEach((n: DownloadSaveNotification): void => { n.hide(); });
    };
  }

  private cancel(task: PendingDownloadSave): void {
    if (!this.tasks.get(task.fileId)?.has(task)) { return; }
    if (task.copying) { task.progress?.hide(); return; }
    task.progress?.onCancelled();
    this.finish(task);
  }

  private release(task: PendingDownloadSave): void {
    if (task.lease !== 0) { releaseTransferKeepAlive(task.lease); task.lease = 0; }
  }

  private finish(task: PendingDownloadSave): void {
    const bucket = this.tasks.get(task.fileId);
    if (!bucket?.delete(task)) { return; }
    if (bucket.size === 0) { this.tasks.delete(task.fileId); }
    this.release(task);
    if (this.tasks.size === 0) {
      this.subscriptions.forEach((off: () => void): void => { off(); });
      this.subscriptions = [];
      this.client = null;
    }
  }

  reset(): void {
    this.session++;
    this.tasks.forEach((bucket: Set<PendingDownloadSave>): void => {
      Array.from(bucket).forEach((t: PendingDownloadSave): void => {
        t.progress?.onCancelled();
        this.finish(t);
      });
    });
    for (const n of Array.from(exportNotices)) { n.hide(); }
  }
}

export const downloadSaveService: DownloadSaveService = new DownloadSaveService();
