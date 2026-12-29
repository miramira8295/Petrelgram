import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import { common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { FoldHoverMetrics, NO_FOLD_HOVER } from '../../util/foldHover';
import { readCurrentFoldHoverMetrics } from '../../util/foldHoverRuntime';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { getChatStore, getTdClient } from '../../tdkit/Globals';
import { MusicLibraryStore } from '../../store/MusicLibraryStore';
import { MusicPlaybackSnapshot, MusicPlayerController } from '../../store/MusicPlayerController';
import {
  addTrackToCollectionById, createCollection, deleteCollection, ensureMusicCollections,
  musicCollections, removeTrackFromCollectionById, subscribeMusicCollections,
  toggleTrackInCollectionById, trackInAnyCollection
} from '../../store/MusicCollectionStore';
import {
  KEY_MUSIC_CENTER_ON, KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, setBoolean
} from '../../store/AppSettings';
import { probeMusicSource } from '../../services/AudioMetadataProbe';
import { cachedMusicCover, ensureMusicCover } from '../../services/MusicCoverCache';
import { audioOutputDevices } from '../../services/AudioOutputDevices';
import { rememberMusicTracks, resolveMusicTracks } from '../../services/MusicTrackResolver';
import { AudioSourceInfo } from '../../util/audioHeaderProbe';
import { MusicCollection } from '../../util/musicCollectionModel';
import { MusicTrack, musicTrackKey, trackKeyOf } from '../../util/musicTrackModel';
import { musicPageBg } from '../../util/musicCenterStyle';
import { AudioOutputDevice, buildCastRows, MusicCastRow, castChipName } from '../../util/musicCastDevices';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { currentNowPlaying, NowPlaying, subscribeNowPlaying } from '../../util/nowPlayingChannel';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { ForwardSheet } from '../chat/ForwardSheet';
import { MusicPlayerView } from './MusicPlayerView';
import { MusicCollectionsView } from './MusicCollectionsView';
import { MusicCollectionDetailView } from './MusicCollectionDetailView';
import {
  MusicAddToSheet, MusicCreateDialog, MusicDeleteConfirmDialog, MusicPlaylistSheet
} from './MusicSheets';
import { MusicCastSheet } from './MusicCastSheet';
import { MusicSearchOverlay } from './MusicSearchOverlay';
import {
  materializeBotTrack, MUSIC_BOT_USERNAME, MusicBotSearchResult, searchMusicBot
} from '../../store/MusicBotSearchApi';
import { ensureMusicBotSent } from '../../store/MusicBotSentStore';
import {
  CHAT_BOT_ERR_OFFLINE, CHAT_BOT_ERR_TIMEOUT, CHAT_BOT_ERR_UNREADABLE, ChatBotSearchOutcome,
  chatBotFetch, chatBotSearch, MUSIC_CHAT_BOT_USERNAME
} from '../../store/MusicChatBotApi';
import { ChatBotHit } from '../../util/musicChatBotParse';
import { MusicCenterTopBar } from './MusicCenterTopBar';

// 音乐中心 V8：连续纯色底面、零页面光晕、非重叠顶栏与裁切滚动容器。
// 一页两个页签（播放 / 我的）+ 合集详情（隐藏页签行）+ 浮层（播放列表/添加到合集/新建合集/删除确认/音频流转/搜索）。

const SHEET_NONE: string = '';
const SHEET_PLAYLIST: string = 'playlist';
const SHEET_ADD: string = 'add';
const SHEET_CREATE: string = 'create';
const SHEET_DELETE_CONFIRM: string = 'delete_confirm';
const SHEET_CAST: string = 'cast';
const SHEET_SEARCH: string = 'search';

// 机器人搜索的防抖。实测 bot 200–600ms 回来，350ms 手感上刚好不抢跑。
const BOT_SEARCH_DEBOUNCE_MS: number = 350;

const QUEUE_LIBRARY: string = 'library';
const QUEUE_COLLECTION: string = 'collection';

const TAB_PLAY: number = 0;
const TAB_MINE: number = 1;

const PAGE_INSET: number = 22;

@Builder
export function MusicCenterPageBuilder(): void {
  MusicCenterPage();
}

@Component
export struct MusicCenterPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private edgeBlur2: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenHeightVp') @Watch('refreshFoldHover') private screenH: number = 780;
  @StorageLink(KEY_MUSIC_CENTER_ON) centerOn: boolean = true;

  @State private foldHover: FoldHoverMetrics = NO_FOLD_HOVER;
  private foldStatusCallback: ((status: display.FoldStatus) => void) | null = null;
  @State private tab: number = TAB_PLAY;
  // 列表滚动边缘雾化需要滚动区自身高度。
  @State private listViewH: number = 0;
  // '' = 不在合集详情里。
  @State private detailId: string = '';
  @State private sheet: string = SHEET_NONE;
  @State private query: string = '';
  @State private newName: string = '';
  @State private createFromAdd: boolean = false;
  @State private tracks: MusicTrack[] = [];
  @State private libLoading: boolean = false;
  @State private botTracks: MusicTrack[] = [];
  @State private botLoading: boolean = false;
  @State private chatLabels: string[] = [];
  @State private chatBusy: boolean = false;
  @State private chatError: string = '';
  @State private chatFetching: number = -1;
  @State private collections: MusicCollection[] = [];
  @State private forwardSheetOpen: boolean = false;
  @State private forwardChatId: number = 0;
  @State private forwardMessageIds: number[] = [];
  @State private forwardSourceTitle: string = '';
  private forwardBackHandler: (() => boolean) | null = null;
  @State private snapshot: MusicPlaybackSnapshot = {
    trackKey: '', index: -1, playing: false, loading: false, positionMs: 0, durationMs: 0
  };
  @State private source: AudioSourceInfo = {
    format: '', sampleRateHz: 0, bitDepth: 0, channels: 0, bitrateKbps: 0, durationSec: 0
  };
  @State private detailTracks: MusicTrack[] = [];
  @State private detailLoading: boolean = false;
  @State private castRows: MusicCastRow[] = [];
  @State private castChip: string = '';
  @State private current: MusicTrack | null = null;
  @State private coverPath: string = '';

  private navStack: NavPathStack | undefined = undefined;
  private library: MusicLibraryStore = new MusicLibraryStore(getTdClient());
  private player: MusicPlayerController = new MusicPlayerController();
  private unsubLibrary: (() => void) | null = null;
  private unsubPlayer: (() => void) | null = null;
  private unsubCollections: (() => void) | null = null;
  private unsubDevices: (() => void) | null = null;
  private unsubNowPlaying: (() => void) | null = null;
  private probedKey: string = '';
  private detailSeq: number = 0;
  private queueSource: string = QUEUE_LIBRARY;
  private botSeq: number = 0;
  private botTimer: number = -1;
  private botQueryId: string = '';
  private botQuery: string = '';
  private chatHits: ChatBotHit[] = [];
  private chatListMessageId: number = 0;

  private refreshFoldHover(): void {
    try {
      const uiCtx = this.getUIContext();
      const winHeightPx: number = uiCtx.vp2px(Math.max(1, this.screenH));
      this.foldHover = readCurrentFoldHoverMetrics(winHeightPx, (px: number): number => uiCtx.px2vp(px));
    } catch (_e) {
      this.foldHover = NO_FOLD_HOVER;
    }
  }

  aboutToAppear(): void {
    this.refreshFoldHover();
    try {
      if (display.isFoldable()) {
        const onFoldStatus = (_status: display.FoldStatus): void => {
          this.refreshFoldHover();
        };
        this.foldStatusCallback = onFoldStatus;
        display.on('foldStatusChange', onFoldStatus);
      }
    } catch (_e) {
    }
    ensureMusicCollections(this.ctx());
    ensureMusicBotSent(this.ctx());
    this.player.setMaterializer((track: MusicTrack): Promise<MusicTrack | null> =>
      materializeBotTrack(this.botQuery, this.botQueryId, track.botResultId, Date.now()));
    this.unsubCollections = subscribeMusicCollections((): void => {
      this.collections = musicCollections().slice();
      this.refreshDetail();
    });
    this.unsubLibrary = this.library.subscribe((): void => { this.onLibraryChanged(); });
    this.unsubPlayer = this.player.subscribe((snapshot: MusicPlaybackSnapshot): void => {
      this.snapshot = snapshot;
      this.current = this.player.current();
      this.probeCurrent();
    });
    this.unsubDevices = audioOutputDevices().subscribe((): void => { this.refreshDevices(); });
    this.refreshDevices();
    this.adoptNowPlaying();
    this.unsubNowPlaying = subscribeNowPlaying((): void => {
      this.adoptNowPlaying();
    });
    this.library.search('');
  }

  aboutToDisappear(): void {
    const onFoldStatus: ((status: display.FoldStatus) => void) | null = this.foldStatusCallback;
    this.foldStatusCallback = null;
    if (onFoldStatus !== null) {
      try {
        display.off('foldStatusChange', onFoldStatus);
      } catch (_e) {
      }
    }
    if (this.botTimer !== -1) { clearTimeout(this.botTimer); this.botTimer = -1; }
    if (this.unsubLibrary !== null) { this.unsubLibrary(); this.unsubLibrary = null; }
    if (this.unsubPlayer !== null) { this.unsubPlayer(); this.unsubPlayer = null; }
    if (this.unsubCollections !== null) { this.unsubCollections(); this.unsubCollections = null; }
    if (this.unsubDevices !== null) { this.unsubDevices(); this.unsubDevices = null; }
    if (this.unsubNowPlaying !== null) { this.unsubNowPlaying(); this.unsubNowPlaying = null; }
    this.library.close();
    this.player.dispose();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  // —— 数据 ——

  private onLibraryChanged(): void {
    this.tracks = this.library.getTracks();
    this.libLoading = this.library.getState() === 'loading';
    rememberMusicTracks(this.tracks);
    this.adoptLibraryQueue();
  }

  private adoptLibraryQueue(): void {
    if (this.queueSource !== QUEUE_LIBRARY) {
      return;
    }
    const playing: MusicTrack | null = this.player.current();
    if (playing !== null) {
      const key: string = musicTrackKey(playing.chatId, playing.messageId);
      const present: boolean = this.tracks.some((t: MusicTrack): boolean =>
        trackKeyOf(t) === key);
      if (!present) {
        return;
      }
    }
    this.player.setQueue(this.tracks);
  }

  private adoptNowPlaying(): void {
    const playing: NowPlaying | null = currentNowPlaying();
    if (playing === null) {
      return;
    }
    const current: MusicTrack | null = this.player.current();
    if (current !== null && current.chatId === playing.chatId
      && current.messageId === playing.messageId && current.sourceMessageId === playing.sourceMessageId) {
      return;
    }
    if (playing.documentTrack !== undefined) { this.player.adopt(playing.documentTrack, playing.documentPlaylist); return; }
    const key: string = musicTrackKey(playing.chatId, playing.messageId);
    resolveMusicTracks([key]).then((tracks: MusicTrack[]): void => {
      if (tracks.length > 0 && currentNowPlaying() === playing) {
        this.player.adopt(tracks[0]);
      }
    });
  }

  private refreshDevices(): void {
    const devices: AudioOutputDevice[] = audioOutputDevices().devices();
    const activeId: number = audioOutputDevices().activeId();
    const fallbacks: Map<string, string> = new Map<string, string>();
    this.castRows = buildCastRows(devices, activeId, fallbacks);
    this.castChip = castChipName(devices, activeId);
  }

  private probeCurrent(): void {
    const track: MusicTrack | null = this.current;
    if (track === null) {
      this.probedKey = '';
      return;
    }
    const key: string = trackKeyOf(track);
    if (key === this.probedKey) {
      return;
    }
    this.probedKey = key;
    this.loadCover(track);
    probeMusicSource(track).then((info: AudioSourceInfo): void => {
      if (this.probedKey === key) {
        this.source = info;
      }
    });
  }

  private loadCover(track: MusicTrack): void {
    const fileId: number = track.coverFileId;
    this.coverPath = cachedMusicCover(fileId);
    if (fileId <= 0 || this.coverPath !== '') {
      return;
    }
    ensureMusicCover(fileId).then((path: string): void => {
      if (path !== '' && this.current?.coverFileId === fileId) {
        this.coverPath = path;
      }
    });
  }

  private detailCollection(): MusicCollection | null {
    return this.collections.find((c: MusicCollection): boolean => c.id === this.detailId) ?? null;
  }

  private refreshDetail(): void {
    const collection: MusicCollection | null = this.detailCollection();
    if (collection === null) {
      this.detailTracks = [];
      this.detailLoading = false;
      return;
    }
    const seq: number = ++this.detailSeq;
    this.detailLoading = true;
    resolveMusicTracks(collection.trackKeys).then((tracks: MusicTrack[]): void => {
      if (seq !== this.detailSeq) {
        return;
      }
      this.detailTracks = tracks;
      this.detailLoading = false;
    });
  }

  // —— 动作 ——

  private scheduleBotSearch(query: string): void {
    if (this.botTimer !== -1) {
      clearTimeout(this.botTimer);
      this.botTimer = -1;
    }
    const q: string = query.trim();
    if (q === '') {
      this.botSeq++;
      this.botTracks = [];
      this.botLoading = false;
      return;
    }
    const seq: number = ++this.botSeq;
    this.botLoading = true;
    this.botTimer = setTimeout((): void => {
      this.botTimer = -1;
      searchMusicBot(q).then((res: MusicBotSearchResult): void => {
        if (this.botSeq !== seq) {
          return;
        }
        this.botTracks = res.tracks;
        this.botQueryId = res.queryId;
        this.botQuery = q;
        this.botLoading = false;
      });
    }, BOT_SEARCH_DEBOUNCE_MS);
  }

  private runChatBotSearch(): void {
    const q: string = this.query.trim();
    if (q === '' || this.chatBusy) {
      return;
    }
    this.chatBusy = true;
    this.chatError = '';
    this.chatLabels = [];
    this.chatHits = [];
    chatBotSearch(q).then((res: ChatBotSearchOutcome): void => {
      this.chatBusy = false;
      if (this.query.trim() !== q) {
        return;
      }
      if (res.error !== '') {
        this.chatError = this.chatBotErrorText(res.error);
        return;
      }
      this.chatHits = res.hits;
      this.chatListMessageId = res.listMessageId;
      this.chatLabels = res.hits.map((h: ChatBotHit): string => h.label);
    });
  }

  private chatBotErrorText(code: string): string {
    if (code === CHAT_BOT_ERR_OFFLINE) {
      return str('mc_search_chatbot_offline', MUSIC_CHAT_BOT_USERNAME);
    }
    if (code === CHAT_BOT_ERR_UNREADABLE) {
      return str('mc_search_chatbot_unreadable', MUSIC_CHAT_BOT_USERNAME);
    }
    return str('mc_search_chatbot_timeout', MUSIC_CHAT_BOT_USERNAME);
  }

  private pickChatBotHit(index: number): void {
    if (index < 0 || index >= this.chatHits.length || this.chatFetching !== -1) {
      return;
    }
    this.chatFetching = index;
    this.chatError = '';
    chatBotFetch(this.chatListMessageId, this.chatHits[index]).then(
      (track: MusicTrack | null): void => {
        this.chatFetching = -1;
        if (track === null) {
          this.chatError = str('mc_search_chatbot_failed');
          return;
        }
        rememberMusicTracks([track]);
        this.player.setQueue([track]);
        this.player.playAt(0);
        this.tab = TAB_PLAY;
        this.detailId = '';
        this.closeSheet();
      });
  }

  private playFromBot(index: number): void {
    this.queueSource = QUEUE_LIBRARY;
    this.player.setQueue(this.botTracks);
    this.player.playAt(index);
    this.tab = TAB_PLAY;
    this.detailId = '';
    this.closeSheet();
  }

  private playFromLibrary(index: number): void {
    this.queueSource = QUEUE_LIBRARY;
    this.player.setQueue(this.tracks);
    this.player.playAt(index);
    this.tab = TAB_PLAY;
    this.detailId = '';
    this.closeSheet();
  }

  private playFromDetail(index: number): void {
    this.queueSource = QUEUE_COLLECTION;
    this.player.setQueue(this.detailTracks);
    this.player.playAt(index);
    this.tab = TAB_PLAY;
    this.detailId = '';
  }

  private shuffleDetail(): void {
    if (this.detailTracks.length === 0) {
      return;
    }
    this.playFromDetail(Math.floor(Math.random() * this.detailTracks.length));
  }

  private closeSheet(): void {
    this.sheet = SHEET_NONE;
    this.newName = '';
    this.createFromAdd = false;
  }

  private confirmCreate(): void {
    const created: MusicCollection | null = createCollection(this.newName);
    if (created === null) {
      showToast(str('mc_create_rejected'), 1600);
      return;
    }
    if (this.createFromAdd && this.snapshot.trackKey !== '') {
      addTrackToCollectionById(created.id, this.snapshot.trackKey);
      this.sheet = SHEET_ADD;
      this.newName = '';
      this.createFromAdd = false;
      return;
    }
    this.closeSheet();
    this.tab = TAB_MINE;
    this.detailId = created.id;
    this.refreshDetail();
  }

  private deleteDetail(): void {
    const collection: MusicCollection | null = this.detailCollection();
    if (collection === null) {
      return;
    }
    deleteCollection(collection.id);
    this.detailId = '';
  }

  private openInChat(): void {
    const track: MusicTrack | null = this.current;
    if (track === null || track.chatId === 0) {
      return;
    }
    const params: Record<string, Object> = { 'chatId': track.chatId, 'jumpTo': track.sourceMessageId ?? track.messageId };
    navigateToChat(params, 'navbar').catch(logChatNavFailure);
  }

  private forwardCurrentTrackOriginal(): void {
    const track: MusicTrack | null = this.current;
    if (track === null || track.chatId === 0) { return; }
    const msgId: number = track.sourceMessageId ?? track.messageId;
    if (msgId <= 0) { return; }
    this.forwardChatId = track.chatId;
    this.forwardMessageIds = [msgId];
    this.forwardSourceTitle = getChatStore().entryOf(track.chatId)?.title ?? '';
    this.forwardSheetOpen = true;
  }

  private goBack(): void {
    const stack: NavPathStack | undefined = this.navStack;
    if (stack !== undefined) {
      stack.pop();
    }
  }

  private onBack(): boolean {
    if (this.forwardSheetOpen) {
      if (this.forwardBackHandler !== null && this.forwardBackHandler()) {
        return true;
      }
      this.forwardSheetOpen = false;
      return true;
    }
    if (this.sheet !== SHEET_NONE) {
      this.closeSheet();
      return true;
    }
    if (this.detailId !== '') {
      this.detailId = '';
      return true;
    }
    return false;
  }

  // —— 画 ——

  @Builder
  underlineTab(label: ResourceStr, index: number) {
    Column() {
      Column().height(3);
      Text(label)
        .fontSize(17)
        .fontWeight(this.tab === index ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.tab === index ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY);
      Column()
        .width(22).height(3).borderRadius(2)
        .backgroundColor(COLOR_PRIMARY)
        .opacity(this.tab === index ? 1 : 0)
        .scale({ x: this.tab === index ? 1 : 0.4, y: 1 })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 200),
          curve: Curve.FastOutSlowIn
        });
    }
    .constraintSize({ minWidth: 42 })
    .height(46)
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(HorizontalAlign.Center)
    .onClick((): void => {
      this.tab = index;
      if (index === TAB_PLAY) {
        this.detailId = '';
      }
    });
  }

  @Builder
  tabsBar() {
    Row() {
      Row({ space: 24 }) {
        this.underlineTab($r('app.string.mc_tab_play'), TAB_PLAY);
        this.underlineTab($r('app.string.mc_tab_mine'), TAB_MINE);
      }
      .alignItems(VerticalAlign.Center);
      Blank();
      if (this.tab === TAB_PLAY) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.superdevice')).fontSize(15).fontColor([COLOR_TEXT_SECONDARY]);
          Text(this.castChip !== '' ? this.castChip : str('mc_cast_title'))
            .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1);
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(11).fontColor([COLOR_TEXT_SECONDARY]);
        }
        .height(44)
        .constraintSize({ maxWidth: '54%' })
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.refreshDevices();
          this.sheet = SHEET_CAST;
        });
      } else {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(15).fontColor([COLOR_PRIMARY]);
          Text($r('app.string.mc_new_collection'))
            .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .height(44)
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.createFromAdd = false;
          this.sheet = SHEET_CREATE;
        });
      }
    }
    .width('100%').height(46)
    .padding({ left: PAGE_INSET, right: PAGE_INSET })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  body() {
    if (this.detailId !== '' && this.detailCollection() !== null) {
      Scroll() {
        Column() {
          MusicCollectionDetailView({
            collection: this.detailCollection()!,
            tracks: this.detailTracks,
            playingKey: this.snapshot.trackKey,
            playing: this.snapshot.playing,
            loading: this.detailLoading,
            onPlayAll: (): void => { this.playFromDetail(0); },
            onShuffle: (): void => { this.shuffleDetail(); },
            onPlay: (index: number): void => { this.playFromDetail(index); },
            onRemove: (trackKey: string): void => {
              removeTrackFromCollectionById(this.detailId, trackKey);
            },
            onDelete: (): void => { this.deleteDetail(); }
          });
        }
        .width('100%')
        .padding({ left: PAGE_INSET, right: PAGE_INSET, top: 8, bottom: this.bottomSafe + 36 });
      }
      .layoutWeight(1).width('100%')
      .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) || edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
      .clip(true)
      .onAreaChange((_o: Area, n: Area): void => {
        const h: number = n.height as number;
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
      })
      .scrollBar(BarState.Off).align(Alignment.Top);
    } else if (this.tab === TAB_MINE) {
      Scroll() {
        Column() {
          MusicCollectionsView({
            collections: this.collections,
            onSelect: (collectionId: string): void => {
              this.detailId = collectionId;
              this.refreshDetail();
            },
            onCreate: (): void => {
              this.createFromAdd = false;
              this.sheet = SHEET_CREATE;
            }
          });
        }
        .width('100%')
        .padding({ left: PAGE_INSET, right: PAGE_INSET, top: 8, bottom: this.bottomSafe + 36 });
      }
      .layoutWeight(1).width('100%')
      .attributeModifier(this.edgeBlur2.bind(edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) || edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
      .clip(true)
      .onAreaChange((_o: Area, n: Area): void => {
        const h: number = n.height as number;
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
      })
      .scrollBar(BarState.Off).align(Alignment.Top);
    } else {
      Column() {
        MusicPlayerView({
          track: this.current,
          snapshot: this.snapshot,
          source: this.source,
          centerOn: this.centerOn,
          coverPath: this.coverPath,
          hoverMode: this.foldHover.isHover,
          hoverUpperHeightVp: Math.max(160, this.foldHover.upperHeightVp - this.topSafe - 56),
          hoverCreaseHeightVp: this.foldHover.creaseHeightVp,
          inCollection: this.snapshot.trackKey !== '' && trackInAnyCollection(this.snapshot.trackKey),
          onToggle: (): void => { this.player.toggle(); },
          onPrev: (): void => { this.player.prev(); },
          onNext: (): void => { this.player.next(); },
          onSeek: (fraction: number): void => { this.player.seekFraction(fraction); },
          onOpenPlaylist: (): void => { this.sheet = SHEET_PLAYLIST; },
          onOpenAddTo: (): void => { if (this.current?.sourceMessageId === undefined) { this.sheet = SHEET_ADD; } },
          onOpenInChat: (): void => { this.openInChat(); },
          onForwardOriginal: (): void => { this.forwardCurrentTrackOriginal(); },
          onOpenSearch: (): void => { this.sheet = SHEET_SEARCH; }
        });
      }
      .layoutWeight(1).width('100%')
      .padding({ bottom: this.bottomSafe + 8 });
    }
  }

  @Builder
  overlays() {
    if (this.sheet !== SHEET_NONE && this.sheet !== SHEET_SEARCH) {
      Column()
        .width('100%').height('100%')
        .backgroundColor('#59101815')
        .onClick((): void => { this.closeSheet(); });
    }
    if (this.sheet === SHEET_PLAYLIST) {
      MusicPlaylistSheet({
        tracks: this.tracks,
        playingKey: this.snapshot.trackKey,
        playing: this.snapshot.playing,
        bottomInset: this.bottomSafe,
        onPlay: (index: number): void => { this.playFromLibrary(index); },
        onClose: (): void => { this.closeSheet(); }
      });
    }
    if (this.sheet === SHEET_ADD) {
      MusicAddToSheet({
        collections: this.collections,
        trackKey: this.snapshot.trackKey,
        trackTitle: this.current?.title ?? '',
        trackArtist: this.current?.artist ?? '',
        bottomInset: this.bottomSafe,
        onToggle: (collectionId: string): void => {
          toggleTrackInCollectionById(collectionId, this.snapshot.trackKey);
        },
        onCreate: (): void => {
          this.createFromAdd = true;
          this.sheet = SHEET_CREATE;
        },
        onClose: (): void => { this.closeSheet(); }
      });
    }
    if (this.sheet === SHEET_CAST) {
      MusicCastSheet({
        rows: this.castRows,
        bottomInset: this.bottomSafe,
        onClose: (): void => { this.closeSheet(); }
      });
    }
    if (this.sheet === SHEET_CREATE) {
      Column() {
        MusicCreateDialog({
          fromAddTo: this.createFromAdd,
          trackTitle: this.current?.title ?? '',
          name: this.newName,
          existingNames: this.collections.map((c: MusicCollection): string => c.name),
          onNameChange: (name: string): void => { this.newName = name; },
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => { this.confirmCreate(); }
        });
      }
      .width('100%').height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ left: 26, right: 26 });
    }
    if (this.sheet === SHEET_DELETE_CONFIRM && this.detailCollection() !== null) {
      Column() {
        MusicDeleteConfirmDialog({
          collectionName: this.detailCollection()!.name,
          onCancel: (): void => { this.closeSheet(); },
          onConfirm: (): void => {
            this.deleteDetail();
            this.closeSheet();
          }
        });
      }
      .width('100%').height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ left: 26, right: 26 });
    }
    if (this.sheet === SHEET_SEARCH) {
      MusicSearchOverlay({
        query: this.query,
        tracks: this.tracks,
        loading: this.libLoading,
        botTracks: this.botTracks,
        botLoading: this.botLoading,
        botName: MUSIC_BOT_USERNAME,
        chatBotName: MUSIC_CHAT_BOT_USERNAME,
        chatLabels: this.chatLabels,
        chatBusy: this.chatBusy,
        chatError: this.chatError,
        chatFetching: this.chatFetching,
        playingKey: this.snapshot.trackKey,
        playing: this.snapshot.playing,
        topInset: this.topSafe,
        bottomInset: this.bottomSafe,
        onQueryChange: (query: string): void => {
          this.query = query;
          this.library.search(query);
          this.scheduleBotSearch(query);
          this.chatLabels = [];
          this.chatHits = [];
          this.chatError = '';
        },
        onClose: (): void => {
          this.query = '';
          this.library.search('');
          this.scheduleBotSearch('');
          this.closeSheet();
        },
        onPlay: (index: number): void => { this.playFromLibrary(index); },
        onPlayBot: (index: number): void => { this.playFromBot(index); },
        onChatSearch: (): void => { this.runChatBotSearch(); },
        onChatPick: (index: number): void => { this.pickChatBotHit(index); },
        onLoadMore: (): void => { this.library.loadMore(); }
      });
    }
    if (this.forwardSheetOpen && this.forwardChatId !== 0 && this.forwardMessageIds.length > 0) {
      ForwardSheet({
        show: this.forwardSheetOpen,
        onShowChange: (show: boolean): void => { this.forwardSheetOpen = show; },
        messageIds: this.forwardMessageIds,
        sourceChatId: this.forwardChatId,
        sourceChatTitle: this.forwardSourceTitle,
        canRemoveCaption: true,
        onRegisterBackHandler: (handler: (() => boolean) | null): void => {
          this.forwardBackHandler = handler;
        },
        onInspectTargetChat: (chatId: number, topicKind: string, topicId: number): void => {
          const params: Record<string, Object> = { 'chatId': chatId };
          if (topicKind === 'forum' && topicId > 0) { params['forumTopicId'] = topicId; }
          else if (topicKind === 'directMessages' && topicId !== 0) { params['directMessagesTopicId'] = topicId; }
          navigateToChat(params, 'navbar').catch(logChatNavFailure);
        }
      });
    }
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Bottom }) {
        Column() {
          // 顶部导航实占高度（方案 3A）：列表滚动区紧随其后并裁切，杜绝内容穿帮进顶栏。
          Column() {
            MusicCenterTopBar({
              centerOn: this.centerOn,
              onBack: (): void => {
                if (!this.onBack()) {
                  this.goBack();
                }
              },
              onToggleCenter: (): void => {
                setBoolean(KEY_MUSIC_CENTER_ON, !this.centerOn);
                this.closeSheet();
              },
              onSearch: (): void => { this.sheet = SHEET_SEARCH; }
            });
            if (this.detailId === '') {
              this.tabsBar();
            }
          }
          .width('100%')
          .padding({ top: this.topSafe })
          .backgroundColor(musicPageBg(this.appDark));

          Column() {
            this.body();
          }
          .layoutWeight(1).width('100%')
          .clip(true);
        }
        .width('100%').height('100%');

        this.overlays();
      }
      .width('100%').height('100%')
      .backgroundColor(musicPageBg(this.appDark))
      .clip(true)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => {
      this.navStack = ctx.pathStack;
    })
    .onBackPressed((): boolean => collapseFloatingVideo() || this.onBack())
    .width('100%').height('100%');
  }
}
