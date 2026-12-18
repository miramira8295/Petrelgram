import { curves, SymbolGlyphModifier } from '@kit.ArkUI';
import {
  TD_ACCOUNT_REGISTRY_EPOCH, TD_ACCOUNT_SWITCHING, TdAccountSummary
} from '../../tdkit/AccountRegistry';
import { getActiveTdAccountSlot, getTdAccounts } from '../../tdkit/Globals';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration
} from '../../store/AppSettings';
import {
  addAccountOrToast, KEY_HOME_ME_AVATAR, KEY_HOME_ME_AVATAR_READY, KEY_HOME_ME_USER_ID, switchAccountOrToast
} from '../../util/accountSwitch';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { avatarInitialOf } from '../../util/avatarInitial';
import { containerBlur, overlayMaterial } from '../../util/overlayMaterial';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { AvatarView } from './AvatarView';

// 首页顶栏左侧个人身份头（独立小组件）：
// 将账号注册表、头像镜像与下拉菜单状态局限在几十个节点内，避免触发整页 V1 ChatListPage 重渲染。
@Component
export struct HomeIdentityHeader {
  @Prop syncState: string = '';
  @Prop connectionReady: boolean = false;
  @Prop authKeyDuplicated: boolean = false;
  onOpenProfile: () => void = (): void => {};

  @StorageProp(TD_ACCOUNT_REGISTRY_EPOCH) @Watch('reloadAccounts') private registryEpoch: number = 0;
  @StorageProp(TD_ACCOUNT_SWITCHING) private switching: boolean = false;
  @StorageProp(LANGUAGE_EPOCH) private languageEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_HOME_ME_AVATAR) private mirroredAvatar: string = '';
  @StorageProp(KEY_HOME_ME_AVATAR_READY) private mirroredAvatarReady: boolean = false;
  @StorageProp(KEY_HOME_ME_USER_ID) private mirroredUserId: number = 0;

  @State private accounts: TdAccountSummary[] = [];
  @State private activeSlotId: string = '';
  @State private menuShown: boolean = false;

  aboutToAppear(): void {
    this.reloadAccounts();
  }

  private reloadAccounts(): void {
    void this.registryEpoch;
    this.accounts = getTdAccounts();
    this.activeSlotId = getActiveTdAccountSlot();
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private activeAccount(): TdAccountSummary | undefined {
    return this.accounts.find((item: TdAccountSummary): boolean => item.slotId === this.activeSlotId);
  }

  private loggedInAccounts(): TdAccountSummary[] {
    return this.accounts.filter((item: TdAccountSummary): boolean => !item.pendingLogin);
  }

  private activeAvatarPath(account: TdAccountSummary | undefined): string {
    if (account !== undefined && account.userId > 0 &&
      account.userId === this.mirroredUserId && this.mirroredAvatarReady) {
      return this.mirroredAvatar;
    }
    if (account !== undefined && account.avatarPath !== '') {
      return account.avatarPath;
    }
    return '';
  }

  private accountTitle(account: TdAccountSummary | undefined): ResourceStr {
    void this.languageEpoch;
    if (account !== undefined) {
      const name: string = account.name.trim();
      if (name !== '') { return name; }
      if (account.username !== '') { return `@${account.username}`; }
      if (account.phone !== '') { return `+${account.phone}`; }
    }
    return $r('app.string.app_name');
  }

  private menuAccountTitle(account: TdAccountSummary): string {
    void this.languageEpoch;
    const name: string = account.name.trim();
    if (name !== '') { return name; }
    if (account.username !== '') { return `@${account.username}`; }
    if (account.phone !== '') { return `+${account.phone}`; }
    return str('settings_telegram_account');
  }

  private menuAccountSubtitle(account: TdAccountSummary): string {
    if (account.username !== '') {
      return `@${account.username}`;
    }
    if (account.phone !== '') {
      return `+${account.phone}`;
    }
    return '';
  }

  private initialsFor(account: TdAccountSummary | undefined): string {
    if (account === undefined) {
      return 'P';
    }
    const raw: string = account.name.trim() !== ''
      ? account.name
      : (account.username !== '' ? account.username : account.phone);
    return avatarInitialOf(raw);
  }

  private statusDotColor(): ResourceColor {
    if (this.authKeyDuplicated || this.syncState === 'connectionStateWaitingForNetwork') {
      return '#FF9500';
    }
    if (this.syncState === '') {
      return $r('app.color.home_online_dot');
    }
    return this.accent();
  }

  private statusText(): ResourceStr {
    void this.languageEpoch;
    if (this.authKeyDuplicated) {
      return $r('app.string.session_expired_status');
    }
    if (this.syncState === 'connectionStateUpdating') {
      return $r('app.string.cl_refreshing');
    }
    if (this.syncState === 'connectionStateWaitingForNetwork') {
      return $r('app.string.cl_waiting_network');
    }
    if (this.syncState === '') {
      return $r('app.string.status_online');
    }
    return $r('app.string.cl_connecting');
  }

  private showsStatusRow(): boolean {
    return this.authKeyDuplicated || this.syncState !== '' || this.connectionReady;
  }

  private chevronAnimateParam(): AnimateParam {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 200) > 0
      ? { curve: curves.interpolatingSpring(0, 1, 320, 32) }
      : { duration: 0 };
  }

  @Builder
  private accountMenuRow(account: TdAccountSummary) {
    Row({ space: 10 }) {
      AvatarView({
        avatarPath: account.slotId === this.activeSlotId
          ? this.activeAvatarPath(account) : account.avatarPath,
        initials: this.initialsFor(account),
        colorSeed: account.userId,
        avatarSize: 30
      });
      Column({ space: 1 }) {
        Text(this.menuAccountTitle(account))
          .fontSize(14.5)
          .fontWeight(account.slotId === this.activeSlotId ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.menuAccountSubtitle(account) !== '') {
          Text(this.menuAccountSubtitle(account))
            .fontSize(11.5)
            .fontColor($r('app.color.home_meta_text'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      if (account.slotId === this.activeSlotId) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([this.accent()]);
      }
    }
    .constraintSize({ minWidth: 204 })
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  private accountMenu() {
    Menu() {
      MenuItemGroup() {
        ForEach(this.loggedInAccounts(), (account: TdAccountSummary): void => {
          MenuItem((): void => { this.accountMenuRow(account); })
            .enabled(!this.switching)
            .onClick((): void => {
              this.menuShown = false;
              if (account.slotId !== this.activeSlotId) {
                switchAccountOrToast(account.slotId);
              }
            });
        }, (account: TdAccountSummary): string =>
          `${account.slotId}:${account.userId}:${account.name}:${account.slotId === this.activeSlotId ? this.activeAvatarPath(account) : account.avatarPath}`);
      }
      MenuItemGroup() {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.plus_circle')).fontColor([this.accent()]),
          content: $r('app.string.settings_add_account')
        })
          .enabled(!this.switching)
          .onClick((): void => {
            this.menuShown = false;
            addAccountOrToast();
          });
      }
    }
  }

  build() {
    Row({ space: 12 }) {
      Stack() {
        AvatarView({
          avatarSize: 44,
          avatarPath: this.activeAvatarPath(this.activeAccount()),
          initials: this.initialsFor(this.activeAccount()),
          colorSeed: this.activeAccount()?.userId ?? 0
        });
      }
      .width(44)
      .height(44)
      .accessibilityText($r('app.string.tab_profile'))
      .onClick((): void => { this.onOpenProfile(); });

      Column({ space: 2 }) {
        Row({ space: 4 }) {
          Text(this.accountTitle(this.activeAccount()))
            .id('homeMainTitle')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1);
          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(13)
            .fontColor([$r('app.color.home_preview_text')])
            .flexShrink(0)
            .rotate({ angle: this.menuShown ? 180 : 0 })
            .animation(this.chevronAnimateParam());
        }
        .alignItems(VerticalAlign.Center);

        if (this.showsStatusRow()) {
          Row({ space: 5 }) {
            Row()
              .width(6.5)
              .height(6.5)
              .borderRadius(3.25)
              .backgroundColor(this.statusDotColor())
              .flexShrink(0);
            Text(this.statusText())
              .fontSize(12)
              .lineHeight(15)
              .fontColor(this.authKeyDuplicated ? '#FF9500' : $r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
          .alignItems(VerticalAlign.Center);
        }
      }
      .layoutWeight(1)
      .constraintSize({ minHeight: 44 })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Start)
      .accessibilityText($r('app.string.settings_switch_account'))
      .onClick((): void => {
        if (!this.switching) {
          this.menuShown = true;
        }
      })
      .bindMenu(this.menuShown, this.accountMenu, {
        placement: Placement.BottomLeft,
        backgroundColor: Color.Transparent,
        backgroundBlurStyle: containerBlur('menu'),
        systemMaterial: overlayMaterial('menu'),
        onDisappear: (): void => { this.menuShown = false; }
      });
    }
    .height(60)
    .width('100%')
    .alignItems(VerticalAlign.Center);
  }
}
