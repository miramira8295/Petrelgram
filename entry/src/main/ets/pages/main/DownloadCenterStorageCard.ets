import { formatBytes } from '../../store/StorageApi';
import { ProtectedGroupRecord } from '../../util/protectedChatsModel';
import { computeInitials } from '../../store/ChatEntry';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { AvatarView } from '../chatlist/AvatarView';
import { str } from '../../util/strings';
import {
  accentSoft, COLOR_DIVIDER, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';

// 下载中心与存储使用情况共用的顶部「应用缓存 + 永不清除」总览卡片（23vp 圆角）。
// 展示应用缓存占用、一键清理入口、已存本地与设备可用空间、最多 3 个例外群头像预览、
// 超出普通缓存上限软提醒，以及例外群读取失败时的 fail-safe 警示条。

const CARD_RADIUS: number = 23;
const MAX_PREVIEW_AVATARS: number = 3;

@Component
export struct DownloadCenterStorageCard {
  @Prop cacheBytes: number = -1;
  @Prop localBytes: number = 0;
  @Prop freeBytes: number = -1;
  @Prop ordinaryLimit: number = 0;
  @Prop clearing: boolean = false;
  @Prop protectedCount: number = 0;
  @Prop protectedPreview: ProtectedGroupRecord[] = [];
  @Prop protectedLoadError: boolean = false;
  @Prop showStorageLink: boolean = true;
  onClear: () => void = (): void => {};
  onOpenStorageUsage: () => void = (): void => {};
  onOpenProtectedGroups: () => void = (): void => {};
  onRetryProtected: () => void = (): void => {};

  private readonly countFlip: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });

  private cacheText(): string {
    return this.cacheBytes < 0 ? '--' : formatBytes(this.cacheBytes);
  }

  private sublineText(): string {
    const parts: string[] = [];
    parts.push(`${str('dc_badge_saved_local')} ${formatBytes(Math.max(0, this.localBytes))}`);
    if (this.freeBytes >= 0) {
      parts.push(`${str('dc_device_free', '').trim()} ${formatBytes(this.freeBytes)}`);
    }
    return parts.join(' · ');
  }

  private overOrdinaryLimit(): boolean {
    return this.ordinaryLimit > 0 && this.cacheBytes > this.ordinaryLimit;
  }

  private previewList(): ProtectedGroupRecord[] {
    return this.protectedPreview.slice(0, MAX_PREVIEW_AVATARS);
  }

  private animateCount(): boolean {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180) > 0;
  }

  build() {
    Column({ space: 10 }) {
      // 顶部主数 + 清理缓存按钮
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Row({ space: 4 }) {
            Text($r('app.string.dc_app_cache_label'))
              .fontSize(12.5).fontWeight(500).fontColor(COLOR_TEXT_SECONDARY);
            if (this.showStorageLink) {
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(11).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.75);
            }
          }
          .alignItems(VerticalAlign.Center);

          Text(this.cacheText())
            .fontSize(28).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .onClick((): void => {
          if (this.showStorageLink && !this.clearing) {
            this.onOpenStorageUsage();
          }
        });

        Button() {
          Row({ space: 5 }) {
            if (this.clearing) {
              LoadingProgress().width(15).height(15).color(COLOR_PRIMARY);
            }
            Text($r('app.string.dc_clear_cache'))
              .fontSize(13.5).fontWeight(600).fontColor(COLOR_PRIMARY);
          }
        }
        .height(36)
        .padding({ left: 15, right: 15 })
        .borderRadius(18)
        .backgroundColor(accentSoft())
        .enabled(!this.clearing && !this.protectedLoadError)
        .opacity(this.protectedLoadError ? 0.45 : 1)
        .onClick((): void => { this.onClear(); });
      }
      .width('100%')
      .alignItems(VerticalAlign.Center);

      // 已存本地 · 设备可用
      Text(this.sublineText())
        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%');

      // 超出普通缓存上限软说明（仅在存在例外群或总量超上限时提示）
      if (this.overOrdinaryLimit()) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(14).fontColor([COLOR_PRIMARY]);
          Text(str('dc_over_limit_note', formatBytes(this.ordinaryLimit)))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .layoutWeight(1);
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 7, bottom: 7 })
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(12)
        .alignItems(VerticalAlign.Center);
      }

      Divider().strokeWidth('1px').color(COLOR_DIVIDER);

      // 永不清除例外群入口行
      Row({ space: 8 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.checkmark_shield'))
            .fontSize(15).fontColor([$r('app.color.dc_ok')]);
        }
        .width(26).height(26).borderRadius(13)
        .backgroundColor($r('app.color.dc_ok_soft'))
        .justifyContent(FlexAlign.Center);

        Text($r('app.string.pg_never_clear'))
          .fontSize(14).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1);

        if (this.protectedCount > 0 && this.previewList().length > 0) {
          Row() {
            ForEach(this.previewList(), (grp: ProtectedGroupRecord, idx: number) => {
              Row() {
                AvatarView({
                  avatarPath: grp.avatarPath,
                  initials: computeInitials(grp.title),
                  colorSeed: grp.chatId,
                  avatarSize: 22,
                  savedMessages: grp.isSavedMessages === true
                });
              }
              .borderRadius(12)
              .borderWidth(1.5)
              .borderColor(COLOR_SURFACE)
              .margin({ left: idx === 0 ? 0 : -7 });
            }, (grp: ProtectedGroupRecord): string => `${grp.chatId}|${grp.avatarPath}|${grp.isSavedMessages ? 1 : 0}`);
          }
          .alignItems(VerticalAlign.Center);
        }

        if (this.protectedCount > 0) {
          Row({ space: 2 }) {
            Text(`${this.protectedCount}`)
              .fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY)
              .contentTransition(this.animateCount() ? this.countFlip : undefined);
            Text($r('app.string.pg_count_suffix'))
              .fontSize(13).fontWeight(500).fontColor(COLOR_TEXT_SECONDARY);
          }
          .alignItems(VerticalAlign.Center);
        } else {
          Text($r('app.string.pg_add_btn'))
            .fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY);
        }

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
      }
      .width('100%')
      .padding({ top: 2, bottom: 2 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onOpenProtectedGroups(); });

      // fail-safe 读取失败提醒条
      if (this.protectedLoadError) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(15).fontColor([$r('app.color.dc_warn')]);
          Text($r('app.string.pg_card_error_banner'))
            .fontSize(12).fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Text($r('app.string.dc_action_retry'))
            .fontSize(12.5).fontWeight(600).fontColor(COLOR_PRIMARY)
            .onClick((): void => { this.onRetryProtected(); });
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.dc_warn_soft'))
        .borderRadius(12)
        .alignItems(VerticalAlign.Center);
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 15, bottom: 13 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(CARD_RADIUS)
    .clip(true)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'));
  }
}
