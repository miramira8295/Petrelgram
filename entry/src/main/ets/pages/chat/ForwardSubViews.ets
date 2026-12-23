import { AvatarView } from '../chatlist/AvatarView';
import {
  COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, COLOR_ICON_SECONDARY
} from '../../util/theme';
import { str } from '../../util/strings';
import {
  ForwardCostLine, ForwardCostSummary, ForwardPreflightIssue, ForwardSchedulePreset,
  ForwardSendOptionsState, ForwardTarget, ForwardTargetProgress,
  countRetryableComments, countRetryableMessages, forwardTargetDisplayPath, hasAnyUncertainProgress
} from '../../util/forwardTargetModel';
import { ForwardSourceItemInfo } from '../../services/ForwardSourceVerifier';
import { ForwardTopicOption } from '../../services/ForwardTargetInspector';

const WARN_BG_LIGHT: string = '#FFF6E8';
const WARN_BG_DARK: string = '#2E2519';
const WARN_ACCENT_LIGHT: string = '#B96A12';
const WARN_ACCENT_DARK: string = '#F5B85C';
const DANGER_COLOR: string = '#E53935';

function topicColorHex(colorInt: number): string {
  if (colorInt <= 0) { return '#4F8EF7'; }
  const hex: string = (colorInt & 0xFFFFFF).toString(16).padStart(6, '0');
  return `#${hex}`;
}

export function formatScheduleLabel(options: ForwardSendOptionsState): string {
  if (options.schedulePreset === 'in_1h') {
    return str('fw_schedule_in_1h');
  }
  if (options.schedulePreset === 'tomorrow_9am') {
    return str('fw_schedule_tomorrow_9am');
  }
  if (options.schedulePreset === 'custom' && options.scheduleUnixSec > 0) {
    const dt = new Date(options.scheduleUnixSec * 1000);
    const m: string = `${dt.getMonth() + 1}`.padStart(2, '0');
    const d: string = `${dt.getDate()}`.padStart(2, '0');
    const hh: string = `${dt.getHours()}`.padStart(2, '0');
    const mm: string = `${dt.getMinutes()}`.padStart(2, '0');
    return `${m}/${d} ${hh}:${mm}`;
  }
  return str('fw_schedule_now');
}

export function formatCustomDateTimeFull(unixSec: number): string {
  if (unixSec <= 0) {
    return str('fw_schedule_custom_placeholder');
  }
  const dt = new Date(unixSec * 1000);
  const y: number = dt.getFullYear();
  const m: string = `${dt.getMonth() + 1}`.padStart(2, '0');
  const d: string = `${dt.getDate()}`.padStart(2, '0');
  const hh: string = `${dt.getHours()}`.padStart(2, '0');
  const mm: string = `${dt.getMinutes()}`.padStart(2, '0');
  return `${y}/${m}/${d} ${hh}:${mm}`;
}

// 1) 转发选项与逐条预览子视图（含相册逐条移出、隐藏来源/去配文联动、复制消息链接）。
@Component
export struct ForwardPreviewSubView {
  @Prop items: ForwardSourceItemInfo[] = [];
  @Prop sourceTitle: string = '';
  @Prop sendCopy: boolean = false;
  @Prop removeCaption: boolean = false;
  @Prop canRemoveCaption: boolean = false;
  @Prop canCopyAll: boolean = true;
  @Prop optionsLocked: boolean = false;
  @Prop copyLinkBusy: boolean = false;
  @Prop appDark: boolean = false;
  @State private currentIndex: number = 0;
  @State private confirmLinkCopy: boolean = false;
  onBack: () => void = (): void => {};
  onToggleHideSource: () => void = (): void => {};
  onToggleRemoveCaption: () => void = (): void => {};
  onExcludeItem: (messageId: number) => void = (_id: number): void => {};
  onCopyLink: (messageId: number, forAlbum: boolean) => void = (_id: number, _forAlbum: boolean): void => {};

  private currentItem(): ForwardSourceItemInfo | null {
    if (this.items.length === 0) { return null; }
    const idx: number = Math.max(0, Math.min(this.currentIndex, this.items.length - 1));
    return this.items[idx];
  }

  private itemKindLabel(kind: string): string {
    if (kind === 'photo') { return str('preview_photo'); }
    if (kind === 'video') { return str('preview_video'); }
    if (kind === 'file') { return str('preview_file'); }
    if (kind === 'audio') { return str('preview_music'); }
    if (kind === 'voice') { return str('preview_voice'); }
    if (kind === 'sticker') { return str('preview_sticker'); }
    if (kind === 'animation') { return 'GIF'; }
    return str('fw_type_text');
  }

  private effectiveIndex(): number {
    if (this.items.length === 0) { return 0; }
    return Math.max(0, Math.min(this.currentIndex, this.items.length - 1));
  }

  private showCaption(item: ForwardSourceItemInfo): boolean {
    if (item.text.trim() === '') { return false; }
    if (item.contentType === 'text') { return true; }
    return !(this.sendCopy && this.removeCaption);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: 12 }) {
        // 顶栏
        Row() {
          Row() {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
          }
          .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.surface_alt'))
          .accessibilityText($r('app.string.back'))
          .onClick((): void => { this.onBack(); });

          Column({ space: 2 }) {
            Text($r('app.string.fw_options_title'))
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
            if (this.items.length > 1) {
              Text(str('fw_options_scope_n', this.items.length))
                .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
            }
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Center);

          Row() {
            Text($r('app.string.done'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
          }
          .constraintSize({ minWidth: 44, minHeight: 44 })
          .padding({ left: 8, right: 8 })
          .justifyContent(FlexAlign.Center)
          .onClick((): void => { this.onBack(); });
        }
        .width('100%');

        Scroll() {
          Column({ space: 14 }) {
            if (this.currentItem() !== null) {
              Column({ space: 10 }) {
                if (!this.sendCopy) {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.arrowshape_turn_up_right'))
                      .fontSize(13).fontColor([COLOR_PRIMARY]);
                    Text(str('fw_forwarded_from_header',
                      this.sourceTitle !== '' ? this.sourceTitle : str('fw_source_unknown')))
                      .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  }
                  .width('100%');
                }

                if (this.currentItem()!.thumbPath !== '') {
                  Image('file://' + this.currentItem()!.thumbPath)
                    .width('100%').height(168).objectFit(ImageFit.Cover).borderRadius(12);
                } else if (this.currentItem()!.contentType !== 'text') {
                  Row({ space: 10 }) {
                    Row() {
                      SymbolGlyph($r('sys.symbol.doc_plaintext'))
                        .fontSize(22).fontColor([COLOR_PRIMARY]);
                    }
                    .width(42).height(42).borderRadius(12).backgroundColor($r('app.color.surface_alt'))
                    .justifyContent(FlexAlign.Center);
                    Column({ space: 2 }) {
                      Text(this.currentItem()!.fileName !== ''
                        ? this.currentItem()!.fileName
                        : this.itemKindLabel(this.currentItem()!.contentType))
                        .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(this.itemKindLabel(this.currentItem()!.contentType))
                        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
                    }
                    .layoutWeight(1).alignItems(HorizontalAlign.Start);
                  }
                  .width('100%').padding(10).borderRadius(12).backgroundColor($r('app.color.surface'));
                }

                if (this.showCaption(this.currentItem()!)) {
                  Text(this.currentItem()!.text)
                    .fontSize(14.5).lineHeight(20).fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(5).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%');
                }

                if (this.items.length > 1) {
                  Row() {
                    Row({ space: 8 }) {
                      Row() {
                        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(14).fontColor([COLOR_TEXT_PRIMARY]);
                      }
                      .width(36).height(36).borderRadius(18).backgroundColor($r('app.color.surface'))
                      .justifyContent(FlexAlign.Center)
                      .opacity(this.effectiveIndex() > 0 ? 1 : 0.4)
                      .enabled(this.effectiveIndex() > 0)
                      .onClick((): void => {
                        if (this.currentIndex > 0) { this.currentIndex--; }
                      });

                      Text(`${this.effectiveIndex() + 1} / ${this.items.length}`)
                        .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);

                      Row() {
                        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_PRIMARY]);
                      }
                      .width(36).height(36).borderRadius(18).backgroundColor($r('app.color.surface'))
                      .justifyContent(FlexAlign.Center)
                      .opacity(this.effectiveIndex() < this.items.length - 1 ? 1 : 0.4)
                      .enabled(this.effectiveIndex() < this.items.length - 1)
                      .onClick((): void => {
                        if (this.currentIndex < this.items.length - 1) { this.currentIndex++; }
                      });
                    }
                    Blank();
                    if (!this.optionsLocked) {
                      Row() {
                        Text($r('app.string.fw_exclude_this_item'))
                          .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
                      }
                      .constraintSize({ minHeight: 36 }).padding({ left: 10, right: 10 })
                      .onClick((): void => {
                        const target = this.currentItem();
                        if (target !== null) {
                          const nextLen: number = this.items.length - 1;
                          if (this.currentIndex >= nextLen && this.currentIndex > 0) {
                            this.currentIndex = nextLen - 1;
                          }
                          this.onExcludeItem(target.messageId);
                        }
                      });
                    }
                  }
                  .width('100%').padding({ top: 4 });
                }
              }
              .width('100%').padding(14).borderRadius(16)
              .backgroundColor($r('app.color.surface_alt'));
            }

            // 隐藏来源开关
            Column({ space: 0 }) {
              Row({ space: 12 }) {
                Column({ space: 3 }) {
                  Text($r('app.string.fw_hide_source'))
                    .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                  Text(this.canCopyAll
                    ? (this.sendCopy ? $r('app.string.fw_hide_source_on_hint') : $r('app.string.fw_hide_source_off_hint'))
                    : $r('app.string.fw_cannot_copy_hint'))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                Toggle({ type: ToggleType.Switch, isOn: this.sendCopy })
                  .selectedColor(COLOR_PRIMARY)
                  .enabled(!this.optionsLocked && this.canCopyAll)
                  .onChange((isOn: boolean): void => {
                    if (isOn !== this.sendCopy) { this.onToggleHideSource(); }
                  });
              }
              .width('100%').padding({ top: 12, bottom: 12 })
              .opacity(this.canCopyAll && !this.optionsLocked ? 1 : 0.5);

              // 仅在隐藏来源开启且选中项存在可移除媒体配文时显示
              if (this.sendCopy && this.canRemoveCaption) {
                Divider().color($r('app.color.divider')).strokeWidth(0.5);
                Row({ space: 12 }) {
                  Column({ space: 3 }) {
                    Text($r('app.string.fw_remove_caption'))
                      .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                    Text($r('app.string.fw_remove_caption_hint'))
                      .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start);

                  Toggle({ type: ToggleType.Switch, isOn: this.removeCaption })
                    .selectedColor(COLOR_PRIMARY)
                    .enabled(!this.optionsLocked)
                    .onChange((isOn: boolean): void => {
                      if (isOn !== this.removeCaption) { this.onToggleRemoveCaption(); }
                    });
                }
                .width('100%').padding({ top: 12, bottom: 12 })
                .opacity(!this.optionsLocked ? 1 : 0.5);
              }
            }
            .width('100%').padding({ left: 4, right: 4 });

            // 具备 can_get_link 权限时提供复制原消息链接快捷入口
            if (this.currentItem() !== null && this.currentItem()!.canGetLink) {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.link'))
                  .fontSize(18).fontColor([COLOR_PRIMARY]);
                Text($r('app.string.fw_copy_message_link'))
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                  .layoutWeight(1);
                if (this.copyLinkBusy) {
                  LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
                } else {
                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(14).fontColor([COLOR_ICON_SECONDARY]);
                }
              }
              .width('100%').constraintSize({ minHeight: 48 })
              .padding({ left: 14, right: 14, top: 10, bottom: 10 })
              .borderRadius(14).backgroundColor($r('app.color.surface_alt'))
              .onClick((): void => {
                if (!this.copyLinkBusy) { this.confirmLinkCopy = true; }
              });
            }
          }
          .width('100%').padding({ bottom: 12 });
        }
        .layoutWeight(1).width('100%').scrollBar(BarState.Off);
      }
      .width('100%').height('100%');

      // 复制链接范围提示确认卡（对齐 Shortcuts.png）
      if (this.confirmLinkCopy && this.currentItem() !== null) {
        Column() {
          Column({ space: 12 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.link')).fontSize(22).fontColor([COLOR_PRIMARY]);
            }
            .width(48).height(48).borderRadius(16)
            .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
            .justifyContent(FlexAlign.Center);

            Text($r('app.string.fw_copy_message_link'))
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
            Text(str('fw_copy_link_scope_hint',
              this.sourceTitle !== '' ? this.sourceTitle : str('fw_source_unknown')))
              .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY)
              .textAlign(TextAlign.Center);

            Button($r('app.string.fw_copy_link_confirm'))
              .width('100%').height(46).borderRadius(23)
              .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
              .fontSize(15.5).fontWeight(FontWeight.Medium)
              .onClick((): void => {
                const it = this.currentItem();
                this.confirmLinkCopy = false;
                if (it !== null) {
                  this.onCopyLink(it.messageId, it.mediaAlbumId !== '');
                }
              });

            Button($r('app.string.cancel'))
              .width('100%').height(42).borderRadius(21)
              .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
              .fontSize(15)
              .onClick((): void => { this.confirmLinkCopy = false; });
          }
          .width('100%').padding({ left: 18, right: 18, top: 20, bottom: 12 })
          .borderRadius(22).backgroundColor($r('app.color.surface'))
          .shadow({ radius: 18, color: '#33000000', offsetX: 0, offsetY: -4 });
        }
        .width('100%').height('100%').backgroundColor('#55000000')
        .justifyContent(FlexAlign.End)
        .onClick((): void => { this.confirmLinkCopy = false; });
      }
    }
    .width('100%').height('100%');
  }
}

// 2) 论坛话题 / 频道私信来信者选择器（对齐 Topics.png）。
@Component
export struct ForwardTopicPickerSubView {
  @Prop chatTitle: string = '';
  @Prop isDirectMessages: boolean = false;
  @Prop loading: boolean = false;
  @Prop loadingMore: boolean = false;
  @Prop hasMore: boolean = false;
  @Prop errorMessage: string = '';
  @Prop options: ForwardTopicOption[] = [];
  @Prop selectedTopicIds: number[] = [];
  @State private query: string = '';
  onBack: () => void = (): void => {};
  onSearch: (q: string) => void = (_q: string): void => {};
  onRetry: (q: string) => void = (_q: string): void => {};
  onLoadMore: (q: string) => void = (_q: string): void => {};
  onPick: (option: ForwardTopicOption) => void = (_opt: ForwardTopicOption): void => {};

  private visibleOptions(): ForwardTopicOption[] {
    const q: string = this.query.trim().toLowerCase();
    if (q === '') { return this.options; }
    return this.options.filter((opt: ForwardTopicOption): boolean =>
      opt.title.toLowerCase().indexOf(q) >= 0 || opt.subtitle.toLowerCase().indexOf(q) >= 0);
  }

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
          Text(this.isDirectMessages ? $r('app.string.fw_pick_dm_sender') : $r('app.string.fw_pick_topic'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(this.chatTitle)
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
        TextInput({
          text: this.query,
          placeholder: this.isDirectMessages ? $r('app.string.fw_search_dm_sender') : $r('app.string.fw_search_topic')
        })
          .layoutWeight(1).height(40).fontSize(15)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor(COLOR_TEXT_SECONDARY)
          .placeholderFont({ size: 15 })
          .caretColor(COLOR_PRIMARY)
          .borderRadius(0)
          .backgroundColor(Color.Transparent).padding({ left: 0, right: 0 })
          .onChange((val: string): void => {
            this.query = val;
            this.onSearch(val);
          });
        if (this.query !== '') {
          Row() {
            SymbolGlyph($r('sys.symbol.xmark_circle_fill')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          }
          .width(44).height(44).justifyContent(FlexAlign.Center)
          .accessibilityText($r('app.string.close'))
          .onClick((): void => { this.query = ''; this.onSearch(''); });
        }
      }
      .width('100%').height(44).padding({ left: 14, right: 2 })
      .borderRadius(22).clip(true).backgroundColor($r('app.color.surface_alt'));

      if (this.loading && this.options.length === 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(26).height(26).color(COLOR_PRIMARY);
          Text($r('app.string.fw_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else if (this.errorMessage !== '' && this.options.length === 0) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
          Text($r('app.string.fw_topic_load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
          Button($r('app.string.settings_retry'))
            .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .onClick((): void => { this.onRetry(this.query); });
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else if (this.visibleOptions().length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(26).fontColor([COLOR_ICON_SECONDARY]);
          Text($r('app.string.fw_no_match')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
      } else {
        List({ space: 2 }) {
          ForEach(this.visibleOptions(), (opt: ForwardTopicOption): void => {
            ListItem() {
              Row({ space: 12 }) {
                if (this.isDirectMessages) {
                  AvatarView({
                    avatarPath: opt.avatarPath,
                    initials: opt.initials,
                    colorSeed: opt.topicId,
                    savedMessages: false,
                    avatarSize: 44
                  });
                } else {
                  Row() {
                    if (opt.isGeneral) {
                      SymbolGlyph($r('sys.symbol.message'))
                        .fontSize(18).fontColor([topicColorHex(opt.iconColor)]);
                    } else {
                      Text('#').fontSize(18).fontWeight(FontWeight.Bold)
                        .fontColor(topicColorHex(opt.iconColor));
                    }
                  }
                  .width(44).height(44).borderRadius(15)
                  .backgroundColor($r('app.color.surface_alt'))
                  .justifyContent(FlexAlign.Center);
                }

                Column({ space: 2 }) {
                  Row({ space: 6 }) {
                    Text(opt.title)
                      .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1);
                    if (opt.isClosed) {
                      Text($r('app.string.fw_topic_closed'))
                        .fontSize(11).fontColor(COLOR_TEXT_SECONDARY)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6).backgroundColor($r('app.color.surface_alt'));
                    }
                  }
                  if (opt.subtitle !== '') {
                    Text(opt.subtitle)
                      .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  }
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                if (this.selectedTopicIds.indexOf(opt.topicId) >= 0) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                    .fontSize(22).fontColor([COLOR_PRIMARY]);
                } else {
                  SymbolGlyph($r('sys.symbol.circle'))
                    .fontSize(22).fontColor([COLOR_ICON_SECONDARY]);
                }
              }
              .width('100%').constraintSize({ minHeight: 56 })
              .padding({ left: 6, right: 6, top: 6, bottom: 6 })
              .borderRadius(12)
              .opacity(opt.isClosed ? 0.55 : 1)
              .onClick((): void => { this.onPick(opt); });
            }
          }, (opt: ForwardTopicOption): string => `${opt.topicKind}:${opt.topicId}`);

          if (this.hasMore) {
            ListItem() {
              Row() {
                if (this.loadingMore) {
                  LoadingProgress().width(20).height(20).color(COLOR_PRIMARY);
                } else {
                  Button($r('app.string.fw_load_more_topics'))
                    .height(44).padding({ left: 20, right: 20 }).borderRadius(22)
                    .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_TEXT_PRIMARY)
                    .fontSize(14)
                    .onClick((): void => { this.onLoadMore(this.query); });
                }
              }
              .width('100%').justifyContent(FlexAlign.Center).padding({ top: 10, bottom: 10 });
            }
          }
        }
        .layoutWeight(1).width('100%').cachedCount(6);
      }
    }
    .width('100%').height('100%');
  }
}

// 3) 已选目标核对与发送前冲突处置子视图（对齐 Search.png / Topics.png / Cost.png / Preflight.png）。
@Component
export struct ForwardSelectedTargetsSubView {
  @Prop targets: ForwardTarget[] = [];
  @Prop issues: ForwardPreflightIssue[] = [];
  @Prop appDark: boolean = false;
  onBack: () => void = (): void => {};
  onRemoveTarget: (targetKey: string) => void = (_k: string): void => {};
  onReplaceTopic: (target: ForwardTarget) => void = (_t: ForwardTarget): void => {};
  onClearAll: () => void = (): void => {};
  onCancelSchedule: () => void = (): void => {};
  onClearComment: () => void = (): void => {};

  private issueFor(targetKey: string): ForwardPreflightIssue | null {
    for (let i: number = 0; i < this.issues.length; i++) {
      if (this.issues[i].targetKey === targetKey) { return this.issues[i]; }
    }
    return null;
  }

  private primaryIssueTitle(issue: ForwardPreflightIssue): string {
    if (issue.kind === 'slow_mode') {
      return str('fw_issue_slow_mode_title', issue.targetTitle);
    }
    if (issue.kind === 'schedule_incompatible' || issue.kind === 'comment_schedule_incompatible') {
      return str('fw_issue_schedule_conflict_title');
    }
    if (issue.kind === 'schedule_expired') {
      return str('fw_schedule_must_be_future');
    }
    if (issue.kind === 'comment_permission_denied') {
      return str('fw_issue_comment_denied_title', issue.targetTitle);
    }
    if (issue.kind === 'topic_unavailable') {
      return str('fw_issue_topic_unavailable_title', issue.targetTitle);
    }
    if (issue.kind === 'needs_topic') {
      return str('fw_issue_needs_topic_title', issue.targetTitle);
    }
    if (issue.kind === 'missing_snapshot') {
      return str('fw_issue_missing_snapshot_title', issue.targetTitle);
    }
    if (issue.kind === 'cannot_initiate') {
      return str('fw_issue_cannot_initiate_title', issue.targetTitle);
    }
    return str('fw_issue_permission_revoked_title');
  }

  private primaryIssueBody(issue: ForwardPreflightIssue): string {
    if (issue.kind === 'slow_mode') {
      return str('fw_issue_slow_mode_body', issue.waitSeconds);
    }
    if (issue.kind === 'schedule_incompatible') {
      return str('fw_issue_schedule_conflict_body');
    }
    if (issue.kind === 'comment_schedule_incompatible') {
      return str('fw_issue_comment_schedule_body');
    }
    if (issue.kind === 'schedule_expired') {
      return str('fw_schedule_must_be_future');
    }
    if (issue.kind === 'comment_permission_denied') {
      return str('fw_issue_comment_denied_body');
    }
    if (issue.kind === 'topic_unavailable') {
      return str('fw_issue_topic_unavailable_body');
    }
    if (issue.kind === 'needs_topic') {
      return str('fw_issue_needs_topic_body');
    }
    if (issue.kind === 'missing_snapshot') {
      return str('fw_issue_missing_snapshot_body');
    }
    if (issue.kind === 'cannot_initiate') {
      return str('fw_issue_cannot_initiate_body');
    }
    return issue.detail !== '' ? issue.detail : str('fw_issue_permission_revoked_body', issue.targetTitle);
  }

  private subtitleFor(target: ForwardTarget): string {
    const issue = this.issueFor(target.key);
    if (issue !== null) {
      return str('fw_target_temporarily_unavailable');
    }
    if (target.isSavedMessages) {
      return str('fw_saved_only_self');
    }
    if (target.topicKind === 'forum') {
      return str('fw_topic_replaceable');
    }
    if (target.topicKind === 'directMessages') {
      return str('fw_dm_replaceable');
    }
    const parts: string[] = [];
    if (target.username !== '') { parts.push(`@${target.username}`); }
    if (target.isArchived) { parts.push(str('cl_archive')); }
    if (target.paidMessageStarCount > 0) {
      parts.push(str('fw_stars_per_msg', target.paidMessageStarCount));
    }
    return parts.join(' · ');
  }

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

        Text(str('fw_selected_targets_header', this.targets.length))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).textAlign(TextAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      if (this.issues.length > 0) {
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(17).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
            Text(this.primaryIssueTitle(this.issues[0]))
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
          }
          Text(this.primaryIssueBody(this.issues[0]))
            .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
            .width('100%');

          Row({ space: 16 }) {
            if (this.issues[0].kind === 'needs_topic') {
              Text($r('app.string.fw_pick_topic'))
                .fontSize(13.5).fontWeight(FontWeight.Medium)
                .fontColor(this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT)
                .constraintSize({ minHeight: 36 }).padding({ top: 6, bottom: 6 })
                .onClick((): void => {
                  const target = this.targets.find((t: ForwardTarget): boolean => t.key === this.issues[0].targetKey);
                  if (target !== undefined) { this.onReplaceTopic(target); }
                });
            } else if (this.issues[0].kind === 'schedule_incompatible' || this.issues[0].kind === 'comment_schedule_incompatible') {
              Text($r('app.string.fw_cancel_schedule'))
                .fontSize(13.5).fontWeight(FontWeight.Medium)
                .fontColor(this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT)
                .constraintSize({ minHeight: 36 }).padding({ top: 6, bottom: 6 })
                .onClick((): void => { this.onCancelSchedule(); });
            } else if (this.issues[0].kind === 'comment_permission_denied') {
              Text($r('app.string.fw_clear_comment'))
                .fontSize(13.5).fontWeight(FontWeight.Medium)
                .fontColor(this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT)
                .constraintSize({ minHeight: 36 }).padding({ top: 6, bottom: 6 })
                .onClick((): void => { this.onClearComment(); });
            }
            if (this.issues[0].targetKey !== '') {
              Text(str('fw_remove_this_target'))
                .fontSize(13.5).fontWeight(FontWeight.Medium)
                .fontColor(this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT)
                .constraintSize({ minHeight: 36 }).padding({ top: 6, bottom: 6 })
                .onClick((): void => { this.onRemoveTarget(this.issues[0].targetKey); });
            }
          }
          .width('100%');
        }
        .width('100%').padding(12).borderRadius(14)
        .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT);
      }

      List({ space: 2 }) {
        ForEach(this.targets, (target: ForwardTarget): void => {
          ListItem() {
            Row({ space: 12 }) {
              AvatarView({
                avatarPath: target.avatarPath,
                initials: target.initials,
                colorSeed: target.chatId,
                savedMessages: target.isSavedMessages,
                avatarSize: 44
              });

              Column({ space: 2 }) {
                Text(forwardTargetDisplayPath(target))
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                if (this.subtitleFor(target) !== '') {
                  Text(this.subtitleFor(target))
                    .fontSize(12.5)
                    .fontColor(this.issueFor(target.key) !== null ? DANGER_COLOR : COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
              .onClick((): void => {
                if (target.topicKind === 'forum' || target.topicKind === 'directMessages') {
                  this.onReplaceTopic(target);
                }
              });

              Row() {
                SymbolGlyph($r('sys.symbol.minus_circle'))
                  .fontSize(20).fontColor([COLOR_ICON_SECONDARY]);
              }
              .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
              .accessibilityText($r('app.string.fw_remove_this_target'))
              .onClick((): void => { this.onRemoveTarget(target.key); });
            }
            .width('100%').constraintSize({ minHeight: 56 })
            .padding({ left: 4, right: 0, top: 4, bottom: 4 });
          }
        }, (target: ForwardTarget): string => target.key);
      }
      .layoutWeight(1).width('100%').cachedCount(6);

      if (this.targets.length > 0) {
        Row() {
          Text($r('app.string.fw_clear_selection'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .onClick((): void => { this.onClearAll(); });
        }
        .width('100%').justifyContent(FlexAlign.Center);
      }

      Button($r('app.string.fw_back_to_sheet'))
        .width('100%').height(46).borderRadius(23)
        .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
        .fontSize(15.5).fontWeight(FontWeight.Medium)
        .onClick((): void => { this.onBack(); });
    }
    .width('100%').height('100%');
  }
}

// 4) 发送方式子视图：静音 + 立即 / 1 小时后 / 明早 09:00 / 指定时间（对齐 Sending.png）。
@Component
export struct ForwardSendOptionsSubView {
  @Prop options: ForwardSendOptionsState = { silent: false, schedulePreset: 'now', scheduleUnixSec: 0 };
  onBack: () => void = (): void => {};
  onUpdate: (next: ForwardSendOptionsState) => void = (_o: ForwardSendOptionsState): void => {};
  onPickCustomDateTime: () => void = (): void => {};

  private setPreset(preset: ForwardSchedulePreset): void {
    this.onUpdate({
      silent: this.options.silent,
      schedulePreset: preset,
      scheduleUnixSec: preset === 'custom' ? this.options.scheduleUnixSec : 0
    });
  }

  @Builder
  presetRow(icon: string, label: Resource, preset: ForwardSchedulePreset, trailingText: string = '') {
    Row({ space: 12 }) {
      SymbolGlyph($r(icon)).fontSize(18).fontColor([COLOR_TEXT_SECONDARY]);
      Text(label)
        .fontSize(15.5).fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1);
      if (trailingText !== '') {
        Text(trailingText).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      }
      if (this.options.schedulePreset === preset) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(22).fontColor([COLOR_PRIMARY]);
      } else {
        SymbolGlyph($r('sys.symbol.circle')).fontSize(22).fontColor([COLOR_ICON_SECONDARY]);
      }
    }
    .width('100%').constraintSize({ minHeight: 50 })
    .padding({ left: 6, right: 6, top: 8, bottom: 8 })
    .onClick((): void => {
      if (preset === 'custom') {
        this.onPickCustomDateTime();
      } else {
        this.setPreset(preset);
      }
    });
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

        Text($r('app.string.fw_send_mode_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).textAlign(TextAlign.Center);

        Row() {
          Text($r('app.string.done'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .constraintSize({ minWidth: 44, minHeight: 44 })
        .padding({ left: 8, right: 8 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => { this.onBack(); });
      }
      .width('100%');

      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text($r('app.string.fw_silent_send'))
                .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.fw_silent_send_hint'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start);

            Toggle({ type: ToggleType.Switch, isOn: this.options.silent })
              .selectedColor(COLOR_PRIMARY)
              .onChange((isOn: boolean): void => {
                if (isOn !== this.options.silent) {
                  this.onUpdate({
                    silent: isOn,
                    schedulePreset: this.options.schedulePreset,
                    scheduleUnixSec: this.options.scheduleUnixSec
                  });
                }
              });
          }
          .width('100%').padding({ top: 6, bottom: 6 });

          Divider().color($r('app.color.divider')).strokeWidth(0.5);

          Text($r('app.string.fw_send_time_section'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
            .width('100%').padding({ top: 4 });

          this.presetRow('sys.symbol.paperplane', $r('app.string.fw_schedule_now'), 'now');
          this.presetRow('sys.symbol.clock', $r('app.string.fw_schedule_in_1h'), 'in_1h');
          this.presetRow('sys.symbol.sun_max', $r('app.string.fw_schedule_tomorrow_9am'), 'tomorrow_9am');
          this.presetRow(
            'sys.symbol.calendar',
            $r('app.string.fw_schedule_custom'),
            'custom',
            formatCustomDateTimeFull(this.options.scheduleUnixSec)
          );

          Text($r('app.string.fw_schedule_local_time_hint'))
            .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
            .width('100%').padding({ top: 6 });
        }
        .width('100%');
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off);
    }
    .width('100%').height('100%');
  }
}

// 5) 付费星币明细与涨价重确认子视图（对齐 Cost.png / Preflight.png）。
@Component
export struct ForwardCostConfirmSubView {
  @Prop summary: ForwardCostSummary = { paidLines: [], freeTargetCount: 0, totalStars: 0, hasPaidTargets: false };
  @Prop priceChangedOld: number = 0;
  @Prop priceChangedNew: number = 0;
  @Prop appDark: boolean = false;
  onBack: () => void = (): void => {};
  onConfirmPay: () => void = (): void => {};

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

        Text($r('app.string.fw_cost_confirm_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).textAlign(TextAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      Scroll() {
        Column({ space: 14 }) {
          if (this.summary.paidLines.length > 0) {
            Column({ space: 6 }) {
              AvatarView({
                avatarPath: this.summary.paidLines[0].avatarPath,
                initials: this.summary.paidLines[0].initials,
                colorSeed: this.summary.paidLines[0].chatId,
                savedMessages: false,
                avatarSize: 56
              });
              Text(this.summary.paidLines.length === 1
                ? this.summary.paidLines[0].targetTitle
                : str('fw_cost_paid_targets_n', this.summary.paidLines.length))
                .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.star_fill')).fontSize(22).fontColor(['#F5A623']);
                Text(str('fw_stars_total', this.summary.totalStars))
                  .fontSize(26).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
              }
            }
            .width('100%').padding({ top: 6, bottom: 6 }).alignItems(HorizontalAlign.Center);
          }

          if (this.priceChangedOld !== this.priceChangedNew && this.priceChangedNew > 0) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
                  .fontSize(16).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
                Text($r('app.string.fw_price_changed_title'))
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
              }
              Text(str('fw_price_changed_body', this.priceChangedOld, this.priceChangedNew))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%').padding(12).borderRadius(14)
            .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT)
            .alignItems(HorizontalAlign.Start);
          }

          Text($r('app.string.fw_cost_breakdown'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
            .width('100%');

          Column({ space: 10 }) {
            ForEach(this.summary.paidLines, (line: ForwardCostLine): void => {
              Column({ space: 6 }) {
                if (this.summary.paidLines.length > 1) {
                  Text(line.targetTitle)
                    .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                    .width('100%');
                }
                Row() {
                  Text(str('fw_cost_messages_line', line.messageCount))
                    .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                  Text(str('fw_stars_total', line.messageStars))
                    .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                }
                .width('100%');
                if (line.commentCount > 0) {
                  Row() {
                    Text($r('app.string.fw_cost_comment_line'))
                      .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                    Text(str('fw_stars_total', line.commentStars))
                      .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                  }
                  .width('100%');
                }
                Divider().color($r('app.color.divider')).strokeWidth(0.5);
              }
              .width('100%');
            }, (line: ForwardCostLine): string => line.targetKey);

            if (this.summary.freeTargetCount > 0) {
              Row() {
                Text(str('fw_cost_other_free_targets', this.summary.freeTargetCount))
                  .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
                Text($r('app.string.fw_cost_free'))
                  .fontSize(14.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width('100%');
            }
          }
          .width('100%');

          Text(this.summary.paidLines.length > 1
            ? str('fw_cost_authorize_multi_note', this.summary.paidLines.length, this.summary.totalStars)
            : str('fw_cost_authorize_note',
              this.summary.paidLines.length > 0 ? this.summary.paidLines[0].unitStars : 0))
            .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY).width('100%');
        }
        .width('100%');
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off);

      Button(str('fw_pay_and_send', this.summary.totalStars))
        .width('100%').height(46).borderRadius(23)
        .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
        .fontSize(15.5).fontWeight(FontWeight.Medium)
        .onClick((): void => { this.onConfirmPay(); });
    }
    .width('100%').height('100%');
  }
}

// 6) 实时进度与结果核对子视图（对齐 Results.png / Recovery.png）。
@Component
export struct ForwardResultSubView {
  @Prop sending: boolean = false;
  @Prop messageCount: number = 0;
  @Prop progressList: ForwardTargetProgress[] = [];
  @Prop commentText: string = '';
  @Prop currentTargetIndex: number = 0;
  @Prop showStopConfirm: boolean = false;
  @Prop appDark: boolean = false;
  onCloseRequest: () => void = (): void => {};
  onStopConfirm: () => void = (): void => {};
  onStopCancel: () => void = (): void => {};
  onRetryRemaining: () => void = (): void => {};
  onRetryCommentsOnly: () => void = (): void => {};
  onInspectChat: (chatId: number, topicKind: string, topicId: number) => void =
    (_c: number, _k: string, _t: number): void => {};
  onDone: () => void = (): void => {};

  private statusLabel(p: ForwardTargetProgress): string {
    if (p.status === 'confirmed') { return str('fw_status_confirmed'); }
    if (p.status === 'submitted') { return str('fw_status_submitted'); }
    if (p.status === 'scheduled') { return str('fw_status_scheduled'); }
    if (p.status === 'sending') { return str('fw_status_sending'); }
    if (p.status === 'pending') { return str('fw_status_pending'); }
    if (p.status === 'stopped') { return str('fw_status_stopped'); }
    if (p.status === 'uncertain') { return str('fw_status_uncertain'); }
    if (p.status === 'comment_failed') { return str('fw_status_comment_failed'); }
    const rem: number = p.failedIds.length + p.notAttemptedIds.length;
    return rem > 0 ? str('fw_status_remaining_n', rem) : str('fw_status_failed');
  }

  private statusDetail(p: ForwardTargetProgress): string {
    if (p.status === 'confirmed') {
      return p.commentStatus === 'confirmed'
        ? str('fw_detail_msgs_and_comment_sent')
        : str('fw_detail_n_confirmed', p.confirmedIds.length > 0 ? p.confirmedIds.length : p.totalMessages);
    }
    if (p.status === 'submitted') { return str('fw_detail_waiting_confirm'); }
    if (p.status === 'scheduled') { return str('fw_detail_scheduled_done'); }
    if (p.status === 'sending') { return str('fw_detail_submitting'); }
    if (p.status === 'pending' || p.status === 'stopped') { return str('fw_detail_not_started'); }
    if (p.status === 'uncertain') { return str('fw_detail_timeout_check'); }
    if (p.status === 'comment_failed') { return str('fw_detail_msgs_sent_comment_failed'); }
    if (p.failedIds.length > 0 && p.notAttemptedIds.length > 0) {
      return str('fw_detail_failed_and_not_started', p.failedIds.length, p.notAttemptedIds.length);
    }
    if (p.failedIds.length > 0) {
      return str('fw_detail_n_failed', p.failedIds.length);
    }
    return p.errorMessage !== '' ? p.errorMessage : str('fw_status_failed');
  }

  private statusColor(p: ForwardTargetProgress): ResourceColor {
    if (p.status === 'confirmed' || p.status === 'scheduled') { return COLOR_PRIMARY; }
    if (p.status === 'uncertain' || p.status === 'comment_failed' || p.status === 'partial') {
      return this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT;
    }
    if (p.status === 'failed') { return DANGER_COLOR; }
    return COLOR_TEXT_SECONDARY;
  }

  private firstUncertainTarget(): ForwardTargetProgress | null {
    for (let i: number = 0; i < this.progressList.length; i++) {
      if (this.progressList[i].status === 'uncertain' ||
        this.progressList[i].uncertainIds.length > 0 ||
        this.progressList[i].commentStatus === 'uncertain') {
        return this.progressList[i];
      }
    }
    return null;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: 12 }) {
        Row() {
          Row().width(44).height(44);
          Column({ space: 2 }) {
            Text(this.sending ? $r('app.string.fw_sending_title') : $r('app.string.fw_results_title'))
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
            Text(str('fw_results_subtitle', this.messageCount, this.progressList.length))
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Center);

          Row() {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          }
          .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.surface_alt'))
          .accessibilityText($r('app.string.close'))
          .onClick((): void => { this.onCloseRequest(); });
        }
        .width('100%');

        if (this.sending) {
          Column({ space: 6 }) {
            Row() {
              Text(str('fw_sending_step', Math.min(this.currentTargetIndex + 1, Math.max(1, this.progressList.length))))
                .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
              Text(`${Math.min(this.currentTargetIndex + 1, this.progressList.length)} / ${this.progressList.length}`)
                .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%');
            Progress({
              value: Math.min(this.currentTargetIndex + 1, Math.max(1, this.progressList.length)),
              total: Math.max(1, this.progressList.length),
              type: ProgressType.Linear
            })
              .width('100%').height(4).color(COLOR_PRIMARY).backgroundColor($r('app.color.surface_alt'));
          }
          .width('100%');
        }

        if (!this.sending && countRetryableMessages(this.progressList) === 0 &&
          countRetryableComments(this.progressList) > 0) {
          Column({ space: 6 }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
                .fontSize(16).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
              Text(str('fw_comment_failed_banner_title', countRetryableComments(this.progressList)))
                .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
            }
            Text($r('app.string.fw_comment_failed_banner_body'))
              .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%').padding(12).borderRadius(14)
          .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT)
          .alignItems(HorizontalAlign.Start);

          if (this.commentText.trim() !== '') {
            Column({ space: 4 }) {
              Text($r('app.string.fw_current_comment_label'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              Text(this.commentText.trim())
                .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY).maxLines(3)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .width('100%').padding(12).borderRadius(12).backgroundColor($r('app.color.surface_alt'))
            .alignItems(HorizontalAlign.Start);
          }
        }

        List({ space: 4 }) {
          ForEach(this.progressList, (p: ForwardTargetProgress): void => {
            ListItem() {
              Row({ space: 12 }) {
                AvatarView({
                  avatarPath: p.avatarPath,
                  initials: p.initials,
                  colorSeed: p.chatId,
                  savedMessages: p.isSavedMessages,
                  avatarSize: 44
                });
                Column({ space: 2 }) {
                  Text(p.displayPath)
                    .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(this.statusDetail(p))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                Row({ space: 4 }) {
                  Text(this.statusLabel(p))
                    .fontSize(13.5).fontWeight(FontWeight.Medium)
                    .fontColor(this.statusColor(p));
                  if (p.status === 'sending') {
                    LoadingProgress().width(15).height(15).color(COLOR_PRIMARY);
                  } else if (p.status === 'confirmed') {
                    SymbolGlyph($r('sys.symbol.checkmark')).fontSize(13).fontColor([COLOR_PRIMARY]);
                  } else if (p.status === 'uncertain') {
                    SymbolGlyph($r('sys.symbol.arrow_up_right'))
                      .fontSize(12).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
                  }
                }
              }
              .width('100%').constraintSize({ minHeight: 56 })
              .padding({ left: 4, right: 4, top: 4, bottom: 4 })
              .onClick((): void => {
                // 发送中绝不允许行点击旁路退出，统一走停止确认流程。
                if (this.sending) {
                  this.onCloseRequest();
                  return;
                }
                if (p.status === 'uncertain' || p.status === 'submitted' || p.status === 'confirmed' ||
                  p.commentStatus === 'uncertain') {
                  this.onInspectChat(p.chatId, p.topicKind, p.topicId);
                }
              });
            }
          }, (p: ForwardTargetProgress): string => `${p.targetKey}:${p.status}:${p.confirmedIds.length}:${p.commentStatus}`);
        }
        .layoutWeight(1).width('100%').cachedCount(6);

        if (this.sending) {
          Text($r('app.string.fw_sent_cannot_recall_hint'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).width('100%');
        } else if (hasAnyUncertainProgress(this.progressList) && this.firstUncertainTarget() !== null) {
          Column({ space: 6 }) {
            Text($r('app.string.fw_uncertain_no_auto_retry_title'))
              .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
            Text(str('fw_uncertain_no_auto_retry_body', this.firstUncertainTarget()!.displayPath))
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
            Text($r('app.string.fw_go_check_chat'))
              .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
              .padding({ top: 4, bottom: 4 })
              .onClick((): void => {
                const target = this.firstUncertainTarget();
                if (target !== null) {
                  this.onInspectChat(target.chatId, target.topicKind, target.topicId);
                }
              });
          }
          .width('100%').padding(12).borderRadius(14)
          .backgroundColor(this.appDark ? '#182C26' : '#ECF6F2')
          .alignItems(HorizontalAlign.Start);
        }

        if (this.sending) {
          Button($r('app.string.fw_stop_remaining'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onCloseRequest(); });
        } else if (countRetryableMessages(this.progressList) > 0) {
          Button(str('fw_retry_remaining_n', countRetryableMessages(this.progressList)))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onRetryRemaining(); });
        } else if (countRetryableComments(this.progressList) > 0) {
          Button($r('app.string.fw_retry_comment_only'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onRetryCommentsOnly(); });
        } else {
          Button($r('app.string.done'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onDone(); });
        }
      }
      .width('100%').height('100%');

      // 发送中关闭二次确认（对齐 Results.png 中屏）
      if (this.showStopConfirm) {
        Column() {
          Column({ space: 12 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.pause_fill')).fontSize(22).fontColor([COLOR_PRIMARY]);
            }
            .width(48).height(48).borderRadius(16)
            .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
            .justifyContent(FlexAlign.Center);

            Text($r('app.string.fw_stop_confirm_title'))
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
            Text($r('app.string.fw_stop_confirm_body'))
              .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY)
              .textAlign(TextAlign.Center);

            Button($r('app.string.fw_stop_remaining'))
              .width('100%').height(46).borderRadius(23)
              .backgroundColor(this.appDark ? '#3D1E1E' : '#FDECEC')
              .fontColor(DANGER_COLOR)
              .fontSize(15.5).fontWeight(FontWeight.Medium)
              .onClick((): void => { this.onStopConfirm(); });

            Button($r('app.string.cancel'))
              .width('100%').height(42).borderRadius(21)
              .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
              .fontSize(15)
              .onClick((): void => { this.onStopCancel(); });
          }
          .width('100%').padding({ left: 18, right: 18, top: 20, bottom: 12 })
          .borderRadius(22).backgroundColor($r('app.color.surface'))
          .shadow({ radius: 18, color: '#33000000', offsetX: 0, offsetY: -4 });
        }
        .width('100%').height('100%').backgroundColor('#55000000')
        .justifyContent(FlexAlign.End)
        .onClick((): void => { this.onStopCancel(); });
      }
    }
    .width('100%').height('100%');
  }
}

// 7) 源消息权限核对子视图：部分可转 / 禁止转发 / 未能核验（对齐 Source.png / Recovery.png）。
@Component
export struct ForwardSourceReviewSubView {
  @Prop mode: string = 'partial'; // 'partial' | 'blocked' | 'error' | 'copy_restricted'
  @Prop items: ForwardSourceItemInfo[] = [];
  @Prop forwardableCount: number = 0;
  @Prop appDark: boolean = false;
  onClose: () => void = (): void => {};
  onConfirmPartial: () => void = (): void => {};
  onRetryVerify: () => void = (): void => {};
  onAcceptAttributedFallback: () => void = (): void => {};

  private blockedCount(): number {
    return Math.max(0, this.items.length - this.forwardableCount);
  }

  private blockedSummaryBody(): string {
    if (this.items.length === 0) {
      return str('fw_cannot_forward_desc_body');
    }
    let allDeleted: boolean = true;
    let allScheduled: boolean = true;
    for (let i: number = 0; i < this.items.length; i++) {
      if (this.items[i].blockReason !== 'deleted') { allDeleted = false; }
      if (this.items[i].blockReason !== 'scheduled') { allScheduled = false; }
    }
    if (allDeleted) { return str('fw_cannot_forward_deleted_body'); }
    if (allScheduled) { return str('fw_cannot_forward_scheduled_body'); }
    return str('fw_cannot_forward_desc_body');
  }

  private reasonLabel(item: ForwardSourceItemInfo): string {
    if (item.blockReason === 'scheduled') { return str('fw_source_reason_scheduled'); }
    if (item.blockReason === 'deleted') { return str('fw_source_reason_deleted'); }
    return str('fw_source_reason_restricted');
  }

  private titleLabel(item: ForwardSourceItemInfo): string {
    if (item.contentType === 'photo') { return str('preview_photo'); }
    if (item.contentType === 'video') { return str('preview_video'); }
    if (item.contentType === 'file') { return item.fileName !== '' ? item.fileName : str('preview_file'); }
    if (item.contentType === 'audio') { return str('preview_music'); }
    if (item.contentType === 'voice') { return str('preview_voice'); }
    return str('fw_type_text');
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
        .onClick((): void => { this.onClose(); });

        Column({ space: 2 }) {
          Text(this.mode === 'partial' ? $r('app.string.fw_review_content_title')
            : (this.mode === 'copy_restricted' ? $r('app.string.fw_copy_restricted_title')
              : (this.mode === 'blocked' ? $r('app.string.fw_cannot_forward_title')
                : $r('app.string.fw_verify_failed_title'))))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          if (this.mode === 'partial') {
            Text(str('fw_selected_messages_n', this.items.length))
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
          }
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Center);

        Row().width(44).height(44);
      }
      .width('100%');

      if (this.mode === 'partial') {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(16).fontColor([this.appDark ? WARN_ACCENT_DARK : WARN_ACCENT_LIGHT]);
            Text(str('fw_partial_blocked_title', this.blockedCount()))
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
          }
          Text(str('fw_partial_blocked_body', this.forwardableCount))
            .fontSize(12.5).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%').padding(12).borderRadius(14)
        .backgroundColor(this.appDark ? WARN_BG_DARK : WARN_BG_LIGHT)
        .alignItems(HorizontalAlign.Start);

        List({ space: 4 }) {
          ForEach(this.items, (item: ForwardSourceItemInfo): void => {
            ListItem() {
              Row({ space: 12 }) {
                if (item.thumbPath !== '' && item.canBeForwarded) {
                  Image('file://' + item.thumbPath)
                    .width(40).height(40).borderRadius(10).objectFit(ImageFit.Cover);
                } else {
                  Row() {
                    SymbolGlyph($r(item.canBeForwarded ? 'sys.symbol.text_bubble' : 'sys.symbol.lock_shield'))
                      .fontSize(18)
                      .fontColor([item.canBeForwarded ? COLOR_PRIMARY : COLOR_ICON_SECONDARY]);
                  }
                  .width(40).height(40).borderRadius(10).backgroundColor($r('app.color.surface_alt'))
                  .justifyContent(FlexAlign.Center);
                }

                Column({ space: 2 }) {
                  Text(item.canBeForwarded ? this.titleLabel(item) : $r('app.string.fw_restricted_message_label'))
                    .fontSize(14.5).fontWeight(FontWeight.Medium)
                    .fontColor(item.canBeForwarded ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY);
                  Text(item.canBeForwarded
                    ? (item.text !== '' ? item.text : this.titleLabel(item))
                    : this.reasonLabel(item))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                SymbolGlyph($r(item.canBeForwarded ? 'sys.symbol.checkmark' : 'sys.symbol.lock'))
                  .fontSize(16)
                  .fontColor([item.canBeForwarded ? COLOR_PRIMARY : COLOR_ICON_SECONDARY]);
              }
              .width('100%').constraintSize({ minHeight: 54 }).padding({ left: 4, right: 4, top: 4, bottom: 4 })
              .opacity(item.canBeForwarded ? 1 : 0.65);
            }
          }, (item: ForwardSourceItemInfo): string => `${item.messageId}`);
        }
        .layoutWeight(1).width('100%').cachedCount(6);

        Button(str('fw_forward_available_n', this.forwardableCount))
          .width('100%').height(46).borderRadius(23)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .fontSize(15.5).fontWeight(FontWeight.Medium)
          .onClick((): void => { this.onConfirmPartial(); });
      } else if (this.mode === 'copy_restricted') {
        Column({ space: 12 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.lock_shield')).fontSize(26).fontColor([COLOR_PRIMARY]);
          }
          .width(56).height(56).borderRadius(18)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center);
          Text($r('app.string.fw_copy_restricted_title'))
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.fw_copy_restricted_body'))
            .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
          Button($r('app.string.fw_continue_with_source'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onAcceptAttributedFallback(); });
          Button($r('app.string.cancel'))
            .width('100%').height(44).borderRadius(22)
            .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_TEXT_PRIMARY)
            .fontSize(15)
            .onClick((): void => { this.onClose(); });
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
      } else if (this.mode === 'blocked') {
        Column({ space: 12 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.lock_shield')).fontSize(26).fontColor([COLOR_PRIMARY]);
          }
          .width(56).height(56).borderRadius(18)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center);
          Text($r('app.string.fw_cannot_forward_desc_title'))
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(this.blockedSummaryBody())
            .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
          Button($r('app.string.fw_back_to_original'))
            .height(44).padding({ left: 24, right: 24 }).borderRadius(22)
            .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
            .fontSize(14.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onClose(); });
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
      } else {
        Column({ space: 12 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.lock_shield')).fontSize(26).fontColor([COLOR_PRIMARY]);
          }
          .width(56).height(56).borderRadius(18)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center);
          Text($r('app.string.fw_verify_failed_title'))
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.fw_verify_failed_body'))
            .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
          Button($r('app.string.fw_recheck_permissions'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => { this.onRetryVerify(); });
          Button($r('app.string.cancel'))
            .width('100%').height(42).borderRadius(21)
            .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
            .fontSize(15)
            .onClick((): void => { this.onClose(); });
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 16, right: 16 });
      }
    }
    .width('100%').height('100%');
  }
}
