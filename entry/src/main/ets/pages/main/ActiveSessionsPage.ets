import { showToast } from '../../util/toast';
import { TelegramQrScanner } from '../../services/TelegramQrScanner';
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { getSessionSecurityStore } from '../../tdkit/Globals';
import { SessionSecurityStore } from '../../store/SessionSecurityStore';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import {
  activeSessionError, freshSessionSeconds, inactiveSessionTtlLabel,
  sessionDeviceType, sessionWaitText
} from '../../util/ActiveSessionPresentation';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY
} from '../../util/theme';
import { plural, str } from '../../util/strings';
import { clockTime, fullDate, monthDayTime } from '../../util/intlFormat';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { logE } from '../../util/log';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import { BLUR_MAX_VP, EDGE_OVERLAY_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';

const CARD_RADIUS: number = 16;
const DANGER: string = '#EF5B5B';
const ONLINE: string = '#34C759';
const WARNING: string = '#F29A2E';
const TTL_DAYS: number[] = [7, 30, 90, 180, 365];
type SessionsLoadState = 'loading' | 'ready' | 'error';

interface SessionRow {
  id: string;
  isCurrent: boolean;
  isPasswordPending: boolean;
  isUnconfirmed: boolean;
  canAcceptSecretChats: boolean;
  canAcceptCalls: boolean;
  type: string;
  apiId: number;
  isOfficialApplication: boolean;
  applicationName: string;
  applicationVersion: string;
  deviceModel: string;
  platform: string;
  systemVersion: string;
  location: string;
  ipAddress: string;
  loginDate: number;
  lastActiveDate: number;
}

function emptySession(): SessionRow {
  return {
    id: '',
    isCurrent: false,
    isPasswordPending: false,
    isUnconfirmed: false,
    canAcceptSecretChats: false,
    canAcceptCalls: false,
    type: '',
    apiId: 0,
    isOfficialApplication: false,
    applicationName: '',
    applicationVersion: '',
    deviceModel: '',
    platform: '',
    systemVersion: '',
    location: '',
    ipAddress: '',
    loginDate: 0,
    lastActiveDate: 0
  };
}

function copySession(row: SessionRow): SessionRow {
  return {
    id: row.id,
    isCurrent: row.isCurrent,
    isPasswordPending: row.isPasswordPending,
    isUnconfirmed: row.isUnconfirmed,
    canAcceptSecretChats: row.canAcceptSecretChats,
    canAcceptCalls: row.canAcceptCalls,
    type: row.type,
    apiId: row.apiId,
    isOfficialApplication: row.isOfficialApplication,
    applicationName: row.applicationName,
    applicationVersion: row.applicationVersion,
    deviceModel: row.deviceModel,
    platform: row.platform,
    systemVersion: row.systemVersion,
    location: row.location,
    ipAddress: row.ipAddress,
    loginDate: row.loginDate,
    lastActiveDate: row.lastActiveDate
  };
}

function sameDay(left: Date, right: Date): boolean {
  return left.getFullYear() === right.getFullYear() &&
    left.getMonth() === right.getMonth() &&
    left.getDate() === right.getDate();
}

function twoDigits(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

// Dates and clock times go through Intl, not through resource strings: only
// the "today" wrapper is copy, and even the month/day order belongs to the
// locale.
function formatClock(seconds: number): string {
  if (seconds <= 0) { return ''; }
  const date = new Date(seconds * 1000);
  const now = new Date();
  if (sameDay(date, now)) { return str('as_today_at', clockTime(date)); }
  if (date.getFullYear() === now.getFullYear()) { return monthDayTime(date); }
  return fullDate(date);
}

function formatLastActive(seconds: number, isCurrent: boolean): string {
  if (isCurrent) { return str('status_online'); }
  const now = Math.floor(Date.now() / 1000);
  const diff = Math.max(0, now - seconds);
  if (diff < 60) { return str('as_just_now'); }
  // The same plural keys the contact list already uses for "N 分钟前".
  if (diff < 3600) {
    const minutes = Math.floor(diff / 60);
    return plural('user_status_minutes_ago', minutes, minutes);
  }
  if (diff < 86400) {
    const hours = Math.floor(diff / 3600);
    return plural('user_status_hours_ago', hours, hours);
  }
  return formatClock(seconds);
}

// 路由表（router_map.json）的 buildFunction 指向这里。系统在跳转时动态加载
// 本模块并调用它，页面因此不再进 main_pages.json——一个页面不能同时是 router
// 页和 NavDestination。形状与 PowerUsagePageBuilder 一致。
@Builder
export function ActiveSessionsPageBuilder(): void {
  ActiveSessionsPage();
}

@Component
export struct ActiveSessionsPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  private hdsScroller: Scroller = new Scroller();
  // 滚动区实测高度（vp）：linearGradientBlur 的 fractionStops 按实际高度归一化。
  @State private blurViewH: number = 0;
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State current: SessionRow | null = null;
  @State others: SessionRow[] = [];
  @State loadState: SessionsLoadState = 'loading';
  @State loadError: string = '';
  @State syncError: string = '';
  @State refreshing: boolean = false;
  @State linking: boolean = false;
  @State actionKey: string = '';
  @State detailOpen: boolean = false;
  @State selected: SessionRow = emptySession();
  @State inactiveTtlDays: number = 180;
  @State nowSeconds: number = Math.floor(Date.now() / 1000);
  @State serverFreshRestricted: boolean = false;
  private active: boolean = false;
  private pageShown: boolean = true;
  @StorageProp('appIsForeground') @Watch('onForegroundChanged') private foreground: boolean = true;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  private sessionStore: SessionSecurityStore | null = null;
  private sessionEpoch: number = 0;
  private offSessionChange: (() => void) | null = null;
  private loadBusy: boolean = false;
  private loadPending: boolean = false;
  private loadSequence: number = 0;
  private clockTimer: number = -1;

  @Styles
  pressNormal() {
    .opacity(1).scale({ x: 1, y: 1 })
  }

  @Styles
  pressDown() {
    .opacity(0.7).scale({ x: 0.985, y: 0.985 })
  }

  aboutToAppear(): void {
    this.active = true;
    this.pageShown = true;
    this.sessionEpoch++;
    this.loadBusy = false;
    this.loadPending = false;
    this.actionKey = '';
    this.sessionStore = getSessionSecurityStore();
    this.offSessionChange = this.sessionStore.onChange((): void => { this.load(false); });
    this.nowSeconds = Math.floor(Date.now() / 1000);
    this.load(true);
    this.clockTimer = setInterval((): void => {
      this.nowSeconds = Math.floor(Date.now() / 1000);
    }, 60000);
  }

  private qrScanner: TelegramQrScanner = new TelegramQrScanner();

  aboutToDisappear(): void {
    this.qrScanner.cancel();
    this.active = false;
    this.sessionEpoch++;
    this.offSessionChange?.();
    this.offSessionChange = null;
    this.sessionStore = null;
    this.loadPending = false;
    this.loadSequence += 1;
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.detailOpen = false;
  }

  private parse(session: TdObject): SessionRow {
    return {
      id: `${session['id']}`,
      isCurrent: (session['is_current'] as boolean | undefined) ?? false,
      isPasswordPending: (session['is_password_pending'] as boolean | undefined) ?? false,
      isUnconfirmed: (session['is_unconfirmed'] as boolean | undefined) ?? false,
      canAcceptSecretChats:
        (session['can_accept_secret_chats'] as boolean | undefined) ?? false,
      canAcceptCalls: (session['can_accept_calls'] as boolean | undefined) ?? false,
      type: sessionDeviceType(session),
      apiId: (session['api_id'] as number | undefined) ?? 0,
      isOfficialApplication:
        (session['is_official_application'] as boolean | undefined) ?? false,
      applicationName: (session['application_name'] as string | undefined) ?? '',
      applicationVersion: (session['application_version'] as string | undefined) ?? '',
      deviceModel: (session['device_model'] as string | undefined) ?? '',
      platform: (session['platform'] as string | undefined) ?? '',
      systemVersion: (session['system_version'] as string | undefined) ?? '',
      location: (session['location'] as string | undefined) ?? '',
      ipAddress: (session['ip_address'] as string | undefined) ?? '',
      loginDate: (session['log_in_date'] as number | undefined) ?? 0,
      lastActiveDate: (session['last_active_date'] as number | undefined) ?? 0
    };
  }

  private currentSessionPage(store: SessionSecurityStore | null, epoch: number): boolean {
    return this.active && epoch === this.sessionEpoch && store !== null && store.isOpen() &&
      this.sessionStore === store && getSessionSecurityStore() === store;
  }

  private onForegroundChanged(): void {
    if (this.foreground && this.active && this.pageShown) { this.load(false); }
  }

  private finishSessionMutation(store: SessionSecurityStore, epoch: number): void {
    if (!this.currentSessionPage(store, epoch)) { return; }
    this.actionKey = '';
    // 成功或失败都重读服务端。超时不重试写请求，不靠本地减一猜待确认数量。
    this.load(false);
  }

  private async load(showLoading: boolean): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch)) { return; }
    if (this.loadBusy || this.actionKey !== '' || !this.pageShown || !this.foreground) {
      this.loadPending = true;
      return;
    }
    this.loadBusy = true;
    this.loadPending = false;
    const sequence = ++this.loadSequence;
    const hasVisibleData = this.current !== null || this.others.length > 0;
    if (showLoading && !hasVisibleData) { this.loadState = 'loading'; }
    else { this.refreshing = true; }
    this.loadError = '';
    try {
      const snapshot = await store.read();
      if (!this.currentSessionPage(store, epoch)) { return; }
      if (!store.isCurrent(snapshot)) { this.loadPending = true; return; }
      const response = snapshot.response;
      const sessions = (response['sessions'] as TdObject[] | undefined) ?? [];
      const rows = sessions.map((session: TdObject): SessionRow => this.parse(session));
      if (!this.currentSessionPage(store, epoch) || sequence !== this.loadSequence) { return; }
      const nextCurrent = rows.find((row: SessionRow): boolean => row.isCurrent) ?? null;
      if (nextCurrent === null) {
        throw new Error('CURRENT_SESSION_MISSING');
      }
      this.current = nextCurrent;
      this.others = rows.filter((row: SessionRow): boolean => !row.isCurrent)
        .sort((left: SessionRow, right: SessionRow): number => {
          if (left.isUnconfirmed !== right.isUnconfirmed) {
            return left.isUnconfirmed ? -1 : 1;
          }
          return right.lastActiveDate - left.lastActiveDate;
        });
      this.inactiveTtlDays =
        (response['inactive_session_ttl_days'] as number | undefined) ?? 180;
      this.loadState = 'ready';
      this.syncError = '';
      this.serverFreshRestricted = false;
      if (this.detailOpen && this.selected.id !== '') {
        const updated = rows.find(
          (row: SessionRow): boolean => row.id === this.selected.id
        );
        if (updated === undefined) {
          this.detailOpen = false;
        } else {
          this.selected = copySession(updated);
        }
      }
    } catch (caught) {
      if (!this.currentSessionPage(store, epoch) || sequence !== this.loadSequence) { return; }
      const error = caught as Error;
      logE(`ActiveSessionsPage.getActiveSessions failed: ${error.message}`);
      const presentation = activeSessionError(error.message, str('as_load_failed_retry'));
      const message = error.message === 'CURRENT_SESSION_MISSING'
        ? str('as_incomplete')
        : presentation.text;
      if (hasVisibleData) {
        this.loadState = 'ready';
        this.syncError = message;
      } else {
        this.loadState = 'error';
        this.loadError = message;
      }
    } finally {
      if (this.currentSessionPage(store, epoch) && sequence === this.loadSequence) {
        this.refreshing = false;
        this.loadBusy = false;
        if (this.loadPending && this.actionKey === '' && this.pageShown && this.foreground) {
          this.load(false);
        }
      }
    }
  }

  private titleFor(row: SessionRow): string {
    if (row.deviceModel !== '') { return row.deviceModel; }
    if (row.applicationName !== '') { return row.applicationName; }
    return str('as_unknown_device');
  }

  private applicationFor(row: SessionRow): string {
    const app = `${row.applicationName}${row.applicationVersion !== ''
      ? ` ${row.applicationVersion}`
      : ''}`.trim();
    const system = `${row.platform}${row.systemVersion !== ''
      ? ` ${row.systemVersion}`
      : ''}`.trim();
    if (app !== '' && system !== '') { return `${app} · ${system}`; }
    return app !== '' ? app : system;
  }

  private locationFor(row: SessionRow): string {
    if (row.location !== '' && row.ipAddress !== '') {
      return `${row.location} · ${row.ipAddress}`;
    }
    return row.location !== '' ? row.location : row.ipAddress;
  }

  private freshRestrictionSeconds(): number {
    if (this.current === null) { return 0; }
    return freshSessionSeconds((this.current as SessionRow).loginDate, this.nowSeconds);
  }

  private isFreshRestricted(): boolean {
    return this.freshRestrictionSeconds() > 0;
  }

  private freshWaitText(): string {
    return sessionWaitText(this.freshRestrictionSeconds());
  }

  private showFreshRestriction(): void {
    showToast(str('as_fresh_limit', this.freshWaitText()), 3000);
  }

  private guardSessionTermination(): boolean {
    if (!this.isFreshRestricted()) { return false; }
    this.showFreshRestriction();
    return true;
  }

  private showMutationError(caught: TdError, fallback: string): void {
    const presentation = activeSessionError(caught.message, fallback);
    if (presentation.kind === 'fresh') { this.serverFreshRestricted = true; }
    showToast(presentation.text, 2800);
    if (presentation.shouldRefresh) { this.load(false); }
  }

  private isMobile(row: SessionRow): boolean {
    const value = `${row.type} ${row.platform} ${row.deviceModel}`.toLowerCase();
    return value.includes('android') || value.includes('iphone') ||
      value.includes('ipad') || value.includes('mobile') ||
      value.includes('harmony') || value.includes('phone');
  }

  private iconColor(row: SessionRow): string {
    const value = `${row.type} ${row.platform}`.toLowerCase();
    if (value.includes('android')) { return '#65C466'; }
    if (value.includes('apple') || value.includes('mac') ||
      value.includes('iphone') || value.includes('ipad')) {
      return '#45BBD6';
    }
    if (value.includes('windows')) { return '#4A90E2'; }
    if (value.includes('harmony')) { return '#ED6C8D'; }
    return '#4CB5E8';
  }

  private unconfirmedSessions(): SessionRow[] {
    return this.others.filter((row: SessionRow): boolean => row.isUnconfirmed);
  }

  private confirmedSessions(): SessionRow[] {
    return this.others.filter((row: SessionRow): boolean => !row.isUnconfirmed);
  }

  private openDetails(row: SessionRow): void {
    this.selected = copySession(row);
    this.detailOpen = true;
  }

  private replaceSession(next: SessionRow): void {
    if (next.isCurrent) {
      this.current = copySession(next);
    } else {
      this.others = this.others.map(
        (row: SessionRow): SessionRow => row.id === next.id ? copySession(next) : row
      );
    }
    if (this.selected.id === next.id) {
      this.selected = copySession(next);
    }
  }

  private async linkDesktopDevice(): Promise<void> {
    if (this.linking || this.actionKey !== '') { return; }
    this.linking = true;
    try {
      const outcome = await this.qrScanner.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
      if (this.active && outcome === 'loggedIn') { await this.load(false); }
    } finally {
      if (this.active) { this.linking = false; }
    }
  }

  private confirmTerminateAll(): void {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (this.others.length === 0 || this.actionKey !== '') { return; }
    if (this.guardSessionTermination()) { return; }
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.as_terminate_others'),
      message: $r('app.string.as_terminate_others_confirm'),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.as_log_out_all'), color: DANGER }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (!this.currentSessionPage(store, epoch)) { return; }
      if (result.index === 1) { this.terminateAllOtherSessions(); }
    }).catch((): void => {});
  }

  private async terminateAllOtherSessions(): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    this.actionKey = 'terminate_all';
    try {
      await store.mutate({ '@type': 'terminateAllOtherSessions' }, current);
      if (!current()) { return; }
      this.others = [];
      this.detailOpen = false;
      showToast($r('app.string.as_others_terminated'), 1800);
      await this.load(false);
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.terminateAll failed: ${error.message}`);
      this.showMutationError(error, str('action_failed_retry'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  private confirmTerminate(row: SessionRow): void {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (row.isCurrent || this.actionKey !== '') { return; }
    if (this.guardSessionTermination()) { return; }
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.as_terminate'),
      message: str('as_terminate_confirm', this.titleFor(row)),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.as_terminate_button'), color: DANGER }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (!this.currentSessionPage(store, epoch)) { return; }
      if (result.index === 1) { this.terminateSession(row); }
    }).catch((): void => {});
  }

  private async terminateSession(row: SessionRow): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    this.actionKey = `terminate_${row.id}`;
    try {
      const request: TdRequest = { '@type': 'terminateSession' };
      request['session_id'] = row.id;
      await store.mutate(request, current);
      if (!current()) { return; }
      this.others = this.others.filter(
        (current: SessionRow): boolean => current.id !== row.id
      );
      this.detailOpen = false;
      showToast($r('app.string.as_terminated'), 1800);
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.terminateSession failed: ${error.message}`);
      this.showMutationError(error, str('as_terminate_failed'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  private async toggleSecretChats(row: SessionRow, enabled: boolean): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    if (this.actionKey !== '') { return; }
    const before = copySession(row);
    const next = copySession(row);
    next.canAcceptSecretChats = enabled;
    this.replaceSession(next);
    this.actionKey = `secret_${row.id}`;
    try {
      const request: TdRequest = { '@type': 'toggleSessionCanAcceptSecretChats' };
      request['session_id'] = row.id;
      request['can_accept_secret_chats'] = enabled;
      await store.mutate(request, current);
      if (!current()) { return; }
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.toggleSecretChats failed: ${error.message}`);
      this.replaceSession(before);
      this.showMutationError(error, str('as_secret_chats_failed'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  private async toggleCalls(row: SessionRow, enabled: boolean): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    if (this.actionKey !== '') { return; }
    const before = copySession(row);
    const next = copySession(row);
    next.canAcceptCalls = enabled;
    this.replaceSession(next);
    this.actionKey = `calls_${row.id}`;
    try {
      const request: TdRequest = { '@type': 'toggleSessionCanAcceptCalls' };
      request['session_id'] = row.id;
      request['can_accept_calls'] = enabled;
      await store.mutate(request, current);
      if (!current()) { return; }
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.toggleCalls failed: ${error.message}`);
      this.replaceSession(before);
      this.showMutationError(error, str('as_calls_failed'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  private async confirmUnconfirmedSession(row: SessionRow): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    if (!row.isUnconfirmed || this.actionKey !== '') { return; }
    this.actionKey = `confirm_${row.id}`;
    try {
      const request: TdRequest = { '@type': 'confirmSession' };
      request['session_id'] = row.id;
      await store.mutate(request, current);
      if (!current()) { return; }
      this.detailOpen = false;
      showToast($r('app.string.as_device_confirmed'), 1800);
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.confirmSession failed: ${error.message}`);
      this.showMutationError(error, str('as_confirm_failed'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  private showTtlMenu(): void {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (this.actionKey !== '') { return; }
    this.getUIContext().getPromptAction().showActionMenu({
      title: $r('app.string.as_inactive_ttl'),
      buttons: [
        {
          text: this.inactiveTtlDays === 7 ? str('menu_selected', str('ps_1_week')) : str('ps_1_week'),
          color: COLOR_TEXT_PRIMARY as string
        },
        {
          text: this.inactiveTtlDays === 30 ? str('menu_selected', str('ps_1_month')) : str('ps_1_month'),
          color: COLOR_TEXT_PRIMARY as string
        },
        {
          text: this.inactiveTtlDays === 90 ? str('menu_selected', str('ps_3_months')) : str('ps_3_months'),
          color: COLOR_TEXT_PRIMARY as string
        },
        {
          text: this.inactiveTtlDays === 180 ? str('menu_selected', str('ps_6_months')) : str('ps_6_months'),
          color: COLOR_TEXT_PRIMARY as string
        },
        {
          text: this.inactiveTtlDays >= 365 ? str('menu_selected', str('as_1_year')) : str('as_1_year'),
          color: COLOR_TEXT_PRIMARY as string
        }
      ]
    }).then((result): void => {
      if (!this.currentSessionPage(store, epoch)) { return; }
      if (result.index >= 0 && result.index < TTL_DAYS.length) {
        this.setInactiveTtl(TTL_DAYS[result.index]);
      }
    }).catch((): void => {});
  }

  private async setInactiveTtl(days: number): Promise<void> {
    const store = this.sessionStore;
    const epoch = this.sessionEpoch;
    if (store === null || !this.currentSessionPage(store, epoch) || !this.pageShown || !this.foreground || this.actionKey !== '') { return; }
    const current = (): boolean => this.currentSessionPage(store, epoch) && this.pageShown && this.foreground;
    if (days === this.inactiveTtlDays) { return; }
    const previous = this.inactiveTtlDays;
    this.inactiveTtlDays = days;
    this.actionKey = 'ttl';
    try {
      const request: TdRequest = { '@type': 'setInactiveSessionTtl' };
      request['inactive_session_ttl_days'] = days;
      await store.mutate(request, current);
      if (!current()) { return; }
      showToast(str('as_ttl_set', inactiveSessionTtlLabel(days)), 1600);
    } catch (caught) {
      if (!current()) { return; }
      const error = caught as TdError;
      logE(`ActiveSessionsPage.setInactiveTtl failed: ${error.message}`);
      this.inactiveTtlDays = previous;
      this.showMutationError(error, str('as_ttl_failed'));
    } finally {
      this.finishSessionMutation(store, epoch);
    }
  }

  @Builder
  sessionIcon(row: SessionRow, size: number) {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r(this.isMobile(row)
        ? 'sys.symbol.phone_fill'
        : 'sys.symbol.computer'))
        .fontSize(size * 0.48).fontColor([Color.White]);
    }
    .width(size).height(size).borderRadius(size / 2)
    .backgroundColor(this.iconColor(row));
  }

  @Builder
  linkDeviceCard() {
    Row({ space: 13 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.qrcode'))
          .fontSize(25).fontColor([COLOR_ON_PRIMARY]);
      }
      .width(46).height(46).borderRadius(14).backgroundColor(COLOR_PRIMARY);
      Column({ space: 3 }) {
        Text(this.linking ? $r('app.string.as_connecting') : $r('app.string.as_connect_desktop'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.as_scan_qr'))
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start);
      if (this.linking) {
        LoadingProgress().width(22).height(22).color(COLOR_PRIMARY);
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(15).fontColor([COLOR_ICON_SECONDARY]);
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 72 })
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor($r('app.color.surface'))
    .borderRadius(CARD_RADIUS)
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
    .enabled(!this.linking && this.actionKey === '')
    .onClick((): void => { this.linkDesktopDevice(); });
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .width('100%')
      .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
      .padding({ left: 16, right: 16, top: 13, bottom: 5 });
  }

  @Builder
  sessionRow(row: SessionRow) {
    Row({ space: 12 }) {
      this.sessionIcon(row, 50);
      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Text(this.titleFor(row))
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          if (row.isCurrent) {
            Text($r('app.string.as_current_short'))
              .fontSize(11).fontColor(COLOR_PRIMARY)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor('#164CB5E8').borderRadius(8);
          }
        }
        .width('100%').alignItems(VerticalAlign.Center);
        Text(this.applicationFor(row))
          .fontSize(13).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Row({ space: 5 }) {
          Text(row.location !== '' ? row.location : $r('app.string.as_unknown_location'))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('·').fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
          Text(row.isUnconfirmed
            ? $r('app.string.as_awaiting_confirmation')
            : formatLastActive(row.lastActiveDate, row.isCurrent))
            .fontSize(12)
            .fontColor(row.isCurrent ? ONLINE : (row.isUnconfirmed ? DANGER : COLOR_TEXT_SECONDARY));
        }
        .width('100%').alignItems(VerticalAlign.Center);
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1);
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15).fontColor([COLOR_ICON_SECONDARY]);
    }
    .width('100%')
    .padding({ left: 14, right: 13, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
    .onClick((): void => this.openDetails(row));
  }

  @Builder
  currentSessionCard() {
    Column() {
      this.sectionTitle(str('as_current_session'));
      if (this.current !== null) {
        this.sessionRow(this.current as SessionRow);
      }
      Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 76 });
      Row({ space: 13 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.xmark_circle'))
            .fontSize(22).fontColor([DANGER]);
        }.width(34).height(34);
        Column({ space: 2 }) {
          Text($r('app.string.as_terminate_others'))
            .fontSize(16)
            .fontColor(this.others.length > 0 ? DANGER : COLOR_TEXT_SECONDARY);
          if (this.isFreshRestricted()) {
            Text(str('as_protected_until', this.freshWaitText()))
              .fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
          }
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1);
        if (this.actionKey === 'terminate_all') {
          LoadingProgress().width(21).height(21).color(DANGER);
        }
      }
      .width('100%')
      .padding({ left: 14, right: 16, top: 11, bottom: 13 })
      .alignItems(VerticalAlign.Center)
      .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
      .enabled(this.others.length > 0 && this.actionKey === '' && !this.isFreshRestricted())
      .onClick((): void => this.confirmTerminateAll());
    }
    .width('100%')
    .backgroundColor($r('app.color.surface'))
    .borderRadius(CARD_RADIUS);
  }

  @Builder
  sessionGroupCard(title: string, rows: SessionRow[], warning: boolean) {
    Column() {
      Row({ space: 7 }) {
        if (warning) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(15).fontColor([WARNING]);
        }
        Text(title)
          .fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(warning ? WARNING : COLOR_PRIMARY);
      }
      .width('100%').padding({ left: 16, right: 16, top: 13, bottom: 5 });
      ForEach(rows, (row: SessionRow, index: number) => {
        if (index > 0) {
          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 76 });
        }
        this.sessionRow(row);
      }, (row: SessionRow): string => `session_${row.id}`);
    }
    .width('100%')
    .backgroundColor($r('app.color.surface'))
    .borderRadius(CARD_RADIUS);
  }

  @Builder
  ttlCard() {
    Column() {
      Row({ space: 13 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.clock'))
            .fontSize(20).fontColor([Color.White]);
        }
        .width(36).height(36).borderRadius(10)
        .backgroundColor('#8E8E93');
        Column({ space: 2 }) {
          Text($r('app.string.as_inactive_ttl'))
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.as_inactive_ttl_sub'))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1);
        if (this.actionKey === 'ttl') {
          LoadingProgress().width(20).height(20).color(COLOR_PRIMARY);
        } else {
          Text(inactiveSessionTtlLabel(this.inactiveTtlDays))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14).fontColor([COLOR_ICON_SECONDARY]);
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
      .enabled(this.actionKey === '')
      .onClick((): void => this.showTtlMenu());
    }
    .width('100%')
    .backgroundColor($r('app.color.surface'))
    .borderRadius(CARD_RADIUS);
  }

  @Builder
  detailInfoRow(symbol: string, title: string, subtitle: string) {
    Row({ space: 14 }) {
      SymbolGlyph($r(symbol))
        .width(30).fontSize(23).fontColor([COLOR_TEXT_PRIMARY]);
      Column({ space: 3 }) {
        Text(title)
          .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(subtitle)
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1);
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  sessionDetailSheet() {
    Column() {
      Scroll() {
        Column({ space: 3 }) {
          this.sessionIcon(this.selected, 78);
          Text(this.titleFor(this.selected))
            .fontSize(24).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 8 });
          Text(this.selected.isCurrent
            ? str('as_current_device_at', formatClock(this.selected.lastActiveDate))
            : formatClock(this.selected.lastActiveDate))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            .margin({ bottom: 7 });
          Row({ space: 6 }) {
            if (this.selected.isOfficialApplication) {
              Text($r('app.string.as_official_app'))
                .fontSize(11).fontColor(COLOR_PRIMARY)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor('#164CB5E8').borderRadius(9);
            } else {
              Text($r('app.string.as_third_party_app'))
                .fontSize(11).fontColor(WARNING)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor('#16F29A2E').borderRadius(9);
            }
            if (this.selected.isUnconfirmed) {
              Text($r('app.string.as_awaiting_confirmation'))
                .fontSize(11).fontColor(DANGER)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor('#16EF5B5B').borderRadius(9);
            }
            if (this.selected.isPasswordPending) {
              Text($r('app.string.as_pending_2fa'))
                .fontSize(11).fontColor(WARNING)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor('#16F29A2E').borderRadius(9);
            }
          }
          .margin({ bottom: 12 });

          this.detailInfoRow(
            'sys.symbol.computer',
            this.applicationFor(this.selected) !== ''
              ? this.applicationFor(this.selected)
              : str('as_unknown_app'),
            str('as_app_and_system')
          );
          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 62 });
          this.detailInfoRow(
            'sys.symbol.info_circle',
            this.locationFor(this.selected) !== ''
              ? this.locationFor(this.selected)
              : str('as_unknown_location'),
            str('as_location_note')
          );
          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 62 });
          this.detailInfoRow(
            'sys.symbol.clock',
            formatClock(this.selected.loginDate) !== ''
              ? formatClock(this.selected.loginDate)
              : str('as_time_unknown'),
            str('as_first_login')
          );
          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 62 });

          Row({ space: 14 }) {
            SymbolGlyph($r('sys.symbol.lock_fill'))
              .width(30).fontSize(23).fontColor([COLOR_TEXT_PRIMARY]);
            Column({ space: 3 }) {
              Text($r('app.string.as_accept_secret')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.as_accept_secret_sub'))
                .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
            }
            .alignItems(HorizontalAlign.Start).layoutWeight(1);
            if (this.actionKey === `secret_${this.selected.id}`) {
              LoadingProgress().width(22).height(22).color(COLOR_PRIMARY);
            } else {
              Toggle({
                type: ToggleType.Switch,
                isOn: this.selected.canAcceptSecretChats
              })
                .selectedColor(COLOR_PRIMARY)
                .enabled(this.actionKey === '')
                .onChange((enabled: boolean): void => {
                  this.toggleSecretChats(this.selected, enabled);
                });
            }
          }
          .width('100%')
          .padding({ left: 18, right: 16, top: 11, bottom: 11 })
          .alignItems(VerticalAlign.Center);

          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ left: 62 });

          Row({ space: 14 }) {
            SymbolGlyph($r('sys.symbol.phone'))
              .width(30).fontSize(23).fontColor([COLOR_TEXT_PRIMARY]);
            Column({ space: 3 }) {
              Text($r('app.string.as_accept_calls')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.as_accept_calls_sub'))
                .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
            }
            .alignItems(HorizontalAlign.Start).layoutWeight(1);
            if (this.actionKey === `calls_${this.selected.id}`) {
              LoadingProgress().width(22).height(22).color(COLOR_PRIMARY);
            } else {
              Toggle({
                type: ToggleType.Switch,
                isOn: this.selected.canAcceptCalls
              })
                .selectedColor(COLOR_PRIMARY)
                .enabled(this.actionKey === '')
                .onChange((enabled: boolean): void => {
                  this.toggleCalls(this.selected, enabled);
                });
            }
          }
          .width('100%')
          .padding({ left: 18, right: 16, top: 11, bottom: 11 })
          .alignItems(VerticalAlign.Center);

          if (this.isFreshRestricted()) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.info_circle'))
                .fontSize(18).fontColor([COLOR_PRIMARY]);
              Text(str('as_fresh_note', this.freshWaitText()))
                .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                .lineHeight(18).layoutWeight(1);
            }
            .width('calc(100% - 32vp)')
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .margin({ left: 16, right: 16, top: 8 })
            .backgroundColor('#124CB5E8')
            .borderRadius(12);
          }

          if (this.selected.isPasswordPending) {
            Text($r('app.string.as_needs_2fa'))
              .width('100%').fontSize(13).fontColor('#FF9500')
              .padding({ left: 18, right: 18, top: 10 });
          }

          if (this.selected.isUnconfirmed) {
            Button(this.actionKey === `confirm_${this.selected.id}`
              ? $r('app.string.as_confirming')
              : $r('app.string.as_confirm_device'))
              .width('calc(100% - 32vp)').height(50)
              .fontSize(16).fontColor(COLOR_ON_PRIMARY)
              .backgroundColor(COLOR_PRIMARY).borderRadius(25)
              .margin({ left: 16, right: 16, top: 16 })
              .enabled(this.actionKey === '')
              .onClick((): void => {
                this.confirmUnconfirmedSession(this.selected);
              });
          }

          if (!this.selected.isCurrent) {
            Button(this.isFreshRestricted()
              ? str('as_terminable_in', this.freshWaitText())
              : (this.actionKey === `terminate_${this.selected.id}`
                ? $r('app.string.as_terminating')
                : $r('app.string.as_terminate_this')))
              .width('calc(100% - 32vp)').height(50)
              .fontSize(16).fontWeight(FontWeight.Medium).fontColor(Color.White)
              .backgroundColor(this.isFreshRestricted() ? '#A0A0A5' : DANGER).borderRadius(25)
              .margin({ left: 16, right: 16, top: 16, bottom: 16 })
              .enabled(this.actionKey === '' && !this.isFreshRestricted())
              .onClick((): void => this.confirmTerminate(this.selected));
          } else {
            Text($r('app.string.as_this_device'))
              .width('100%').fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
              .textAlign(TextAlign.Center)
              .padding({ top: 18, bottom: 18 });
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 16, bottom: this.bottomSafe + 10 });
      }
      .align(Alignment.Top)
      .width('100%').layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);
    }
    .width('100%').height('100%');
  }

  @Builder
  loadingSkeleton() {
    Column({ space: 12 }) {
      Row({ space: 13 }) {
        Row().width(46).height(46).borderRadius(14)
          .backgroundColor($r('app.color.surface_alt'));
        Column({ space: 8 }) {
          Row().width('48%').height(14).borderRadius(7)
            .backgroundColor($r('app.color.surface_alt'));
          Row().width('72%').height(10).borderRadius(5)
            .backgroundColor($r('app.color.surface_alt'));
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      }
      .width('100%').height(72).padding({ left: 14, right: 14 })
      .backgroundColor($r('app.color.surface')).borderRadius(CARD_RADIUS);
      ForEach([0, 1, 2], (index: number) => {
        Column({ space: 10 }) {
          Row().width(index === 0 ? '32%' : '24%').height(11).borderRadius(6)
            .backgroundColor($r('app.color.surface_alt'));
          Row({ space: 12 }) {
            Circle({ width: 50, height: 50 }).fill($r('app.color.surface_alt'));
            Column({ space: 8 }) {
              Row().width(index === 1 ? '58%' : '46%').height(13).borderRadius(7)
                .backgroundColor($r('app.color.surface_alt'));
              Row().width(index === 1 ? '72%' : '62%').height(10).borderRadius(5)
                .backgroundColor($r('app.color.surface_alt'));
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          }.width('100%');
        }
        .width('100%').padding(14)
        .backgroundColor($r('app.color.surface')).borderRadius(CARD_RADIUS);
      }, (index: number): string => `session_skeleton_${index}`);
    }
    .layoutWeight(1).width('100%')
    .padding({ left: 12, right: 12, top: 8 });
  }

  @Builder
  errorState() {
    Column({ space: 11 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(31).fontColor([WARNING]);
      }
      .width(64).height(64).borderRadius(22).backgroundColor('#16F29A2E');
      Text($r('app.string.as_load_failed'))
        .fontSize(19).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
      Text(this.loadError !== '' ? this.loadError : $r('app.string.as_unreadable'))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
        .lineHeight(19).textAlign(TextAlign.Center).width('78%');
      Button($r('app.string.settings_reload'))
        .height(42).padding({ left: 24, right: 24 })
        .fontSize(15).fontColor(COLOR_ON_PRIMARY).backgroundColor(COLOR_PRIMARY).borderRadius(21)
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .onClick((): void => { this.load(true); });
    }
    .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center)
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
      curve: Curve.EaseOut
    }));
  }

  @Builder
  syncWarning() {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
        .fontSize(17).fontColor([WARNING]);
      Text(this.syncError)
        .fontSize(12).fontColor(COLOR_TEXT_PRIMARY).lineHeight(18).layoutWeight(1);
      Text($r('app.string.settings_retry')).fontSize(13).fontColor(COLOR_PRIMARY).fontWeight(FontWeight.Medium)
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .onClick((): void => { this.load(false); });
    }
    .width('100%').padding({ left: 13, right: 9, top: 9, bottom: 9 })
    .backgroundColor('#14F29A2E').borderRadius(12)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -4 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 170),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  securityProtectionCard() {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(18).fontColor([COLOR_PRIMARY]);
      }.width(34).height(34).borderRadius(11).backgroundColor('#164CB5E8');
      Column({ space: 3 }) {
        Text($r('app.string.as_fresh_protection'))
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text(this.isFreshRestricted()
          ? str('as_fresh_banner', this.freshWaitText())
          : $r('app.string.as_fresh_rejected'))
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY).lineHeight(18);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
    }
    .width('100%').padding({ left: 13, right: 13, top: 10, bottom: 10 })
    .backgroundColor('#104CB5E8').borderRadius(13);
  }

  @Builder
  noOtherSessionsCard() {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(25).fontColor([ONLINE]);
      }.width(44).height(44).borderRadius(14).backgroundColor('#1634C759');
      Column({ space: 3 }) {
        Text($r('app.string.as_no_others'))
          .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.as_no_others_sub'))
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
    }
    .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor($r('app.color.surface')).borderRadius(CARD_RADIUS);
  }

  build() {
    Column() {
    // 三个状态分支一起包进来——只包 Scroll 那一支的话，加载态和错误态就没有
    // 标题栏了。
    HdsSubDestination({
      title: $r('app.string.as_title'),
      pageBackground: $r('app.color.page_bg'),
      scroller: this.hdsScroller,
      onShown: (): void => {
        if (!this.pageShown) { this.pageShown = true; this.load(false); }
      },
      onHidden: (): void => { this.pageShown = false; }
    }) {
      Column() {
      if (this.loadState === 'loading') {
        this.loadingSkeleton();
      } else if (this.loadState === 'error') {
        this.errorState();
      } else {
        Scroll(this.hdsScroller) {
          Column({ space: 12 }) {
            if (this.syncError !== '') { this.syncWarning(); }
            this.linkDeviceCard();
            if (this.current !== null) {
              this.currentSessionCard();
              Text($r('app.string.as_note'))
                .width('100%').fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                .padding({ left: 16, right: 16 });
              if (this.isFreshRestricted() || this.serverFreshRestricted) {
                this.securityProtectionCard();
              }
            }
            if (this.unconfirmedSessions().length > 0) {
              this.sessionGroupCard(str('as_needs_confirmation'), this.unconfirmedSessions(), true);
            }
            if (this.confirmedSessions().length > 0) {
              this.sessionGroupCard(str('as_other_sessions'), this.confirmedSessions(), false);
            }
            if (this.others.length === 0) {
              this.noOtherSessionsCard();
            }
            this.ttlCard();
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: EDGE_OVERLAY_VP, bottom: this.bottomSafe + 24 });
        }
        .layoutWeight(1).width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
          // 不裁剪，内容才能穿到标题栏底下。
          .clip(false)
          // 边缘渐变虚化：与设置页/首页同一套参数（顶/底 118vp、峰 22px）。
          .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) || edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.blurViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
          .onAreaChange((_old: Area, area: Area): void => {
            const h: number = Number(area.height);
            if (h > 0 && Math.abs(h - this.blurViewH) > 0.5) {
              this.blurViewH = h;
            }
          });
      }
      }.width('100%').height('100%');
    }
    }
    .width('100%').height('100%')
    // bindSheet 留在最外层：它是页面级的浮层，不属于标题栏管辖的内容区。
    .bindSheet($$this.detailOpen, this.sessionDetailSheet(), {
      height: '78%',
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      backgroundColor: $r('app.color.surface'),
      dragBar: true,
      blurStyle: containerBlur('dialog'), systemMaterial: overlayMaterial('dialog')
    });
  }
}
