import { searchSegments, SearchSegment, searchHit, searchExcerpt } from '../../util/searchPresentation';
import { DownloadDeleteEffects } from '../../util/downloadDeleteEffects';
import { DissolveDeleteEffect } from '../common/DissolveDeleteEffect';
import { CachedImage } from '../common/CachedImage';
import { StaticMiniThumbnail } from '../common/StaticMiniThumbnail';
import { CachedImageSpecCache } from '../../util/cachedImageSpec';
import {
  isThumbFileFailed, requestMessageThumb, requestThumbFile, ResolvedMsgThumb, subscribeMessageThumb,
  subscribeThumbFileFailed
} from '../../util/downloadCenterThumbStore';
import { publishThumbPath, subscribeThumbPath, thumbPathFor } from '../../util/mediaThumbChannel';
import { formatDuration } from '../../store/StorageApi';
import { formatFileSize } from '../../util/formatFileSize';
import { formatTime } from '../../util/formatTime';
import { monthDay } from '../../util/intlFormat';
import { str } from '../../util/strings';
import { accentSoft, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import {
  DC_KIND_APK, DC_KIND_AUDIO, DC_KIND_PHOTO, DC_KIND_VIDEO, DC_KIND_VOICE, DC_STATE_COMPLETE, DC_STATE_DOWNLOADING,
  DC_STATE_FAILED, DC_STATE_PARTIAL, DC_STATE_PAUSED, DC_STATE_QUEUED, DC_STATE_WAITING_NETWORK, DC_STATE_WAITING_WIFI,
  etaSeconds, progressPercent
} from '../../util/downloadCenterModel';
import { dcKindLabel } from '../../util/downloadCenterLabels';
import {
  DC_ACTION_ALLOW_CELLULAR, DC_ACTION_MORE, DC_ACTION_PAUSE, DC_ACTION_RESUME,
  DC_ACTION_RETRY, DC_ACTION_SAVE, DC_ACTION_SELECT
} from '../../util/downloadCenterRows';
import { DcRowVM } from '../../util/downloadCenterRowVM';
import { posterEligible } from '../../util/videoPoster';
import { posterFor, requestPoster, subscribePoster } from '../../util/videoPosterStore';

// 下载中心卡片里的一行（@ReusableV2 复用，内容走 DcRowVM 的 @Trace 原地刷新）。
// 52vp 缩略图；受保护群来源旁显示盾牌标志；独立「仅缓存 / 已存本地」标签；
// 进行中进度条启用 enableSmoothEffect（未知大小时不展示假百分比）；
// 暂停/继续按钮触发一次 ReplaceSymbolEffect；行末统一「...」打开底部操作抽屉。

const ROW_RADIUS: number = 18;
const THUMB_SIZE: number = 52;
const THUMB_RADIUS: number = 13;
const HAIRLINE: string = '1px';
const BUTTON_SIZE: number = 32;

@ReusableV2
@ComponentV2
export struct DownloadCenterRow {
  private imageCache: CachedImageSpecCache = new CachedImageSpecCache();
  @Require @Param deleteEffects: DownloadDeleteEffects;
  @Require @Param listIndex: number;
  @Local private leaving: number = 0;
  @Local private stateTrigger: number = 0;
  private lastVisualState: string = '';
  private unsubDelete: (() => void) | null = null;
  private attachedDeleteKey: string = '';
  @Param query: string = '';
  @Require @Param row: DcRowVM;
  @Param batch: boolean = false;
  @Event onAction: (itemId: string, action: string) => void = (_itemId: string, _action: string): void => {};

  @Local private thumbPath: string = '';
  @Local private miniThumb: string = '';
  private unsubThumb: (() => void) | null = null;
  private unsubThumbFail: (() => void) | null = null;
  private unsubMsgThumb: (() => void) | null = null;
  private unsubPoster: (() => void) | null = null;
  private attachedThumbKey: string = '';
  private activeThumbFileId: number = 0;
  private messageFallbackStarted: boolean = false;

  aboutToAppear(): void {
    this.lastVisualState = this.row.state;
    this.attachDelete();
    this.attachThumb();
  }

  aboutToDisappear(): void {
    this.detachDelete();
    this.detachThumb();
  }

  aboutToRecycle(): void {
    this.detachDelete();
    this.detachThumb();
  }

  aboutToReuse(): void {
    this.lastVisualState = this.row.state;
    this.attachDelete();
    this.attachThumb();
  }

  @Monitor('row', 'row.path', 'row.thumbFileId', 'row.thumbPath', 'row.miniThumb', 'row.state', 'listIndex')
  onRowChanged(): void {
    if (this.row.state !== this.lastVisualState) {
      this.lastVisualState = this.row.state;
      this.stateTrigger++;
    }
    this.attachDelete();
    this.attachThumb();
  }

  private attachDelete(): void {
    const key = `${this.listIndex}:${this.row.itemId}`;
    const channel = this.deleteEffects.channel(this.listIndex);
    const rowKey = this.deleteEffects.rowKey(this.row.itemId);
    if (this.unsubDelete !== null && this.attachedDeleteKey === key) {
      this.leaving = channel.value(rowKey);
      return;
    }
    this.detachDelete();
    this.attachedDeleteKey = key;
    this.unsubDelete = channel.subscribe(rowKey, (strength: number): void => { this.leaving = strength; });
  }

  private detachDelete(): void {
    this.unsubDelete?.();
    this.unsubDelete = null;
    this.attachedDeleteKey = '';
  }

  private attachThumb(): void {
    const key: string = `${this.row.itemId}|${this.row.path}|${this.row.thumbFileId}|${this.row.thumbPath}|` +
      `${this.row.miniThumb}|${this.row.state}|${this.row.chatId}|${this.row.messageId}`;
    if (key === this.attachedThumbKey) {
      return;
    }
    this.detachThumb();
    this.attachedThumbKey = key;
    this.miniThumb = this.row.miniThumb;
    if (this.row.kind === DC_KIND_PHOTO && this.row.path !== '') {
      return;
    }
    if (this.row.thumbPath !== '') {
      this.thumbPath = this.row.thumbPath;
      if (this.row.thumbFileId > 0) {
        publishThumbPath(this.row.thumbFileId, this.row.thumbPath);
      }
      return;
    }
    if (this.row.thumbFileId > 0) {
      this.bindThumbFile(this.row.thumbFileId, true);
      return;
    }
    if (this.row.chatId !== 0 && this.row.messageId > 0) {
      if (posterEligible(this.row.kind, this.row.state, this.row.path)) {
        const cachedPoster: string = posterFor(this.row.path);
        if (cachedPoster !== '') {
          this.thumbPath = cachedPoster;
        }
      }
      this.startMessageLookup();
      return;
    }
    this.startPosterFallback();
  }

  private bindThumbFile(thumbFileId: number, allowMessageFallback: boolean): void {
    if (thumbFileId <= 0) {
      if (allowMessageFallback && !this.messageFallbackStarted) {
        this.startMessageLookup();
      } else {
        this.startPosterFallback();
      }
      return;
    }
    this.unsubThumb?.();
    this.unsubThumb = null;
    this.unsubThumbFail?.();
    this.unsubThumbFail = null;
    this.activeThumbFileId = thumbFileId;
    const known: string = thumbPathFor(thumbFileId);
    if (known !== '') {
      this.thumbPath = known;
      return;
    }
    if (isThumbFileFailed(thumbFileId)) {
      this.handleThumbFileFailure(allowMessageFallback);
      return;
    }
    this.unsubThumb = subscribeThumbPath(thumbFileId, (path: string): void => {
      if (this.activeThumbFileId === thumbFileId && path !== '') {
        this.thumbPath = path;
      }
    });
    this.unsubThumbFail = subscribeThumbFileFailed(thumbFileId, (failedId: number): void => {
      if (this.activeThumbFileId === failedId && this.thumbPath === '') {
        this.handleThumbFileFailure(allowMessageFallback);
      }
    });
    requestThumbFile(thumbFileId);
  }

  private handleThumbFileFailure(allowMessageFallback: boolean): void {
    if (allowMessageFallback && !this.messageFallbackStarted && this.row.chatId !== 0 && this.row.messageId > 0) {
      this.startMessageLookup();
    } else {
      this.startPosterFallback();
    }
  }

  private startMessageLookup(): void {
    if (this.messageFallbackStarted || this.row.chatId === 0 || this.row.messageId === 0) {
      this.startPosterFallback();
      return;
    }
    this.messageFallbackStarted = true;
    const chatId: number = this.row.chatId;
    const messageId: number = this.row.messageId;
    const fileId: number = this.row.fileId;
    this.unsubMsgThumb?.();
    this.unsubMsgThumb = subscribeMessageThumb(chatId, messageId, fileId, (info: ResolvedMsgThumb): void => {
      if (info.miniThumb !== '' && this.miniThumb === '') {
        this.miniThumb = info.miniThumb;
      }
      if (info.thumbPath !== '') {
        this.thumbPath = info.thumbPath;
        if (info.thumbFileId > 0) {
          publishThumbPath(info.thumbFileId, info.thumbPath);
        }
        return;
      }
      if (info.thumbFileId > 0 && info.thumbFileId !== this.activeThumbFileId && !isThumbFileFailed(info.thumbFileId)) {
        this.bindThumbFile(info.thumbFileId, false);
        return;
      }
      if (this.thumbPath === '') {
        this.startPosterFallback();
      }
    });
    requestMessageThumb(chatId, messageId, fileId);
  }

  private startPosterFallback(): void {
    if (!posterEligible(this.row.kind, this.row.state, this.row.path) || this.unsubPoster !== null) {
      return;
    }
    const path: string = this.row.path;
    const existing: string = posterFor(path);
    if (existing !== '') {
      this.thumbPath = existing;
      return;
    }
    this.unsubPoster = subscribePoster(path, (jpg: string): void => {
      if (jpg !== '' && this.thumbPath === '') {
        this.thumbPath = jpg;
      }
    });
    requestPoster(path, this.row.sizeBytes, Math.floor(this.row.mtime / 1000) * 1000);
  }

  private detachThumb(): void {
    this.unsubThumb?.();
    this.unsubThumb = null;
    this.unsubThumbFail?.();
    this.unsubThumbFail = null;
    this.unsubMsgThumb?.();
    this.unsubMsgThumb = null;
    this.unsubPoster?.();
    this.unsubPoster = null;
    this.attachedThumbKey = '';
    this.activeThumbFileId = 0;
    this.messageFallbackStarted = false;
    this.thumbPath = '';
    this.miniThumb = '';
  }

  private done(): boolean {
    return this.row.state === DC_STATE_COMPLETE;
  }

  private waiting(): boolean {
    return this.row.state === DC_STATE_WAITING_WIFI || this.row.state === DC_STATE_WAITING_NETWORK;
  }

  private knownSize(): boolean {
    return this.row.sizeBytes > 0;
  }

  private percent(): number {
    return progressPercent(this.row.downloaded, this.row.sizeBytes, this.done());
  }

  private title(): string {
    if (this.row.name !== '') {
      return this.row.name;
    }
    return this.row.mtime > 0
      ? `${dcKindLabel(this.row.kind)} · ${monthDay(new Date(this.row.mtime))}` : dcKindLabel(this.row.kind);
  }

  private metaText(): string {
    const parts: string[] = [];
    if (this.row.session !== '') {
      parts.push(this.row.session);
    }
    if (this.row.sizeBytes > 0) {
      parts.push(formatFileSize(this.row.sizeBytes));
    }
    if (this.done() && this.row.mtime > 0) {
      parts.push(formatTime(Math.floor(this.row.mtime / 1000), Math.floor(Date.now() / 1000)));
    }
    return parts.join(' · ');
  }

  private showBar(): boolean {
    const state: string = this.row.state;
    return state === DC_STATE_DOWNLOADING || state === DC_STATE_PAUSED || state === DC_STATE_PARTIAL || this.waiting();
  }

  // 进行中状态行：已知总大小展示 速度 · 已下/总量 · 预计剩余；未知总大小绝不捏造假百分比。
  private subText(): string {
    const state: string = this.row.state;
    if (state === DC_STATE_DOWNLOADING) {
      if (!this.knownSize()) {
        const speedPart: string = this.row.speed > 0 ? `${formatFileSize(this.row.speed)}/s · ` : '';
        return this.row.downloaded > 0
          ? `${speedPart}${formatFileSize(this.row.downloaded)}`
          : str('dc_status_downloading_unknown');
      }
      const dlText: string = `${formatFileSize(Math.min(this.row.downloaded, this.row.sizeBytes))}/${formatFileSize(this.row.sizeBytes)}`;
      const eta: number = etaSeconds(this.row.sizeBytes, this.row.downloaded, this.row.speed);
      if (eta >= 0 && this.row.speed > 0) {
        return `${formatFileSize(this.row.speed)}/s · ${dlText} · ${formatDuration(eta)}`;
      }
      return `${dlText} · ${this.percent()}%`;
    }
    if (state === DC_STATE_WAITING_WIFI) {
      return this.knownSize()
        ? str('dc_status_waiting_wifi', this.percent())
        : str('dc_status_waiting_wifi_unknown');
    }
    if (state === DC_STATE_WAITING_NETWORK) {
      return this.knownSize()
        ? str('dc_status_waiting_network', this.percent())
        : str('dc_status_waiting_network_unknown');
    }
    if (state === DC_STATE_QUEUED) {
      return str('dc_status_queued');
    }
    if (state === DC_STATE_FAILED) {
      return str('dc_status_failed');
    }
    return this.knownSize()
      ? str('dc_status_paused', this.percent())
      : str('dc_status_paused_unknown');
  }

  private subColor(): ResourceColor {
    if (this.row.state === DC_STATE_DOWNLOADING) {
      return COLOR_PRIMARY;
    }
    return this.row.state === DC_STATE_FAILED ? $r('app.color.dc_err') : COLOR_TEXT_SECONDARY;
  }

  private tint(): string {
    const kind: string = this.row.kind;
    if (kind === DC_KIND_VIDEO) { return '#3F8FD8'; }
    if (kind === DC_KIND_PHOTO) { return '#3AA66C'; }
    if (kind === DC_KIND_AUDIO) { return '#8E6CD0'; }
    if (kind === DC_KIND_VOICE) { return '#D98A2B'; }
    if (kind === DC_KIND_APK) { return '#2FA3A3'; }
    return '#6B7A89';
  }

  private tintSoft(): string {
    return `#22${this.tint().substring(1)}`;
  }

  private kindIcon(): Resource {
    const kind: string = this.row.kind;
    if (kind === DC_KIND_VIDEO) { return $r('sys.symbol.video'); }
    if (kind === DC_KIND_PHOTO) { return $r('sys.symbol.picture'); }
    if (kind === DC_KIND_AUDIO) { return $r('sys.symbol.music_note_list'); }
    if (kind === DC_KIND_VOICE) { return $r('sys.symbol.mic'); }
    if (kind === DC_KIND_APK) { return $r('sys.symbol.square_grid_2x2'); }
    return $r('sys.symbol.doc_text');
  }

  private act(action: string): void {
    this.onAction(this.row.itemId, action);
  }

  build() {
    DissolveDeleteEffect({
      instanceKey: 'download-' + this.listIndex,
      rowId: this.deleteEffects.rowKey(this.row.itemId), leaving: this.leaving,
      channel: this.deleteEffects.channel(this.listIndex)
    }) {
      Column() {
        Row({ space: 12 }) {
          if (this.batch) {
            Row() {
              if (this.row.selected) {
                SymbolGlyph($r('sys.symbol.checkmark'))
                  .fontSize(12).fontWeight(FontWeight.Bold).fontColor([Color.White]);
              }
            }
            .width(22).height(22).borderRadius(11)
            .backgroundColor(this.row.selected ? COLOR_PRIMARY : Color.Transparent)
            .borderWidth(this.row.selected ? 0 : 1.5)
            .borderColor(COLOR_TEXT_SECONDARY)
            .justifyContent(FlexAlign.Center)
            .onClick((): void => { this.act(DC_ACTION_SELECT); });
          }

          if (this.row.kind === DC_KIND_PHOTO && this.row.path !== '') {
            CachedImage({ spec: this.imageCache.prepare({
              path: this.row.path, boxWidth: THUMB_SIZE, boxHeight: THUMB_SIZE,
              radius: THUMB_RADIUS, fit: ImageFit.Cover, backdropImage: this.miniThumb
            }) });
          } else if (this.thumbPath !== '') {
            Stack() {
              CachedImage({ spec: this.imageCache.prepare({
                path: this.thumbPath, boxWidth: THUMB_SIZE, boxHeight: THUMB_SIZE,
                radius: THUMB_RADIUS, fit: ImageFit.Cover, backdropImage: this.miniThumb
              }) });
              if (this.row.kind === DC_KIND_VIDEO) {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(15).fontColor([Color.White]);
              }
            }
            .width(THUMB_SIZE).height(THUMB_SIZE);
          } else if (this.miniThumb !== '') {
            Stack() {
              StaticMiniThumbnail({ source: this.miniThumb, boxW: THUMB_SIZE, boxH: THUMB_SIZE, imageFit: ImageFit.Cover })
                .borderRadius(THUMB_RADIUS)
                .clip(true);
              if (this.row.kind === DC_KIND_VIDEO) {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(15).fontColor([Color.White]);
              }
            }
            .width(THUMB_SIZE).height(THUMB_SIZE);
          } else {
            Row() {
              SymbolGlyph(this.kindIcon()).fontSize(24).fontColor([this.tint()]);
            }
            .width(THUMB_SIZE).height(THUMB_SIZE).borderRadius(THUMB_RADIUS)
            .backgroundColor(this.tintSoft())
            .justifyContent(FlexAlign.Center);
          }

          Column() {
            Text() {
              ForEach(searchSegments(searchExcerpt(this.title(), this.query), this.row.name === '' ? '' : this.query),
                (part: SearchSegment) => {
                  Span(part.text).fontColor(part.hit ? COLOR_PRIMARY : COLOR_TEXT_PRIMARY)
                    .fontWeight(part.hit ? FontWeight.Bold : FontWeight.Normal);
                }, (part: SearchSegment, index: number): string => `${index}:${part.text}`);
            }
            .width('100%')
            .fontSize(14.5).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });

            if (searchHit(this.row.name, this.query)) {
              Text($r('app.string.gs_hit_filename')).fontSize(11).fontColor(COLOR_PRIMARY);
            }

            if (this.done()) {
              Row({ space: 5 }) {
                Text(this.row.savedLocal ? $r('app.string.dc_badge_saved_local') : $r('app.string.dc_badge_cache_only'))
                  .fontSize(10.5).fontWeight(600)
                  .fontColor(this.row.savedLocal ? $r('app.color.dc_ok') : $r('app.color.dc_warn'))
                  .backgroundColor(this.row.savedLocal ? $r('app.color.dc_ok_soft') : $r('app.color.dc_warn_soft'))
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(5)
                  .flexShrink(0);
                if (this.row.protectedByRule) {
                  SymbolGlyph($r('sys.symbol.checkmark_shield'))
                    .fontSize(12).fontColor([$r('app.color.dc_ok')])
                    .flexShrink(0);
                }
                Text(this.metaText())
                  .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1);
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ top: 5 });
            } else {
              if (this.metaText() !== '' || this.row.protectedByRule) {
                Row({ space: 4 }) {
                  if (this.row.protectedByRule) {
                    SymbolGlyph($r('sys.symbol.checkmark_shield'))
                      .fontSize(12).fontColor([$r('app.color.dc_ok')])
                      .flexShrink(0);
                  }
                  Text(this.metaText())
                    .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1);
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .margin({ top: 3 });
              }
              if (this.showBar()) {
                if (this.knownSize()) {
                  Progress({ value: this.percent(), total: 100, type: ProgressType.Linear })
                    .width('100%')
                    .height(4)
                    .color(this.row.state === DC_STATE_DOWNLOADING ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
                    .backgroundColor($r('app.color.dc_chip'))
                    .style({ strokeWidth: 4, enableSmoothEffect: true })
                    .margin({ top: 7 });
                } else {
                  Row() {
                    Row()
                      .width('34%').height('100%').borderRadius(2)
                      .backgroundColor(this.row.state === DC_STATE_DOWNLOADING ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
                      .opacity(0.65);
                  }
                  .width('100%').height(4).borderRadius(2).clip(true)
                  .backgroundColor($r('app.color.dc_chip'))
                  .margin({ top: 7 });
                }
              }
              Text(this.subText())
                .width('100%')
                .fontSize(12).fontWeight(this.row.state === DC_STATE_FAILED ? 600 : 500)
                .fontColor(this.subColor())
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 5 });
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);

          if (!this.batch) {
            Row({ space: 6 }) {
              if (this.row.state === DC_STATE_DOWNLOADING) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.pause'))
                    .fontSize(14).fontColor([COLOR_PRIMARY])
                    .symbolEffect(new ReplaceSymbolEffect(EffectScope.WHOLE), this.stateTrigger);
                }
                .width(BUTTON_SIZE).height(BUTTON_SIZE)
                .backgroundColor($r('app.color.dc_chip'))
                .accessibilityText($r('app.string.dc_action_pause'))
                .onClick((): void => { this.act(DC_ACTION_PAUSE); });
              }
              if (this.row.state === DC_STATE_WAITING_WIFI) {
                Button($r('app.string.dc_allow_cellular_short'))
                  .height(BUTTON_SIZE)
                  .padding({ left: 10, right: 10 })
                  .fontSize(12).fontWeight(600)
                  .fontColor(COLOR_PRIMARY)
                  .backgroundColor(accentSoft())
                  .accessibilityText($r('app.string.dc_allow_cellular'))
                  .onClick((): void => { this.act(DC_ACTION_ALLOW_CELLULAR); });
              }
              if (this.row.state === DC_STATE_PAUSED || this.row.state === DC_STATE_PARTIAL) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.play_fill'))
                    .fontSize(14).fontColor([COLOR_PRIMARY])
                    .symbolEffect(new ReplaceSymbolEffect(EffectScope.WHOLE), this.stateTrigger);
                }
                .width(BUTTON_SIZE).height(BUTTON_SIZE)
                .backgroundColor(accentSoft())
                .accessibilityText($r('app.string.dc_action_resume'))
                .onClick((): void => { this.act(DC_ACTION_RESUME); });
              }
              if (this.row.state === DC_STATE_FAILED) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.arrow_clockwise'))
                    .fontSize(14).fontColor([$r('app.color.dc_err')]);
                }
                .width(BUTTON_SIZE).height(BUTTON_SIZE)
                .backgroundColor($r('app.color.dc_err_soft'))
                .accessibilityText($r('app.string.dc_action_retry'))
                .onClick((): void => { this.act(DC_ACTION_RETRY); });
              }
              if (this.done() && !this.row.savedLocal) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.square_and_arrow_down'))
                    .fontSize(14).fontColor([COLOR_PRIMARY]);
                }
                .width(BUTTON_SIZE).height(BUTTON_SIZE)
                .backgroundColor(accentSoft())
                .accessibilityText($r('app.string.dc_action_save'))
                .onClick((): void => { this.act(DC_ACTION_SAVE); });
              }
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
                  .fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
              }
              .width(BUTTON_SIZE).height(BUTTON_SIZE)
              .backgroundColor(Color.Transparent)
              .accessibilityText($r('app.string.dc_action_more'))
              .onClick((): void => { this.act(DC_ACTION_MORE); });
            }
            .flexShrink(0);
          }
        }
        .width('100%')
        .padding({ left: 14, right: 10, top: 11, bottom: 11 })
        .alignItems(VerticalAlign.Center);

        if (!this.row.last) {
          Divider().strokeWidth(HAIRLINE).color($r('app.color.dc_line')).margin({ left: 78 });
        }
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderWidth({
        left: HAIRLINE, right: HAIRLINE, top: this.row.first ? HAIRLINE : 0, bottom: this.row.last ? HAIRLINE : 0
      })
      .borderColor($r('app.color.dc_line'))
      .borderRadius({
        topLeft: this.row.first ? ROW_RADIUS : 0, topRight: this.row.first ? ROW_RADIUS : 0,
        bottomLeft: this.row.last ? ROW_RADIUS : 0, bottomRight: this.row.last ? ROW_RADIUS : 0
      })
      .clip(true);
    }
  }
}
