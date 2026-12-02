import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';

function draftPath(directory: string, chatId: number, scope: string): string {
  if (directory === '' || !Number.isSafeInteger(chatId) || chatId === 0 ||
    !/^(chat|(direct|forum|thread):-?[0-9]+)$/.test(scope)) {
    throw new Error('Invalid long post draft scope');
  }
  return `${directory}/markdown_post_drafts/${chatId}_${scope.replace(':', '_')}.md`;
}

// The captured account database directory follows the account's lifetime,
// including removal. Keep long post source independent of TDLib's text draft.
export function loadMarkdownPostDraft(directory: string, chatId: number, scope: string): string {
  const path = draftPath(directory, chatId, scope);
  try { return fileIo.accessSync(path) ? fileIo.readTextSync(path) : ''; }
  catch (error) {
    if ((error as BusinessError).code === 13900002) { return ''; }
    throw error as Error;
  }
}

function removeIfPresent(path: string): void {
  try { fileIo.unlinkSync(path); }
  catch (error) { if ((error as BusinessError).code !== 13900002) { throw error as Error; } }
}

export function saveMarkdownPostDraft(directory: string, chatId: number, scope: string, source: string): void {
  const path = draftPath(directory, chatId, scope);
  if (source === '') {
    removeIfPresent(path);
    return;
  }
  const folder = `${directory}/markdown_post_drafts`;
  try { fileIo.mkdirSync(folder); }
  catch (error) { if ((error as BusinessError).code !== 13900015) { throw error as Error; } }
  const temp = `${path}.${util.generateRandomUUID(true)}.tmp`;
  const bytes = new util.TextEncoder().encodeInto(source);
  let staged = false;
  try {
    const file = fileIo.openSync(temp, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    staged = true;
    try {
      if (fileIo.writeSync(file.fd, bytes.buffer as ArrayBuffer) !== bytes.byteLength) {
        throw new Error('Incomplete long post draft write');
      }
      fileIo.fsyncSync(file.fd);
    } finally { fileIo.closeSync(file); }
    try { fileIo.renameSync(temp, path); }
    catch (error) {
      if ((error as BusinessError).code !== 13900015) { throw error as Error; }
      fileIo.moveFileSync(temp, path, 0);
    }
    staged = false;
  } finally {
    if (staged) { removeIfPresent(temp); }
  }
}
