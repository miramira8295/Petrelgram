import { SharedItem, SharedPayload, extensionOf } from './sharedContent';
import { PENDING_MEDIA_MAX } from './pendingMedia';
import { directShareSteps } from './directSharePlan';

export type ShareContentCategory =
  'text' | 'link' | 'photos' | 'videos' | 'media' | 'files' | 'audios' | 'mixed';

export type SharePrimaryActionKind =
  'disabled' | 'edit' | 'send_files' | 'send_audios' | 'send_files_and_edit' |
  'confirm_capacity' | 'direct_send' | 'retry_send' | 'check_chat';

export type ShareTargetSendStatus =
  'pending' | 'sending' | 'submitted' | 'failed' | 'uncertain';

export interface ShareSummaryModel {
  category: ShareContentCategory;
  totalCount: number;
  photoCount: number;
  videoCount: number;
  fileCount: number;
  audioCount: number;
  stageableMedia: SharedItem[];
  immediateMedia: SharedItem[];
  firstThumbUri: string;
  firstReadableName: string;
  caption: string;
  hasStageable: boolean;
  hasImmediate: boolean;
  isMixed: boolean;
  hasLink: boolean;
  batchCountForDirect: number;
}

export interface SharePrimaryActionState {
  kind: SharePrimaryActionKind;
  labelKey: string;
  arrow: 'none' | 'right' | 'up' | 'chevron';
  enabled: boolean;
  hintKey: string;
  hintCount: number;
}

export interface ShareCapacityPlan {
  maxSlots: number;
  existingKnown: boolean;
  existingCount: number;
  remainingSlots: number;
  incomingCount: number;
  willAdd: SharedItem[];
  willDrop: SharedItem[];
  zeroSlots: boolean;
  mixedCaptionNeedsConfirm: boolean;
}

export interface ShareTargetProgressRow {
  chatId: number;
  title: string;
  avatarPath: string;
  initials: string;
  isSavedMessages: boolean;
  status: ShareTargetSendStatus;
  errorMessage: string;
}

// 活跃根会话当前已暂存的附件数登记表：按页面实例 ownerId 隔离登记，
// 避免同 chatId 子话题销毁或旧保活页覆盖/清零当前活跃主会话的真实余量；
// 绝不猜测未打开会话的已有暂存数。
interface StagedCountEntry {
  chatId: number;
  count: number;
  order: number;
}

const activeStagedByOwner: Map<string, StagedCountEntry> = new Map<string, StagedCountEntry>();
let stagedReportOrder: number = 0;

export function reportChatStagedMediaCount(chatId: number, count: number, ownerId: string = ''): void {
  if (chatId === 0) { return; }
  const normalized: number = Math.max(0, Math.floor(count));
  if (ownerId === '') {
    const legacyKey: string = `legacy:${chatId}`;
    if (normalized <= 0) {
      activeStagedByOwner.delete(legacyKey);
    } else {
      activeStagedByOwner.set(legacyKey, { chatId, count: normalized, order: ++stagedReportOrder });
    }
    return;
  }
  activeStagedByOwner.set(ownerId, { chatId, count: normalized, order: ++stagedReportOrder });
}

export function clearChatStagedMediaCount(chatId: number, ownerId: string = ''): void {
  if (ownerId !== '') {
    activeStagedByOwner.delete(ownerId);
    return;
  }
  const toDelete: string[] = [];
  activeStagedByOwner.forEach((entry: StagedCountEntry, key: string): void => {
    if (entry.chatId === chatId) { toDelete.push(key); }
  });
  for (let i: number = 0; i < toDelete.length; i++) {
    activeStagedByOwner.delete(toDelete[i]);
  }
}

export function knownChatStagedMediaCount(chatId: number): number | null {
  let latest: StagedCountEntry | null = null;
  activeStagedByOwner.forEach((entry: StagedCountEntry): void => {
    if (entry.chatId !== chatId) { return; }
    if (latest === null || entry.order > latest.order) {
      latest = entry;
    }
  });
  return latest !== null ? (latest as StagedCountEntry).count : null;
}

// 从 SharedItem 提取安全可读名称（绝不暴露沙箱 cacheDir 路径）。
export function readableSharedItemName(item: SharedItem): string {
  const cleanTitle: string = item.title.trim();
  if (cleanTitle !== '' && cleanTitle.indexOf('/') < 0 && cleanTitle.indexOf('\\') < 0) {
    return cleanTitle;
  }
  const rawUri: string = item.uri.split(/[?#]/)[0].replace(/\/+$/, '');
  const slash: number = rawUri.lastIndexOf('/');
  const base: string = slash >= 0 ? rawUri.substring(slash + 1) : rawUri;
  try {
    const decoded: string = decodeURIComponent(base);
    if (decoded !== '' && decoded.indexOf('/') < 0) {
      return decoded;
    }
  } catch (_e) { /* 保留原 basename */ }
  if (base !== '') { return base; }
  const ext: string = extensionOf(item.uri).toUpperCase();
  return ext !== '' ? ext : item.kind;
}

function containsUrl(text: string): boolean {
  return /https?:\/\/\S+/i.test(text);
}

export function summarizeSharedPayload(payload: SharedPayload | null): ShareSummaryModel {
  if (payload === null) {
    return {
      category: 'text',
      totalCount: 0,
      photoCount: 0,
      videoCount: 0,
      fileCount: 0,
      audioCount: 0,
      stageableMedia: [],
      immediateMedia: [],
      firstThumbUri: '',
      firstReadableName: '',
      caption: '',
      hasStageable: false,
      hasImmediate: false,
      isMixed: false,
      hasLink: false,
      batchCountForDirect: 0
    };
  }
  const stageableMedia: SharedItem[] = [];
  const immediateMedia: SharedItem[] = [];
  let photoCount: number = 0;
  let videoCount: number = 0;
  let fileCount: number = 0;
  let audioCount: number = 0;
  let firstThumbUri: string = '';

  for (let i: number = 0; i < payload.media.length; i++) {
    const item: SharedItem = payload.media[i];
    if (item.kind === 'image') {
      photoCount++;
      stageableMedia.push(item);
      if (firstThumbUri === '' && item.uri !== '') {
        firstThumbUri = item.uri;
      }
    } else if (item.kind === 'video') {
      videoCount++;
      stageableMedia.push(item);
    } else if (item.kind === 'audio') {
      audioCount++;
      immediateMedia.push(item);
    } else {
      fileCount++;
      immediateMedia.push(item);
    }
  }

  const hasStageable: boolean = stageableMedia.length > 0;
  const hasImmediate: boolean = immediateMedia.length > 0;
  const isMixed: boolean = hasStageable && hasImmediate;
  const hasLink: boolean = containsUrl(payload.caption);

  let category: ShareContentCategory = 'text';
  if (payload.media.length === 0) {
    category = hasLink ? 'link' : 'text';
  } else if (isMixed) {
    category = 'mixed';
  } else if (hasStageable) {
    if (videoCount === 0) { category = 'photos'; }
    else if (photoCount === 0) { category = 'videos'; }
    else { category = 'media'; }
  } else if (fileCount === 0) {
    category = 'audios';
  } else if (audioCount === 0) {
    category = 'files';
  } else {
    category = 'mixed';
  }

  const firstReadableName: string = payload.media.length > 0
    ? readableSharedItemName(payload.media[0])
    : '';
  const steps = directShareSteps(payload);

  return {
    category,
    totalCount: payload.media.length,
    photoCount,
    videoCount,
    fileCount,
    audioCount,
    stageableMedia,
    immediateMedia,
    firstThumbUri,
    firstReadableName,
    caption: payload.caption,
    hasStageable,
    hasImmediate,
    isMixed,
    hasLink,
    batchCountForDirect: steps.length
  };
}

export function computeShareCapacityPlan(
  summary: ShareSummaryModel,
  knownExistingStaged: number | null
): ShareCapacityPlan {
  const existingKnown: boolean = knownExistingStaged !== null;
  const existingCount: number = existingKnown ? Math.max(0, Math.min(PENDING_MEDIA_MAX, knownExistingStaged!)) : 0;
  const remainingSlots: number = Math.max(0, PENDING_MEDIA_MAX - existingCount);
  const incoming: SharedItem[] = summary.stageableMedia;
  const willAdd: SharedItem[] = incoming.slice(0, remainingSlots);
  const willDrop: SharedItem[] = incoming.slice(remainingSlots);
  const zeroSlots: boolean = incoming.length > 0 && remainingSlots === 0;
  const mixedCaptionNeedsConfirm: boolean = summary.isMixed && zeroSlots && summary.caption.trim() !== '';

  return {
    maxSlots: PENDING_MEDIA_MAX,
    existingKnown,
    existingCount,
    remainingSlots,
    incomingCount: incoming.length,
    willAdd,
    willDrop,
    zeroSlots,
    mixedCaptionNeedsConfirm
  };
}

export function needsSingleTargetCapacityConfirm(
  summary: ShareSummaryModel,
  knownExistingStaged: number | null
): boolean {
  if (!summary.hasStageable) { return false; }
  const plan: ShareCapacityPlan = computeShareCapacityPlan(summary, knownExistingStaged);
  return plan.willDrop.length > 0 || plan.zeroSlots;
}

// 底部动态主按钮状态机（严格对齐 UED README 主按钮表）。
export function computeSharePrimaryAction(
  summary: ShareSummaryModel,
  selectedCount: number,
  hasActiveMultiTask: boolean,
  hasUncertainTargets: boolean,
  hasRetryableTargets: boolean,
  singleTargetExistingStaged: number | null
): SharePrimaryActionState {
  if (hasActiveMultiTask) {
    if (hasUncertainTargets && !hasRetryableTargets) {
      return {
        kind: 'check_chat',
        labelKey: 'ss_btn_open_chat_check',
        arrow: 'none',
        enabled: true,
        hintKey: '',
        hintCount: 0
      };
    }
    if (selectedCount > 0 && hasRetryableTargets) {
      return {
        kind: 'retry_send',
        labelKey: 'ss_btn_retry_send',
        arrow: 'up',
        enabled: true,
        hintKey: 'ss_hint_retry_only_remaining',
        hintCount: 0
      };
    }
  }

  if (selectedCount === 0) {
    return {
      kind: 'disabled',
      labelKey: 'ss_btn_continue',
      arrow: 'right',
      enabled: false,
      hintKey: '',
      hintCount: 0
    };
  }

  if (selectedCount >= 2) {
    const multiBatchPhotos: boolean = summary.stageableMedia.length > PENDING_MEDIA_MAX && !summary.hasImmediate;
    return {
      kind: 'direct_send',
      labelKey: 'ss_btn_direct_send',
      arrow: 'up',
      enabled: true,
      hintKey: multiBatchPhotos ? 'ss_hint_multi_batch_direct' : 'ss_hint_multi_direct',
      hintCount: multiBatchPhotos ? summary.stageableMedia.length : 0
    };
  }

  // selectedCount === 1
  if (needsSingleTargetCapacityConfirm(summary, singleTargetExistingStaged)) {
    return {
      kind: 'confirm_capacity',
      labelKey: summary.videoCount > 0 ? 'ss_btn_confirm_media' : 'ss_btn_confirm_photos',
      arrow: 'chevron',
      enabled: true,
      hintKey: 'ss_hint_capacity_confirm',
      hintCount: PENDING_MEDIA_MAX
    };
  }

  if (summary.isMixed) {
    return {
      kind: 'send_files_and_edit',
      labelKey: 'ss_btn_send_files_and_continue',
      arrow: 'up',
      enabled: true,
      hintKey: summary.audioCount > 0 ? 'ss_hint_mixed_files_audio_and_media' : 'ss_hint_mixed_files_and_media',
      hintCount: 0
    };
  }

  if (summary.hasImmediate) {
    const onlyAudio: boolean = summary.fileCount === 0 && summary.audioCount > 0;
    return {
      kind: onlyAudio ? 'send_audios' : 'send_files',
      labelKey: onlyAudio ? 'ss_btn_send_audio' : 'ss_btn_send_file',
      arrow: 'up',
      enabled: true,
      hintKey: 'ss_hint_immediate_and_open',
      hintCount: 0
    };
  }

  return {
    kind: 'edit',
    labelKey: 'ss_btn_enter_chat_edit',
    arrow: 'right',
    enabled: true,
    hintKey: '',
    hintCount: 0
  };
}

// 过滤掉不可加入的超额图/视频项（当用户在容量确认页明确确认「仅加入前 N 张并编辑」时调用）。
export function trimPayloadForSingleStage(
  payload: SharedPayload,
  maxStageable: number,
  dropCaptionWhenNoStageable: boolean = false
): SharedPayload {
  const safeMax: number = Math.max(0, Math.floor(maxStageable));
  let keptStageable: number = 0;
  const nextMedia: SharedItem[] = [];
  for (let i: number = 0; i < payload.media.length; i++) {
    const item: SharedItem = payload.media[i];
    if (item.kind === 'image' || item.kind === 'video') {
      if (keptStageable < safeMax) {
        keptStageable++;
        nextMedia.push(item);
      }
    } else {
      nextMedia.push(item);
    }
  }
  const nextCaption: string = (dropCaptionWhenNoStageable && keptStageable === 0) ? '' : payload.caption;
  return { caption: nextCaption, media: nextMedia };
}
