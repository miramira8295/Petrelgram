import { CachedImage } from '../common/CachedImage';
import { CachedImageSpec, CachedImageSpecCache } from '../../util/cachedImageSpec';
import { DrawnMediaPlaceholder } from './DrawnMediaPlaceholder';
import { DrawnMediaControl } from './DrawnMediaControl';
import { textMeasureEnvironment } from '../../util/textMeasureCache';
import { DrawnLoadingSpinner } from './DrawnLoadingSpinner';
import { MessageEntry } from '../../store/MessageEntry';
import { ChatEnvMirror, chatEnv } from '../../util/chatEnvMirror';
import { TgsStickerView } from './TgsStickerView';
import { SmartLoopVideo } from '../common/SmartLoopVideo';
import { animationDurationFor, scrollActiveNow } from '../../util/scrollEffects';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { str } from '../../util/strings';
import { progressForOr, subscribeProgress } from '../../util/mediaProgressChannel';
import { subscribeThumbPath, thumbPathFor } from '../../util/mediaThumbChannel';
import { AlbumGroup } from '../../util/collapseAlbums';
import { MessageBubbleActions, MessageBubbleRenderData } from './ReusableMessageBubble';
import { stickerFramesCached } from '../../services/stickerFrameIndex';
import { MessageBubbleContext, MessageBubbleShell } from './MessageBubbleShell';

interface DrawnStickerStatusSpec { failed: boolean; percent: number; }

const STICKER_MAX: number = 160;

// 贴纸与独立表情的完整行入口：下载、播放回退和省电策略在此归属。
@ComponentV2
export struct StickerMessageBubble {
  @Require @Param msg: MessageEntry;
  @Require @Param group: AlbumGroup;
  @Require @Param data: MessageBubbleRenderData;
  @Require @Param actions: MessageBubbleActions;
  @Param contentMax: number = 160;
  @Param contentOnly: boolean = false;
  @Event onClaim: () => boolean = (): boolean => true;
  @Param nowSec: number = 0;
  @Param jumpFocus: number = 0;
  @Param leaving: number = 0;
  private imageSpecs: CachedImageSpecCache = new CachedImageSpecCache();
  private statusPainter: DrawnMediaControl = new DrawnMediaControl();
  @Computed private get decorationEnvironment(): string {
    return `${this.env.appearanceEpoch}:${this.env.langEpoch}:${textMeasureEnvironment.epoch}`;
  }
  private context: MessageBubbleContext = new MessageBubbleContext();
  private env: ChatEnvMirror = chatEnv;
  @Local private stickerPlaybackFailed: boolean = false;
  @Local private premiumReplayToken: number = 0;
  private contentRowId: number = 0;
  private contentType: string = '';
  private contentFileId: number = 0;
  private contentFormat: string = '';
  private contentPath: string = '';

  private syncContentIdentity(): void {
    const resolvedStickerPath: string = this.resolvedStickerPath();
    if (this.contentRowId !== this.msg.rowId || this.contentType !== this.msg.contentType ||
      this.contentFileId !== this.msg.stickerFileId || this.contentFormat !== this.msg.stickerFormat ||
      this.contentPath !== resolvedStickerPath) {
      this.contentRowId = this.msg.rowId;
      this.contentType = this.msg.contentType;
      this.contentFileId = this.msg.stickerFileId;
      this.contentFormat = this.msg.stickerFormat;
      this.contentPath = resolvedStickerPath;
      if (this.stickerPlaybackFailed) { this.stickerPlaybackFailed = false; }
    }
  }

  private releaseContent(): void {
    this.detachMessageChannels();
  }

  private channelGeneration: number = 0;
  private attachedRowId: number = 0;
  private attachedPhotoFileId: number = 0;
  @Local private livePhotoProgress: number = 0;
  @Local private livePhotoPath: string = '';
  private unsubPhotoProgress: (() => void) | null = null;
  private unsubPhotoPath: (() => void) | null = null;
  private attachedStickerFileId: number = 0;
  @Local private liveStickerProgress: number = 0;
  @Local private liveStickerPath: string = '';
  private unsubStickerProgress: (() => void) | null = null;
  private unsubStickerPath: (() => void) | null = null;

  private attachMessageChannels(message: MessageEntry): void {
    this.detachMessageChannels();
    this.premiumReplayToken = 0;
    this.seedLiveMedia(message);
    // 身份必须在种子落位后再同步，确保 resolvedStickerPath 与 attachedStickerFileId 对齐。
    this.attachedRowId = message.rowId;
    this.attachedPhotoFileId = message.photoFileId;
    this.attachedStickerFileId = message.stickerFileId;
    this.syncContentIdentity();
    const generation = this.channelGeneration;
    if (message.photoFileId !== 0) {
      this.unsubPhotoProgress = subscribeProgress(message.photoFileId,
        (percent: number): void => { if (generation === this.channelGeneration) { this.livePhotoProgress = percent; } });
      // MessageStore 对 photoFileId 完成只发旁路 mediaThumbChannel、不再 notifySoon()；
      // 静态 WebP 贴纸与动图贴纸缩略图都走 photoFileId，必须订阅该通道才能实时出图。
      this.unsubPhotoPath = subscribeThumbPath(message.photoFileId,
        (path: string): void => {
          if (generation === this.channelGeneration && path !== '' && this.livePhotoPath !== path) {
            this.livePhotoPath = path;
          }
        });
      const seededPhoto: string = thumbPathFor(message.photoFileId);
      if (seededPhoto !== '' && this.livePhotoPath !== seededPhoto) {
        this.livePhotoPath = seededPhoto;
      }
    }
    if (message.stickerFileId !== 0) {
      this.unsubStickerProgress = subscribeProgress(message.stickerFileId,
        (percent: number): void => { if (generation === this.channelGeneration) { this.liveStickerProgress = percent; } });
      // TGS 源文件下载完成时 MessageStore 也会同步发布到 mediaThumbChannel，订阅后即便
      // notifySoon 处于滚动/首屏合并窗也能零等待开播。
      if (message.stickerFormat === 'tgs') {
        this.unsubStickerPath = subscribeThumbPath(message.stickerFileId,
          (path: string): void => {
            if (generation === this.channelGeneration && path !== '' && this.liveStickerPath !== path) {
              this.liveStickerPath = path;
              this.syncContentIdentity();
            }
          });
        const seededSticker: string = thumbPathFor(message.stickerFileId);
        if (seededSticker !== '' && this.liveStickerPath !== seededSticker) {
          this.liveStickerPath = seededSticker;
        }
      }
    }
  }

  private seedLiveMedia(message: MessageEntry): void {
    this.livePhotoProgress = progressForOr(message.photoFileId, message.photoProgress);
    this.liveStickerProgress = progressForOr(message.stickerFileId, message.stickerProgress);
    this.livePhotoPath = message.photoPath !== ''
      ? message.photoPath
      : (message.photoFileId !== 0 ? thumbPathFor(message.photoFileId) : '');
    this.liveStickerPath = message.stickerPath !== ''
      ? message.stickerPath
      : (message.stickerFormat === 'tgs' && message.stickerFileId !== 0 ? thumbPathFor(message.stickerFileId) : '');
  }

  private resolvedPhotoPath(): string {
    if (this.msg.photoPath !== '') {
      return this.msg.photoPath;
    }
    if (this.attachedPhotoFileId === this.msg.photoFileId && this.livePhotoPath !== '') {
      return this.livePhotoPath;
    }
    return this.msg.photoFileId !== 0 ? thumbPathFor(this.msg.photoFileId) : '';
  }

  private resolvedStickerPath(): string {
    if (this.msg.stickerPath !== '') {
      return this.msg.stickerPath;
    }
    if (this.attachedStickerFileId === this.msg.stickerFileId && this.liveStickerPath !== '') {
      return this.liveStickerPath;
    }
    return this.msg.stickerFormat === 'tgs' && this.msg.stickerFileId !== 0
      ? thumbPathFor(this.msg.stickerFileId) : '';
  }

  private stickerSourceReady(): boolean {
    return this.resolvedStickerPath() !== '' ||
      (this.msg.stickerFormat === 'webm' && this.webmFramesCached());
  }

  private needsStickerSourceBadge(): boolean {
    if (this.msg.stickerFileId === 0 || this.stickerSourceReady()) {
      return false;
    }
    // 动效关闭/省电态且静态缩略图已到位时展示缩略图即终态，不再挂动图源加载圈。
    if (this.stickerAnimationSuspended() && this.resolvedPhotoPath() !== '') {
      return false;
    }
    return true;
  }

  private detachMessageChannels(): void {
    this.channelGeneration++;
    if (this.unsubPhotoProgress !== null) {
      this.unsubPhotoProgress();
      this.unsubPhotoProgress = null;
    }
    if (this.unsubPhotoPath !== null) {
      this.unsubPhotoPath();
      this.unsubPhotoPath = null;
    }
    if (this.unsubStickerProgress !== null) {
      this.unsubStickerProgress();
      this.unsubStickerProgress = null;
    }
    if (this.unsubStickerPath !== null) {
      this.unsubStickerPath();
      this.unsubStickerPath = null;
    }
    this.attachedRowId = 0;
    this.attachedPhotoFileId = 0;
    this.attachedStickerFileId = 0;
    this.livePhotoPath = '';
    this.liveStickerPath = '';
    this.premiumReplayToken = 0;
  }

  @Monitor('msg')
  onMsgPropChanged(): void {
    if (this.attachedRowId !== this.msg.rowId ||
      this.attachedPhotoFileId !== this.msg.photoFileId ||
      this.attachedStickerFileId !== this.msg.stickerFileId) {
      this.attachMessageChannels(this.msg);
    } else {
      this.seedLiveMedia(this.msg);
      this.syncContentIdentity();
    }
  }

  aboutToAppear(): void { this.attachMessageChannels(this.msg); }
  aboutToReuse(): void { this.attachMessageChannels(this.msg); }
  aboutToDisappear(): void { this.releaseContent(); }
  aboutToRecycle(): void { this.releaseContent(); }

  private claimContent(): boolean {
    return !this.context.gestureClaimed && (!this.contentOnly || this.onClaim());
  }
  private playbackFailure(): () => void {
    const rowId = this.msg.rowId, fileId = this.msg.stickerFileId, path = this.resolvedStickerPath();
    const generation = this.channelGeneration;
    return (): void => {
      if (generation === this.channelGeneration && rowId === this.msg.rowId &&
        fileId === this.msg.stickerFileId && path === this.resolvedStickerPath()) { this.stickerPlaybackFailed = true; }
    };
  }

  private accent(): ResourceColor {
    return this.env.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private effectDuration(duration: number): number {
    return animationDurationFor(
      this.env.chatEffects && this.env.messageEffects && !this.env.powerSaving,
      scrollActiveNow(), duration);
  }

  @Builder
  stickerStatusBadge($$: DrawnStickerStatusSpec) {
    Stack() {
      if (!$$.failed && $$.percent <= 0) { DrawnLoadingSpinner({ ringSize: 17, ringColor: '#FFFFFF' }); }
    }
    .width(30).height(30)
    .drawModifier(this.statusPainter.bind(this.getUIContext(), this.decorationEnvironment, 30,
      '#78000000', '#FFFFFF', $$.failed ? 'retry' : '', $$.failed ? 0 : $$.percent))
    .accessibilityText($$.failed ? $r('app.string.mb_sticker_failed') : $r('app.string.mb_sticker_loading'));
  }

  @Builder
  stickerUnavailable() {
    DrawnMediaPlaceholder({ primary: '!', secondaryKey: 'mb_sticker_unavailable', primarySize: 24,
      boxWidth: this.stickerW(), boxHeight: this.stickerH(), tone: '#12000000', cornerRadius: 18 });
  }

  @Builder
  stickerPausedFallback() {
    if (this.msg.text !== '') {
      DrawnMediaPlaceholder({ primary: this.msg.text, primarySize: this.msg.isEmojiSticker ? 52 : 42, primaryColor: COLOR_TEXT_PRIMARY,
        boxWidth: this.stickerW(), boxHeight: this.stickerH() });
    } else {
      DrawnMediaPlaceholder({ primary: 'Ⅱ', secondaryKey: 'mb_animation_paused', primarySize: 21,
        boxWidth: this.stickerW(), boxHeight: this.stickerH(), gap: 5 });
    }
  }

  private stickerImageSpec(path: string): CachedImageSpec {
    return this.imageSpecs.prepare({ path, boxWidth: this.stickerW(), boxHeight: this.stickerH(), fit: ImageFit.Contain,
      drawOnCanvas: true, opaque: false, sourceKey: `${this.data.chatId}:${this.msg.rowId}:${this.msg.stickerFileId || this.msg.photoFileId}` });
  }

  private stickerNodeId(): string {
    return `sticker_bubble_${this.data.chatId}_${this.msg.id}`;
  }

  private mirrorPremiumSticker(): boolean {
    return !this.msg.isOutgoing && (this.msg.premiumAnimationFileId ?? 0) > 0;
  }

  private emojiScale(): number {
    return this.contentOnly ? Math.min(1, Math.max(1, this.contentMax) / 72) : 1;
  }

  private stickerW(): number {
    const w = this.msg.photoWidth > 0 ? this.msg.photoWidth : 512;
    const h = this.msg.photoHeight > 0 ? this.msg.photoHeight : 512;
    const side = this.contentOnly ? Math.max(1, Math.min(this.msg.isEmojiSticker ? 72 : STICKER_MAX, this.contentMax)) : STICKER_MAX;
    return w >= h ? side : Math.round(side * (w / h));
  }

  private stickerH(): number {
    const w = this.msg.photoWidth > 0 ? this.msg.photoWidth : 512;
    const h = this.msg.photoHeight > 0 ? this.msg.photoHeight : 512;
    const side = this.contentOnly ? Math.max(1, Math.min(this.msg.isEmojiSticker ? 72 : STICKER_MAX, this.contentMax)) : STICKER_MAX;
    return h >= w ? side : Math.round(side * (h / w));
  }

  private webmFramesCached(): boolean {
    return stickerFramesCached(this.msg.stickerUniqueId,
      Math.max(this.getUIContext().vp2px(this.stickerW()), this.getUIContext().vp2px(this.stickerH())), this.msg.isEmojiSticker);
  }

  private stickerAnimationSuspended(): boolean {
    if (this.msg.stickerFormat !== 'tgs' && this.msg.stickerFormat !== 'webm') {
      return false;
    }
    if (this.env.powerSaving || this.env.reduceAnim) {
      return true;
    }
    if (this.msg.isEmojiSticker) {
      return !this.env.animatedEmoji || !this.env.emojiChat;
    }
    return !this.env.stickers || !this.env.stickerAutoplay;
  }

  @Builder
  content() {
    if (this.msg.contentType === 'emoji' || this.msg.contentType === 'customEmoji') {
      // Keep the Unicode alternative visible while a custom emoji resolves;
      // a small corner state communicates loading without replacing it.
      Stack() {
        if (this.msg.text !== '') {
          DrawnMediaPlaceholder({ primary: this.msg.text,
            primarySize: (this.msg.contentType === 'customEmoji' ? 52 : 56) * this.emojiScale(), primaryColor: COLOR_TEXT_PRIMARY,
            boxWidth: 72 * this.emojiScale(), boxHeight: 68 * this.emojiScale() });
        } else {
          DrawnMediaPlaceholder({ primaryKey: 'mb_emoji_unavailable', primarySize: 12,
            boxWidth: 72 * this.emojiScale(), boxHeight: 68 * this.emojiScale() });
        }
        if (this.msg.contentType === 'customEmoji') {
          Column() {
            if (this.msg.photoFailed) {
              this.stickerStatusBadge({ failed: true, percent: 0 });
            } else {
              DrawnLoadingSpinner({ ringSize: 14, ringColor: this.accent() })
                .backgroundColor('#CCFFFFFF').borderRadius(9).padding(2);
            }
          }
          .width('100%').height('100%')
          .padding({ right: 1, top: 1 })
          .justifyContent(FlexAlign.Start)
          .alignItems(HorizontalAlign.End);
        }
      }
      .width(72 * this.emojiScale()).height(68 * this.emojiScale())
      .alignContent(Alignment.Center)
      .onClick(() => {
        if (!this.claimContent()) { return; }
        if (this.msg.contentType === 'customEmoji' && this.msg.photoFailed) {
          this.actions.onStickerRetry(this.msg.id);
        }
      })
      .accessibilityText(this.msg.contentType === 'customEmoji'
        ? (this.msg.photoFailed ? str('mb_custom_emoji_failed') : str('mb_custom_emoji_loading'))
        : this.msg.text);
    } else if (this.msg.contentType === 'sticker') {
      Stack() {
        if (this.stickerAnimationSuspended() && this.resolvedPhotoPath() === '') {
          this.stickerPausedFallback();
        } else if (this.stickerPlaybackFailed && this.resolvedPhotoPath() !== '') {
          CachedImage({ spec: this.stickerImageSpec(this.resolvedPhotoPath()) })
            .scale({ x: this.mirrorPremiumSticker() ? -1 : 1, y: 1 });
        } else if (this.stickerAnimationSuspended() && this.resolvedPhotoPath() !== '') {
          CachedImage({ spec: this.stickerImageSpec(this.resolvedPhotoPath()) })
            .scale({ x: this.mirrorPremiumSticker() ? -1 : 1, y: 1 });
        } else if (!this.stickerPlaybackFailed &&
          this.msg.stickerFormat === 'tgs' && this.resolvedStickerPath() !== '') {
          TgsStickerView({ tgsPath: this.resolvedStickerPath(), thumbPath: this.resolvedPhotoPath(),
            boxWidth: this.stickerW(), boxHeight: this.stickerH(),
            powerCategory: this.msg.isEmojiSticker ? 'emojiChat' : 'sticker',
            chatTimeline: true,
            mirrorX: this.mirrorPremiumSticker(),
            replayToken: this.premiumReplayToken,
            onFailed: this.playbackFailure() })
            .hitTestBehavior(HitTestMode.None);
        } else if (!this.stickerPlaybackFailed &&
          this.msg.stickerFormat === 'webm' && (this.resolvedStickerPath() !== '' || this.webmFramesCached())) {
          SmartLoopVideo({ videoPath: this.resolvedStickerPath(), thumbPath: this.resolvedPhotoPath(),
            stickerUid: this.msg.stickerUniqueId,
            boxWidth: this.stickerW(), boxHeight: this.stickerH(),
            powerCategory: this.msg.isEmojiSticker ? 'emojiChat' : 'sticker',
            // 会话里的 webm 贴纸跟 TGS 一样吃滑动闸。以前没传：那时它们全走
            // ijkplayer（独立 surface，不占 UI 线程），而现在走帧序列，一屏
            // 十几张同时往 Canvas 上画，滑动必卡。
            scrollGated: true,
            onPlaybackFailed: this.playbackFailure() })
            .hitTestBehavior(HitTestMode.None);
        } else if (this.resolvedPhotoPath() !== '') {
          CachedImage({ spec: this.stickerImageSpec(this.resolvedPhotoPath()) })
            .scale({ x: this.mirrorPremiumSticker() ? -1 : 1, y: 1 })
            .transition(TransitionEffect.asymmetric(
              TransitionEffect.OPACITY.animation({
                duration: this.effectDuration(180), curve: Curve.EaseOut
              }),
              TransitionEffect.IDENTITY
            ));
        } else if (this.msg.photoFileId === 0 && this.msg.stickerFileId === 0) {
          this.stickerUnavailable();
        } else {
          Stack()
            .width(this.stickerW()).height(this.stickerH())
            .backgroundColor('#10000000').borderRadius(18);
        }

        if (this.needsStickerSourceBadge()) {
          Column() {
            this.stickerStatusBadge({ failed: this.msg.stickerFailed,
              percent: this.liveStickerProgress > 0 ? this.liveStickerProgress : this.livePhotoProgress });
          }
          .width('100%').height('100%')
          .padding({ right: 7, top: 7 })
          .justifyContent(FlexAlign.Start)
          .alignItems(HorizontalAlign.End);
        } else if (this.resolvedPhotoPath() === '' && this.msg.photoFileId !== 0 && !this.stickerSourceReady()) {
          Column() {
            this.stickerStatusBadge({ failed: this.msg.photoFailed, percent: this.livePhotoProgress });
          }
          .width('100%').height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center);
        } else if (this.stickerPlaybackFailed) {
          Column() {
            this.stickerStatusBadge({ failed: true, percent: 0 });
          }
          .width('100%').height('100%')
          .padding({ right: 7, top: 7 })
          .justifyContent(FlexAlign.Start)
          .alignItems(HorizontalAlign.End);
        }
      }
      .id(this.stickerNodeId())
      .width(this.stickerW()).height(this.stickerH())
      .onClick(() => {
        if (!this.claimContent()) { return; }
        if (this.stickerPlaybackFailed) {
          this.stickerPlaybackFailed = false;
          return;
        }
        if (this.msg.stickerFailed || this.msg.photoFailed) {
          this.actions.onStickerRetry(this.msg.id);
          return;
        }
        if ((this.msg.premiumAnimationFileId ?? 0) > 0 && !this.stickerAnimationSuspended()) {
          this.premiumReplayToken++;
          this.actions.onPlayPremiumStickerEffect(this.msg.id, this.stickerNodeId());
          return;
        }
        // 正常状态下点贴纸 = 看它属于哪个合集（官方端的行为）。不属于任何
        // 合集的贴纸（set_id 为 0）点了没有面板可开，保持原来的"无反应"。
        if (this.msg.stickerSetId !== '') {
          this.actions.onViewStickerSet(this.msg.id);
        }
      })
      .accessibilityText(this.msg.stickerFailed || this.msg.photoFailed || this.stickerPlaybackFailed
        ? $r('app.string.mb_sticker_failed') : $r('app.string.sticker_tab'));

    }
  }

  build() {
    if (this.contentOnly) {
      this.content();
    } else {
      MessageBubbleShell({ msg: this.msg, group: this.group, data: this.data, actions: this.actions,
        nowSec: this.nowSec, jumpFocus: this.jumpFocus, leaving: this.leaving, context: this.context }) {
        this.content();
      }
    }
  }
}
