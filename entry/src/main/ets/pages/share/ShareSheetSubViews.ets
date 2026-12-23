import { AvatarView } from '../chatlist/AvatarView';
import {
  COLOR_ICON_SECONDARY, COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { str } from '../../util/strings';
import { SharedItem, extensionOf } from '../../util/sharedContent';
import {
  ShareCapacityPlan, SharePrimaryActionState, ShareSummaryModel, ShareTargetProgressRow,
  readableSharedItemName
} from '../../util/shareSheetModel';

const WARN_BG_LIGHT: string = '#FFF4E5';
const WARN_BG_DARK: string = '#322618';
const WARN_ACCENT_LIGHT: string = '#9A5408';
const WARN_ACCENT_DARK: string = '#F6C16C';
const DANGER_COLOR: string = '#E53935';

function imageSrcOf(uri: string): string {
  if (uri === '') { return ''; }
  return uri.startsWith('file://') ? uri : `file://${uri}`;
}

function itemTypeLabel(item: SharedItem): string {
  if (item.kind === 'image') { return str('ss_kind_photo'); }
  if (item.kind === 'video') { return str('ss_kind_video'); }
  if (item.kind === 'audio') { return str('ss_kind_audio'); }
  const ext: string = extensionOf(item.uri);
  if (ext === 'zip' || ext === 'rar' || ext === '7z' || ext === 'tar' || ext === 'gz') {
    return str('ss_kind_archive');
  }
  if (ext === 'pdf') { return 'PDF'; }
  return str('ss_kind_file');
}

function itemTypeSymbol(item: SharedItem): string {
  if (item.kind === 'audio') { return 'sys.symbol.music_note_list'; }
  if (item.kind === 'video') { return 'sys.symbol.play_circle'; }
  if (item.kind === 'image') { return 'sys.symbol.picture'; }
  return 'sys.symbol.doc_plaintext';
}

export interface ShareSelectedRowDisplay {
  chatId: number;
  title: string;
  subtitle: string;
  avatarPath: string;
  initials: string;
  isSavedMessages: boolean;
  locked?: boolean;
}

// 1) 分享内容只读预览子页（对齐 Preview.png）
@Component
export struct ShareContentPreviewSubView {
  @Prop summary: ShareSummaryModel = {
    category: 'text', totalCount: 0, photoCount: 0, videoCount: 0, fileCount: 0, audioCount: 0,
    stageableMedia: [], immediateMedia: [], firstThumbUri: '', firstReadableName: '',
    caption: '', hasStageable: false, hasImmediate: false, isMixed: false, hasLink: false,
    batchCountForDirect: 0
  };
  @Prop orderedItems: SharedItem[] = [];
  @Prop selectedCount: number = 0;
  @Prop isRetryMode: boolean = false;
  @Prop appDark: boolean = false;
  @State private selectedPhotoIndex: number = 0;
  onBack: () => void = (): void => {};

  private subtitleText(): string {
    if (this.summary.totalCount === 0) {
      return this.summary.hasLink ? str('ss_sub_text_and_link') : str('ss_sub_text');
    }
    if (this.summary.category === 'photos') {
      return str('ss_count_photos', this.summary.photoCount);
    }
    if (this.summary.category === 'videos') {
      return str('ss_count_videos', this.summary.videoCount);
    }
    return str('ss_count_attachments', this.summary.totalCount);
  }

  private safeStageableIndex(): number {
    if (this.summary.stageableMedia.length === 0) { return 0; }
    return Math.max(0, Math.min(this.selectedPhotoIndex, this.summary.stageableMedia.length - 1));
  }

  private activeStageableItem(): SharedItem | null {
    if (this.summary.stageableMedia.length === 0) { return null; }
    return this.summary.stageableMedia[this.safeStageableIndex()];
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.back'))
        .onClick((): void => { this.onBack(); });

        Column({ space: 2 }) {
          Text($r('app.string.ss_preview_title'))
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(this.subtitleText())
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      Scroll() {
        Column({ space: 14 }) {
          if (this.isRetryMode) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.info_circle'))
                .fontSize(16).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
              Text($r('app.string.ss_preview_retry_note'))
                .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                .layoutWeight(1);
            }
            .width('100%').padding(12).borderRadius(14)
            .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT);
          }

          if (this.summary.totalCount === 0) {
            // 纯文字或链接
            Column({ space: 6 }) {
              Text($r('app.string.ss_preview_raw_text'))
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
                .width('100%');
              Text(this.summary.caption)
                .fontSize(15).lineHeight(22).fontColor(COLOR_TEXT_PRIMARY)
                .width('100%').padding(14).borderRadius(14)
                .backgroundColor($r('app.color.surface_alt'));
              Text(this.selectedCount >= 2
                ? $r('app.string.ss_preview_multi_text_note')
                : $r('app.string.ss_preview_text_note'))
                .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
                .width('100%').padding({ top: 2 });
            }
            .width('100%');
          } else if (!this.summary.hasImmediate && this.summary.hasStageable) {
            // 纯图/视频相册预览
            if (this.activeStageableItem() !== null) {
              Stack({ alignContent: Alignment.BottomEnd }) {
                if (this.activeStageableItem()!.kind === 'image' && this.activeStageableItem()!.uri !== '') {
                  Image(imageSrcOf(this.activeStageableItem()!.uri))
                    .width('100%').height(220).objectFit(ImageFit.Cover).borderRadius(18);
                } else {
                  Column({ space: 8 }) {
                    SymbolGlyph($r('sys.symbol.play_circle')).fontSize(42).fontColor([COLOR_PRIMARY]);
                    Text(readableSharedItemName(this.activeStageableItem()!))
                      .fontSize(14).fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  }
                  .width('100%').height(200).borderRadius(18)
                  .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);
                }

                if (this.summary.stageableMedia.length > 1) {
                  Text(`${this.safeStageableIndex() + 1} / ${this.summary.stageableMedia.length}`)
                    .fontSize(12).fontWeight(FontWeight.Medium).fontColor(Color.White)
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .margin({ right: 10, bottom: 10 })
                    .borderRadius(12).backgroundColor('#88000000');
                }
              }
              .width('100%');
            }

            if (this.summary.stageableMedia.length > 1) {
              Scroll() {
                Row({ space: 8 }) {
                  ForEach(this.summary.stageableMedia, (item: SharedItem, idx: number): void => {
                    Stack() {
                      if (item.kind === 'image' && item.uri !== '') {
                        Image(imageSrcOf(item.uri))
                          .width(54).height(54).objectFit(ImageFit.Cover).borderRadius(12);
                      } else {
                        Row() {
                          SymbolGlyph($r('sys.symbol.play_circle')).fontSize(22).fontColor([COLOR_PRIMARY]);
                        }
                        .width(54).height(54).borderRadius(12)
                        .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);
                      }
                    }
                    .border({
                      width: this.safeStageableIndex() === idx ? 2 : 0,
                      color: COLOR_PRIMARY
                    })
                    .borderRadius(13)
                    .onClick((): void => { this.selectedPhotoIndex = idx; });
                  }, (item: SharedItem, idx: number): string => `pv_${idx}_${item.uri}`);
                }
                .padding({ top: 2, bottom: 2 });
              }
              .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%');
            }

            if (this.summary.caption.trim() !== '') {
              Column({ space: 6 }) {
                Text($r('app.string.ss_preview_caption'))
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY).width('100%');
                Text(this.summary.caption.trim())
                  .fontSize(14.5).lineHeight(20).fontColor(COLOR_TEXT_PRIMARY)
                  .width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.surface_alt'));
              }
              .width('100%');
            }

            Text(this.selectedCount >= 2
              ? $r('app.string.ss_preview_multi_direct_note')
              : $r('app.string.ss_preview_stage_limit_note'))
              .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).width('100%');
          } else if (this.selectedCount >= 2 || this.selectedCount === 0) {
            // 多选直发或未选目标：按原始附件顺序统一展示，绝不把多选图片误标为「在会话中编辑」。
            Column({ space: 8 }) {
              Row() {
                Text(this.selectedCount >= 2
                  ? $r('app.string.ss_group_multi_direct_order')
                  : $r('app.string.ss_group_content_list'))
                  .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(str('ss_count_items', this.orderedItems.length > 0 ? this.orderedItems.length : this.summary.totalCount))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width('100%');

              ForEach(
                this.orderedItems.length > 0 ? this.orderedItems : this.summary.immediateMedia.concat(this.summary.stageableMedia),
                (item: SharedItem, idx: number): void => {
                  Row({ space: 12 }) {
                    if (item.kind === 'image' && item.uri !== '') {
                      Image(imageSrcOf(item.uri))
                        .width(42).height(42).objectFit(ImageFit.Cover).borderRadius(10);
                    } else {
                      Row() {
                        SymbolGlyph($r(itemTypeSymbol(item)))
                          .fontSize(20).fontColor([item.kind === 'audio' ? '#6D5BD0' : COLOR_PRIMARY]);
                      }
                      .width(42).height(42).borderRadius(12)
                      .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);
                    }

                    Column({ space: 2 }) {
                      Text(readableSharedItemName(item))
                        .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(itemTypeLabel(item))
                        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                    }
                    .layoutWeight(1).alignItems(HorizontalAlign.Start);
                  }
                  .width('100%').padding({ top: 4, bottom: 4 });
                },
                (item: SharedItem, idx: number): string => `ord_${idx}_${item.uri}`
              );
            }
            .width('100%');

            if (this.summary.caption.trim() !== '') {
              Column({ space: 6 }) {
                Text($r('app.string.ss_preview_caption'))
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY).width('100%');
                Text(this.summary.caption.trim())
                  .fontSize(14.5).lineHeight(20).fontColor(COLOR_TEXT_PRIMARY)
                  .width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.surface_alt'));
                Text(this.selectedCount >= 2
                  ? $r('app.string.ss_preview_multi_direct_note')
                  : (this.summary.hasStageable
                    ? $r('app.string.ss_preview_mixed_caption_note')
                    : $r('app.string.ss_preview_file_caption_note')))
                  .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).width('100%');
              }
              .width('100%');
            } else if (this.selectedCount >= 2) {
              Text($r('app.string.ss_preview_multi_direct_note'))
                .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).width('100%');
            }
          } else {
            // 单选：文件 / 音频 / 混合分享按真实去向分组展示（立即发送清单保持原始附件顺序）
            if (this.summary.immediateMedia.length > 0) {
              Column({ space: 8 }) {
                Row() {
                  Text($r('app.string.ss_group_immediate'))
                    .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                  Text(str('ss_count_items', this.summary.immediateMedia.length))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                }
                .width('100%');

                ForEach(this.summary.immediateMedia, (item: SharedItem, idx: number): void => {
                  Row({ space: 12 }) {
                    Row() {
                      SymbolGlyph($r(itemTypeSymbol(item)))
                        .fontSize(20).fontColor([item.kind === 'audio' ? '#6D5BD0' : COLOR_PRIMARY]);
                    }
                    .width(42).height(42).borderRadius(12)
                    .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);

                    Column({ space: 2 }) {
                      Text(readableSharedItemName(item))
                        .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(itemTypeLabel(item))
                        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                    }
                    .layoutWeight(1).alignItems(HorizontalAlign.Start);
                  }
                  .width('100%').padding({ top: 4, bottom: 4 });
                }, (item: SharedItem, idx: number): string => `imm_${idx}_${item.uri}`);
              }
              .width('100%');
            }

            if (this.summary.immediateMedia.length > 0 && this.summary.stageableMedia.length > 0) {
              Divider().color($r('app.color.divider')).strokeWidth(0.5);
            }

            if (this.summary.stageableMedia.length > 0) {
              Column({ space: 8 }) {
                Row() {
                  Text($r('app.string.ss_group_edit_in_chat'))
                    .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                  Text(str('ss_count_items', this.summary.stageableMedia.length))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                }
                .width('100%');

                ForEach(this.summary.stageableMedia, (item: SharedItem, idx: number): void => {
                  Row({ space: 12 }) {
                    if (item.kind === 'image' && item.uri !== '') {
                      Image(imageSrcOf(item.uri))
                        .width(42).height(42).objectFit(ImageFit.Cover).borderRadius(10);
                    } else {
                      Row() {
                        SymbolGlyph($r('sys.symbol.play_circle')).fontSize(20).fontColor([COLOR_PRIMARY]);
                      }
                      .width(42).height(42).borderRadius(10)
                      .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);
                    }

                    Column({ space: 2 }) {
                      Text(readableSharedItemName(item))
                        .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(itemTypeLabel(item))
                        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                    }
                    .layoutWeight(1).alignItems(HorizontalAlign.Start);
                  }
                  .width('100%').padding({ top: 4, bottom: 4 });
                }, (item: SharedItem, idx: number): string => `stg_${idx}_${item.uri}`);
              }
              .width('100%');
            }

            if (this.summary.caption.trim() !== '') {
              Column({ space: 6 }) {
                Text($r('app.string.ss_preview_caption'))
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY).width('100%');
                Text(this.summary.caption.trim())
                  .fontSize(14.5).lineHeight(20).fontColor(COLOR_TEXT_PRIMARY)
                  .width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.surface_alt'));
                Text(this.summary.hasStageable
                  ? $r('app.string.ss_preview_mixed_caption_note')
                  : $r('app.string.ss_preview_file_caption_note'))
                  .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).width('100%');
              }
              .width('100%');
            }
          }
        }
        .width('100%').padding({ bottom: 8 });
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off);

      Button($r('app.string.ss_back_to_pick'))
        .width('100%').height(46).borderRadius(23)
        .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
        .fontSize(15.5).fontWeight(FontWeight.Medium)
        .onClick((): void => { this.onBack(); });
    }
    .width('100%').height('100%');
  }
}

// 2) 已选会话核对子页（对齐 Find.png 右屏）
@Component
export struct ShareSelectedChatsSubView {
  @Prop rows: ShareSelectedRowDisplay[] = [];
  @Prop primaryAction: SharePrimaryActionState = {
    kind: 'disabled', labelKey: 'ss_btn_continue', arrow: 'right', enabled: false, hintKey: '', hintCount: 0
  };
  @Prop hasNewlyAddedInRetry: boolean = false;
  @Prop appDark: boolean = false;
  onBack: () => void = (): void => {};
  onRemove: (chatId: number) => void = (_id: number): void => {};
  onConfirmAction: () => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.back'))
        .onClick((): void => { this.onBack(); });

        Column({ space: 2 }) {
          Text($r('app.string.ss_selected_chats_title'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(str('ss_selected_chats_sub', this.rows.length))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Center);

        Row() {
          Text($r('app.string.done'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .constraintSize({ minWidth: 44, minHeight: 44 }).padding({ left: 8, right: 8 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => { this.onBack(); });
      }
      .width('100%');

      List({ space: 2 }) {
        ForEach(this.rows, (row: ShareSelectedRowDisplay): void => {
          ListItem() {
            Row({ space: 12 }) {
              AvatarView({
                avatarPath: row.avatarPath,
                initials: row.initials,
                colorSeed: row.chatId,
                savedMessages: row.isSavedMessages,
                avatarSize: 44
              });
              Column({ space: 2 }) {
                Text(row.title)
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                if (row.subtitle !== '') {
                  Text(row.subtitle)
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);

              Row() {
                SymbolGlyph($r('sys.symbol.minus_circle')).fontSize(20).fontColor([COLOR_ICON_SECONDARY]);
              }
              .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
              .accessibilityText(str('ss_remove_target_a11y', row.title))
              .onClick((): void => { this.onRemove(row.chatId); });
            }
            .width('100%').constraintSize({ minHeight: 56 }).padding({ left: 4, top: 4, bottom: 4 });
          }
        }, (row: ShareSelectedRowDisplay): string => `sel_${row.chatId}`);
      }
      .layoutWeight(1).width('100%').cachedCount(6);

      if (this.hasNewlyAddedInRetry) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(14).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
          Text($r('app.string.ss_adjust_added_full_content_hint'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
        }
        .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(12)
        .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT);
      }

      if (this.primaryAction.hintKey !== '') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
          Text(this.primaryAction.hintCount > 0
            ? str(this.primaryAction.hintKey, this.primaryAction.hintCount)
            : str(this.primaryAction.hintKey))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
        }
        .width('100%').padding({ left: 4, right: 4, top: 2 });
      }

      Button(str(this.primaryAction.labelKey))
        .width('100%').height(46).borderRadius(23)
        .backgroundColor(this.primaryAction.enabled ? COLOR_PRIMARY : $r('app.color.surface_alt'))
        .fontColor(this.primaryAction.enabled ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY)
        .fontSize(15.5).fontWeight(FontWeight.Medium)
        .enabled(this.primaryAction.enabled)
        .onClick((): void => { this.onConfirmAction(); });
    }
    .width('100%').height('100%');
  }
}

// 3) 单选容量确认子页（对齐 Capacity.png 中屏：余量已知/超 9 张/0 余量禁入）
@Component
export struct ShareCapacityConfirmSubView {
  @Prop chatTitle: string = '';
  @Prop isMixed: boolean = false;
  @Prop onlyAudioImmediate: boolean = false;
  @Prop plan: ShareCapacityPlan = {
    maxSlots: 9, existingKnown: false, existingCount: 0, remainingSlots: 9,
    incomingCount: 0, willAdd: [], willDrop: [], zeroSlots: false, mixedCaptionNeedsConfirm: false
  };
  @Prop appDark: boolean = false;
  onBack: () => void = (): void => {};
  onConfirmTrimmed: (dropCaption: boolean) => void = (_dropCap: boolean): void => {};

  build() {
    Column({ space: 12 }) {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.back'))
        .onClick((): void => { this.onBack(); });

        Column({ space: 2 }) {
          Text($r('app.string.ss_capacity_title'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(this.chatTitle)
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 6 }) {
            if (!this.plan.zeroSlots) {
              Row({ space: 4 }) {
                Text(`${this.plan.willAdd.length}`)
                  .fontSize(26).fontWeight(FontWeight.Bold).fontColor(COLOR_PRIMARY);
                Text(str('ss_capacity_ratio_suffix', this.plan.incomingCount))
                  .fontSize(15).fontColor(COLOR_TEXT_SECONDARY);
              }
              .alignItems(VerticalAlign.Bottom);
              Text(this.plan.existingKnown
                ? str('ss_capacity_partial_headline', this.plan.willAdd.length)
                : str('ss_capacity_partial_headline_max', this.plan.willAdd.length))
                .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
              Text(this.plan.existingKnown
                ? str('ss_capacity_known_detail', this.plan.maxSlots, this.plan.existingCount, this.plan.willDrop.length)
                : str('ss_capacity_unknown_detail', this.plan.maxSlots, this.plan.willDrop.length))
                .fontSize(13).lineHeight(19).fontColor(COLOR_TEXT_SECONDARY);
            } else {
              Text($r('app.string.ss_capacity_zero_headline'))
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
              Text(this.plan.mixedCaptionNeedsConfirm
                ? str('ss_capacity_zero_mixed_caption_detail', this.plan.maxSlots)
                : str('ss_capacity_zero_detail', this.plan.maxSlots))
                .fontSize(13).lineHeight(19).fontColor(COLOR_TEXT_SECONDARY);
            }
          }
          .width('100%').padding(16).borderRadius(16)
          .backgroundColor(this.appDark ? '#172722' : '#ECF6F2')
          .alignItems(HorizontalAlign.Start);

          if (this.plan.willAdd.length > 0) {
            Column({ space: 8 }) {
              Row() {
                Text($r('app.string.ss_capacity_will_add'))
                  .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(str('ss_capacity_n_items', this.plan.willAdd.length))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width('100%');

              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.plan.willAdd, (item: SharedItem, idx: number): void => {
                  Stack() {
                    if (item.kind === 'image' && item.uri !== '') {
                      Image(imageSrcOf(item.uri))
                        .width(58).height(58).objectFit(ImageFit.Cover).borderRadius(12);
                    } else {
                      Row() {
                        SymbolGlyph($r('sys.symbol.play_circle')).fontSize(22).fontColor([COLOR_PRIMARY]);
                      }
                      .width(58).height(58).borderRadius(12)
                      .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center);
                    }
                  }
                  .margin({ right: 8, bottom: 8 });
                }, (item: SharedItem, idx: number): string => `add_${idx}_${item.uri}`);
              }
              .width('100%');
            }
            .width('100%');
          }

          if (this.plan.willDrop.length > 0) {
            Column({ space: 8 }) {
              Row() {
                Text($r('app.string.ss_capacity_will_drop'))
                  .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text(str('ss_capacity_n_items', this.plan.willDrop.length))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width('100%');

              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.plan.willDrop, (item: SharedItem, idx: number): void => {
                  Stack({ alignContent: Alignment.Center }) {
                    if (item.kind === 'image' && item.uri !== '') {
                      Image(imageSrcOf(item.uri))
                        .width(58).height(58).objectFit(ImageFit.Cover).borderRadius(12).opacity(0.45);
                    } else {
                      Row() {
                        SymbolGlyph($r('sys.symbol.play_circle')).fontSize(22).fontColor([COLOR_ICON_SECONDARY]);
                      }
                      .width(58).height(58).borderRadius(12)
                      .backgroundColor($r('app.color.surface_alt')).justifyContent(FlexAlign.Center).opacity(0.5);
                    }
                    SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([Color.White]);
                  }
                  .margin({ right: 8, bottom: 8 });
                }, (item: SharedItem, idx: number): string => `drop_${idx}_${item.uri}`);
              }
              .width('100%');
            }
            .width('100%');
          }
        }
        .width('100%');
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off);

      if (!this.plan.zeroSlots) {
        Button(this.isMixed
          ? str('ss_capacity_confirm_mixed', this.plan.willAdd.length)
          : str('ss_capacity_confirm_add', this.plan.willAdd.length))
          .width('100%').height(46).borderRadius(23)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .fontSize(15.5).fontWeight(FontWeight.Medium)
          .onClick((): void => { this.onConfirmTrimmed(false); });
      } else if (this.isMixed) {
        Button(this.onlyAudioImmediate
          ? $r('app.string.ss_capacity_send_audios_only_no_caption')
          : $r('app.string.ss_capacity_send_files_only_no_caption'))
          .width('100%').height(46).borderRadius(23)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .fontSize(15.5).fontWeight(FontWeight.Medium)
          .onClick((): void => { this.onConfirmTrimmed(true); });
      }

      Button($r('app.string.ss_back_to_pick'))
        .width('100%').height(44).borderRadius(22)
        .backgroundColor(this.plan.zeroSlots && !this.isMixed ? COLOR_PRIMARY : Color.Transparent)
        .fontColor(this.plan.zeroSlots && !this.isMixed ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY)
        .fontSize(15)
        .onClick((): void => { this.onBack(); });
    }
    .width('100%').height('100%');
  }
}

// 4) 多会话直发进度与部分失败 / 待核对结果子页（对齐 Results.png）
@Component
export struct ShareProgressSubView {
  @Prop sending: boolean = false;
  @Prop itemSummaryText: string = '';
  @Prop rows: ShareTargetProgressRow[] = [];
  @Prop retryableCount: number = 0;
  @Prop activeChatTitle: string = '';
  @Prop appDark: boolean = false;
  onClose: () => void = (): void => {};
  onRetryFailed: () => void = (): void => {};
  onAdjustSelection: () => void = (): void => {};
  onOpenChatToCheck: (chatId: number) => void = (_id: number): void => {};

  private submittedCount(): number {
    let n: number = 0;
    for (let i: number = 0; i < this.rows.length; i++) {
      if (this.rows[i].status === 'submitted') { n++; }
    }
    return n;
  }

  private failedCount(): number {
    let n: number = 0;
    for (let i: number = 0; i < this.rows.length; i++) {
      if (this.rows[i].status === 'failed') { n++; }
    }
    return n;
  }

  private uncertainRows(): ShareTargetProgressRow[] {
    return this.rows.filter((r: ShareTargetProgressRow): boolean => r.status === 'uncertain');
  }

  private statusLabel(st: string): string {
    if (st === 'submitted') { return str('ss_status_submitted'); }
    if (st === 'sending') { return str('ss_status_submitting'); }
    if (st === 'failed') { return str('ss_status_incomplete'); }
    if (st === 'uncertain') { return str('ss_status_uncertain'); }
    return str('ss_status_waiting');
  }

  private statusColor(st: string): ResourceColor {
    if (st === 'submitted') { return COLOR_PRIMARY; }
    if (st === 'failed') { return DANGER_COLOR; }
    if (st === 'uncertain') { return this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT; }
    return COLOR_TEXT_SECONDARY;
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text($r('app.string.ss_progress_title'))
          .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
        Row() {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.close'))
        .onClick((): void => { this.onClose(); });
      }
      .width('100%');

      Column({ space: 8 }) {
        if (this.sending) {
          Row() {
            LoadingProgress().width(24).height(24).color(COLOR_PRIMARY);
          }
          .width(50).height(50).borderRadius(16)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0').justifyContent(FlexAlign.Center);
          Text($r('app.string.ss_submitting_headline'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(str('ss_submitting_target_body', this.activeChatTitle))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        } else if (this.failedCount() > 0) {
          Row() {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(24).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
          }
          .width(50).height(50).borderRadius(16)
          .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT).justifyContent(FlexAlign.Center);
          Text(str('ss_partial_failed_headline', this.failedCount()))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.ss_partial_failed_body'))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        } else if (this.uncertainRows().length > 0) {
          Row() {
            SymbolGlyph($r('sys.symbol.info_circle'))
              .fontSize(24).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
          }
          .width(50).height(50).borderRadius(16)
          .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT).justifyContent(FlexAlign.Center);
          Text(str('ss_uncertain_headline', this.uncertainRows().length))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(str('ss_uncertain_body', this.uncertainRows()[0].title))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        } else if (this.submittedCount() > 0) {
          Row() {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(24).fontColor([COLOR_PRIMARY]);
          }
          .width(50).height(50).borderRadius(16)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0').justifyContent(FlexAlign.Center);
          Text(str('ss_all_submitted_headline', this.submittedCount()))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.ss_all_submitted_body'))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        }
      }
      .width('100%').padding({ top: 4, bottom: 4 }).alignItems(HorizontalAlign.Center);

      Column({ space: 6 }) {
        Row() {
          Text($r('app.string.ss_status_submitted'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
          Text(str('ss_progress_fraction', this.submittedCount(), this.rows.length))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%');
        Progress({
          value: this.submittedCount(),
          total: Math.max(1, this.rows.length),
          type: ProgressType.Linear
        })
          .width('100%').height(4).color(COLOR_PRIMARY).backgroundColor($r('app.color.surface_alt'));
      }
      .width('100%');

      List({ space: 4 }) {
        ForEach(this.rows, (row: ShareTargetProgressRow): void => {
          ListItem() {
            Row({ space: 12 }) {
              AvatarView({
                avatarPath: row.avatarPath,
                initials: row.initials,
                colorSeed: row.chatId,
                savedMessages: row.isSavedMessages,
                avatarSize: 44
              });
              Column({ space: 2 }) {
                Text(row.title)
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                Text(this.itemSummaryText)
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);

              Row({ space: 4 }) {
                if (row.status === 'submitted') {
                  SymbolGlyph($r('sys.symbol.checkmark')).fontSize(13).fontColor([COLOR_PRIMARY]);
                } else if (row.status === 'sending') {
                  LoadingProgress().width(14).height(14).color(COLOR_PRIMARY);
                } else if (row.status === 'failed') {
                  SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(14).fontColor([DANGER_COLOR]);
                } else if (row.status === 'uncertain') {
                  SymbolGlyph($r('sys.symbol.info_circle'))
                    .fontSize(14).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
                } else {
                  SymbolGlyph($r('sys.symbol.clock')).fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
                }
                Text(this.statusLabel(row.status))
                  .fontSize(13.5).fontWeight(FontWeight.Medium)
                  .fontColor(this.statusColor(row.status));
              }
            }
            .width('100%').constraintSize({ minHeight: 56 }).padding({ left: 4, right: 4, top: 4, bottom: 4 })
            .onClick((): void => {
              if (!this.sending && (row.status === 'uncertain' || row.status === 'submitted')) {
                this.onOpenChatToCheck(row.chatId);
              }
            });
          }
        }, (row: ShareTargetProgressRow): string => `sp_${row.chatId}_${row.status}`);
      }
      .layoutWeight(1).width('100%').cachedCount(6);

      if (this.sending) {
        Text($r('app.string.ss_close_during_send_note'))
          .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center)
          .width('100%').padding({ top: 6, bottom: 4 });
      } else if (this.failedCount() > 0) {
        Column({ space: 6 }) {
          Button(str('ss_retry_n_chats', this.retryableCount))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(this.retryableCount > 0 ? COLOR_PRIMARY : $r('app.color.surface_alt'))
            .fontColor(this.retryableCount > 0 ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .enabled(this.retryableCount > 0)
            .onClick((): void => { this.onRetryFailed(); });
          Button($r('app.string.ss_adjust_selection'))
            .width('100%').height(44).borderRadius(22)
            .backgroundColor(Color.Transparent).fontColor(COLOR_PRIMARY)
            .fontSize(14.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onAdjustSelection(); });
        }
        .width('100%');
      } else if (this.uncertainRows().length > 0) {
        Column({ space: 6 }) {
          Button($r('app.string.ss_btn_open_chat_check'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onOpenChatToCheck(this.uncertainRows()[0].chatId); });
          Button($r('app.string.close'))
            .width('100%').height(44).borderRadius(22)
            .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
            .fontSize(14.5)
            .onClick((): void => { this.onClose(); });
        }
        .width('100%');
      } else {
        Button($r('app.string.done'))
          .width('100%').height(46).borderRadius(23)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .fontSize(15.5).fontWeight(FontWeight.Medium)
          .onClick((): void => { this.onClose(); });
      }
    }
    .width('100%').height('100%');
  }
}
