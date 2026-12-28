import { curves } from '@kit.ArkUI';
import { logE, logW } from '../../util/log';
import {
  canReturnToPreviousTdAccount, getAuthService, getTdClient, waitForConnection
} from '../../tdkit/Globals';
import { AuthStage, UnsupportedAuthStageKind } from '../../tdkit/AuthService';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import {
  accentSoft, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY
} from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import {
  CountryOption, fallbackCountries, filterCountries, loadCountries
} from './CountryData';
import { LoginHero } from './LoginHero';
import { str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import {
  containerBlur, overlayBackdropBlur, overlayMaterial, MATERIAL_EPOCH
} from '../../util/overlayMaterial';
import { authErrorText } from '../../util/authErrorText';
import { classifyAuthError } from '../../util/authError';
import { submitPhoneWithRecovery, AUTH_RESET_NOTICE } from '../../util/loginFlow';
import {
  formatLocalPhoneForDisplay, InternationalPhoneParseResult, isValidLocalPhoneLength,
  parseInternationalPhoneInput
} from '../../util/loginPhoneFormat';
import { computeLoginLayout, LoginLayoutMetrics } from '../../util/loginLayoutModel';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { KEY_POWER_ACTIVE, KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { KEY_PROXY_MIRROR, parseProxyMirror } from '../../util/proxyMirror';
import { ProxyEntry } from '../../store/ProxyApi';
import {
  CountryListDataSource, loginMotionEnabled, loginOnAccentColor, LoginStatusBanner
} from './LoginUiParts';

type PhonePendingAction = 'none' | 'phone' | 'qr';

@Preview
@Component
export struct PhoneNumberPage {
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenWidthVp: number = 402;
  @StorageProp('screenHeightVp') private screenHeightVp: number = 844;
  @StorageProp('keyboardHeightVp') private keyboardHeightVp: number = 0;
  @StorageProp(LANGUAGE_EPOCH) @Watch('onLanguageChanged') private langEpoch: number = 0;
  @StorageProp(KEY_POWER_SMOOTH_TRANSITIONS) private smoothTransitions: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;
  @StorageProp(KEY_PROXY_MIRROR) @Watch('refreshProxyMirrorState') private proxyMirror: string = '';

  @State private phoneDigits: string = '';
  @State private displayPhone: string = '';
  @State private phoneFocused: boolean = false;
  @State private errorText: string = '';
  @State private errorIsConnection: boolean = false;
  @State private noticeText: string = '';
  @State private pendingAction: PhonePendingAction = 'none';
  @State private failedAction: PhonePendingAction = 'none';
  @State private connecting: boolean = false;
  @State private proxyActive: boolean = false;
  @State private unsupportedStageKind: UnsupportedAuthStageKind = 'none';
  @State private pickerOpen: boolean = false;
  @State private pickerReady: boolean = false;
  @State private countrySearch: string = '';
  @State private countries: CountryOption[] = fallbackCountries();
  @State private filteredCount: number = 51;
  @State private selectedCountry: CountryOption = {
    iso2: 'CN',
    name: str('country_cn'),
    englishName: 'China',
    callingCode: '86',
    flag: '🇨🇳'
  };

  private countryDataSource: CountryListDataSource = new CountryListDataSource([]);
  private pickerReadyTimer: number = -1;
  private unsubscribeStage: (() => void) | null = null;
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    this.syncFilteredCountries();
    this.reloadCountries();
    this.refreshProxyMirrorState();
    this.queryLiveProxyState();
    const auth = getAuthService();
    this.unsupportedStageKind = auth.getUnsupportedAuthStageKind();
    this.unsubscribeStage = auth.onStageChange((_stage: AuthStage): void => {
      if (!this.disposed) {
        this.unsupportedStageKind = auth.getUnsupportedAuthStageKind();
      }
    });
    if (AppStorage.get<boolean>(AUTH_RESET_NOTICE) === true) {
      AppStorage.setOrCreate<boolean>(AUTH_RESET_NOTICE, false);
      this.noticeText = str('lg_auth_reset_notice');
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.clearPickerTimer();
    if (this.unsubscribeStage !== null) {
      this.unsubscribeStage();
      this.unsubscribeStage = null;
    }
  }

  private isBusy(): boolean {
    return this.pendingAction !== 'none';
  }

  private refreshProxyMirrorState(): void {
    const entries: ProxyEntry[] = parseProxyMirror(this.proxyMirror);
    if (entries.some((e: ProxyEntry): boolean => e.isEnabled)) {
      this.proxyActive = true;
    }
  }

  private queryLiveProxyState(): void {
    getTdClient().send({ '@type': 'getProxies' }).then((resp: TdObject): void => {
      if (this.disposed) { return; }
      const list = (resp['proxies'] as TdObject[] | undefined) ?? [];
      this.proxyActive = list.some((item: TdObject): boolean => item['is_enabled'] === true);
    }).catch((): void => {});
  }

  private clearPickerTimer(): void {
    if (this.pickerReadyTimer !== -1) {
      clearTimeout(this.pickerReadyTimer);
      this.pickerReadyTimer = -1;
    }
  }

  private onLanguageChanged(): void {
    this.countries = fallbackCountries();
    this.adoptSelection();
    this.syncFilteredCountries();
    this.reloadCountries();
  }

  private reloadCountries(): void {
    loadCountries().then((countries: CountryOption[]): void => {
      if (this.disposed) {
        return;
      }
      this.countries = countries;
      this.adoptSelection();
      this.syncFilteredCountries();
    });
  }

  private adoptSelection(): void {
    const iso2: string = this.selectedCountry.iso2;
    const callingCode: string = this.selectedCountry.callingCode;
    const match = this.countries.find(
      (item: CountryOption): boolean => item.iso2 === iso2 && item.callingCode === callingCode
    );
    if (match !== undefined) {
      this.selectedCountry = match;
      this.displayPhone = formatLocalPhoneForDisplay(
        this.phoneDigits, match.iso2, match.callingCode
      );
    }
  }

  private syncFilteredCountries(): void {
    const next: CountryOption[] = filterCountries(this.countries, this.countrySearch);
    this.filteredCount = next.length;
    this.countryDataSource.replaceAll(next);
  }

  private onPhoneChange(value: string): void {
    // 等待连接与发码期间锁定表单，避免展示号码与正在提交的号码不一致。
    if (this.isBusy()) { return; }
    const callingCodes: string[] = this.countries.map((c: CountryOption): string => c.callingCode);
    const parsed: InternationalPhoneParseResult = parseInternationalPhoneInput(
      value, callingCodes, this.selectedCountry.callingCode
    );
    let nextNotice: string = '';
    if (parsed.matchedCallingCode !== '' && parsed.switchedRegion) {
      const targetCountry = this.countries.find(
        (item: CountryOption): boolean => item.callingCode === parsed.matchedCallingCode
      );
      if (targetCountry !== undefined) {
        this.selectedCountry = targetCountry;
        nextNotice = str('lg_region_auto_switched', targetCountry.name);
      }
    }
    this.phoneDigits = parsed.localDigits;
    const formatted: string = formatLocalPhoneForDisplay(
      parsed.localDigits, this.selectedCountry.iso2, this.selectedCountry.callingCode
    );
    if (this.displayPhone !== formatted) {
      this.displayPhone = formatted;
    }
    this.errorText = '';
    this.errorIsConnection = false;
    if (this.failedAction === 'phone') {
      this.failedAction = 'none';
    }
    this.noticeText = nextNotice;
  }

  private onPhoneEditChange(isEditing: boolean): void {
    this.phoneFocused = isEditing;
    if (!isEditing && this.phoneDigits.length > 0 && !isValidLocalPhoneLength(this.phoneDigits)) {
      this.errorText = str('lg_invalid_phone');
      this.errorIsConnection = false;
    }
  }

  private clearPhone(): void {
    if (this.isBusy()) { return; }
    this.phoneDigits = '';
    this.displayPhone = '';
    this.errorText = '';
    this.errorIsConnection = false;
    if (this.failedAction === 'phone') {
      this.failedAction = 'none';
    }
  }

  private submitPhone(): void {
    if (this.isBusy()) { return; }
    if (!isValidLocalPhoneLength(this.phoneDigits)) {
      this.errorText = str('lg_invalid_phone');
      this.errorIsConnection = false;
      this.failedAction = 'phone';
      return;
    }
    const fullPhone: string = `+${this.selectedCountry.callingCode}${this.phoneDigits}`;
    this.runWhenConnected('phone', (): Promise<void> => submitPhoneWithRecovery(fullPhone));
  }

  private startQrLogin(): void {
    this.runWhenConnected('qr', (): Promise<void> => getAuthService().requestQrLogin());
  }

  private runWhenConnected(kind: PhonePendingAction, action: () => Promise<void>): void {
    if (this.isBusy() || kind === 'none') { return; }
    this.pendingAction = kind;
    this.failedAction = 'none';
    this.connecting = true;
    this.errorText = '';
    this.errorIsConnection = false;
    this.noticeText = '';
    waitForConnection().then((connected: boolean): Promise<void> => {
      if (this.disposed) {
        return Promise.resolve();
      }
      this.connecting = false;
      if (!connected) {
        logW('PhoneNumberPage: sending login request without a ready connection');
      }
      return action();
    }).catch((caught: TdError): void => {
      if (this.disposed) {
        return;
      }
      const raw: string = caught.message ?? '';
      this.errorText = authErrorText(raw);
      this.errorIsConnection = classifyAuthError(raw).kind === 'connection';
      this.failedAction = kind;
    }).finally((): void => {
      if (!this.disposed) {
        this.pendingAction = 'none';
        this.connecting = false;
      }
    });
  }

  private continueLabel(): ResourceStr {
    if (this.pendingAction === 'phone') {
      return this.connecting
        ? $r('app.string.proxy_state_connecting')
        : $r('app.string.lg_sending_code');
    }
    if (this.failedAction === 'phone' && this.errorIsConnection) {
      return $r('app.string.lg_retry');
    }
    return $r('app.string.lg_get_code');
  }

  private qrActionLabel(): ResourceStr {
    if (this.pendingAction === 'qr') {
      return this.connecting
        ? $r('app.string.proxy_state_connecting')
        : $r('app.string.lg_preparing_qr');
    }
    if (this.failedAction === 'qr') {
      return $r('app.string.lg_retry_qr');
    }
    return $r('app.string.lg_qr_sign_in_other');
  }

  private unsupportedNoticeMessage(): string {
    void this.langEpoch;
    if (this.unsupportedStageKind === 'wait_email_address' ||
      this.unsupportedStageKind === 'wait_email_code') {
      return str('lg_unsupported_email_notice');
    }
    if (this.unsupportedStageKind === 'wait_premium_purchase') {
      return str('lg_unsupported_premium_notice');
    }
    return '';
  }

  private selectCountry(country: CountryOption): void {
    if (!this.pickerReady || this.isBusy()) { return; }
    this.selectedCountry = country;
    this.displayPhone = formatLocalPhoneForDisplay(
      this.phoneDigits, country.iso2, country.callingCode
    );
    this.countrySearch = '';
    this.syncFilteredCountries();
    this.closeCountryPicker();
    this.errorText = '';
  }

  private openCountryPicker(): void {
    if (this.isBusy()) { return; }
    this.clearPickerTimer();
    this.pickerReady = false;
    this.pickerOpen = true;
    this.syncFilteredCountries();
    this.pickerReadyTimer = setTimeout((): void => {
      this.pickerReadyTimer = -1;
      if (!this.disposed && this.pickerOpen) {
        this.pickerReady = true;
      }
    }, 180);
  }

  private closeCountryPicker(): void {
    this.clearPickerTimer();
    this.pickerReady = false;
    this.pickerOpen = false;
  }

  private openProxySettings(): void {
    if (this.isBusy()) { return; }
    this.getUIContext().getRouter().pushUrl({ url: 'pages/login/LoginProxyPage' }).catch((e: Error): void => {
      logE(`PhoneNumberPage.openProxy failed: ${e.message}`);
    });
  }

  private compactProxyChrome(): boolean {
    return canReturnToPreviousTdAccount() || this.layoutMetrics().isNarrow;
  }

  private layoutMetrics(): LoginLayoutMetrics {
    return computeLoginLayout({
      screenWidthVp: this.screenWidthVp,
      screenHeightVp: this.screenHeightVp,
      keyboardHeightVp: this.keyboardHeightVp,
      topSafeVp: this.topSafe,
      bottomSafeVp: this.bottomSafe,
      hasTopChrome: true
    });
  }

  private accentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private onAccentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.White : loginOnAccentColor(COLOR_PRIMARY);
  }

  private softAccentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : accentSoft();
  }

  private motionOn(): boolean {
    void this.smoothTransitions;
    void this.powerActive;
    return loginMotionEnabled();
  }

  private renderFlagOrCode(country: CountryOption): boolean {
    return country.flag !== '' && country.iso2 !== 'TW';
  }

  @Builder
  private countryBadge(country: CountryOption, compact: boolean) {
    if (this.renderFlagOrCode(country)) {
      Text(country.flag)
        .fontSize(compact ? 22 : 25)
        .width(compact ? 28 : 34)
        .textAlign(TextAlign.Center);
    } else {
      Text(country.iso2)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.login_secondary_text'))
        .width(compact ? 28 : 32)
        .height(22)
        .textAlign(TextAlign.Center)
        .borderRadius(6)
        .backgroundColor($r('app.color.login_disabled_bg'));
    }
  }

  @Builder
  private countryPickerSheet() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Text($r('app.string.lg_pick_country'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1);
        Row() {
          Blank();
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(17).fontColor([$r('app.color.login_secondary_text')]);
          }
          .width(44).height(44)
          .backgroundColor(Color.Transparent)
          .accessibilityText($r('app.string.close'))
          .onClick((): void => this.closeCountryPicker());
        }
        .width('100%');
      }
      .width('100%')
      .height(48)
      .padding({ left: 12, right: 6 });

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(17).fontColor([COLOR_ICON_SECONDARY]);
        TextInput({ text: this.countrySearch, placeholder: $r('app.string.lg_search_country') })
          .fontSize(15).fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor($r('app.color.login_secondary_text'))
          .caretColor(this.accentColor())
          .backgroundColor(Color.Transparent)
          .layoutWeight(1)
          .height(44)
          .onChange((value: string): void => {
            this.countrySearch = value;
            this.syncFilteredCountries();
          });
        if (this.countrySearch !== '') {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
              .fontSize(17).fontColor([COLOR_ICON_SECONDARY]);
          }
          .width(36).height(36)
          .backgroundColor(Color.Transparent)
          .accessibilityText($r('app.string.lg_clear_search'))
          .onClick((): void => {
            this.countrySearch = '';
            this.syncFilteredCountries();
          });
        }
      }
      .padding({ left: 14, right: 8 })
      .margin({ left: 16, right: 16, top: 4, bottom: 10 })
      .borderRadius(14)
      .backgroundColor($r('app.color.login_card_bg'));

      if (this.filteredCount === 0) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(34).fontColor([COLOR_ICON_SECONDARY]);
          Text($r('app.string.lg_country_empty_title'))
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.lg_country_empty_hint'))
            .fontSize(13).fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center);
          Button($r('app.string.lg_clear_search'))
            .height(40)
            .padding({ left: 18, right: 18 })
            .margin({ top: 4 })
            .fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .onClick((): void => {
              this.countrySearch = '';
              this.syncFilteredCountries();
            });
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: 24, right: 24, bottom: 40 });
      } else {
        List() {
          LazyForEach(
            this.countryDataSource,
            (country: CountryOption) => {
              ListItem() {
                Row({ space: 12 }) {
                  this.countryBadge(country, false);
                  Column({ space: 2 }) {
                    Text(country.name)
                      .fontSize(16)
                      .fontWeight(
                        country.iso2 === this.selectedCountry.iso2 &&
                          country.callingCode === this.selectedCountry.callingCode
                          ? FontWeight.Medium : FontWeight.Normal
                      )
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    if (country.englishName !== '' && country.englishName !== country.name) {
                      Text(country.englishName)
                        .fontSize(12).fontColor($r('app.color.login_secondary_text'))
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1);
                  Text(`+${country.callingCode}`)
                    .fontSize(15).fontColor($r('app.color.login_secondary_text'));
                  if (country.iso2 === this.selectedCountry.iso2 &&
                    country.callingCode === this.selectedCountry.callingCode) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(16).fontColor([this.accentColor()]);
                  }
                }
                .width('100%')
                .constraintSize({ minHeight: 54 })
                .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                .borderRadius(14)
                .backgroundColor(
                  country.iso2 === this.selectedCountry.iso2 &&
                    country.callingCode === this.selectedCountry.callingCode
                    ? this.softAccentColor() : Color.Transparent
                )
                .onClick((): void => this.selectCountry(country));
              }
              .padding({ left: 10, right: 10, top: 1, bottom: 1 });
            },
            (country: CountryOption): string =>
              `${country.iso2}_${country.callingCode}_${country.name}`
          );
        }
        .layoutWeight(1)
        .cachedCount(12)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring);
      }
    }
    .width('100%').height('100%')
    .padding({ top: 6, bottom: 12 + this.bottomSafe });
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Scroll() {
        Column({ space: 14 }) {
          if (this.layoutMetrics().heroVisible) {
            LoginHero({
              active: this.phoneDigits.length > 0,
              boxSize: this.layoutMetrics().heroBoxVp,
              compact: this.layoutMetrics().keyboardOpen || this.phoneFocused
            });
          }

          Column({ space: 6 }) {
            Text(canReturnToPreviousTdAccount()
              ? $r('app.string.ar_new_account')
              : $r('app.string.lg_login_title'))
              .fontSize(this.layoutMetrics().titleFontFp)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.Center);
            Text($r('app.string.lg_phone_hint'))
              .fontSize(this.layoutMetrics().subtitleFontFp)
              .fontColor($r('app.color.login_secondary_text'))
              .textAlign(TextAlign.Center)
              .lineHeight(22)
              .padding({ left: 8, right: 8 });
          }
          .width('100%')
          .margin({ bottom: 6 });

          // 分组圆角表单卡片（圆角 19vp，行高 60vp，分割线内收，区号仅在号码行显示一次）
          Column() {
            Row({ space: 12 }) {
              this.countryBadge(this.selectedCountry, true);
              Text(this.selectedCountry.name)
                .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(15).fontColor([COLOR_ICON_SECONDARY]);
            }
            .width('100%')
            .height(this.layoutMetrics().inputRowHeightVp)
            .padding({ left: 16, right: 16 })
            .alignItems(VerticalAlign.Center)
            .opacity(this.isBusy() ? 0.6 : 1)
            .enabled(!this.isBusy())
            .accessibilityText(`${str('lg_pick_country')}: ${this.selectedCountry.name}`)
            .onClick((): void => this.openCountryPicker());

            Divider()
              .strokeWidth(0.7)
              .color($r('app.color.divider'))
              .margin({ left: 16, right: 16 });

            Row({ space: 10 }) {
              Text(`+${this.selectedCountry.callingCode}`)
                .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                .constraintSize({ minWidth: 42 });

              TextInput({ text: this.displayPhone, placeholder: $r('app.string.ct_phone') })
                .id('telegram_login_phone')
                .type(InputType.PhoneNumber)
                .contentType(ContentType.PHONE_NUMBER)
                .fontSize(17).fontColor(COLOR_TEXT_PRIMARY)
                .placeholderColor($r('app.color.login_secondary_text'))
                .caretColor(this.accentColor())
                .backgroundColor(Color.Transparent)
                .height(this.layoutMetrics().inputRowHeightVp)
                .padding({ left: 4, right: 4 })
                .layoutWeight(1)
                .enabled(!this.isBusy())
                .enterKeyType(EnterKeyType.Go)
                .onEditChange((isEditing: boolean): void => this.onPhoneEditChange(isEditing))
                .onChange((value: string): void => this.onPhoneChange(value))
                .onSubmit((): void => this.submitPhone());

              if (this.phoneDigits !== '' && !this.isBusy()) {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                    .fontSize(18).fontColor([COLOR_ICON_SECONDARY]);
                }
                .width(40).height(40)
                .backgroundColor(Color.Transparent)
                .accessibilityText($r('app.string.clear'))
                .onClick((): void => this.clearPhone());
              }
            }
            .width('100%')
            .height(this.layoutMetrics().inputRowHeightVp)
            .padding({ left: 16, right: 8 })
            .alignItems(VerticalAlign.Center);
          }
          .width('100%')
          .borderRadius(19)
          .backgroundColor($r('app.color.login_card_bg'))
          .border({
            width: this.errorText !== '' ? 1.2 : 0,
            color: $r('app.color.login_err')
          });

          if (this.unsupportedNoticeMessage() !== '') {
            LoginStatusBanner({ message: this.unsupportedNoticeMessage(), tone: 'error' });
          } else if (this.errorText !== '') {
            LoginStatusBanner({ message: this.errorText, tone: 'error' });
          } else if (this.noticeText !== '') {
            LoginStatusBanner({ message: this.noticeText, tone: 'success' });
          }

          Row({ space: 10 }) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Row({ space: 8 }) {
                if (this.pendingAction === 'phone') {
                  LoadingProgress()
                    .width(18).height(18)
                    .color(this.onAccentColor());
                }
                Text(this.continueLabel())
                  .fontSize(17)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(
                    (this.pendingAction !== 'phone' && !isValidLocalPhoneLength(this.phoneDigits))
                      ? $r('app.color.login_disabled_text')
                      : this.onAccentColor()
                  );
              }
              .justifyContent(FlexAlign.Center);
            }
            .layoutWeight(1)
            .height(this.layoutMetrics().primaryButtonHeightVp)
            .backgroundColor(
              (this.pendingAction !== 'phone' && !isValidLocalPhoneLength(this.phoneDigits))
                ? $r('app.color.login_disabled_bg')
                : this.accentColor()
            )
            .borderRadius(17)
            .enabled(!this.isBusy() && isValidLocalPhoneLength(this.phoneDigits))
            .onClick((): void => this.submitPhone());

            if (this.layoutMetrics().keyboardOpen || this.phoneFocused) {
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                if (this.pendingAction === 'qr') {
                  LoadingProgress()
                    .width(20).height(20)
                    .color(this.accentColor());
                } else {
                  SymbolGlyph($r('sys.symbol.qrcode'))
                    .fontSize(23).fontColor([this.accentColor()]);
                }
              }
              .width(this.layoutMetrics().primaryButtonHeightVp)
              .height(this.layoutMetrics().primaryButtonHeightVp)
              .backgroundColor(this.softAccentColor())
              .borderRadius(17)
              .enabled(!this.isBusy())
              .accessibilityText(this.failedAction === 'qr'
                ? $r('app.string.lg_retry_qr')
                : $r('app.string.lg_qr_sign_in'))
              .transition(this.motionOn()
                ? TransitionEffect.OPACITY
                    .combine(TransitionEffect.scale({ x: 0.86, y: 0.86 }))
                    .animation({ curve: curves.springMotion(0.3, 0.86) })
                : TransitionEffect.IDENTITY)
              .onClick((): void => this.startQrLogin());
            }
          }
          .width('100%')
          .margin({ top: 4 });

          if (!this.layoutMetrics().keyboardOpen && !this.phoneFocused) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Row({ space: 7 }) {
                if (this.pendingAction === 'qr') {
                  LoadingProgress()
                    .width(16).height(16)
                    .color(this.accentColor());
                } else {
                  SymbolGlyph($r('sys.symbol.qrcode'))
                    .fontSize(16).fontColor([this.accentColor()]);
                }
                Text(this.qrActionLabel())
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.accentColor());
              }
              .justifyContent(FlexAlign.Center);
            }
            .width('100%')
            .constraintSize({ minHeight: 44 })
            .backgroundColor(Color.Transparent)
            .enabled(!this.isBusy())
            .transition(this.motionOn()
              ? TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseOut })
              : TransitionEffect.IDENTITY)
            .onClick((): void => this.startQrLogin());
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: this.layoutMetrics().maxFormWidthVp })
        .padding({
          left: this.layoutMetrics().sidePaddingVp,
          right: this.layoutMetrics().sidePaddingVp,
          top: this.layoutMetrics().topContentPaddingVp,
          bottom: this.layoutMetrics().bottomContentPaddingVp
        });
      }
      .width('100%').height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);

      // 右上角轻玻璃代理胶囊：添加账号或窄屏下自动收为图标按钮（含 44vp 点击热区与代理启用态指示点），
      // 避免与左上角「返回原账号」在长译文语种下碰撞。
      Row() {
        Stack({ alignContent: Alignment.TopEnd }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.network_acceleration'))
              .fontSize(17)
              .fontColor([this.proxyActive ? this.accentColor() : COLOR_TEXT_PRIMARY]);
            if (!this.compactProxyChrome()) {
              Text($r('app.string.px_title'))
                .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                .maxLines(1);
            }
          }
          .height(40)
          .constraintSize({
            minWidth: this.compactProxyChrome() ? 40 : 44,
            minHeight: 40
          })
          .justifyContent(FlexAlign.Center)
          .padding(this.compactProxyChrome()
            ? { left: 10, right: 10 }
            : { left: 13, right: 14 })
          .borderRadius(20)
          .backgroundColor($r('app.color.login_pill_bg'))
          .backdropBlur(this.materialEpoch >= 0 && overlayBackdropBlur('bar') > 0 ? 12 : 0)
          .border({ width: 0.8, color: $r('app.color.login_pill_border') })
          .shadow({ radius: 10, color: '#10000000', offsetY: 2 });

          if (this.proxyActive) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor($r('app.color.login_ok'))
              .border({ width: 1.2, color: $r('app.color.login_bg') })
              .margin({ top: 3, right: 3 });
          }
        }
      }
      .constraintSize({ minWidth: 44, minHeight: 44 })
      .padding({ right: 16, top: 6, bottom: 2 })
      .alignItems(VerticalAlign.Center)
      .accessibilityText($r('app.string.px_title'))
      .enabled(!this.isBusy())
      .onClick((): void => this.openProxySettings());
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.login_bg'))
    .bindSheet($$this.pickerOpen, this.countryPickerSheet(), {
      height: '82%',
      preferType: adaptiveSheetPreferTypeByWidth(this.screenWidthVp),
      enableHoverMode: true,
      backgroundColor: $r('app.color.login_bg'),
      dragBar: true,
      blurStyle: containerBlur('dialog'),
      systemMaterial: overlayMaterial('dialog'),
      onDisappear: (): void => {
        this.clearPickerTimer();
        this.pickerReady = false;
      }
    });
  }
}
