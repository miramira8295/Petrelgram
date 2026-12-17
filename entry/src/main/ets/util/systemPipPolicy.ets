/**
 * Pure policy helpers for coordinating system Picture-in-Picture (PiP) across
 * 1:1 calls, live streams / voice rooms, and media video playback.
 *
 * Kept dependency-free so Hypium unit tests run without HarmonyOS UI/window kits.
 */

export type SystemPipKind = 'call_video' | 'call_voice' | 'live_video' | 'live_audio' | 'video';

export type SystemPipCloseAction = 'hide_only' | 'leave' | 'pause';

export interface PipDimensions {
  width: number;
  height: number;
}

const DEFAULT_PIP_WIDTH = 1280;
const DEFAULT_PIP_HEIGHT = 720;
const AUDIO_CARD_WIDTH = 640;
const AUDIO_CARD_HEIGHT = 360;
const MIN_PIP_DIMENSION = 120;
const MAX_PIP_DIMENSION = 1920;
const MIN_PIP_RATIO = 9 / 21;
const MAX_PIP_RATIO = 21 / 9;

export function pipPriorityOf(kind: SystemPipKind): number {
  if (kind === 'call_video' || kind === 'call_voice') {
    return 300;
  }
  if (kind === 'live_video' || kind === 'live_audio') {
    return 200;
  }
  return 100;
}

export function canPreemptPip(activeKind: SystemPipKind | null, candidateKind: SystemPipKind): boolean {
  if (activeKind === null) {
    return true;
  }
  return pipPriorityOf(candidateKind) >= pipPriorityOf(activeKind);
}

export function normalizePipDimensions(width: number, height: number, isAudioCard: boolean): PipDimensions {
  if (isAudioCard) {
    return { width: AUDIO_CARD_WIDTH, height: AUDIO_CARD_HEIGHT };
  }
  if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
    return { width: DEFAULT_PIP_WIDTH, height: DEFAULT_PIP_HEIGHT };
  }
  let ratio = width / height;
  if (ratio < MIN_PIP_RATIO) {
    ratio = MIN_PIP_RATIO;
  } else if (ratio > MAX_PIP_RATIO) {
    ratio = MAX_PIP_RATIO;
  }
  let targetW = Math.round(width);
  let targetH = Math.round(height);
  if (ratio !== width / height) {
    if (width >= height) {
      targetH = Math.round(targetW / ratio);
    } else {
      targetW = Math.round(targetH * ratio);
    }
  }
  if (targetW < MIN_PIP_DIMENSION || targetH < MIN_PIP_DIMENSION) {
    if (ratio >= 1) {
      targetH = MIN_PIP_DIMENSION;
      targetW = Math.round(targetH * ratio);
    } else {
      targetW = MIN_PIP_DIMENSION;
      targetH = Math.round(targetW / ratio);
    }
  }
  if (targetW > MAX_PIP_DIMENSION || targetH > MAX_PIP_DIMENSION) {
    if (ratio >= 1) {
      targetW = MAX_PIP_DIMENSION;
      targetH = Math.max(MIN_PIP_DIMENSION, Math.round(targetW / ratio));
    } else {
      targetH = MAX_PIP_DIMENSION;
      targetW = Math.max(MIN_PIP_DIMENSION, Math.round(targetH * ratio));
    }
  }
  return { width: Math.max(1, targetW), height: Math.max(1, targetH) };
}

export function shouldKeepVideoPlayingInBackground(
  embedded: boolean,
  appOnly: boolean,
  bgPlaySetting: boolean,
  pipActive: boolean
): boolean {
  if (embedded) {
    return false;
  }
  if (pipActive) {
    return true;
  }
  return !appOnly && bgPlaySetting;
}

export function pipCloseActionOf(kind: SystemPipKind): SystemPipCloseAction {
  if (kind === 'call_video' || kind === 'call_voice') {
    return 'hide_only';
  }
  if (kind === 'live_video' || kind === 'live_audio') {
    return 'leave';
  }
  return 'pause';
}

export type HeadlessPipStopAction = 'restore' | 'leave' | 'ignore';

export function decideHeadlessLivePipStopAction(
  restored: boolean,
  startingPip: boolean,
  restoringToFullPage: boolean,
  takingSession: boolean,
  closing: boolean
): HeadlessPipStopAction {
  if (startingPip || restoringToFullPage || takingSession || closing) {
    return 'ignore';
  }
  return restored ? 'restore' : 'leave';
}

export function shouldBindLivePageSurface(pipActive: boolean): boolean {
  return !pipActive;
}
