import { acquireBannerQuietReason } from '../../services/InAppBannerContext';
import { CreateResultNotice } from '../../util/createResultNoticeChannel';
import { formatPartialFailureNames } from '../../util/newGroupLogic';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

// 新建群组/频道完成进入会话后的可关闭结果提示卡片（对齐 UED Results.png）。
// 注意：外层容器使用 HitTestMode.Default + 空 onClick 阻止穿透到底层消息列表，
// 绝不可使用 HitTestMode.Block（会拦截子节点关闭钮与「查看管理」按钮触摸）。
@ComponentV2
export struct CreateResultNoticeBanner {
  @Require @Param notice: CreateResultNotice;
  @Param appDark: boolean = false;
  @Param canManageGroup: boolean = false;
  @Event onManage: () => void = (): void => {};
  @Event onDismiss: () => void = (): void => {};
  @Event onMeasuredHeight: (heightVp: number) => void = (_h: number): void => {};
  private releaseQuiet: (() => void) | null = null;

  aboutToAppear(): void {
    this.releaseQuiet = acquireBannerQuietReason('createNotice');
  }

  aboutToDisappear(): void {
    this.releaseQuiet?.();
    this.releaseQuiet = null;
  }

  private titleText(): string {
    if (this.notice.kind === 'group_partial') {
      return str('ng_notice_group_partial_title', this.notice.failedCount);
    }
    if (this.notice.kind === 'channel_partial') {
      return str('ng_notice_channel_partial_title', this.notice.failedCount);
    }
    if (this.notice.kind === 'channel_invite_pending') {
      return str('ng_notice_channel_pending_title');
    }
    if (this.notice.kind === 'channel_invite_rate_limited') {
      return str('ng_notice_channel_rate_limited_title');
    }
    if (this.notice.kind === 'channel_invite_failed') {
      return str('ng_notice_channel_failed_title');
    }
    return str('ng_notice_channel_uncertain_title');
  }

  private detailText(): string {
    if (this.notice.kind === 'channel_invite_pending') {
      return str('ng_notice_channel_pending_detail', this.notice.invitedCount);
    }
    if (this.notice.kind === 'channel_invite_rate_limited') {
      return str('ng_notice_channel_rate_limited_detail');
    }
    if (this.notice.kind === 'channel_invite_failed') {
      return str('ng_notice_channel_failed_detail');
    }
    if (this.notice.kind === 'channel_invite_uncertain') {
      return str('ng_notice_channel_uncertain_detail');
    }
    const formatted = formatPartialFailureNames(this.notice.failedNames);
    if (formatted !== '') {
      return str('ng_notice_failed_names_detail', formatted);
    }
    return this.notice.isChannel
      ? str('ng_notice_channel_partial_fallback')
      : str('ng_notice_group_partial_fallback');
  }

  private manageLabel(): string {
    return this.notice.isChannel ? str('ng_view_channel_admin') : str('ng_view_group_admin');
  }

  private isPending(): boolean {
    return this.notice.kind === 'channel_invite_pending';
  }

  private cardBg(): string {
    if (this.isPending()) {
      return this.appDark ? '#1B2A24' : '#EAF5F0';
    }
    return this.appDark ? '#2D2418' : '#FFF7E8';
  }

  private cardBorder(): string {
    if (this.isPending()) {
      return this.appDark ? '#2B4A3E' : '#CBE6DC';
    }
    return this.appDark ? '#4F3C20' : '#F3DCAA';
  }

  private accentColor(): ResourceColor {
    if (this.isPending()) {
      return COLOR_PRIMARY;
    }
    return this.appDark ? '#F5B85C' : '#B96A12';
  }

  build() {
    Row({ space: 10 }) {
      if (this.isPending()) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(COLOR_PRIMARY)
          .margin({ top: 2 });
      } else {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
          .fontSize(18)
          .fontColor([this.accentColor()])
          .margin({ top: 1 });
      }

      Column({ space: 4 }) {
        Text(this.titleText())
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.detailText())
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.canManageGroup) {
          Row({ space: 4 }) {
            Text(this.manageLabel())
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accentColor());
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(11)
              .fontColor([this.accentColor()]);
          }
          .constraintSize({ minHeight: 36 })
          .padding({ top: 4, bottom: 4, right: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.onManage(); });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      // 扩大关闭热区至 40vp（保持紧凑 13fp 图标视觉）
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(13)
          .fontColor([COLOR_TEXT_SECONDARY]);
      }
      .width(40)
      .height(40)
      .margin({ top: -6, right: -6 })
      .borderRadius(20)
      .justifyContent(FlexAlign.Center)
      .accessibilityText($r('app.string.close'))
      .onClick((): void => { this.onDismiss(); });
    }
    .width('calc(100% - 24vp)')
    .margin({ left: 12, right: 12, top: 6, bottom: 2 })
    .padding({ left: 12, right: 10, top: 10, bottom: 8 })
    .backgroundColor(this.cardBg())
    .border({ width: 0.75, color: this.cardBorder() })
    .borderRadius(16)
    .alignItems(VerticalAlign.Top)
    .hitTestBehavior(HitTestMode.Default)
    .onClick((): void => {
      // 仅消费卡片空白区域点击，避免误触穿透到底层聊天气泡；子控件仍优先响应。
    })
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const h: number = Number(newArea.height);
      if (Number.isFinite(h) && h > 0) {
        // 含卡片外边距 top:6 + bottom:2
        this.onMeasuredHeight(Math.ceil(h + 8));
      }
    })
    .transition(TransitionEffect.OPACITY.combine(
      TransitionEffect.translate({ y: -8 })
    ).animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
      curve: Curve.EaseOut
    }));
  }
}
