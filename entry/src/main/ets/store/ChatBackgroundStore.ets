import { fileIo } from '@kit.CoreFileKit';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { ChatStore } from './ChatStore';
import { ChatThemeStore } from './ChatThemeStore';
import { fillColorsOf, objectOrNull } from '../util/backgroundPresentation';
import { inflateTgvIfNeeded } from '../util/gunzipTgs';
import {
  KEY_APP_BG_DARK, KEY_APP_BG_LIGHT, KEY_APP_BG_STATE_DARK, KEY_APP_BG_STATE_LIGHT,
  KEY_CHAT_BG_SNAP_DARK, KEY_CHAT_BG_SNAP_LIGHT, KEY_LOCAL_BG_DARK, KEY_LOCAL_BG_LIGHT, setString
} from './AppSettings';
import { localWallpaperWins } from '../util/localWallpaper';
import { logE, logI } from '../util/log';

// Everything the chat surface needs to paint its background. One immutable
// snapshot instead of the nine separate page state variables this replaces.
export interface ChatBackgroundState {
  custom: boolean;        // false = fall back to the app's chat_bg resource
  colors: string[];       // gradient fill, empty when the background is an image
  angle: number;          // gradient rotation, degrees
  path: string;           // local file once downloaded, '' while pending
  imageOpacity: number;   // pattern intensity, 1 for plain wallpapers
  dimming: number;        // 0..1, applied over the image in dark mode
  // Preserved for TDLib/serialized-state compatibility; never applied by wallpaper rendering.
  blurred: boolean;
  bubbleOutColor: string; // outgoing bubble tint carried by a chat theme
  // A pattern is a small tileable motif drawn over the fill; a photo wallpaper
  // is a single image that covers the surface. They need different fits, so the
  // renderer has to be able to tell them apart.
  isPattern: boolean;
}

// TdObject 的 background → 我们的 ChatBackgroundState。
//
// 【为什么抽出来】APP 壁纸槽位选**原生壁纸**时要走同一段转换：那条路不经过本
// store（Telegram 协议里根本没有「APP 背景」这个概念，它只能是本机设置），但必须
// 得到**一模一样**的状态——否则同一张壁纸在聊天里和在主界面上会长得不一样。
//
// 返回里 state.path 恒为 ''：文档要异步下载，由调用方拿 file 自己去取。
// themeName 非空表示这是 backgroundTypeChatTheme，那条路要走主题解析而不是壁纸。
// state 为 null 表示这个 background 画不出任何东西（既没有填充也没有文档）。
export interface BackgroundStateResult {
  state: ChatBackgroundState | null;
  file: TdObject | null;
  fileId: number;
  typeName: string;
  themeName: string;
}

export function backgroundStateOf(chatBackground: TdObject): BackgroundStateResult {
  // Chat.background 是包着可复用 background 对象的 chatBackground；裸的
  // background 也接受，保持接口兼容。
  const nested = objectOrNull(chatBackground['background']);
  const background = nested !== null ? nested : chatBackground;
  const type = objectOrNull(background['type']);
  if (type === null) {
    return { state: null, file: null, fileId: 0, typeName: '', themeName: '' };
  }
  const typeName: string = (type['@type'] as string | undefined) ?? '';
  if (typeName === 'backgroundTypeChatTheme') {
    return {
      state: null, file: null, fileId: 0, typeName,
      themeName: (type['theme_name'] as string | undefined) ?? ''
    };
  }
  let fill: TdObject | null = null;
  let pattern: boolean = false;
  if (typeName === 'backgroundTypeFill' || typeName === 'backgroundTypePattern') {
    fill = objectOrNull(type['fill']);
    pattern = typeName === 'backgroundTypePattern';
  }
  const colors: string[] = fillColorsOf(fill);
  const angle: number = fill !== null
    ? ((fill['rotation_angle'] as number | undefined) ?? 180) : 180;
  const document = objectOrNull(background['document']);
  const file = document !== null ? objectOrNull(document['document']) : null;
  const fileId: number = file !== null ? ((file['id'] as number | undefined) ?? 0) : 0;
  if (colors.length === 0 && fileId === 0) {
    return { state: null, file: null, fileId: 0, typeName, themeName: '' };
  }
  const dimming: number = Math.max(0, Math.min(
    1, ((chatBackground['dark_theme_dimming'] as number | undefined) ?? 0) / 100
  ));
  const blurred: boolean = typeName === 'backgroundTypeWallpaper' &&
    ((type['is_blurred'] as boolean | undefined) ?? false);
  let imageOpacity: number = 1;
  if (pattern) {
    const intensity: number = Math.abs((type['intensity'] as number | undefined) ?? 50);
    imageOpacity = Math.max(0.08, Math.min(1, intensity / 100));
  }
  return {
    state: {
      custom: true, colors, angle, path: '',
      imageOpacity, dimming, blurred, bubbleOutColor: '', isPattern: pattern
    },
    file, fileId, typeName, themeName: ''
  };
}

// 此刻仍被某个壁纸槽位引用着的本机图片路径。
//
// 上传过的壁纸是**共用的**：同一张图可以同时给多个槽位用，不必重传（用户要求）。
// 因此换图/移除时不能再无条件删旧文件——那张图可能正被别的槽位引用着。调用方拿这
// 份清单配合 util/localWallpaper.wallpaperFileStillUsed 判断，**先写入新值再判断**，
// 这样本槽位的旧引用已经解除、只剩别人的。
export function referencedWallpaperPaths(): string[] {
  const out: string[] = [];
  for (const key of [KEY_APP_BG_STATE_LIGHT, KEY_APP_BG_STATE_DARK]) {
    const st: ChatBackgroundState | null = parseSnapshot(AppStorage.get<string>(key) ?? '');
    if (st !== null && st.path !== '') {
      out.push(st.path);
    }
  }
  for (const key of [KEY_LOCAL_BG_LIGHT, KEY_LOCAL_BG_DARK]) {
    const p: string = AppStorage.get<string>(key) ?? '';
    if (p !== '') {
      out.push(p);
    }
  }
  return out;
}

export function emptyChatBackground(): ChatBackgroundState {
  return {
    custom: false, colors: [], angle: 180, path: '',
    imageOpacity: 1, dimming: 0, blurred: false, bubbleOutColor: '', isPattern: false
  };
}

// 本机自选壁纸画出来是什么样。
//
// **渲染和设置页的缩略图必须用同一个构造。**原来只有 applyDefault 里有这三行，
// 设置页的四行缩略图则只读了账号默认快照——用户给「聊天浅色/聊天深色」传了自己
// 的图之后，那两行的缩略图一直是空的（真机实报）。两处各写一遍必然跑偏，所以
// 收成一个函数。
//
// 本机图保持原图，不再提供背景模糊。
export function localWallpaperState(path: string): ChatBackgroundState {
  return {
    custom: true, colors: [], angle: 180, path: path,
    imageOpacity: 1, dimming: 0, blurred: false, bubbleOutColor: '', isPattern: false
  };
}

// 四槽位版本以前，APP 浅/深背景只存一条裸文件路径。升级后渲染只读序列化状态，
// 若不迁移，原来设置过的背景会像被清空一样消失。迁移成功后清掉旧键，否则用户
// 日后在新界面点“重置”，下一次冷启动又会被旧路径复活。
export function migrateLegacyAppWallpaperStates(): void {
  migrateLegacyAppWallpaper(KEY_APP_BG_LIGHT, KEY_APP_BG_STATE_LIGHT);
  migrateLegacyAppWallpaper(KEY_APP_BG_DARK, KEY_APP_BG_STATE_DARK);
}

function migrateLegacyAppWallpaper(legacyKey: string, stateKey: string): void {
  const legacyPath: string = AppStorage.get<string>(legacyKey) ?? '';
  if (legacyPath === '') {
    return;
  }
  const current: string = AppStorage.get<string>(stateKey) ?? '';
  if (current === '') {
    setString(stateKey, serialiseSnapshot(localWallpaperState(legacyPath)));
  }
  setString(legacyKey, '');
}

type Listener = (state: ChatBackgroundState) => void;

// The last fully-resolved account-default background, remembered process-wide
// so a freshly opened ChatPage can seed its initial `chatBg` from it instead
// of `emptyChatBackground()`. Without this, every chat that resolves to the
// account default (the common case) starts one frame — really, however long
// the getChat round trip takes — on the empty state,
// whose `colors.length === 0` branch paints the near-white `chat_bg` resource
// in light mode. That's the white flash: not a rendering-layer bug, but the
// store's own `subscribe()` synchronously handing a brand-new ChatPage's
// listener the constructor's empty state before `open()` has had a chance to
// resolve anything real.
//
// Keyed by dark/light because the two modes usually resolve to different
// wallpapers; a stale wrong-mode snapshot would itself flash the wrong colors
// for a frame, which is why a mismatch just falls back to empty instead of
// serving the other mode's cache.
let lastDefaultSnapshot: ChatBackgroundState | null = null;
let lastDefaultIsDark: boolean = false;

// Only a state that actually carries something visible (a fill or a path) is
// worth caching — the transient "cleared" state some code paths patch through
// on their way to a real background would otherwise overwrite a good snapshot
// with an empty one and reintroduce exactly the flash this exists to avoid.
function rememberDefaultSnapshot(state: ChatBackgroundState, forDark: boolean): void {
  if (state.colors.length === 0 && state.path === '') {
    return;
  }
  lastDefaultSnapshot = state;
  lastDefaultIsDark = forDark;
  // 同时落盘：进程内的这一份只在本次启动内有效，而白屏恰恰发生在冷启动后
  // 的第一次进入——那时内存里还什么都没有。
  setString(forDark ? KEY_CHAT_BG_SNAP_DARK : KEY_CHAT_BG_SNAP_LIGHT,
    serialiseSnapshot(state));
}

// 手写序列化而不是 JSON：字段就这几个，且 colors 是字符串数组，用制表符分隔
// 比 JSON.parse 后逐字段做类型断言更直白，也不依赖 ArkTS 对 parse 结果的
// 类型处理。颜色值本身是 '#RRGGBB' 形式，不含分隔符。
export function serialiseSnapshot(s: ChatBackgroundState): string {
  return [
    s.colors.join(','), `${s.angle}`, s.path, `${s.imageOpacity}`,
    `${s.dimming}`, s.blurred ? '1' : '0', s.bubbleOutColor,
    s.isPattern ? '1' : '0', s.custom ? '1' : '0'
  ].join('\t');
}

export function parseSnapshot(raw: string): ChatBackgroundState | null {
  if (raw === '') {
    return null;
  }
  const f: string[] = raw.split('\t');
  if (f.length < 9) {
    return null;
  }
  const colors: string[] = f[0] === '' ? [] : f[0].split(',');
  // 空快照没有意义——它正是这套机制要避免的东西。
  if (colors.length === 0 && f[2] === '') {
    return null;
  }
  return {
    custom: f[8] === '1',
    colors,
    angle: Number.parseFloat(f[1]),
    path: f[2],
    imageOpacity: Number.parseFloat(f[3]),
    dimming: Number.parseFloat(f[4]),
    blurred: f[5] === '1',
    bubbleOutColor: f[6],
    isPattern: f[7] === '1'
  };
}

// 账号默认背景被改动时作废快照。设置页直接调 TDLib、不经过本 store，所以
// 改完背景不会触发 patch()/rememberDefaultSnapshot——盘上那份会一直是旧的。
// 不在这里"算出新快照"是因为设置页手里只有用户的选择，真正的 colors/path
// 要等 TDLib 解析回来；作废之后最坏退化成一次空种子（白一下），比拿旧快照
// 画出**错误的背景**要好。下一次打开会话时 patch() 会重新落一份正确的。
export function invalidateDefaultSnapshot(forDark: boolean): void {
  if (lastDefaultSnapshot !== null && lastDefaultIsDark === forDark) {
    lastDefaultSnapshot = null;
  }
  setString(forDark ? KEY_CHAT_BG_SNAP_DARK : KEY_CHAT_BG_SNAP_LIGHT, '');
}

// Returns the last known account-default snapshot for the given mode, or an
// empty background if none has resolved yet (first run) or the cached one is
// for the other color mode.
export function defaultChatBackgroundSnapshot(forDark: boolean): ChatBackgroundState {
  if (lastDefaultSnapshot !== null && lastDefaultIsDark === forDark) {
    return lastDefaultSnapshot;
  }
  // 冷启动：内存里还没有，回读上次落盘的那一份。命中后提到内存，后续
  // 每个会话都走上面那条快路径。
  const key: string = forDark ? KEY_CHAT_BG_SNAP_DARK : KEY_CHAT_BG_SNAP_LIGHT;
  const stored = parseSnapshot(AppStorage.get<string>(key) ?? '');
  if (stored !== null) {
    lastDefaultSnapshot = stored;
    lastDefaultIsDark = forDark;
    return stored;
  }
  return emptyChatBackground();
}

// Inflated .tgv → .svg, remembered for the process.
//

// Resolves the background for one open chat, following the same precedence the
// official client uses: the chat's own background → its theme's background →
// the account default → the installed default for the current light/dark mode.
//
// Extracted from ChatPage, where this logic sat as nine @State variables, four
// TDLib subscriptions wired into aboutToAppear, and a dozen private methods.
// `isDarkMode` is injected rather than read here because determining it needs a
// UI resource context, which a store has no business holding.
export class ChatBackgroundStore {
  private client: TdClient;
  private chats: ChatStore;
  private themes: ChatThemeStore;
  private isDarkMode: () => boolean;

  private chatId: number = 0;
  private state: ChatBackgroundState = emptyChatBackground();
  private listeners: Listener[] = [];
  private unsubs: Array<() => void> = [];

  // Guards async resolution against a newer one having started meanwhile.
  private resolveSeq: number = 0;
  // Last applied background, serialized — avoids re-running identical updates.
  private signature: string = '';
  private fileId: number = 0;
  private fileSeq: number = 0;
  private fileForDark: boolean = false;

  constructor(client: TdClient, chats: ChatStore, themes: ChatThemeStore,
    isDarkMode: () => boolean) {
    this.client = client;
    this.chats = chats;
    this.themes = themes;
    this.isDarkMode = isDarkMode;
  }

  current(): ChatBackgroundState {
    return this.state;
  }

  // Seeds this store's initial state from the last known account-default
  // snapshot (see rememberDefaultSnapshot above), before the first
  // subscribe() call synchronously hands that state to the page. No emit —
  // there are no listeners yet, and open()/refresh() will patch a real
  // (possibly different) state in shortly after regardless. Call this before
  // subscribe(), only for a store that is about to open() the account default
  // (chatId 0, or a chat known to have no specific background/theme).
  seedFromDefault(): void {
    const forDark: boolean = this.isDarkMode();
    const local: string = this.localWallpaperPath(forDark);
    if (local !== '') {
      this.state = localWallpaperState(local);
      return;
    }
    this.state = defaultChatBackgroundSnapshot(forDark);
  }

  subscribe(listener: Listener): () => void {
    this.listeners = [...this.listeners, listener];
    listener(this.state);
    return (): void => {
      this.listeners = this.listeners.filter((l: Listener): boolean => l !== listener);
    };
  }

  private emit(): void {
    for (const listener of this.listeners) {
      listener(this.state);
    }
  }

  private patch(next: ChatBackgroundState, persistDefault: boolean = true): void {
    this.state = next;
    // Only remember this as "the account default" when this chat has no
    // background/theme of its own and this update isn't a local-only override.
    if (persistDefault && !this.hasSpecificBackground()) {
      rememberDefaultSnapshot(next, this.isDarkMode());
    }
    this.emit();
  }

  // ArkTS forbids object spread (arkts-no-spread), so field-wise copy it is.
  private cloned(): ChatBackgroundState {
    return {
      custom: this.state.custom,
      colors: this.state.colors,
      angle: this.state.angle,
      path: this.state.path,
      imageOpacity: this.state.imageOpacity,
      dimming: this.state.dimming,
      blurred: this.state.blurred,
      bubbleOutColor: this.state.bubbleOutColor,
      isPattern: this.state.isPattern
    };
  }

  private patchBubbleColor(color: string): void {
    // 2026-11-06 主题切换专项：refresh() 会无条件用 '' 重置主题气泡色。若当前本来就是
    // ''（没套主题的普通会话，占绝大多数），patch() 依然 cloned()+emit()，订阅端拿到
    // 「值完全没变」的新对象后照样 bump chatBackgroundRevision，于是每次深浅色切换都
    // 白跑一轮 preparedMessageCache 失效 + 可见行重算。这里只比较气泡色这一个字段：
    // 值相同就不广播；最终状态与原来逐字段一致，不改变主题生效时机。
    if (this.state.bubbleOutColor === color) {
      return;
    }
    const next: ChatBackgroundState = this.cloned();
    next.bubbleOutColor = color;
    this.patch(next);
  }

  private patchPath(path: string): void {
    const next: ChatBackgroundState = this.cloned();
    next.path = path;
    this.patch(next);
  }

  open(chatId: number): void {
    this.close();
    this.chatId = chatId;
    this.unsubs = [
      this.client.onUpdate('updateChatBackground', (u: TdObject): void => {
        if ((u['chat_id'] as number | undefined) !== this.chatId) {
          return;
        }
        ++this.resolveSeq;
        const background = objectOrNull(u['background']);
        if (background !== null) {
          this.applyBackground(background);
        } else {
          this.applyDefault();
        }
      }),
      this.client.onUpdate('updateChatTheme', (u: TdObject): void => {
        if ((u['chat_id'] as number | undefined) !== this.chatId) {
          return;
        }
        const seq: number = ++this.resolveSeq;
        const themeName: string = (u['theme_name'] as string | undefined) ?? '';
        if (themeName === '') {
          const specific = this.chats.entryOf(this.chatId)?.background ?? null;
          if (specific !== null) {
            this.applyBackground(specific);
          } else {
            this.applyDefault();
          }
        } else {
          this.applyTheme(themeName, seq);
        }
      }),
      this.client.onUpdate('updateDefaultBackground', (u: TdObject): void => {
        const forDarkTheme: boolean = (u['for_dark_theme'] as boolean | undefined) ?? false;
        if (forDarkTheme !== this.isDarkMode() || this.hasSpecificBackground()) {
          return;
        }
        const local: string = this.localWallpaperPath(forDarkTheme);
        if (localWallpaperWins(this.hasSpecificBackground(), local)) {
          return;
        }
        ++this.resolveSeq;
        const background = objectOrNull(u['background']);
        if (background !== null) {
          this.applyBackground(background);
        } else {
          this.applySystemDefault(forDarkTheme);
        }
      }),
      this.client.onUpdate('updateFile', (u: TdObject): void => {
        const file = u['file'] as TdObject | undefined;
        if (file !== undefined) {
          this.applyFile(file);
        }
      })
    ];
    this.refresh();
  }

  close(): void {
    for (const unsub of this.unsubs) {
      unsub();
    }
    this.unsubs = [];
    this.resolveSeq++;
    this.fileSeq++;
    this.signature = '';
    this.fileId = 0;
    this.chatId = 0;
  }

  refresh(): void {
    // Zero denotes the account default, never a real TDLib chat. Resolve from
    // ChatStore immediately and keep the existing default/file subscriptions.
    if (this.chatId === 0) {
      ++this.resolveSeq;
      this.applyDefault();
      return;
    }
    // Reset the theme bubble tint; the theme path re-derives it in the same
    // tick when this chat still carries a theme.
    this.patchBubbleColor('');
    const cached = this.chats.entryOf(this.chatId);
    if (cached?.background !== null && cached?.background !== undefined) {
      this.applyBackground(cached.background);
    }
    const seq: number = ++this.resolveSeq;
    const request: TdRequest = { '@type': 'getChat' };
    request['chat_id'] = this.chatId;
    this.client.send(request).then((chat: TdObject): void => {
      if (seq !== this.resolveSeq) {
        return;
      }
      const background = objectOrNull(chat['background']);
      const themeName: string = (chat['theme_name'] as string | undefined) ?? '';
      if (background !== null || themeName === '') {
        if (background !== null) {
          this.applyBackground(background);
        } else {
          this.applyDefault();
        }
      } else {
        this.applyTheme(themeName, seq);
      }
    }).catch((error: TdError): void => {
      logE(`ChatBackgroundStore getChat failed: ${error.message}`);
    });
  }

  // A background already carried by a cached ChatEntry — the page hands this in
  // when it refreshes header identity, saving a round trip.
  applyKnownBackground(background: TdObject | null): void {
    ++this.resolveSeq;
    this.applyBackground(background);
  }

  private hasSpecificBackground(): boolean {
    const entry = this.chats.entryOf(this.chatId);
    return entry !== undefined && (entry.background !== null || entry.themeName !== '');
  }

  // The image for a background is always the full document.
  //
  // Patterns used to take the thumbnail instead, and that is what made them
  // render at the wrong scale: the thumbnail is a picker-sized raster of the
  // whole motif sheet, so stretching it across the screen scales the motif up by
  // whatever the viewport/thumbnail ratio happens to be. No objectFit fixes a
  // source that is already the wrong thing. The real document is a .tgv —
  // gzipped SVG — which inflateIfPattern() unpacks below; being a vector it
  // scales exactly.
  private documentFile(background: TdObject): TdObject | null {
    const document = objectOrNull(background['document']);
    if (document === null) {
      return null;
    }
    return objectOrNull(document['document']);
  }

  // Pattern documents arrive as .tgv (gzipped SVG), which ArkUI's Image cannot
  // read. Inflate once next to the download and hand back the .svg path; the
  // file is regenerated if TDLib's cache ever drops it.
  private async inflateIfPattern(path: string): Promise<string> {
    // 与 APP 壁纸槽位共用同一份实现，见 util/gunzipTgs。
    return inflateTgvIfNeeded(path);
  }

  private localPathOf(file: TdObject): string {
    const local = objectOrNull(file['local']);
    if (local === null ||
      !((local['is_downloading_completed'] as boolean | undefined) ?? false)) {
      return '';
    }
    return (local['path'] as string | undefined) ?? '';
  }

  private isFileTargetCurrent(id: number, seq: number, forDark: boolean): boolean {
    return id !== 0 &&
      id === this.fileId &&
      seq === this.fileSeq &&
      forDark === this.isDarkMode() &&
      !localWallpaperWins(this.hasSpecificBackground(), this.localWallpaperPath(forDark));
  }

  private applyFile(file: TdObject, expectedSeq?: number): void {
    const id: number = (file['id'] as number | undefined) ?? 0;
    const seq: number = expectedSeq !== undefined ? expectedSeq : this.fileSeq;
    if (!this.isFileTargetCurrent(id, seq, this.fileForDark)) {
      return;
    }
    const path: string = this.localPathOf(file);
    if (path !== '' && path !== this.state.path) {
      this.usePath(path, id, seq, this.fileForDark);
    }
  }

  // Inflation is async, so a background or theme switch in the meantime must win:
  // fileId, fileSeq, mode, and local override are re-checked before patching.
  private usePath(path: string, id: number, seq: number, forDark: boolean): void {
    logI(`[ChatBackground] usePath id=${id} seq=${seq} path=${path}`);
    if (!this.isFileTargetCurrent(id, seq, forDark)) {
      return;
    }
    if (!path.endsWith('.tgv')) {
      this.patchPath(path);
      return;
    }
    this.inflateIfPattern(path).then((usable: string): void => {
      const match: boolean = this.isFileTargetCurrent(id, seq, forDark);
      logI(`[ChatBackground] inflate id=${id} seq=${seq} usable=${usable} match=${match}`);
      if (usable !== '' && match) {
        this.patchPath(usable);
      }
    });
  }

  private requestFile(file: TdObject): void {
    const id: number = (file['id'] as number | undefined) ?? 0;
    const seq: number = ++this.fileSeq;
    const forDark: boolean = this.isDarkMode();
    this.fileId = id;
    this.fileForDark = forDark;
    if (id <= 0) {
      return;
    }
    const localPath: string = this.localPathOf(file);
    if (localPath !== '') {
      logI(`[ChatBackground] chat=${this.chatId} file=${id} seq=${seq} cached=true`);
      this.usePath(localPath, id, seq, forDark);
      return;
    }
    logI(`[ChatBackground] chat=${this.chatId} file=${id} seq=${seq} download=true`);
    const request: TdRequest = { '@type': 'downloadFile' };
    request['file_id'] = id;
    request['priority'] = 1;
    request['offset'] = 0;
    request['limit'] = 0;
    request['synchronous'] = false;
    this.client.send(request).then((downloaded: TdObject): void => {
      this.applyFile(downloaded, seq);
    }).catch((error: TdError): void => {
      logE(`ChatBackgroundStore download ${id} failed: ${error.message}`);
    });
  }

  private applyBackground(chatBackground: TdObject | null): void {
    const signature: string =
      chatBackground !== null ? JSON.stringify(chatBackground) : 'none';
    if (signature === this.signature) {
      return;
    }
    this.signature = signature;
    this.fileSeq++;
    this.fileId = 0;
    const bubbleOutColor: string = this.state.bubbleOutColor;
    const cleared: ChatBackgroundState = emptyChatBackground();
    cleared.bubbleOutColor = bubbleOutColor;
    this.patch(cleared);
    if (chatBackground === null) {
      return;
    }

    const parsed: BackgroundStateResult = backgroundStateOf(chatBackground);
    if (parsed.themeName !== '') {
      this.applyTheme(parsed.themeName, ++this.resolveSeq);
      return;
    }
    logI(
      `[ChatBackground] chat=${this.chatId} type=${parsed.typeName}` +
      ` colors=${parsed.state !== null ? parsed.state.colors.length : 0} file=${parsed.fileId}`
    );
    if (parsed.state === null) {
      return;
    }
    const next: ChatBackgroundState = parsed.state;
    next.bubbleOutColor = bubbleOutColor;
    this.patch(next);
    if (parsed.file !== null) {
      this.requestFile(parsed.file);
    }
  }

  // 本机自选壁纸的路径（'' = 没设）。深浅色各一张。
  private localWallpaperPath(forDarkTheme: boolean): string {
    return AppStorage.get<string>(forDarkTheme ? KEY_LOCAL_BG_DARK : KEY_LOCAL_BG_LIGHT) ?? '';
  }

  private applyDefault(): void {
    const forDarkTheme: boolean = this.isDarkMode();
    // 本机自选壁纸插在**账号默认背景之前**：那是用户在这台设备上明确挑的图，
    // 而账号默认多半是服务端下发或从别的端同步来的。会话自己的背景仍然更优先——
    // 走不到这里（applyBackground 已经处理），localWallpaperWins 里再挡一道，
    // 判据与完整推导见 util/localWallpaper。
    const local: string = this.localWallpaperPath(forDarkTheme);
    if (localWallpaperWins(this.hasSpecificBackground(), local)) {
      this.signature = '';
      this.fileId = 0;
      this.fileSeq++;
      this.patch(localWallpaperState(local), false);
      return;
    }
    if (!this.chats.defaultBackgroundKnown(forDarkTheme)) {
      // updateDefaultBackground 还没到（登录后 TDLib 一定会推一次）：先用上次的快照，
      // 等那条更新来了再定，免得先画平底再跳成图。没有快照就是跟随系统的纯色。
      const snapshot: ChatBackgroundState = defaultChatBackgroundSnapshot(forDarkTheme);
      if (snapshot.colors.length === 0 && snapshot.path === '') {
        this.applyBackground(null);
        return;
      }
      // 签名清掉：快照不是 TDLib 对象，之后真正的默认背景到了不能被当成"没变"挡掉。
      this.signature = '';
      this.fileId = 0;
      this.fileSeq++;
      this.patch(snapshot, false);
      return;
    }
    const background = this.chats.defaultBackground(forDarkTheme);
    if (background !== null) {
      this.applyBackground(background);
      return;
    }
    this.applySystemDefault(forDarkTheme);
  }

  // 用户没设过默认背景：画跟随系统明暗的纯色（app.color.chat_bg），**不再**去拿
  // TDLib「已安装背景」里的官方壁纸（2026-09-27 用户定：默认与系统明暗色调统一）。
  // 旧版本留在盘上的快照可能还是那张官方壁纸，这里顺手作废，否则冷启动第一帧
  // seedFromDefault 会先把它画出来。
  private applySystemDefault(forDarkTheme: boolean): void {
    const snapshot: ChatBackgroundState = defaultChatBackgroundSnapshot(forDarkTheme);
    if (snapshot.colors.length > 0 || snapshot.path !== '') {
      invalidateDefaultSnapshot(forDarkTheme);
    }
    logI(`[ChatBackground] chat=${this.chatId} source=system dark=${forDarkTheme}`);
    this.applyBackground(null);
  }

  // theme_name backgrounds live in TDLib's chat theme catalog rather than on
  // Chat.background. TDLib has no getChatThemes request — the list arrives once
  // per connection via updateChatThemes and is cached by ChatThemeStore.
  private applyTheme(themeName: string, seq: number): void {
    if (seq !== this.resolveSeq) {
      return;
    }
    const theme = this.themes.chatThemes().find((item: TdObject): boolean =>
      ((item['name'] as string | undefined) ?? '') === themeName
    );
    if (theme === undefined) {
      this.patchBubbleColor('');
      this.applyBackground(null);
      return;
    }
    const settingsName: string = this.isDarkMode() ? 'dark_settings' : 'light_settings';
    const settings = objectOrNull(theme[settingsName]);
    const bubbleColors: string[] = fillColorsOf(settings !== null
      ? objectOrNull(settings['outgoing_message_fill']) : null);
    this.patchBubbleColor(bubbleColors.length > 0 ? bubbleColors[0] : '');
    this.applyBackground(settings !== null ? objectOrNull(settings['background']) : null);
  }
}

// Resolve the account-default background once at startup so the first chat that
// opens finds the file downloaded and the pattern already inflated, instead of
// paying for both between the tap and the first frame.
//
// chatId 0 matches no chat, so the per-chat updates this store subscribes to
// never fire for it and it settles on the account default — exactly what most
// chats resolve to anyway. It is closed straight after; the work it warms lives
// in TDLib's file cache and in util/gunzipTgs 的解压缓存，两者都是进程级的。
export function preloadDefaultChatBackground(
  client: TdClient, chats: ChatStore, themes: ChatThemeStore, isDarkMode: () => boolean,
  onResolved: (state: ChatBackgroundState) => void = (): void => {}
): void {
  const store = new ChatBackgroundStore(client, chats, themes, isDarkMode);
  const unsub = store.subscribe((state: ChatBackgroundState): void => {
    // A pure-gradient background is fully resolved with no file at all, so
    // waiting for a path would leave those unrasterised forever.
    if (state.path !== '' || state.colors.length > 0) {
      unsub();
      store.close();
      onResolved(state);
    }
  });
  store.open(0);
}
