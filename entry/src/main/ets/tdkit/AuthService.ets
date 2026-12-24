import { systemLanguageForTd } from '../services/TdLanguage';
import { TdClient } from './TdClient';
import { TdObject, TdRequest } from './TdTypes';
import { clientRev, clientSig } from './ApiCredentials';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { str } from '../util/strings';
import { logE, logW } from '../util/log';
import { FALLBACK_TD_DEVICE_PARAMS, TdDeviceParams } from '../util/tdDeviceParams';

export enum AuthStage {
  Init = 'Init',
  WaitPhone = 'WaitPhone',
  WaitQrCode = 'WaitQrCode',
  WaitCode = 'WaitCode',
  WaitPassword = 'WaitPassword',
  WaitRegistration = 'WaitRegistration',
  Ready = 'Ready',
  LoggedOut = 'LoggedOut'
}

export type UnsupportedAuthStageKind =
  | 'none'
  | 'wait_email_address'
  | 'wait_email_code'
  | 'wait_premium_purchase';

const QR_CONFIRMATION_STATE: string = 'authorizationStateWaitOtherDeviceConfirmation';

// 鉴权请求撞上 "unexpected"（时机冲突）时的重试上限与间隔——见 sendAuthRequest。
// 三次 × 1.5 秒足够覆盖冷启动的授权态过渡和一次扫码 token 刷新的在途窗口；
// 再多只是把真失败的反馈往后拖。
const AUTH_RETRY_ATTEMPTS: number = 3;
const AUTH_RETRY_DELAY_MS: number = 1500;
// destroy 的等待上限。与 closeDatabase 的 5 秒同量级：再久用户就该怀疑应用挂了。
const DESTROY_TIMEOUT_MS: number = 5000;

// Set true to connect to Telegram's test datacenter, which validates the login
// flow end-to-end without SMS or production flood limits. Test phone numbers are
// 99966<dc><4 digits> (e.g. 9996627777 for DC 2); the login code is the dc id
// repeated to the code length (DC 2 -> "22222"). Keep false for real accounts.
const USE_TEST_DC: boolean = false;

const STATE_TO_STAGE: Map<string, AuthStage> = new Map([
  ['authorizationStateWaitPhoneNumber', AuthStage.WaitPhone],
  [QR_CONFIRMATION_STATE, AuthStage.WaitQrCode],
  ['authorizationStateWaitCode', AuthStage.WaitCode],
  ['authorizationStateWaitPassword', AuthStage.WaitPassword],
  ['authorizationStateWaitRegistration', AuthStage.WaitRegistration],
  ['authorizationStateReady', AuthStage.Ready],
  ['authorizationStateClosed', AuthStage.LoggedOut],
  ['authorizationStateLoggingOut', AuthStage.LoggedOut],
]);

export class AuthService {
  private client: TdClient;
  private databaseDirectory: string;
  private filesDirectory: string;
  private callbacks: Array<(stage: AuthStage) => void> = [];
  private closedCallbacks: Array<() => void> = [];
  private currentStage: AuthStage = AuthStage.Init;
  private currentAuthType: string = '';
  private authenticationPhoneNumber: string = '';
  private authenticationCodeLength: number = 5;
  private authenticationCodeHasFixedLength: boolean = true;
  private authenticationCodeType: string = '';
  // codeInfo.timeout：还要等多少秒才允许重发。0 表示没有等待限制。
  private authenticationCodeTimeout: number = 0;
  // authorizationStateWaitRegistration 携带的服务条款：注册流程要求展示并同意。
  private termsOfServiceText: string = '';
  private termsMinUserAge: number = 0;
  private authenticationCodeDestination: string = '';
  private authenticationCodeFirstLetter: string = '';
  private authenticationCodePattern: string = '';
  private nextAuthenticationCodeType: string = '';
  private codeInfoSeq: number = 0;
  private passwordHint: string = '';
  private hasRecoveryEmail: boolean = false;
  private recoveryEmailPattern: string = '';
  // 仅在内存中记住当前登录尝试是否已成功发送恢复码，绝不落盘明文。
  private recoveryCodeSentAttemptSeq: number = -1;
  private qrLoginLink: string = '';
  private qrLinkCallbacks: Array<(link: string) => void> = [];
  // 用户在扫码页选择「改用手机号登录」后置位。TDLib 仍会周期性推送新的
  // WaitOtherDeviceConfirmation（token 刷新），若不记住这个选择，用户会被反复
  // 拽回扫码页。setAuthenticationPhoneNumber 在该状态下依然可用，所以本地
  // 直接把阶段回退到 WaitPhone 即可，无需先取消服务端的扫码会话。
  private phoneLoginPreferred: boolean = false;
  // 用户在验证码页确认「更换手机号」后置位。TDLib 允许在 WaitCode 态直接
  // 再次调用 setAuthenticationPhoneNumber，无需清库模拟返回；同时递增
  // authAttemptSeq 隔离旧验证码页的迟到回调。
  private phoneEditFromCode: boolean = false;
  // 换号重新提交手机号在途期间，记录目标纯数字号码以拦截迟到的旧号码 WaitCode。
  private pendingSubmittedPhoneDigits: string = '';
  private authAttemptSeq: number = 0;
  // 本次进程里用户是否主动点过「扫码登录」。TDLib 会把扫码等待态持久化，
  // 冷启动原样恢复——但登录的默认入口应该是手机号页，扫码只在用户本次主动
  // 选择时展示。没有这个标记，上次点过一次扫码，之后每次冷启动都直接落在
  // 扫码页（用户点名不对）。
  private sessionQrRequested: boolean = false;
  private offAuthorizationState: (() => void) | null = null;
  // 交给 setTdlibParameters 的机型/系统/应用版本（issue #147）。单测不传就用兜底。
  private readonly deviceParams: TdDeviceParams;

  constructor(client: TdClient, databaseDirectory: string, filesDirectory: string,
    deviceParams: TdDeviceParams = FALLBACK_TD_DEVICE_PARAMS) {
    this.client = client;
    this.databaseDirectory = databaseDirectory;
    this.filesDirectory = filesDirectory;
    this.deviceParams = deviceParams;
    this.offAuthorizationState =
      client.onUpdate('updateAuthorizationState', (u: TdObject) => this.onAuthState(u));
  }

  // Registers a listener and immediately replays the current stage, so a
  // subscriber that mounts after the auth state has already arrived is not
  // left waiting for the next transition.
  onStageChange(cb: (stage: AuthStage) => void): () => void {
    this.callbacks = [...this.callbacks, cb];
    cb(this.currentStage);
    return (): void => {
      this.callbacks = this.callbacks.filter(
        (current: (stage: AuthStage) => void): boolean => current !== cb
      );
    };
  }

  // 注册二维码链接监听并立即回放当前链接：扫码页可能在链接到达之后才挂载，
  // 没有回放就会一直空白等待下一次 token 刷新。
  onQrLinkChange(cb: (link: string) => void): () => void {
    this.qrLinkCallbacks = [...this.qrLinkCallbacks, cb];
    cb(this.qrLoginLink);
    return (): void => {
      this.qrLinkCallbacks = this.qrLinkCallbacks.filter(
        (current: (link: string) => void): boolean => current !== cb
      );
    };
  }

  getQrLoginLink(): string {
    return this.qrLoginLink;
  }

  // 鉴权请求的统一发送口，带 "unexpected" 重试。
  //
  // TDLib 对鉴权类请求有一条硬约束：**同一时刻只接受一个在途请求**，而且当前
  // 授权态必须正好是该请求期待的那个。不满足时它不排队、不等待，直接回
  // "Call to <method> unexpected"。这不是调用方写错了，是纯粹的时机问题——
  // 等一拍重发即可。两个已知的撞车窗口：
  //
  //   · 冷启动进扫码页：TDLib 还在 WaitTdlibParameters → WaitPhoneNumber 之间
  //     过渡，此时发 requestQrCodeAuthentication 必被拒（手机模拟器上稳定复现：
  //     冷启动、确认已连上 DC、只点一次扫码入口，照样弹回手机号页）。
  //   · 扫码态切回手机号：扫码 token 每 30 秒刷新一次，慢链路（代理）下刷新
  //     请求经常正好在途，撞上就拒 setAuthenticationPhoneNumber。
  //
  // 两处是同一个根因，所以共用这一个重试口——别再单独给某一处补重试了。
  private async sendAuthRequest(request: TdRequest): Promise<void> {
    let lastError: Error | null = null;
    for (let attempt = 0; attempt < AUTH_RETRY_ATTEMPTS; attempt++) {
      try {
        await this.client.send(request);
        return;
      } catch (e) {
        lastError = e as Error;
        // 真错误（号码格式非法、被封禁等）不该重试——重试三次只是把用户多晾
        // 4.5 秒，错误依旧。只有 "unexpected" 这一类时机冲突值得重来。
        if (`${lastError.message}`.indexOf('unexpected') < 0) {
          throw lastError;
        }
        await new Promise<void>((resolve: (v: void) => void): void => {
          setTimeout((): void => resolve(), AUTH_RETRY_DELAY_MS);
        });
      }
    }
    throw lastError ?? new Error(`${request['@type']} failed`);
  }

  // 请求扫码登录：TDLib 随后进入 WaitOtherDeviceConfirmation 并给出 tg://login 链接。
  // other_user_ids 仅用于「同一设备上的已登录账号免确认」，本机是新会话故传空。
  async requestQrLogin(): Promise<void> {
    this.authAttemptSeq += 1;
    this.sessionQrRequested = true;
    this.phoneLoginPreferred = false;
    this.phoneEditFromCode = false;
    const request: TdRequest = { '@type': 'requestQrCodeAuthentication' };
    request['other_user_ids'] = [];
    await this.sendAuthRequest(request);
  }

  // 从扫码页退回手机号登录。不向 TDLib 发请求，避免打断仍然有效的授权会话；
  // 用户输入手机号后 setAuthenticationPhoneNumber 会自然覆盖扫码状态。
  switchToPhoneLogin(): void {
    if (this.currentStage !== AuthStage.WaitQrCode) {
      return;
    }
    this.authAttemptSeq += 1;
    this.phoneLoginPreferred = true;
    this.setQrLoginLink('');
    this.emitStage(AuthStage.WaitPhone);
  }

  // 从验证码页确认「更换手机号」退回手机号输入页。
  // 不清库：TDLib 原生允许在 WaitCode 状态下重新调用 setAuthenticationPhoneNumber，
  // 只需本地切回 WaitPhone 并推进 authAttemptSeq 隔离旧请求回调。
  returnToPhoneFromCode(): void {
    if (this.currentStage !== AuthStage.WaitCode) {
      return;
    }
    this.authAttemptSeq += 1;
    this.phoneEditFromCode = true;
    this.emitStage(AuthStage.WaitPhone);
  }

  getStage(): AuthStage {
    return this.currentStage;
  }

  getAuthAttemptSeq(): number {
    return this.authAttemptSeq;
  }

  getCodeInfoSeq(): number {
    return this.codeInfoSeq;
  }

  hasFixedCodeLength(): boolean {
    return this.authenticationCodeHasFixedLength;
  }

  getCodePattern(): string {
    return this.authenticationCodePattern;
  }

  hasRequestedPasswordRecovery(): boolean {
    return this.currentAuthType === 'authorizationStateWaitPassword' &&
      this.recoveryCodeSentAttemptSeq === this.authAttemptSeq;
  }

  getUnsupportedAuthStageKind(): UnsupportedAuthStageKind {
    switch (this.currentAuthType) {
      case 'authorizationStateWaitEmailAddress':
        return 'wait_email_address';
      case 'authorizationStateWaitEmailCode':
        return 'wait_email_code';
      case 'authorizationStateWaitPremiumPurchase':
        return 'wait_premium_purchase';
      default:
        return 'none';
    }
  }

  async submitPhone(phone: string): Promise<void> {
    const wasEditingFromCode: boolean = this.phoneEditFromCode;
    const prevDigits: string = this.authenticationPhoneNumber.replace(/[^0-9]/g, '');
    const nextDigits: string = phone.replace(/[^0-9]/g, '');
    this.authAttemptSeq += 1;
    // 换号重提且号码不同时，在请求在途期间拦截迟到的旧号码 WaitCode。
    if (wasEditingFromCode && nextDigits !== '' && nextDigits !== prevDigits) {
      this.pendingSubmittedPhoneDigits = nextDigits;
    } else {
      this.pendingSubmittedPhoneDigits = '';
      this.phoneEditFromCode = false;
    }
    const request: TdRequest = { '@type': 'setAuthenticationPhoneNumber' };
    request['phone_number'] = phone;
    // 时机冲突与重试规则见 sendAuthRequest 的注释——扫码 token 刷新在途时
    // 这次提交会被拒，等一拍重发即可。
    try {
      await this.sendAuthRequest(request);
      this.phoneEditFromCode = false;
      this.pendingSubmittedPhoneDigits = '';
    } catch (caught) {
      this.phoneEditFromCode = wasEditingFromCode;
      this.pendingSubmittedPhoneDigits = '';
      throw caught as Error;
    }
  }

  async submitCode(code: string): Promise<void> {
    const request: TdRequest = { '@type': 'checkAuthenticationCode' };
    request['code'] = code;
    await this.client.send(request);
  }

  async submitPassword(pw: string): Promise<void> {
    const request: TdRequest = { '@type': 'checkAuthenticationPassword' };
    request['password'] = pw;
    await this.client.send(request);
  }

  // 登录前两步验证密码恢复（仅在 authorizationStateWaitPassword 且已绑定恢复邮箱时可用）。
  async requestPasswordRecovery(): Promise<string> {
    const expectedSeq: number = this.authAttemptSeq;
    const request: TdRequest = { '@type': 'requestAuthenticationPasswordRecovery' };
    const response: TdObject = await this.client.send(request);
    const pattern: string = (response['email_address_pattern'] as string | undefined) ?? '';
    if (pattern !== '') {
      this.recoveryEmailPattern = pattern;
    }
    if (this.authAttemptSeq === expectedSeq &&
      this.currentAuthType === 'authorizationStateWaitPassword') {
      this.recoveryCodeSentAttemptSeq = expectedSeq;
    }
    return this.recoveryEmailPattern;
  }

  async checkPasswordRecoveryCode(recoveryCode: string): Promise<void> {
    const request: TdRequest = { '@type': 'checkAuthenticationPasswordRecoveryCode' };
    request['recovery_code'] = recoveryCode;
    await this.client.send(request);
  }

  async recoverPassword(
    recoveryCode: string, newPassword: string = '', newHint: string = ''
  ): Promise<void> {
    const request: TdRequest = { '@type': 'recoverAuthenticationPassword' };
    request['recovery_code'] = recoveryCode;
    request['new_password'] = newPassword;
    request['new_hint'] = newHint;
    await this.client.send(request);
  }

  async logOut(): Promise<void> {
    const request: TdRequest = { '@type': 'logOut' };
    await this.client.send(request);
    if (this.currentAuthType === 'authorizationStateClosed') {
      return;
    }
    await new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      let finished: boolean = false;
      let timer: number = -1;
      const complete = (): void => {
        if (finished) { return; }
        finished = true;
        if (timer !== -1) { clearTimeout(timer); }
        this.closedCallbacks = this.closedCallbacks.filter(
          (callback: () => void): boolean => callback !== complete
        );
        resolve();
      };
      this.closedCallbacks = [...this.closedCallbacks, complete];
      timer = setTimeout((): void => {
        if (finished) { return; }
        finished = true;
        this.closedCallbacks = this.closedCallbacks.filter(
          (callback: () => void): boolean => callback !== complete
        );
        reject(new Error(str('auth_logout_timeout')));
      }, 15000);
    });
  }

  async resendCode(): Promise<void> {
    const request: TdRequest = { '@type': 'resendAuthenticationCode' };
    await this.client.send(request);
  }

  getPhoneNumber(): string {
    return this.authenticationPhoneNumber;
  }

  getCodeLength(): number {
    return this.authenticationCodeLength;
  }

  getCodeType(): string {
    return this.authenticationCodeType;
  }

  getCodeDestination(): string {
    return this.authenticationCodeDestination;
  }

  getCodeFirstLetter(): string {
    return this.authenticationCodeFirstLetter;
  }

  getNextCodeType(): string {
    return this.nextAuthenticationCodeType;
  }

  getPasswordHint(): string {
    return this.passwordHint;
  }

  hasPasswordRecoveryEmail(): boolean {
    return this.hasRecoveryEmail;
  }

  getRecoveryEmailPattern(): string {
    return this.recoveryEmailPattern;
  }

  getTermsOfServiceText(): string {
    return this.termsOfServiceText;
  }

  getTermsMinUserAge(): number {
    return this.termsMinUserAge;
  }

  // 号码尚未注册时 TDLib 会停在 authorizationStateWaitRegistration，必须
  // 提交姓名才能继续。first_name 必填，last_name 可空。
  async registerUser(firstName: string, lastName: string): Promise<void> {
    const request: TdRequest = { '@type': 'registerUser' };
    request['first_name'] = firstName;
    request['last_name'] = lastName;
    request['disable_notification'] = false;
    await this.client.send(request);
  }

  getCodeTimeout(): number {
    return this.authenticationCodeTimeout;
  }

  // next_type 为空表示这次登录**没有**下一种可用通道，重发一定会被服务端
  // 拒为 "Code can't be resent"。按钮该直接禁用，而不是让用户点出个报错。
  canResendCode(): boolean {
    return this.nextAuthenticationCodeType !== '';
  }

  // 当前的 TDLib 授权态原文。判定要不要重置授权流时要看它——见
  // util/authError.ets 的 needsAuthorizationReset。
  getCurrentAuthType(): string {
    return this.currentAuthType;
  }

  // **销毁本地授权数据**并等 TDLib 关闭。
  //
  // 与 closeDatabase 的区别是关键的：`close` 只关库，**binlog 原样留着**，重开之后
  // 授权态照旧恢复；`destroy` 才会把本地数据删掉，重开时 TDLib 从零开始，授权态
  // 回到 WaitPhoneNumber。扫码态卡死只有这一条出路（见 needsAuthorizationReset 的
  // 注释）。
  //
  // **只在未登录时调用。** 卡在扫码授权态意味着这个账号槽根本没登录成功过，
  // binlog 里只有待定的授权态和 TDLib 参数，没有消息、没有账号——删掉不丢任何东西。
  // 已登录的槽走 logOut，不要走这里。
  //
  // 超时兜底与 closeDatabase 同款：TDLib 不回 closed 时也要让调用方往下走，
  // 否则用户卡在一个转圈的登录页上，比重建失败更糟。
  destroyAuthorization(): Promise<void> {
    if (this.currentAuthType === 'authorizationStateClosed') {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void): void => {
      let finished: boolean = false;
      let timer: number = -1;
      const complete = (): void => {
        if (finished) { return; }
        finished = true;
        if (timer !== -1) { clearTimeout(timer); }
        this.closedCallbacks = this.closedCallbacks.filter(
          (callback: () => void): boolean => callback !== complete
        );
        resolve();
      };
      this.closedCallbacks = [...this.closedCallbacks, complete];
      timer = setTimeout((): void => {
        logW('AuthService.destroyAuthorization timed out; recreating TDLib client anyway');
        complete();
      }, DESTROY_TIMEOUT_MS);
      const request: TdRequest = { '@type': 'destroy' };
      this.client.send(request, DESTROY_TIMEOUT_MS).catch((caught: Error): void => {
        logE(`AuthService.destroyAuthorization failed: ${caught.message}`);
        complete();
      });
    });
  }

  closeDatabase(): Promise<void> {
    if (this.currentAuthType === 'authorizationStateClosed') {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void): void => {
      let finished: boolean = false;
      let timer: number = -1;
      const complete = (): void => {
        if (finished) { return; }
        finished = true;
        if (timer !== -1) { clearTimeout(timer); }
        this.closedCallbacks = this.closedCallbacks.filter(
          (callback: () => void): boolean => callback !== complete
        );
        resolve();
      };
      this.closedCallbacks = [...this.closedCallbacks, complete];
      timer = setTimeout((): void => {
        logW('AuthService.closeDatabase timed out; recreating TDLib client');
        complete();
      }, 5000);
      const request: TdRequest = { '@type': 'close' };
      this.client.send(request, 5000).catch((caught: Error): void => {
        logE(`AuthService.closeDatabase failed: ${caught.message}`);
        complete();
      });
    });
  }

  dispose(): void {
    if (this.offAuthorizationState !== null) {
      this.offAuthorizationState();
      this.offAuthorizationState = null;
    }
    this.callbacks = [];
    this.qrLinkCallbacks = [];
    const closed = this.closedCallbacks;
    this.closedCallbacks = [];
    for (const callback of closed) { callback(); }
  }

  private onAuthState(update: TdObject): void {
    const state = update['authorization_state'] as TdObject;
    const type = state['@type'] as string;
    this.currentAuthType = type;
    hilog.info(0x0000, 'TDLib', '[TDLib] auth state -> %{public}s', type);
    if (type === 'authorizationStateWaitTdlibParameters') {
      this.sendTdlibParameters();
      return;
    }
    if (type === QR_CONFIRMATION_STATE && !this.sessionQrRequested) {
      // 恢复出来的扫码态（不是本次会话里用户点的）：默认回手机号页。
      this.phoneLoginPreferred = true;
    }
    if (type === QR_CONFIRMATION_STATE && !this.phoneLoginPreferred) {
      // token 会被服务端周期性刷新，每次刷新都是一条新的同类型更新。
      this.setQrLoginLink((state['link'] as string | undefined) ?? '');
    } else if (this.qrLoginLink !== '') {
      this.setQrLoginLink('');
    }
    if (type !== 'authorizationStateWaitPassword') {
      this.recoveryCodeSentAttemptSeq = -1;
    }
    if (type === 'authorizationStateWaitPhoneNumber') {
      // 服务端确实回到了手机号阶段，此前的「改用手机号」偏好已无意义。
      this.phoneLoginPreferred = false;
      this.phoneEditFromCode = false;
      this.pendingSubmittedPhoneDigits = '';
    }
    if (type === 'authorizationStateWaitCode') {
      const codeInfo = state['code_info'] as TdObject | undefined;
      const incomingPhone: string =
        (codeInfo?.['phone_number'] as string | undefined) ?? '';
      const incomingDigits: string = incomingPhone.replace(/[^0-9]/g, '');
      // 换号重提新号码在途期间，若旧号码的 WaitCode 迟到，直接忽略，避免把界面切回旧号。
      if (this.pendingSubmittedPhoneDigits !== '' &&
        incomingDigits !== '' &&
        incomingDigits !== this.pendingSubmittedPhoneDigits) {
        hilog.info(
          0x0000,
          'TDLib',
          '[TDLib] ignoring stale WaitCode for previous phone while submitting new phone'
        );
        return;
      }
      if (this.pendingSubmittedPhoneDigits !== '' &&
        (incomingDigits === '' || incomingDigits === this.pendingSubmittedPhoneDigits)) {
        this.phoneEditFromCode = false;
        this.pendingSubmittedPhoneDigits = '';
      }
      this.authenticationPhoneNumber = incomingPhone;
      const codeType = codeInfo?.['type'] as TdObject | undefined;
      this.authenticationCodeType =
        (codeType?.['@type'] as string | undefined) ?? '';
      this.authenticationCodePattern =
        (codeType?.['pattern'] as string | undefined) ?? '';
      this.authenticationCodeDestination =
        (codeType?.['email_address_pattern'] as string | undefined) ??
        (codeType?.['phone_number_prefix'] as string | undefined) ??
        (codeType?.['url'] as string | undefined) ??
        this.authenticationCodePattern;
      this.authenticationCodeFirstLetter =
        (codeType?.['first_letter'] as string | undefined) ??
        (codeType?.['first_word'] as string | undefined) ?? '';
      const nextCodeType = codeInfo?.['next_type'] as TdObject | undefined;
      this.nextAuthenticationCodeType =
        (nextCodeType?.['@type'] as string | undefined) ?? '';
      this.authenticationCodeTimeout =
        Math.max(0, (codeInfo?.['timeout'] as number | undefined) ?? 0);
      const rawLength = codeType?.['length'] as number | undefined;
      this.authenticationCodeHasFixedLength =
        typeof rawLength === 'number' && rawLength > 0;
      const length: number = this.authenticationCodeHasFixedLength ? (rawLength as number) : 5;
      this.authenticationCodeLength = Math.max(4, Math.min(8, length));
      this.codeInfoSeq += 1;
      hilog.info(
        0x0000,
        'TDLib',
        '[TDLib] authentication code delivery -> %{public}s, next -> %{public}s, timeout -> %{public}d',
        this.authenticationCodeType,
        this.nextAuthenticationCodeType,
        this.authenticationCodeTimeout
      );
    }
    if (type === 'authorizationStateWaitPassword') {
      this.phoneEditFromCode = false;
      this.pendingSubmittedPhoneDigits = '';
      this.passwordHint = (state['password_hint'] as string | undefined) ?? '';
      this.hasRecoveryEmail = (state['has_recovery_email_address'] as boolean | undefined) === true;
      this.recoveryEmailPattern =
        (state['recovery_email_address_pattern'] as string | undefined) ?? '';
    }
    if (type === 'authorizationStateWaitRegistration') {
      this.phoneEditFromCode = false;
      this.pendingSubmittedPhoneDigits = '';
      const terms = state['terms_of_service'] as TdObject | undefined;
      const formatted = terms !== undefined
        ? (terms['text'] as TdObject | undefined) : undefined;
      this.termsOfServiceText = (formatted?.['text'] as string | undefined) ?? '';
      this.termsMinUserAge = Math.max(0,
        (terms?.['min_user_age'] as number | undefined) ?? 0);
      hilog.info(
        0x0000,
        'TDLib',
        '[TDLib] registration required, terms length -> %{public}d, min age -> %{public}d',
        this.termsOfServiceText.length,
        this.termsMinUserAge
      );
    }
    if (type === 'authorizationStateReady' || type === 'authorizationStateClosed' ||
      type === 'authorizationStateLoggingOut') {
      this.phoneEditFromCode = false;
      this.pendingSubmittedPhoneDigits = '';
    }
    const mapped = STATE_TO_STAGE.get(type);
    if (mapped !== undefined) {
      let stage: AuthStage = mapped;
      if (mapped === AuthStage.WaitQrCode && this.phoneLoginPreferred) {
        stage = AuthStage.WaitPhone;
      } else if (mapped === AuthStage.WaitCode && this.phoneEditFromCode) {
        stage = AuthStage.WaitPhone;
      }
      this.emitStage(stage);
    } else if (type === 'authorizationStateWaitEmailAddress' ||
      type === 'authorizationStateWaitEmailCode' ||
      type === 'authorizationStateWaitPremiumPurchase') {
      // 基线尚未单独立项的独立授权阶段：通知手机号页展示明确受阻说明，避免静默停滞。
      this.emitStage(AuthStage.WaitPhone);
    }
    if (type === 'authorizationStateClosed') {
      const closed = this.closedCallbacks;
      this.closedCallbacks = [];
      for (const callback of closed) { callback(); }
    }
  }

  private emitStage(stage: AuthStage): void {
    this.currentStage = stage;
    for (const cb of this.callbacks) {
      cb(stage);
    }
  }

  private setQrLoginLink(link: string): void {
    if (this.qrLoginLink === link) {
      return;
    }
    this.qrLoginLink = link;
    for (const cb of this.qrLinkCallbacks) {
      cb(link);
    }
  }

  private sendTdlibParameters(): void {
    const request: TdRequest = { '@type': 'setTdlibParameters' };
    request['use_test_dc'] = USE_TEST_DC;
    request['database_directory'] = this.databaseDirectory;
    request['files_directory'] = this.filesDirectory;
    request['use_message_database'] = true;
    // **必须为 true**：资料页有「开始秘密聊天」入口，而 TDLib 的
    // createNewSecretChat 那条路一个闸都没有（Requests.cpp →
    // UserManager::create_new_secret_chat → SecretChatsManager::create_chat，
    // 是该文件里唯一不检查 use_secret_chats_ 的创建函数）。关着它去创建，
    // actor 会照建，一关闭就撞上 SecretChatsManager.cpp:455 的
    // CHECK(use_secret_chats_) 直接 abort——线上崩溃 2026-09-04 08:14 就是它。
    // 要改回 false，必须同时摘掉那个入口。
    request['use_secret_chats'] = true;
    request['api_id'] = clientRev;
    request['api_hash'] = clientSig;
    request['system_language_code'] = systemLanguageForTd();
    // 三项都显示在 Telegram 的「活跃会话」列表里。原来写死成 'HarmonyOS Device'
    // / '1.3.1'，发版忘了改就一直陈旧（issue #147）；现在由 Globals 从包信息和
    // deviceInfo 里读（util/tdDeviceParamsReader）。
    request['device_model'] = this.deviceParams.deviceModel;
    request['system_version'] = this.deviceParams.systemVersion;
    request['application_version'] = this.deviceParams.applicationVersion;
    this.client.send(request).catch((e: Error) => {
      logE(`setTdlibParameters failed: ${e.message}`);
    });
  }
}
