import { pushUrl, showDialog } from '../../util/uiContext';
import { showToast } from '../../util/toast';
import { pinnedVisibilityFor } from '../../services/PinnedVisibility';
import { KEY_HIDE_PINNED_DEFAULT, PinnedVisibility } from '../../util/pinnedVisibilityState';
import { setBoolean } from '../../store/AppSettings';
import { NowPlaying, subscribeNowPlaying, clearNowPlaying } from '../../util/nowPlayingChannel';
import { getVoicePlayback, VoiceState } from '../../services/VoicePlayback';
// 顶栏下挂那张浮卡（置顶消息条 + 直播/群通话条）的状态机。
// 从 ChatPage 整体搬出（B5 批）。
//
// 【为什么要搬】
// 这一簇的心跳是 livePulseTimer：直播条只要亮着，就每 780ms 翻一次
// livePulseExpanded。搬之前那是 ChatPage 的 @Local，于是每 780ms 都要重跑一遍
// 页面的 chatTitleBarBottom 闭包、再逐个比较 TopBanners 的 13 个 @Param——
// 一次呼吸动画，代价是整页的一轮依赖重算。搬进 @ObservedV2 之后，TopBanners
// 直接持有本控制器的引用、在自己的 build() 里读 @Trace，翻转只刷新读到它的那
// 几个节点，ChatPage 一个字都不读。
//
// 只把字段搬走、读点留在页面，收益就只有行数——所以 TopBanners 必须改成直读
// 本对象，这是 B5 唯一真正缩小重渲染半径的地方。
//
// 【为什么仍有几个字段收窄不了】
// pinnedPreview / liveGroupCallId / liveCallIsActive
// 这 3 个决定顶栏高度（chromeGeometryInput → headerChromeHeight/topBannerHeight），
// 几何链贯穿整页；shouldShow() 也是页面级 build 的判定。页面读它们时走
// this.topCard.xxx，依赖粒度仍是该字段本身，与搬之前一一对应。
// liveLoadState 是全簇唯一 build 链完全不读的显示态，但它仍是 @Trace：与同组
// 字段保持一致的语义，且多一个无人订阅的 @Trace 只是一次空通知。
//
// 【为什么是 per-ChatPage 实例，不是模块级单例】
// 平板分栏、导航栈多层时同时活着多个 ChatPage，每个都有自己的 chatId、自己的
// group call、自己的置顶轮转位置。做成单例会让两页互相改对方的横幅。页面用
// 字段初始化器 new 一个：首帧前就已存在、引用全生命周期稳定、类型非空。
//
// 【为什么 dispose() 里 seq 先自增、再清定时器】
// liveChatResolveSeq / liveGroupResolveSeq 是 getChat / getGroupCall 的在途响应
// 守卫：响应回来时先比 seq，对不上就整个丢掉。先 ++seq 再 clearTimeout /
// clearInterval，是为了让「已经发出、还没回来」的那一趟 TDLib 请求在 then/catch
// 里被判成过期，而不是回来往一个已经 dispose 的对象上写字段。反过来先清定时器
// 再 ++seq，中间那一小段窗口里回来的响应就会漏进来。这个顺序与搬之前
// aboutToDisappear 的 disposeTimersAndSeqGuards 一致。
//
// 【不在本类里声明 @Monitor】
// 官方规则：类中 @Monitor 的解注册依赖 GC，销毁时机不可靠。本簇的所有联动都用
// 显式方法调用表达。

import { router, promptAction } from '@kit.ArkUI';
import { getChatStore, getTdClient } from '../../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { MessageStore } from '../../store/MessageStore';
import { ChatEntry } from '../../store/ChatEntry';
import { KEY_POWER_PARTICLES, powerFeatureEnabled } from '../../store/AppSettings';
import { AlbumGroup, groupIndexOf } from '../../util/collapseAlbums';
import {
  PINNED_EMPTY, PINNED_IGNORE, PINNED_JUMP, PINNED_LATEST, PINNED_RETRY,
  pinnedTapAction
} from '../../util/pinnedJump';
import { groupCallGone, groupCallIsLive } from '../../util/liveCallState';
import { PinnedEntry } from '../../util/pinnedEntry';
import { TOP_CARD_ACTION_GUARD_MS } from '../../util/chatPageTuning';
import { plural, str } from '../../util/strings';
import { logE } from '../../util/log';
import { floatingLiveWindow } from './LiveFloatingWindow';

// 宿主（ChatPage）暴露给控制器的那一小片接口，全是箭头函数字段——取值器读页面
// 当下的真值，动作回调把副作用交回页面执行。仿 util/chatPageLifecycle.ets 的
// ChatPageHiddenHooks。
//
// 两条纪律：
// 1. 这里只放**取值器**，不放页面的 @Local 引用。控制器不缓存页面的值，每次要
//    用就现取——否则页面改了字段、控制器手里还是旧的。
// 2. 共享的滚动/跳转真源（curStartIdx、pendingJumpId、scroller）留在页面：控制器
//    只读地看 curStartIdx，要改就走显式动作回调。
export interface LiveTopCardHost {
  // 当前会话 id。0 表示路由还没落地。
  chatId: () => number;
  // >0 表示这是评论区/话题视图——决定置顶条的初始加载态（评论区没有置顶条，
  // 直接算 'ready'，不必先转一圈同步态）。
  threadRootId: () => number;
  // 会话标题，进直播页时作为初始标题带过去。
  title: () => string;
  // 当前 MessageStore；路由切换途中可能为 null。
  store: () => MessageStore | null;
  // 时间线当前的行分组（置顶条要拿视口顶部那一行的消息 id）。
  groups: () => AlbumGroup[];
  // 视口最上面那一行的行号，取不到时为 -1。
  curStartIdx: () => number;
  // 用户主动跳转前的清场：清浮动日期、stayAtUnread=false、jumpLayoutSeq++、
  // 取消高亮闪烁。留在页面，因为它碰的全是页面自己的跳转状态。
  prepareUserJump: () => void;
  // 回到最新消息。
  scrollToLatest: () => void;
  // 行号用于首次居中，消息 ID 用于相册成员高亮和后续校位。
  scrollToIndex: (index: number, messageId: number) => void;
  flashAtIndex: (index: number, messageId: number) => void;
  // 目标不在当前窗口内，要先去取。**所有权裁决（B5）**：pendingJumpId 是整个
  // 跳转系统的共享字段（landPendingJump / openStoreForRoute /
  // resetOrPreserveScrollSession 都读写它），留在页面。页面侧在这里做
  // pendingJumpId = messageId + store.loadAround(...)，取不到时复位
  // pendingJumpId、调本控制器的 finishPinnedJump()、refreshPinned() 并弹提示。
  jumpToPinned: (messageId: number) => void;
  // 可选：V8 入场确认半模态（未提供时退回 showDialog，保持既有单测兼容）。
  onRequestJoinConfirm?: (isRtmp: boolean, title: string, participantCount: number, onConfirm: () => void) => void;
}

@ObservedV2
export class LiveTopCardController {
  // ——— 显示态：TopBanners 直接读这些 @Trace ———

  @Trace pinnedVisibility: PinnedVisibility = new PinnedVisibility();
  // 顶栏箭头的当前会话临时覆写（仅内存、不写盘；重进会话或全局设置变更时让位给全局开关）。
  @Trace private pinnedSessionOverride: boolean | null = null;
  @Trace private pinnedOverrideRevision: number = 0;
  // pinnedPreview 字符串本身在滚动经过多条置顶消息时高频切换（1/13 → 2/13）；
  // 拆出布尔 @Trace hasPinnedPreview 专供 pinnedVisible() 订阅，避免 ChatPage.build()
  // 因置顶文案变化而整页重跑。
  @Trace private pinnedPreviewValue: string = '';
  @Trace private hasPinnedPreview: boolean = false;
  get pinnedPreview(): string { return this.pinnedPreviewValue; }
  set pinnedPreview(value: string) {
    if (this.pinnedPreviewValue !== value) {
      this.pinnedPreviewValue = value;
    }
    const has: boolean = value !== '';
    if (this.hasPinnedPreview !== has) {
      this.hasPinnedPreview = has;
    }
  }
  @Trace pinnedCount: number = 0;
  @Trace pinnedHasUnread: boolean = false;
  @Trace pinnedLoadState: string = 'loading'; // loading | ready | error
  @Trace pinnedJumpBusy: boolean = false;
  @Trace pinnedReturnsToLatest: boolean = false;
  // B5 更正：搬进来之前这条注释写的是「@Local: the segment indicator renders
  // from this — a plain field wouldn't trigger a re-render when
  // scrolling/tapping moves the shown pinned index.」。装饰器换成 @Trace，理由
  // 不变：分段指示器就是从它渲染的，普通字段在滚动/点击换页时不会触发重绘。
  // （搬之前它孤零零声明在页面的另一处、与其余 pinned 字段隔了 170 行，这里
  // 归位到同一块。）
  @Trace pinnedCycle: number = 0;
  @Trace private musicTrackValue: NowPlaying | null = null;
  @Trace private musicStatusValue: string = 'idle';
  @Trace private musicVisibleFlag: boolean = false;
  get musicTrack(): NowPlaying | null { return this.musicTrackValue; }
  set musicTrack(value: NowPlaying | null) {
    if (this.musicTrackValue !== value) {
      this.musicTrackValue = value;
    }
    this.syncMusicVisible();
  }
  get musicStatus(): string { return this.musicStatusValue; }
  set musicStatus(value: string) {
    if (this.musicStatusValue !== value) {
      this.musicStatusValue = value;
    }
    this.syncMusicVisible();
  }
  private syncMusicVisible(): void {
    const status: string = this.musicStatusValue;
    const visible: boolean = this.musicTrackValue !== null &&
      (status === 'playing' || status === 'loading' || status === 'paused');
    if (this.musicVisibleFlag !== visible) {
      this.musicVisibleFlag = visible;
    }
  }
  @Trace musicPositionMs: number = 0;
  @Trace musicDurationMs: number = 0;
  // 音乐条 / 置顶条两张卡当前停在哪一张：'music' | 'pinned'。两条同时可见时由
  // TopBanners 里的 Swiper 读写，其余时候不参与布局（只决定重开后停在哪一页）。
  @Trace musicPage: string = 'music';
  // 正在直播入口条:chat.video_chat.group_call_id > 0 时显示("正在直播").
  @Trace liveGroupCallId: number = 0;
  @Trace liveCallIsActive: boolean = false;
  @Trace liveCallIsRtmp: boolean = false;
  @Trace liveParticipantCount: number = 0;
  @Trace livePulseExpanded: boolean = false;
  @Trace liveLoadState: string = 'loading'; // loading | ready | error
  @Trace liveDialogOpening: boolean = false;
  @Trace liveNavigationBusy: boolean = false;

  // ——— 内部机件：一律**不加 @Trace** ———
  // 定时器句柄、在途标志、序号守卫都不驱动任何 UI，加了 @Trace 只会在每次
  // setInterval/清标志时白发一轮通知。这与 FloatingDateState 里 hideTimer /
  // armedAt 用普通字段是同一条惯例。

  private livePulseTimer: number = -1;
  private liveStateRefreshTimer: number = -1;
  private liveChatRefreshInFlight: boolean = false;
  private liveGroupRefreshInFlight: boolean = false;
  private liveChatResolveSeq: number = 0;
  private liveGroupResolveSeq: number = 0;
  private liveGroupRequestId: number = 0;
  private idleLiveProbeTicks: number = 0;
  private serverProbeInFlight: boolean = false;
  private topCardActionTimer: number = -1;
  private pinnedEntries: PinnedEntry[] = [];
  // null 随手动阅读位置选择；0 表示刚回到最新；正数是上次成功定位的置顶。
  private lastPinnedJumpId: number | null = null;
  private pendingPinnedJumpId: number = 0;
  private unsubMusicTrack: (() => void) | null = null;
  private unsubMusicVoice: (() => void) | null = null;
  // 上一次回调里"音乐条该亮着"的判定。只用来取边沿（见 applyMusicVoiceState），
  // 不驱动 UI，所以不进 @Trace。
  private musicWasLive: boolean = false;

  // 未 bind 时的空宿主：字段类型非空，且控制器在 aboutToAppear 之前就已经被
  // 构造出来（页面的字段初始化器 new）。取值器返回的都是「什么都还没有」的值，
  // 与页面同名字段的初值一致。
  private host: LiveTopCardHost = {
    chatId: (): number => 0,
    threadRootId: (): number => 0,
    title: (): string => '',
    store: (): MessageStore | null => null,
    groups: (): AlbumGroup[] => [],
    curStartIdx: (): number => -1,
    prepareUserJump: (): void => {},
    scrollToLatest: (): void => {},
    scrollToIndex: (_index: number): void => {},
    flashAtIndex: (_index: number): void => {},
    jumpToPinned: (_messageId: number): void => {}
  };

  // ChatPage.aboutToAppear 里调一次。
  bind(host: LiveTopCardHost): void {
    this.host = host;
  }

  // ——— 生命周期 ———

  // 两个 setInterval 的注册点。搬之前它们在 applyRouteParams 阶段 A 的
  // subscribeLiveCallUpdatesAndTimers() 末尾，紧跟在 'videoChat' / 'groupCall'
  // 两个 TDLib 订阅之后；页面在原位置调 open()，注册时机不变。
  // 两个订阅本身留在页面：它们要 set 进页面的 subscriptions 表，由
  // disposeSubscriptionsInOrder 按既定顺序摘除。
  //
  // 与 applyRouteParams 一样，本方法依赖 beginRouteApply() 的一次性守卫——每个
  // ChatPage 实例只会走到这里一次。句柄不做重入保护是搬之前的原样。
  open(): void {
    this.unsubMusicTrack = subscribeNowPlaying((state: NowPlaying | null): void => {
      this.musicTrack = state;
      if (state !== null && this.musicPage !== 'pinned') { this.musicPage = 'music'; }
    });
    this.unsubMusicVoice = getVoicePlayback().subscribe((state: VoiceState): void => {
      this.applyMusicVoiceState(state.mode, state.status, state.positionMs, state.durationMs);
    });
    this.livePulseTimer = setInterval((): void => {
      if (!this.liveCallIsActive || !powerFeatureEnabled(KEY_POWER_PARTICLES)) {
        if (this.livePulseExpanded) {
          this.livePulseExpanded = false;
        }
        return;
      }
      this.livePulseExpanded = !this.livePulseExpanded;
    }, 780);
    // Updates remain the fast path. Polling is a small safety net for devices
    // that resume this cached page after an update was delivered while its
    // subscriptions were inactive.
    this.liveStateRefreshTimer = setInterval((): void => {
      if (AppStorage.get<boolean>('appIsForeground') === false) {
        return;
      }
      if (this.liveGroupCallId > 0 || this.liveLoadState !== 'ready') {
        this.idleLiveProbeTicks = 0;
        this.refreshVideoChat();
        return;
      }
      // Even when a group/channel was not live on entry, gently probe server full info
      // every ~14s so a newly started live stream surfaces without leaving the chat.
      this.idleLiveProbeTicks++;
      if (this.idleLiveProbeTicks >= 7) {
        this.idleLiveProbeTicks = 0;
        this.probeServerVideoChat();
      }
    }, 2000);
  }

  // 音乐播放态的唯一入口（VoicePlayback 的订阅回调只做一次转调，好让这段判定
  // 能被单测直接钉住）。
  //
  // 【用户报的「置顶条和音乐条左右切换不好使」有一半在这里】VoicePlayback 播放
  // 期间每次 timeUpdate 都推一次状态，几百毫秒一次。原来那行是无条件的
  // `musicPage = 'music'`：用户刚把卡片划到置顶页，下一次进度回调就把它翻了回来。
  // 不是手势没识别，是切过去又被自己弹回去。现在两条防线：
  //   1. 'pinned' 时不写。那是用户自己的选择，自动翻页不覆盖它。
  //   2. 只在"从没在播变成在播"这一瞬才写（wasLive 取边沿）。播放期间的每一条
  //      进度回调连 musicPage 都不碰——即使写的是同一个值，@Trace 也要走一遍
  //      通知路径，而这条回调是全页频率最高的。
  // wasLive 是普通字段：它只参与判定，不驱动任何节点。
  //
  // 另一半（手势本身的阈值与跟手反馈）在 TopBanners 里，由 Swiper 接管。
  applyMusicVoiceState(mode: string, status: string, positionMs: number, durationMs: number): void {
    const live: boolean = mode === 'music' && (status === 'playing' || status === 'loading');
    this.musicStatus = mode === 'music' ? status : 'idle';
    this.musicPositionMs = mode === 'music' ? positionMs : 0;
    this.musicDurationMs = mode === 'music' ? durationMs : 0;
    if (live && !this.musicWasLive && this.musicPage !== 'pinned') {
      this.musicPage = 'music';
    }
    this.musicWasLive = live;
  }

  // 页面从后台/被遮挡回到前台。搬之前这是 handleShown 交给
  // coordinateChatPageShown 的 clearLiveNavigationBusy 钩子（在 util 里它是倒数
  // 第二步，之后才是 chatId>0 时的 refreshVideoChat；那个 chatId 判定留在 util，
  // 不属于本簇）。
  // 路由忙标志必须在这里清：进直播页再返回时，busy 是在离开前置上的，回来时那
  // 次导航早已结束，不清就会把横幅永久钉成「不可点」。
  // 注意：handleHidden / handleWillHide 一个字都不碰本簇，所以这里没有对应的
  // onPageHidden()。
  onPageShown(): void {
    this.liveDialogOpening = false;
    this.liveNavigationBusy = false;
    this.idleLiveProbeTicks = 0;
    this.probeServerVideoChat();
  }

  // ChatPage.aboutToDisappear 调用，放在原来清 live*/topCard* 字段的位置
  // （disposeTimersAndSeqGuards）。
  //
  // 顺序照搬 aboutToDisappear：两个 seq++ 在最前（作废在途的 getChat /
  // getGroupCall），再清在途标志与忙标志，最后才清定时器句柄。
  // 唯一的合并：两个 setInterval 搬之前是在 teardown 最后一步 closeStores 里清
  // 的，现在提前到这里一并清。中间隔着的 stopVoicePlaybackKeepingMusic 与
  // disposeSubscriptionsInOrder 都不 await，定时器插不进去，时序等价。
  dispose(): void {
    this.liveChatResolveSeq++;
    this.liveGroupResolveSeq++;
    this.liveChatRefreshInFlight = false;
    this.liveGroupRefreshInFlight = false;
    this.liveGroupRequestId = 0;
    this.idleLiveProbeTicks = 0;
    this.serverProbeInFlight = false;
    this.liveDialogOpening = false;
    this.liveNavigationBusy = false;
    this.pinnedSessionOverride = null;
    this.clearPinnedCycle();
    if (this.livePulseTimer !== -1) { clearInterval(this.livePulseTimer); this.livePulseTimer = -1; }
    if (this.liveStateRefreshTimer !== -1) {
      clearInterval(this.liveStateRefreshTimer);
      this.liveStateRefreshTimer = -1;
    }
    if (this.unsubMusicTrack !== null) { this.unsubMusicTrack(); this.unsubMusicTrack = null; }
    if (this.unsubMusicVoice !== null) { this.unsubMusicVoice(); this.unsubMusicVoice = null; }
    this.musicTrack = null;
    this.musicStatus = 'idle';
  }

  // ——— 卡片整体 ———

  resetTopCardState(): void {
    this.pinnedVisibility = pinnedVisibilityFor(this.host.chatId());
    this.pinnedSessionOverride = null;
    this.liveChatResolveSeq++;
    this.liveGroupResolveSeq++;
    this.clearPinnedCycle();
    this.pinnedLoadState = this.host.threadRootId() > 0 ? 'ready' : 'loading';
    this.liveGroupCallId = 0;
    this.liveCallIsActive = false;
    this.liveCallIsRtmp = false;
    this.liveParticipantCount = 0;
    this.livePulseExpanded = false;
    this.liveLoadState = 'loading';
    this.liveDialogOpening = false;
    this.liveNavigationBusy = false;
    this.liveChatRefreshInFlight = false;
    this.liveGroupRefreshInFlight = false;
    this.liveGroupRequestId = 0;
    this.idleLiveProbeTicks = 0;
    this.serverProbeInFlight = false;
    // 不再挂「正在同步会话动态」占位卡（2026-09-17，issue #173）：原来 180ms 内置顶/直播
    // 没查回来就先挂一张，请求走默认 15 秒超时、直播还是 getChat→getGroupCall 串着发，
    // 网络慢时能挂十几秒到半分钟，不能点不能关、文案用户看不懂；没有置顶的群（大多数）
    // 顶部还白白跳两下。置顶/直播是可选内容，到了再由各自的条淡入。
  }

  // 设置页开关与聊天菜单「显示/隐藏置顶」写的是全局持久化键 KEY_HIDE_PINNED_DEFAULT；
  // 顶栏箭头走 togglePinnedSessionVisibility()，仅作用于当前会话、不改写全局默认隐藏。
  isPinnedHidden(): boolean {
    const globalHidden: boolean = this.pinnedVisibility.hidden;
    if (this.pinnedSessionOverride !== null && this.pinnedOverrideRevision === this.pinnedVisibility.revision) {
      return this.pinnedSessionOverride;
    }
    return globalHidden;
  }

  togglePinnedSessionVisibility(): void {
    const globalHidden: boolean = this.pinnedVisibility.hidden;
    const nextHidden: boolean = !this.isPinnedHidden();
    if (nextHidden === globalHidden) {
      this.pinnedSessionOverride = null;
    } else {
      this.pinnedSessionOverride = nextHidden;
      this.pinnedOverrideRevision = this.pinnedVisibility.revision;
    }
  }

  togglePinnedVisibility(): void {
    const nextHidden: boolean = !this.isPinnedHidden();
    this.pinnedSessionOverride = null;
    try {
      setBoolean(KEY_HIDE_PINNED_DEFAULT, nextHidden);
    } catch (_) {
      logE('PinnedVisibility write failed');
    }
  }

  pinnedVisible(): boolean {
    return !this.isPinnedHidden() && this.hasPinnedPreview;
  }

  shouldShow(): boolean {
    // Pinned/live information is optional chrome. If its background probe
    // fails while TDLib is reconnecting and there is no confirmed content,
    // don't turn that transient transport problem into a persistent banner.
    return this.musicVisible() || this.pinnedVisible() ||
      (this.liveGroupCallId > 0 && this.liveCallIsActive);
  }

  // 'paused' 也算可见。暂停是用户自己按的，控制条得留在原地等着他按继续——
  // 一暂停就收掉的话，会话里就再没有能把这首接着放下去的入口了（底栏那条迷你
  // 播放条只在会话列表那一页上）。
  // 'completed' 不算：那是这一条放完了，会话页不该留一张常驻的空控制条。
  musicVisible(): boolean {
    return this.musicVisibleFlag;
  }

  musicAndPinnedVisible(): boolean { return this.musicVisible() && this.pinnedVisible(); }

  // 两张横幅卡（音乐条 / 置顶条）之间的左右切换。落页来自 Swiper 的 onChange。
  // 先守 musicAndPinnedVisible：只有一条时压根没有"另一页"，这时候写进 musicPage
  // 只会留下一个指向不存在页面的值，等另一条重新出现，Swiper 会一上来就开在空白页。
  setMusicPage(page: string): void {
    if (!this.musicAndPinnedVisible()) { return; }
    if (page !== 'music' && page !== 'pinned') { return; }
    if (this.musicPage !== page) { this.musicPage = page; }
  }
  // 只认 id。曲目信息里那条 path 在流式起播时是空串，按 path 走会在
  // audioSourcePlayable() 那里被挡掉——见 VoicePlayback.toggleMusicById。
  toggleMusic(): void {
    const track: NowPlaying | null = this.musicTrack;
    if (track !== null) { getVoicePlayback().toggleMusicById(track.messageId); }
  }
  stopMusic(): void {
    const track: NowPlaying | null = this.musicTrack;
    getVoicePlayback().stop();
    if (track !== null) { clearNowPlaying(track.messageId); }
  }

  // ——— 置顶条：订阅入口 ———

  private clearPinnedCycle(): void {
    this.finishPinnedJump();
    this.lastPinnedJumpId = null;
    this.pinnedEntries = [];
    this.pinnedCount = 0;
    if (this.pinnedHasUnread) { this.pinnedHasUnread = false; }
    this.showPin(0);
  }

  private showPin(index: number): void {
    if (this.pinnedCycle !== index) { this.pinnedCycle = index; }
    const entry = this.pinnedEntries[index];
    this.pinnedPreview = entry?.preview ?? '';
    const returnsToLatest = entry !== undefined && entry.id === this.lastPinnedJumpId;
    if (this.pinnedReturnsToLatest !== returnsToLatest) { this.pinnedReturnsToLatest = returnsToLatest; }
  }

  applyPinned(entries: PinnedEntry[], loadState: string, hasUnread: boolean = false): void {
    this.pinnedLoadState = loadState;
    if (entries.length === 0) {
      this.clearPinnedCycle();
      return;
    }
    if (this.pinnedHasUnread !== hasUnread) { this.pinnedHasUnread = hasUnread; }
    const shownId = this.pinnedEntries[this.pinnedCycle]?.id ?? 0;
    this.pinnedEntries = entries;
    this.pinnedCount = entries.length;
    if (this.lastPinnedJumpId === null && this.pendingPinnedJumpId === 0) {
      this.showPin(this.viewportPinIndex(this.host.curStartIdx()));
      return;
    }
    // 刷新可能在两个置顶之间插入或删除一条，保住条上已显示的目标。
    let index = entries.findIndex((entry: PinnedEntry): boolean => entry.id === shownId);
    if (index < 0) {
      index = entries.findIndex((entry: PinnedEntry): boolean => entry.id < shownId);
      if (index < 0) { index = entries.length - 1; }
    } else if (shownId === this.lastPinnedJumpId && index + 1 < entries.length) {
      // 已读完的最旧置顶之后又补进了更旧的一条。
      index++;
    }
    this.showPin(index);
  }

  // ——— 直播条：拉取与身份守卫 ———

  // Resolve chat.video_chat first, then the referenced group call. Sequence
  // guards make a late response from a previous call/chat unable to restore a
  // banner that has already ended or changed identity.
  private probeServerVideoChat(): void {
    const chatId: number = this.host.chatId();
    if (chatId >= 0 || this.host.threadRootId() > 0 || this.serverProbeInFlight) {
      return;
    }
    let sgId: number = 0;
    let bgId: number = 0;
    try {
      const store = getChatStore();
      sgId = store.supergroupIdOf(chatId);
      bgId = sgId > 0 ? 0 : store.basicGroupIdOf(chatId);
    } catch (_) {
      return;
    }
    if (sgId <= 0 && bgId <= 0) {
      return;
    }
    this.serverProbeInFlight = true;
    const req: TdRequest = sgId > 0
      ? { '@type': 'getSupergroupFullInfo' }
      : { '@type': 'getBasicGroupFullInfo' };
    if (sgId > 0) {
      req['supergroup_id'] = sgId;
    } else {
      req['basic_group_id'] = bgId;
    }
    try {
      getTdClient().send(req).then((): void => {
        this.serverProbeInFlight = false;
        if (this.host.chatId() === chatId) {
          this.refreshVideoChat();
        }
      }).catch((): void => {
        this.serverProbeInFlight = false;
      });
    } catch (_) {
      this.serverProbeInFlight = false;
    }
  }

  refreshVideoChat(showLoading: boolean = false): void {
    if (this.host.chatId() === 0) {
      this.liveLoadState = 'error';
      return;
    }
    if (showLoading) {
      this.probeServerVideoChat();
    }
    if (this.liveChatRefreshInFlight) {
      return;
    }
    this.liveChatRefreshInFlight = true;
    const seq: number = ++this.liveChatResolveSeq;
    if (showLoading && !this.liveCallIsActive) {
      this.liveLoadState = 'loading';
    }
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = this.host.chatId();
    getTdClient().send(req).then((chat: TdObject): void => {
      if (seq !== this.liveChatResolveSeq) {
        return;
      }
      this.liveChatRefreshInFlight = false;
      this.liveLoadState = 'ready';
      const vc = chat['video_chat'] as TdObject | undefined;
      this.setLiveGroupCallId(vc !== undefined ? ((vc['group_call_id'] as number | undefined) ?? 0) : 0);
    }).catch((e: TdError): void => {
      if (seq !== this.liveChatResolveSeq) {
        return;
      }
      this.liveChatRefreshInFlight = false;
      // A transient refresh failure must not invalidate an active call already
      // confirmed by ChatStore/updateGroupCall.
      if (!this.liveCallIsActive) {
        this.liveLoadState = 'error';
      }
      logE(`ChatPage.refreshVideoChat getChat failed: ${e.message}`);
    });
  }

  setLiveGroupCallId(groupCallId: number): void {
    const changed = groupCallId !== this.liveGroupCallId;
    if (changed) {
      this.liveGroupResolveSeq++;
      this.liveGroupRefreshInFlight = false;
      this.liveGroupRequestId = 0;
      this.liveGroupCallId = groupCallId;
      this.liveCallIsActive = false;
      this.liveCallIsRtmp = false;
      this.liveParticipantCount = 0;
      this.livePulseExpanded = false;
    }
    if (groupCallId <= 0) {
      this.liveLoadState = 'ready';
      return;
    }
    // An unchanged id still needs refreshing because a scheduled call may
    // become active (or an active call end) without changing its identifier.
    if (this.liveGroupRefreshInFlight && this.liveGroupRequestId === groupCallId) {
      return;
    }
    const seq: number = ++this.liveGroupResolveSeq;
    this.liveGroupRefreshInFlight = true;
    this.liveGroupRequestId = groupCallId;
    if (!this.liveCallIsActive) {
      this.liveLoadState = 'loading';
    }
    const request: TdRequest = { '@type': 'getGroupCall' };
    request['group_call_id'] = groupCallId;
    getTdClient().send(request).then((groupCall: TdObject): void => {
      if (seq !== this.liveGroupResolveSeq || this.liveGroupCallId !== groupCallId) {
        return;
      }
      this.liveGroupRefreshInFlight = false;
      this.liveGroupRequestId = 0;
      this.applyLiveGroupCall(groupCall);
    }).catch((error: TdError): void => {
      if (seq !== this.liveGroupResolveSeq || this.liveGroupCallId !== groupCallId) {
        return;
      }
      this.liveGroupRefreshInFlight = false;
      this.liveGroupRequestId = 0;
      if (groupCallGone(error.code)) {
        // 404 是答案不是失败：通话已经不存在 = 直播结束，横幅该收掉。
        // 原来只置 loadState，于是"正在直播"一直挂着（用户 2026-09-23 实报）。
        this.liveCallIsActive = false;
        this.liveCallIsRtmp = false;
        this.liveParticipantCount = 0;
        this.livePulseExpanded = false;
        this.liveDialogOpening = false;
        this.liveLoadState = 'ready';
        return;
      }
      // 其余错误码只说明这次没问到，不能据此撤掉一个已确认在播的通话。
      if (!this.liveCallIsActive) {
        this.liveLoadState = 'error';
      }
      logE(`ChatPage.getGroupCall failed: ${error.message}`);
    });
  }

  // ── 推送到达时的两个入口：先作废在途请求，再应用推送内容 ──────────────
  //
  // 【为什么必须由控制器提供入口，而不是让页面直接写字段】
  // 这两组 seq/in-flight 是**并发守卫**：横幅的状态有两条来源——TDLib 主动推送
  // （快）与我们自己发出的 getChat/getGroupCall（慢）。推送先到时，那趟还没回来的
  // 请求带的是**更旧**的快照；不把 seq 自增作废掉，它回来时 seq 仍然匹配，就会把
  // 刚被推送更新的横幅**覆盖回旧值**；in-flight 标志不复位还会短暂挡掉下一次
  // refresh。seq 与 in-flight 都是本类 private，所以只能由本类提供入口——页面
  // 直接写字段的写法在搬进控制器之后已经不成立了。
  applyVideoChatUpdate(groupCallId: number): void {
    this.liveChatResolveSeq++;
    this.liveChatRefreshInFlight = false;
    this.liveLoadState = 'ready';
    this.setLiveGroupCallId(groupCallId);
  }

  applyGroupCallUpdate(groupCall: TdObject): void {
    this.liveGroupResolveSeq++;
    this.liveGroupRefreshInFlight = false;
    this.liveGroupRequestId = 0;
    this.applyLiveGroupCall(groupCall);
  }

  applyLiveGroupCall(groupCall: TdObject): void {
    // 判据不是 is_active——它只说明"通话对象还没被销毁"。详见 groupCallIsLive，
    // 真机上误报那个频道就是 is_active=true / participant_count=0。
    this.liveCallIsActive = groupCallIsLive(groupCall);
    this.liveCallIsRtmp = (groupCall['is_rtmp_stream'] as boolean | undefined) ?? false;
    this.liveParticipantCount = (groupCall['participant_count'] as number | undefined) ?? 0;
    this.liveLoadState = 'ready';
    if (!this.liveCallIsActive) {
      this.livePulseExpanded = false;
      this.liveDialogOpening = false;
    }
    try {
      getChatStore().noteLiveGroupCall(this.host.chatId(), groupCall);
    } catch (_) {
      // Ignore in unit tests or while Globals runtime is inactive.
    }
  }

  // ChatStore already resolves updateChatVideoChat + updateGroupCall for the
  // chat list. Reuse that confirmed state as the fast path when entering or
  // resuming a chat instead of hiding the live banner until a second
  // getChat/getGroupCall round trip finishes. The direct probe below remains
  // authoritative and will still remove a call once TDLib confirms it ended.
  syncLiveFromChatEntry(entry: ChatEntry): void {
    if (entry.liveGroupCallId <= 0) {
      // A cache miss is not proof that a call ended: getChat may already have
      // found a newer call which hasn't reached ChatStore yet.
      return;
    }
    if (entry.liveGroupCallId !== this.liveGroupCallId) {
      this.setLiveGroupCallId(entry.liveGroupCallId);
    } else if (entry.liveHasParticipants === true && !this.liveCallIsActive) {
      this.setLiveGroupCallId(entry.liveGroupCallId);
    }
    if (!entry.isLive || entry.liveGroupCallId !== this.liveGroupCallId) {
      return;
    }
    this.liveCallIsActive = true;
    this.liveCallIsRtmp = entry.isRtmpLive;
    this.liveLoadState = 'ready';
  }

  // ——— 直播条：进入 ———

  private enterLiveStream(groupCallId: number): void {
    if (this.liveNavigationBusy) {
      return;
    }
    if (groupCallId <= 0 || groupCallId !== this.liveGroupCallId ||
      !this.liveCallIsActive || this.liveLoadState === 'error') {
      showToast($r('app.string.cp_live_ended'), 1500);
      return;
    }
    const isRtmp: boolean = this.liveCallIsRtmp;
    const params: Record<string, Object> = {
      'groupCallId': groupCallId,
      'chatId': this.host.chatId(),
      'initialTitle': this.host.title(),
      'initialParticipantCount': this.liveParticipantCount
    };
    this.liveNavigationBusy = true;
    // Returning to the live stream that is already floating must hand the
    // existing Session back to the viewer. Closing it here would briefly leave
    // the call and force the page to join again.
    if (floatingLiveWindow.isShowing(groupCallId, isRtmp)) {
      floatingLiveWindow.restoreFullPage().finally((): void => {
        this.liveNavigationBusy = false;
      });
      return;
    }
    floatingLiveWindow.prepareForOpeningFullPage().finally((): void => {
      if (groupCallId !== this.liveGroupCallId || !this.liveCallIsActive) {
        this.liveNavigationBusy = false;
        showToast($r('app.string.cp_live_ended'), 1500);
        return;
      }
      pushUrl({
        url: isRtmp
          ? 'pages/chat/RtmpLiveStreamViewerPage' : 'pages/chat/LiveStreamViewerPage',
        params: params
      }).then((): void => {
        // Busy only represents the route transition. Joining/recovery status
        // belongs to the viewer and must not leak into the chat banner.
        this.liveNavigationBusy = false;
      }).catch((error: Error): void => {
        this.liveNavigationBusy = false;
        logE(`ChatPage.enterLiveStream failed: ${error.message}`);
        showToast($r('app.string.cp_live_join_failed'), 1600);
      });
    });
  }

  // All live entry points confirm before joining. The viewer itself joins
  // muted, so the dialog can state the privacy behavior precisely.
  onLiveStreamTap(): void {
    if (this.liveDialogOpening || this.liveNavigationBusy) {
      return;
    }
    if (this.liveLoadState === 'loading') {
      showToast($r('app.string.cp_live_syncing'), 1200);
      return;
    }
    if (this.liveLoadState === 'error') {
      this.refreshVideoChat(true);
      showToast($r('app.string.cp_live_refetching'), 1200);
      return;
    }
    if (this.liveGroupCallId <= 0 || !this.liveCallIsActive) {
      showToast($r('app.string.cp_live_ended'), 1500);
      return;
    }
    const groupCallId = this.liveGroupCallId;
    if (this.host.onRequestJoinConfirm !== undefined) {
      const isRtmp = this.liveCallIsRtmp;
      const title = this.host.title();
      const count = this.liveParticipantCount;
      this.host.onRequestJoinConfirm(isRtmp, title, count, (): void => {
        this.enterLiveStream(groupCallId);
      });
      return;
    }
    const onlineText = this.liveParticipantCount > 0 ? plural('cp_live_online_now', this.liveParticipantCount, this.liveParticipantCount) : '';
    // str(), not $r(): this is concatenated into the dialog's message below, and
    // a Resource in a template literal stringifies to "[object Object]".
    const privacyText: string = this.liveCallIsRtmp
      ? str('cp_live_one_way_body')
      : str('cp_live_two_way_body');
    this.liveDialogOpening = true;
    showDialog({
      title: $r('app.string.cp_live_join_title'),
      message: `${onlineText}${privacyText}`,
      buttons: [
        { text: $r('app.string.cancel'), color: '#8E8E93' },
        { text: $r('app.string.cp_live_join'), color: '#0C705E' }
      ]
    }).then((result): void => {
      this.liveDialogOpening = false;
      if (result.index === 1) { this.enterLiveStream(groupCallId); }
    }).catch((error: Object): void => {
      this.liveDialogOpening = false;
      logE(`ChatPage live confirmation failed: ${JSON.stringify(error)}`);
    });
  }

  // ——— 置顶条：跟随滚动 / 点击 ———

  private viewportPinIndex(start: number): number {
    const top = this.host.groups()[start];
    if (top === undefined) { return 0; }
    const index = this.pinnedEntries.findIndex((entry: PinnedEntry): boolean => entry.id < top.head.id);
    return index >= 0 ? index : this.pinnedEntries.length - 1;
  }

  updatePinnedFromScroll(start: number): void {
    if (this.lastPinnedJumpId === null && this.pendingPinnedJumpId === 0 && this.pinnedEntries.length > 0) {
      this.showPin(this.viewportPinIndex(start));
    }
  }

  onPinnedUserScroll(): void {
    if (this.lastPinnedJumpId === null && this.pendingPinnedJumpId === 0 && !this.pinnedJumpBusy) { return; }
    this.lastPinnedJumpId = null;
    this.finishPinnedJump();
    this.updatePinnedFromScroll(this.host.curStartIdx());
  }

  private advanceAfterPinnedJump(messageId: number): void {
    const index = this.pinnedEntries.findIndex((entry: PinnedEntry): boolean => entry.id === messageId);
    if (index < 0) { return; }
    this.lastPinnedJumpId = messageId;
    this.showPin(Math.min(index + 1, this.pinnedEntries.length - 1));
  }

  onPinnedTap(): void {
    const store = this.host.store();
    if (store === null) { return; }
    const entry = this.pinnedEntries[this.pinnedCycle];
    const action = pinnedTapAction({
      busy: this.pinnedJumpBusy,
      loadState: this.pinnedLoadState,
      targetId: entry?.id ?? 0,
      lastVisitedId: this.lastPinnedJumpId ?? 0
    }, (messageId: number): number => groupIndexOf(this.host.groups(), messageId));

    if (action.kind === PINNED_IGNORE) {
      return;
    }
    if (action.kind === PINNED_RETRY) {
      store.refreshPinned();
      showToast($r('app.string.cp_resyncing_pinned'), 1200);
      return;
    }
    if (action.kind === PINNED_EMPTY) {
      this.clearPinnedCycle();
      return;
    }
    if (action.kind === PINNED_LATEST) {
      this.lastPinnedJumpId = 0;
      this.showPin(0);
      this.host.scrollToLatest();
      this.startPinnedJumpGuard(TOP_CARD_ACTION_GUARD_MS);
      return;
    }
    this.host.prepareUserJump();
    if (action.kind === PINNED_JUMP) {
      this.advanceAfterPinnedJump(action.targetId);
      this.startPinnedJumpGuard(TOP_CARD_ACTION_GUARD_MS);
      this.host.scrollToIndex(action.index, action.targetId);
      this.host.flashAtIndex(action.index, action.targetId);
      return;
    }
    this.pendingPinnedJumpId = action.targetId;
    this.startPinnedJumpGuard(2500);
    this.host.jumpToPinned(action.targetId);
  }

  private startPinnedJumpGuard(duration: number): void {
    this.pinnedJumpBusy = true;
    if (this.topCardActionTimer !== -1) {
      clearTimeout(this.topCardActionTimer);
    }
    this.topCardActionTimer = setTimeout((): void => {
      this.topCardActionTimer = -1;
      this.pinnedJumpBusy = false;
    }, duration);
  }

  finishPinnedJump(landedId: number = 0): void {
    if (landedId > 0) {
      if (landedId !== this.pendingPinnedJumpId) { return; }
      this.advanceAfterPinnedJump(landedId);
    }
    this.pendingPinnedJumpId = 0;
    this.pinnedJumpBusy = false;
    if (this.topCardActionTimer !== -1) {
      clearTimeout(this.topCardActionTimer);
      this.topCardActionTimer = -1;
    }
  }
}
