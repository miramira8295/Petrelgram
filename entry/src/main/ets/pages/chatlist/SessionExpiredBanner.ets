import {
  getActiveTdAccountSlot, getTdAccounts
} from '../../tdkit/Globals';
import { TD_ACCOUNT_REGISTRY_EPOCH, TD_ACCOUNT_SWITCHING, TdAccountSummary } from '../../tdkit/AccountRegistry';
import { reloginAccountWithLiveWindow, switchAccountOrToast } from '../../util/accountSwitch';
import { KEY_SESSION_AUTH_DUPLICATED } from '../../util/authError';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import { logE } from '../../util/log';
import { showToast } from '../../util/toast';

// 当前会话被 Telegram 服务端报 406 AUTH_KEY_DUPLICATED 作废后展示在首页顶部的恢复横幅：
// 直接提供「重新登录」和（多账号时）「切换账号」，避免用户卡死在「刷新中...」无出口。
@Component
export struct SessionExpiredBanner {
  @StorageProp(KEY_SESSION_AUTH_DUPLICATED) private duplicated: boolean = false;
  @StorageProp(TD_ACCOUNT_SWITCHING) private switching: boolean = false;
  @StorageProp(TD_ACCOUNT_REGISTRY_EPOCH) @Watch('reloadAccounts') private registryEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) private languageEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @State private accounts: TdAccountSummary[] = [];
  @State private activeSlotId: string = '';
  @State private reloginBusy: boolean = false;

  aboutToAppear(): void {
    this.reloadAccounts();
  }

  private reloadAccounts(): void {
    void this.registryEpoch;
    this.accounts = getTdAccounts();
    this.activeSlotId = getActiveTdAccountSlot();
  }

  private otherAccounts(): TdAccountSummary[] {
    return this.accounts.filter((item: TdAccountSummary): boolean =>
      item.slotId !== this.activeSlotId && !item.pendingLogin && item.userId !== 0);
  }

  private accountLabel(account: TdAccountSummary): string {
    const name: string = account.name.trim();
    if (name !== '') { return name; }
    if (account.username !== '') { return `@${account.username}`; }
    if (account.phone !== '') { return `+${account.phone}`; }
    return str('settings_telegram_account');
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private startRelogin(): void {
    if (this.reloginBusy || this.switching) { return; }
    this.reloginBusy = true;
    reloginAccountWithLiveWindow().catch((caught: Error): void => {
      logE(`SessionExpiredBanner.relogin failed: ${caught.message}`);
      showToast(str('session_relogin_failed'), 2000);
    }).finally((): void => {
      this.reloginBusy = false;
    });
  }

  @Builder
  accountSwitchMenu() {
    Menu() {
      ForEach(this.otherAccounts(), (account: TdAccountSummary): void => {
        MenuItem({ content: this.accountLabel(account) })
          .onClick((): void => {
            if (this.reloginBusy || this.switching) { return; }
            switchAccountOrToast(account.slotId);
          });
      }, (account: TdAccountSummary): string => `${account.slotId}:${account.userId}:${account.name}`);
    }
  }

  build() {
    if (this.duplicated) {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(22)
            .fontColor(['#FF9500']);
          Column({ space: 2 }) {
            Text(this.languageEpoch >= 0 ? $r('app.string.session_expired_title') : '')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            Text(this.languageEpoch >= 0 ? $r('app.string.session_expired_sub') : '')
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);
        }
        .width('100%')
        .alignItems(VerticalAlign.Top);

        Row({ space: 8 }) {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Row({ space: 6 }) {
              if (this.reloginBusy) {
                LoadingProgress().width(14).height(14).color(Color.White);
              }
              Text($r('app.string.session_relogin_action'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White);
            }
            .alignItems(VerticalAlign.Center);
          }
          .height(32)
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.accent())
          .enabled(!this.reloginBusy && !this.switching)
          .onClick((): void => { this.startRelogin(); });

          if (this.otherAccounts().length > 0) {
            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Text($r('app.string.session_switch_account_action'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY);
            }
            .height(32)
            .padding({ left: 14, right: 14 })
            .backgroundColor($r('app.color.surface_alt'))
            .enabled(!this.reloginBusy && !this.switching)
            .bindMenu(this.accountSwitchMenu());
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .flexShrink(0);
    }
  }
}
