import { curves } from '@kit.ArkUI';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import { NativeGlassHost } from '../chat/NativeGlassHost';
import { AvatarView } from '../chatlist/AvatarView';
import { contentSideGutter } from '../../util/contentWidth';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { formatTTL } from '../../util/formatTTL';
import { SLOW_MODE_PRESETS } from '../../util/chatPermissions';
import { str } from '../../util/strings';

// Petrelgram V8 群管理统一视觉规范（对齐全部 18 组 UED 设计稿与深浅色主题）
export const GA_CONTENT_MAX_W: number = 402;
export const GA_SIDE_PADDING: number = 21;
export const GA_ROW_H: number = 57;
export const GA_HEADER_H: number = 56;
export const GA_CARD_RADIUS: number = 16;

export type GaTint = 'green' | 'blue' | 'purple' | 'orange' | 'red' | 'neutral';

export function gaPageBg(dark: boolean): string {
  return dark ? '#101513' : '#FFFFFF';
}

export function gaSurfaceBg(dark: boolean): string {
  return dark ? '#1B221F' : '#F3F6F4';
}

export function gaDividerColor(dark: boolean): string {
  return dark ? '#1FFFFFFF' : '#12000000';
}

export function gaSoftFill(tint: GaTint, dark: boolean): string {
  if (tint === 'green') { return dark ? '#243C33' : '#E2F2EB'; }
  if (tint === 'blue') { return dark ? '#203044' : '#E7F0FC'; }
  if (tint === 'purple') { return dark ? '#2B2540' : '#EFEAFC'; }
  if (tint === 'orange') { return dark ? '#3D2E1D' : '#FDEEE0'; }
  if (tint === 'red') { return dark ? '#3F2323' : '#FDEAEA'; }
  return dark ? '#262E2B' : '#EEF2F0';
}

export function gaIconFg(tint: GaTint, dark: boolean): string {
  if (tint === 'green') { return dark ? '#5AD1A4' : '#0D6A4E'; }
  if (tint === 'blue') { return dark ? '#79B2FF' : '#2E6FD8'; }
  if (tint === 'purple') { return dark ? '#B29CFF' : '#6A4BD1'; }
  if (tint === 'orange') { return dark ? '#FFB36B' : '#C96A14'; }
  if (tint === 'red') { return dark ? '#FF8080' : '#C63838'; }
  return dark ? '#B8C2BD' : '#525B62';
}

export function gaDangerColor(dark: boolean): string {
  return dark ? '#FF6B6B' : '#C63838';
}

export function gaHorizontalPad(screenW: number): number {
  const gutter: number = contentSideGutter(screenW);
  if (gutter > 0) {
    return GA_SIDE_PADDING + gutter;
  }
  if (screenW > GA_CONTENT_MAX_W + GA_SIDE_PADDING * 2) {
    return Math.floor((screenW - GA_CONTENT_MAX_W) / 2);
  }
  return GA_SIDE_PADDING;
}

export function gaFormatDateTime(epochSeconds: number): string {
  if (epochSeconds <= 0) {
    return '';
  }
  const d: Date = new Date(epochSeconds * 1000);
  const year: number = d.getFullYear();
  const month: number = d.getMonth() + 1;
  const day: number = d.getDate();
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `${year}-${month < 10 ? '0' + month : month}-${day < 10 ? '0' + day : day} ${hh}:${mm}`;
}

export function gaRelativeTime(epochSeconds: number): string {
  if (epochSeconds <= 0) {
    return '';
  }
  const nowSec: number = Math.floor(Date.now() / 1000);
  const diff: number = Math.max(0, nowSec - epochSeconds);
  if (diff < 60) {
    return str('ga_time_just_now');
  }
  if (diff < 3600) {
    return str('ga_time_minutes_ago', `${Math.floor(diff / 60)}`);
  }
  if (diff < 86400) {
    return str('ga_time_hours_ago', `${Math.floor(diff / 3600)}`);
  }
  return gaFormatDateTime(epochSeconds);
}

export function gaErrorText(rawMessage: string, fallback: string): string {
  const upper: string = rawMessage.toUpperCase();
  const isNonPermAdminErr: boolean = upper.indexOf('ADMIN_RIGHTS_EMPTY') >= 0 ||
    upper.indexOf('ADMINS_TOO_MUCH') >= 0 ||
    upper.indexOf('ADMIN_RANK_INVALID') >= 0 ||
    upper.indexOf('ADMIN_RANK_EMOJI') >= 0;
  if (!isNonPermAdminErr && (upper.indexOf('CHAT_ADMIN_REQUIRED') >= 0 ||
    upper.indexOf('RIGHT_FORBIDDEN') >= 0 ||
    upper.indexOf('FORBIDDEN') >= 0 ||
    upper.indexOf('RIGHTS') >= 0)) {
    return str('ga_no_permission');
  }
  return fallback !== '' ? fallback : rawMessage;
}

export function gaAutoDeleteSummary(seconds: number): string {
  if (seconds <= 0) { return str('close'); }
  if (seconds === 86400) { return str('ps_1_day'); }
  if (seconds === 604800) { return str('ps_1_week'); }
  if (seconds === 2592000 || seconds === 2678400) { return str('ps_1_month'); }
  if (seconds === 31536000) { return `1${str('ttl_badge_year')}`; }
  if (seconds % 86400 === 0) {
    return `${Math.round(seconds / 86400)}${str('ttl_badge_day')}`;
  }
  return formatTTL(seconds);
}

export function gaSlowModeLabel(seconds: number): string {
  if (seconds <= 0) { return str('slow_off'); }
  if (seconds === 5) { return str('slow_5s'); }
  if (seconds === 10) { return str('slow_10s'); }
  if (seconds === 30) { return str('slow_30s'); }
  if (seconds === 60) { return str('slow_1m'); }
  if (seconds === 300) { return str('slow_5m'); }
  if (seconds === 900) { return str('slow_15m'); }
  if (seconds === 3600) { return str('slow_1h'); }
  return formatTTL(seconds);
}

export const GA_SLOW_MODE_VALUES: number[] = SLOW_MODE_PRESETS;

export function gaSlowModeLabels(): string[] {
  return [str('slow_off'), str('slow_5s'), str('slow_10s'), str('slow_30s'), str('slow_1m'),
    str('slow_5m'), str('slow_15m'), str('slow_1h')];
}

// ─── 统一页面顶栏（悬浮玻璃返回键 + 标题 + 徽章 / 右侧动作）───
@Component
export struct GaPageHeader {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @Prop title: string = '';
  @Prop badgeText: string = '';
  @Prop actionText: string = '';
  @Prop actionEnabled: boolean = true;
  @Prop actionIcon: string = '';
  @Prop busy: boolean = false;
  @State private backPressed: boolean = false;
  @State private iconPressed: boolean = false;
  onBack: () => void = (): void => {};
  onAction: () => void = (): void => {};

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Stack() {
          NativeGlassHost({
            effectsEnabled: systemMaterialState.chatEnabled,
            hostWidth: 40,
            hostHeight: 40,
            hostRadius: 20,
            dark: this.appDark,
            surface: 'control'
          });
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(20)
              .fontColor([COLOR_TEXT_PRIMARY]);
          }
          .width(40)
          .height(40)
          .backgroundColor(this.appDark ? '#24FFFFFF' : '#CCF3F6F4')
          .border({ width: 0.6, color: this.appDark ? '#2BFFFFFF' : '#14000000' })
          .borderRadius(20)
          .stateEffect(false)
          .onTouch((event: TouchEvent): void => {
            if (event.type === TouchType.Down) { this.backPressed = true; }
            else if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.backPressed = false; }
          })
          .accessibilityText($r('app.string.back'))
          .onClick((): void => { this.onBack(); });
        }
        .width(40)
        .height(40)
        .opacity(this.backPressed ? 0.72 : 1)
        .scale({ x: this.backPressed ? 0.92 : 1, y: this.backPressed ? 0.92 : 1 })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
          curve: Curve.EaseOut
        });

        Text(this.title)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1);

        if (this.busy) {
          LoadingProgress().width(18).height(18).color(this.accent());
        } else if (this.badgeText !== '') {
          Text(this.badgeText)
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(gaIconFg('green', this.appDark))
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor(gaSoftFill('green', this.appDark));
        } else if (this.actionText !== '') {
          Text(this.actionText)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.actionEnabled ? this.accent() : COLOR_TEXT_SECONDARY)
            .opacity(this.actionEnabled ? 1 : 0.45)
            .padding({ left: 8, right: 4, top: 6, bottom: 6 })
            .onClick((): void => {
              if (this.actionEnabled) {
                this.onAction();
              }
            });
        } else if (this.actionIcon !== '') {
          Stack() {
            NativeGlassHost({
              effectsEnabled: systemMaterialState.chatEnabled,
              hostWidth: 40,
              hostHeight: 40,
              hostRadius: 20,
              dark: this.appDark,
              surface: 'control'
            });
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r(this.actionIcon))
                .fontSize(19)
                .fontColor([COLOR_TEXT_PRIMARY]);
            }
            .width(40)
            .height(40)
            .backgroundColor(this.appDark ? '#24FFFFFF' : '#CCF3F6F4')
            .border({ width: 0.6, color: this.appDark ? '#2BFFFFFF' : '#14000000' })
            .borderRadius(20)
            .enabled(this.actionEnabled)
            .opacity(this.actionEnabled ? 1 : 0.45)
            .stateEffect(false)
            .onTouch((event: TouchEvent): void => {
              if (!this.actionEnabled) { return; }
              if (event.type === TouchType.Down) { this.iconPressed = true; }
              else if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.iconPressed = false; }
            })
            .onClick((): void => {
              if (this.actionEnabled) { this.onAction(); }
            });
          }
          .width(40)
          .height(40)
          .opacity(this.iconPressed ? 0.72 : 1)
          .scale({ x: this.iconPressed ? 0.92 : 1, y: this.iconPressed ? 0.92 : 1 })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
            curve: Curve.EaseOut
          });
        }
      }
      .width('100%')
      .height(GA_HEADER_H)
      .padding({ left: 14, right: 16 })
      .alignItems(VerticalAlign.Center);
    }
    .width('100%')
    .padding({ top: this.topSafe })
    .backgroundColor(this.appDark ? '#E6101513' : '#EBFFFFFF')
    .hitTestBehavior(HitTestMode.Default);
  }
}

// ─── 圆角底色图标徽章 ───
@Component
export struct GaIconBadge {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop icon: string = 'sys.symbol.gearshape';
  @Prop tint: GaTint = 'neutral';
  @Prop badgeSize: number = 34;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r(this.icon))
        .fontSize(Math.round(this.badgeSize * 0.52))
        .fontColor([gaIconFg(this.tint, this.appDark)]);
    }
    .width(this.badgeSize)
    .height(this.badgeSize)
    .borderRadius(Math.round(this.badgeSize * 0.32))
    .backgroundColor(gaSoftFill(this.tint, this.appDark))
    .flexShrink(0);
  }
}

// ─── 分区小标题与分隔线 ───
@Component
export struct GaSectionHeader {
  @Prop title: string = '';
  @Prop trailing: string = '';
  @Prop trailingTint: GaTint = 'green';
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  onTrailingTap: () => void = (): void => {};

  build() {
    Row() {
      Text(this.title)
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_SECONDARY)
        .layoutWeight(1);
      if (this.trailing !== '') {
        Text(this.trailing)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(gaIconFg(this.trailingTint, this.appDark))
          .padding({ left: 8, top: 4, bottom: 4 })
          .onClick((): void => { this.onTrailingTap(); });
      }
    }
    .width('100%')
    .padding({ top: 18, bottom: 6 });
  }
}

@Component
export struct GaDivider {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop indent: number = 46;

  build() {
    Divider()
      .strokeWidth(0.5)
      .color(gaDividerColor(this.appDark))
      .margin({ left: this.indent });
  }
}

// ─── V8 导航行（57vp 行高，连续纯色底 + 细分隔线）───
@Component
export struct GaNavRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop icon: string = '';
  @Prop tint: GaTint = 'green';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop valueText: string = '';
  @Prop danger: boolean = false;
  @Prop showChevron: boolean = true;
  @Prop showDivider: boolean = true;
  @Prop rowEnabled: boolean = true;
  @State private pressed: boolean = false;
  onTap: () => void = (): void => {};

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.icon !== '') {
          GaIconBadge({ icon: this.icon, tint: this.danger ? 'red' : this.tint, badgeSize: 34 });
        }
        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(15.5)
            .fontWeight(FontWeight.Normal)
            .fontColor(this.danger ? gaDangerColor(this.appDark) : COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.subtitle !== '') {
            Text(this.subtitle)
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);

        if (this.valueText !== '') {
          Text(this.valueText)
            .fontSize(13.5)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 140 });
        }
        if (this.showChevron) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(13)
            .fontColor([COLOR_TEXT_SECONDARY])
            .opacity(0.65);
        }
      }
      .width('100%')
      .constraintSize({ minHeight: GA_ROW_H })
      .padding({ top: 9, bottom: 9 })
      .alignItems(VerticalAlign.Center)
      .opacity(this.rowEnabled ? (this.pressed ? 0.72 : 1) : 0.48)
      .scale({ x: this.pressed ? 0.99 : 1, y: this.pressed ? 0.99 : 1 })
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 100),
        curve: Curve.EaseOut
      })
      .onTouch((event: TouchEvent): void => {
        if (!this.rowEnabled) { return; }
        if (event.type === TouchType.Down) { this.pressed = true; }
        else if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.pressed = false; }
      })
      .onClick((): void => {
        if (this.rowEnabled) { this.onTap(); }
      });

      if (this.showDivider) {
        GaDivider({ indent: this.icon !== '' ? 46 : 0 });
      }
    }
    .width('100%');
  }
}

// ─── V8 开关行（自带 next !== rowValue 守卫，杜绝程序回填/回滚误发请求）───
@Component
export struct GaToggleRow {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @Prop icon: string = '';
  @Prop tint: GaTint = 'green';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop rowValue: boolean = false;
  @Prop rowEnabled: boolean = true;
  @Prop showDivider: boolean = true;
  onToggle: (next: boolean) => void = (): void => {};

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.icon !== '') {
          GaIconBadge({ icon: this.icon, tint: this.tint, badgeSize: 34 });
        }
        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(15.5)
            .fontColor(this.rowEnabled ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.subtitle !== '') {
            Text(this.subtitle)
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);

        Toggle({ type: ToggleType.Switch, isOn: this.rowValue })
          .selectedColor(this.accent())
          .enabled(this.rowEnabled)
          .onChange((next: boolean): void => {
            if (next !== this.rowValue) {
              this.onToggle(next);
            }
          });
      }
      .width('100%')
      .constraintSize({ minHeight: GA_ROW_H })
      .padding({ top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .opacity(this.rowEnabled ? 1 : 0.52);

      if (this.showDivider) {
        GaDivider({ indent: this.icon !== '' ? 46 : 0 });
      }
    }
    .width('100%');
  }
}

// ─── 分段胶囊切换（translate + 阻尼弹簧滑块，零布局重排）───
@Component
export struct GaSegmentedControl {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop labels: string[] = [];
  @Prop selectedIndex: number = 0;
  @State private trackWidth: number = 0;
  onSelect: (index: number) => void = (): void => {};

  private thumbWidth(): number {
    const count: number = Math.max(1, this.labels.length);
    return Math.max(0, (this.trackWidth - 6) / count);
  }

  private thumbOffset(): number {
    return this.selectedIndex * this.thumbWidth();
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      if (this.trackWidth > 0 && this.labels.length > 0) {
        Row()
          .width(this.thumbWidth())
          .height(32)
          .borderRadius(16)
          .backgroundColor(this.appDark ? '#2B3632' : '#FFFFFF')
          .shadow({ radius: 4, color: this.appDark ? '#33000000' : '#14000000', offsetX: 0, offsetY: 1 })
          .translate({ x: this.thumbOffset() })
          .animation(powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220) > 0
            ? { curve: curves.interpolatingSpring(0, 1, 340, 32) }
            : { duration: 0 });
      }
      Row() {
        ForEach(this.labels, (label: string, index: number) => {
          Text(label)
            .fontSize(13.5)
            .fontWeight(this.selectedIndex === index ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.selectedIndex === index ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .height(32)
            .onClick((): void => {
              if (index !== this.selectedIndex) {
                this.onSelect(index);
              }
            });
        }, (label: string, index: number): string => `seg_${index}_${label}`);
      }
      .width('100%')
      .height(32);
    }
    .width('100%')
    .height(38)
    .padding(3)
    .borderRadius(19)
    .backgroundColor(gaSurfaceBg(this.appDark))
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const w: number = Number(newArea.width);
      if (Number.isFinite(w) && w > 0 && Math.abs(w - this.trackWidth) > 0.5) {
        this.trackWidth = w;
      }
    });
  }
}

// ─── 统一底部确认半屏内容体（解限 / 解封 / 撤职 / 撤链 / 重置主链 / 批量审核）───
@Component
export struct GaConfirmSheetBody {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @Prop title: string = '';
  @Prop targetName: string = '';
  @Prop targetSubtitle: string = '';
  @Prop targetAvatar: string = '';
  @Prop targetInitials: string = '';
  @Prop targetSeed: number = 0;
  @Prop badgeText: string = '';
  @Prop message: string = '';
  @Prop confirmText: string = '';
  @Prop cancelText: string = '';
  @Prop danger: boolean = false;
  @Prop busy: boolean = false;
  onConfirm: () => void = (): void => {};
  onCancel: () => void = (): void => {};

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  build() {
    Column({ space: 14 }) {
      Row() {
        Text(this.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1);
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
        }
        .width(30)
        .height(30)
        .backgroundColor(gaSurfaceBg(this.appDark))
        .onClick((): void => { this.onCancel(); });
      }
      .width('100%')
      .alignItems(VerticalAlign.Center);

      if (this.targetName !== '') {
        Row({ space: 12 }) {
          AvatarView({
            avatarPath: this.targetAvatar,
            animPath: '',
            animationPaused: true,
            initials: this.targetInitials,
            colorSeed: this.targetSeed,
            avatarSize: 42
          });
          Column({ space: 2 }) {
            Text(this.targetName)
              .fontSize(15.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.targetSubtitle !== '') {
              Text(this.targetSubtitle)
                .fontSize(12.5)
                .fontColor(COLOR_TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
          if (this.badgeText !== '') {
            Text(this.badgeText)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(gaIconFg('green', this.appDark))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(8)
              .backgroundColor(gaSoftFill('green', this.appDark));
          }
        }
        .width('100%')
        .padding(12)
        .borderRadius(14)
        .backgroundColor(gaSurfaceBg(this.appDark));
      }

      if (this.message !== '') {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(17)
            .fontColor([this.danger ? gaDangerColor(this.appDark) : COLOR_TEXT_SECONDARY])
            .margin({ top: 1 });
          Text(this.message)
            .fontSize(13.5)
            .lineHeight(19)
            .fontColor(this.danger ? gaDangerColor(this.appDark) : COLOR_TEXT_SECONDARY)
            .layoutWeight(1);
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(this.danger ? gaSoftFill('red', this.appDark) : gaSurfaceBg(this.appDark))
        .alignItems(VerticalAlign.Top);
      }

      Button(this.busy ? str('loading_short') : this.confirmText)
        .width('100%')
        .height(46)
        .fontSize(15.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(this.danger ? '#C63838' : this.accent())
        .borderRadius(23)
        .enabled(!this.busy)
        .onClick((): void => { this.onConfirm(); });

      Button(this.cancelText !== '' ? this.cancelText : str('cancel'))
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(gaSurfaceBg(this.appDark))
        .borderRadius(22)
        .enabled(!this.busy)
        .onClick((): void => { this.onCancel(); });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 });
  }
}

// ─── 空态 / 错误态提示卡 ───
@Component
export struct GaStatusNotice {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop icon: string = 'sys.symbol.info_circle';
  @Prop tint: GaTint = 'orange';
  @Prop message: string = '';
  @Prop actionText: string = '';
  onAction: () => void = (): void => {};

  build() {
    Row({ space: 10 }) {
      SymbolGlyph($r(this.icon))
        .fontSize(18)
        .fontColor([gaIconFg(this.tint, this.appDark)]);
      Text(this.message)
        .fontSize(13.5)
        .fontColor(gaIconFg(this.tint, this.appDark))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
      if (this.actionText !== '') {
        Text(this.actionText)
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(gaIconFg(this.tint, this.appDark))
          .padding({ left: 8, right: 4, top: 4, bottom: 4 })
          .onClick((): void => { this.onAction(); });
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .borderRadius(14)
    .backgroundColor(gaSoftFill(this.tint, this.appDark))
    .alignItems(VerticalAlign.Center);
  }
}
