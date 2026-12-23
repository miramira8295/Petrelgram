import { Want } from '@kit.AbilityKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { BusinessError, zlib } from '@kit.BasicServicesKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { fileNameFromUri } from '../util/mediaPick';
import { SHARE_STAGING_DIR } from '../util/sendStaging';
import { sweepStaging } from '../util/sendStagingFs';
import {
  SharedItem, SharedPayload, SharedRecordLike,
  ancestorCandidates, itemOf, splitPayload
} from '../util/sharedContent';
import { logE } from '../util/log';

// 别的应用分享进来的东西，从 want 一路到"可以发送的载荷"。
//
// 【为什么要把文件复制进沙箱】分享方给的是临时授权的 URI，授权跟着**接收它的
// 那个进程**走。两条路都需要复制：
//   · 分享面板里那个扩展进程只负责"选人"，真正发送在主应用进程里 —— URI 授权
//     不会跟着 want 传过去，不复制的话主应用打开就是一个读不了的路径；
//   · 就算是直接拉起主应用这条路，授权也可能在用户还在挑会话时就过期了。
// 复制到 cacheDir 之后，后面的发送链和"从相册选图"走的是同一条路。

// 一次分享最多收几条。系统侧本来就有 500 条上限，我们再收一道——
// 一次发几十个文件不是正常用法，而每一条都要复制一遍磁盘。
const MAX_RECORDS: number = 20;

// 待处理的分享。主应用取走之前一直放在这里。
let pending: SharedPayload | null = null;
let generation: number = 0;
let pendingBatchId: number = 0;
let pendingAccountSlot: string = '';
let quickShareRecovery: boolean = false;

export type ShareTargetClaimStatus = 'none' | 'claimed' | 'editing';

export interface ShareContactTarget {
  chatId: number;
  accountSlotId: string;
}

export function pendingShareGeneration(): number { return generation; }
export function pendingShareBatchId(): number { return pendingBatchId; }
export function pendingShareAccountSlot(): string { return pendingAccountSlot; }
export function isQuickShareRecovery(): boolean { return quickShareRecovery; }
export function markQuickShareRecovery(flag: boolean): void { quickShareRecovery = flag; }
const pendingListeners: Set<() => void> = new Set<() => void>();

export function onPendingShareChanged(listener: () => void): () => void {
  pendingListeners.add(listener);
  return (): void => { pendingListeners.delete(listener); };
}

export function clearPendingShareIf(expected: SharedPayload, expectedBatchId: number = 0): boolean {
  if (pending !== expected) { return false; }
  if (expectedBatchId > 0 && pendingBatchId !== expectedBatchId) { return false; }
  pending = null;
  pendingBatchId = 0;
  pendingAccountSlot = '';
  quickShareRecovery = false;
  return true;
}

export function takePendingShare(expectedBatchId: number = 0, expectedAccountSlot: string = ''): SharedPayload | null {
  if (pending === null) { return null; }
  if (expectedBatchId > 0 && pendingBatchId !== expectedBatchId) { return null; }
  if (expectedAccountSlot !== '' && pendingAccountSlot !== '' && pendingAccountSlot !== expectedAccountSlot) {
    return null;
  }
  const payload: SharedPayload | null = pending;
  pending = null;
  pendingBatchId = 0;
  pendingAccountSlot = '';
  quickShareRecovery = false;
  return payload;
}

export function hasPendingShare(): boolean {
  return pending !== null;
}

// 只看不取。选择器要用它渲染"分享了什么"的那行摘要，而载荷得留到用户
// 真的选好会话之后再由 ChatPage 取走。
export function peekPendingShare(): SharedPayload | null {
  return pending;
}

// --- 「目标会话已经开着」这条旁路 ----------------------------------------
//
// 正常路径是路由参数 sharePending，会话页在应用路由参数时取走载荷。但
// util/splitRouting 的 decideChatPush 有一支 `action: 'skip'`：目标会话已经
// 在栈顶时**什么都不做**，路由参数根本不会被重新应用——分享就静默丢了。
// （复现：会话 X 开着 → 切到图库 → 分享给 Petrelgram → 选 X → 没反应。）
//
// 所以再开一条：选好目标时广播一次 chatId，按后注册（栈顶/最新页面）优先认领。
// 若最新匹配页正在编辑旧消息，返回 'editing' 提示用户先完成或取消编辑，不打断原编辑。

export type ShareTargetListener = (
  chatId: number, autoSend: boolean, batchId?: number, accountSlot?: string
) => ShareTargetClaimStatus | void;

const targetListeners: ShareTargetListener[] = [];

export function onShareTargeted(listener: ShareTargetListener): () => void {
  targetListeners.push(listener);
  return (): void => {
    const idx: number = targetListeners.indexOf(listener);
    if (idx >= 0) {
      targetListeners.splice(idx, 1);
    }
  };
}

export function notifyShareTargeted(
  chatId: number, autoSend: boolean = false, batchId: number = 0, accountSlot: string = ''
): ShareTargetClaimStatus {
  const snapshot: ShareTargetListener[] = targetListeners.slice();
  let status: ShareTargetClaimStatus = 'none';
  // 逆序遍历：最新打开（栈顶）的会话页优先认领，避免同 chatId 旧保活页抢走新批次。
  for (let i: number = snapshot.length - 1; i >= 0; i--) {
    const res: ShareTargetClaimStatus | void = snapshot[i](chatId, autoSend, batchId, accountSlot);
    if (res === 'claimed') {
      return 'claimed';
    }
    if (res === 'editing') {
      status = 'editing';
    }
  }
  return status;
}

export function stashPendingShare(payload: SharedPayload, accountSlot: string = ''): number {
  pending = payload;
  quickShareRecovery = false;
  generation++;
  pendingBatchId = generation;
  pendingAccountSlot = accountSlot;
  pendingListeners.forEach((listener: () => void): void => listener());
  return pendingBatchId;
}

// 这个 want 是不是"别人分享东西给我们"。
export function isShareWant(want: Want): boolean {
  return (want.action ?? '') === 'ohos.want.action.sendData';
}

// 把 UTD 归化到我们认识的中间类型。认不出来返回空串，分类器自己会退化。
// getTypeDescriptor 对未注册的类型会抛，所以整段包起来。
function ancestorOf(typeId: string): string {
  if (typeId === '') {
    return '';
  }
  try {
    const descriptor: utd.TypeDescriptor = utd.getTypeDescriptor(typeId);
    const candidates: string[] = ancestorCandidates();
    for (let i = 0; i < candidates.length; i++) {
      if (descriptor.belongsTo(candidates[i])) {
        return candidates[i];
      }
    }
  } catch (e) {
    // 未注册的自定义类型走这里，属于正常情况，不当错误记。
  }
  return '';
}

function shareFileName(uri: string): string {
  const name = fileNameFromUri(uri.split(/[?#]/)[0].replace(/\/+$/, ''));
  if (name === '' || name === '.' || name === '..' || /[\/\\\x00]/.test(name)) {
    throw new Error('Invalid shared filename');
  }
  return name;
}

// Enumerate the authorized directory explicitly. A denied child or unsupported
// link aborts the share before a partial archive can enter the send queue.
async function copyShareDirectory(source: string, dest: string): Promise<number> {
  await fs.mkdir(dest);
  let bytes = 0;
  for (const name of await fs.listFile(source)) {
    const from = `${source}/${name}`;
    const to = `${dest}/${name}`;
    const stat = await fs.lstat(from);
    if (stat.isDirectory()) {
      bytes += await copyShareDirectory(from, to);
    } else if (stat.isFile()) {
      await fs.copyFile(from, to);
      bytes += stat.size;
    } else {
      throw new Error('Shared folder contains an unsupported entry');
    }
  }
  return bytes;
}

async function archiveDirectory(source: string, outputDir: string, name: string): Promise<string> {
  const root = source.replace(/\/+$/, '');
  if (outputDir === root || outputDir.startsWith(root + '/')) {
    throw new Error('Share staging is inside the selected directory');
  }
  // A wrapper makes even an empty selected folder a named ZIP entry on API 20+.
  const wrapper = `${outputDir}/source`;
  await fs.mkdir(wrapper);
  const bytes = await copyShareDirectory(source, `${wrapper}/${name}`);
  const archive = `${outputDir}/${name}.zip`;
  await zlib.compressFile(wrapper, archive, {});
  if (await zlib.getOriginalSize(archive) !== bytes) { throw new Error('Incomplete shared archive'); }
  await fs.rmdir(wrapper);
  return archive;
}

async function stageShareItem(item: SharedItem, outputDir: string): Promise<SharedItem> {
  const name = shareFileName(item.uri);
  await fs.mkdir(outputDir);
  let src: fs.File;
  try {
    src = await fs.open(item.uri, fs.OpenMode.READ_ONLY);
  } catch (error) {
    // Some providers grant directory traversal without opening a directory fd.
    const path = new fileUri.FileUri(item.uri).path;
    if (!(await fs.lstat(path)).isDirectory()) { throw error as Error; }
    const archive = await archiveDirectory(path, outputDir, name);
    return { kind: 'file', uri: archive, text: '', title: name + '.zip', sourceUri: '' };
  }
  try {
    const stat = await fs.stat(src.fd);
    if (stat.isDirectory()) {
      const archive = await archiveDirectory(src.path, outputDir, name);
      return { kind: 'file', uri: archive, text: '', title: name + '.zip', sourceUri: '' };
    }
    if (!stat.isFile()) { throw new Error('Unreadable shared file'); }
    const dest = `${outputDir}/${name}`;
    await fs.copyFile(src.fd, dest);
    return { kind: item.kind, uri: dest, text: '', title: item.title, sourceUri: item.sourceUri };
  } finally {
    await fs.close(src);
  }
}

// SharedData → 我们的载荷。文件在这一步就复制进沙箱。
async function payloadOf(data: systemShare.SharedData, cacheDir: string): Promise<SharedPayload> {
  const records = data.getRecords();
  if (records.length > MAX_RECORDS) { throw new Error('Too many shared records'); }
  const items: SharedItem[] = [];
  let batch = '';
  try {
    for (const record of records) {
      const like: SharedRecordLike = { utd: record.utd ?? '', uri: record.uri,
        content: record.content, title: record.title };
      const item = itemOf(like, ancestorOf(like.utd));
      if (item === null) { throw new Error('Missing shared record content'); }
      if (item.uri === '') { items.push(item); continue; }
      if (batch === '') {
        const root = `${cacheDir}/${SHARE_STAGING_DIR}`;
        sweepStaging(cacheDir, SHARE_STAGING_DIR, Date.now());
        try {
          await fs.mkdir(root);
        } catch (error) {
          // HarmonyOS returns EEXIST even when mkdir uses its recursive overload.
          if ((error as BusinessError).code !== 13900015) { throw error as Error; }
        }
        batch = await fs.mkdtemp(`${root}/${Date.now()}_XXXXXX`);
      }
      items.push(await stageShareItem(item, `${batch}/${items.length}`));
    }
    return splitPayload(items);
  } catch (error) {
    if (batch !== '') {
      await fs.rmdir(batch).catch((): void => { logE('Failed to remove incomplete share'); });
    }
    throw error as Error;
  }
}

export async function parseShareWant(want: Want, cacheDir: string): Promise<SharedPayload | null> {
  try {
    const payload = await payloadOf(await systemShare.getSharedData(want), cacheDir);
    return payload.caption !== '' || payload.media.length > 0 ? payload : null;
  } catch (error) {
    logE(`ShareInbox.parseShareWant failed: ${(error as BusinessError).code ?? 'invalid share'}`);
    return null;
  }
}

export function parseShareContactId(raw: string): ShareContactTarget {
  const trimmed: string = raw.trim();
  if (trimmed === '') {
    return { chatId: 0, accountSlotId: '' };
  }
  const colon: number = trimmed.lastIndexOf(':');
  if (colon > 0) {
    const slot: string = trimmed.substring(0, colon).trim();
    const id: number = Number.parseInt(trimmed.substring(colon + 1), 10);
    return Number.isNaN(id) ? { chatId: 0, accountSlotId: '' } : { chatId: id, accountSlotId: slot };
  }
  const id: number = Number.parseInt(trimmed, 10);
  return Number.isNaN(id) ? { chatId: 0, accountSlotId: '' } : { chatId: id, accountSlotId: '' };
}

// 意图框架推荐的联系人。用户从分享面板上直接点某个头像时，系统会把那个
// 联系人的 entityId 放进 want——含账号槽位与 chatId。
// 拿不到就返回 { chatId: 0, accountSlotId: '' }，走"进应用自己挑"的路。
export function contactTargetOf(want: Want): Promise<ShareContactTarget> {
  return systemShare.getContactInfo(want).then(
    (info: systemShare.ContactInfo): ShareContactTarget => parseShareContactId(info.contactId ?? '')
  ).catch((): ShareContactTarget => ({ chatId: 0, accountSlotId: '' }));
}

export function contactChatIdOf(want: Want): Promise<number> {
  return contactTargetOf(want).then((t: ShareContactTarget): number => t.chatId);
}
