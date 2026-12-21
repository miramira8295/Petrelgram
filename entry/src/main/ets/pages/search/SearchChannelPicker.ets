import { GlobalSearchStore, SearchRow } from '../../store/GlobalSearchStore';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { getTdClient } from '../../tdkit/Globals';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { SearchChatRow } from './SearchResultRows';

@Component
export struct SearchChannelPicker {
  onPick: (id: number, title: string, avatarPath?: string, initials?: string) => void =
    (_id: number, _title: string, _avatarPath?: string, _initials?: string): void => {};
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @State private query: string = '';
  @State private rows: SearchRow[] = [];
  @State private busy: boolean = true;
  @State private failed: boolean = false;
  @State private searchFocused: boolean = false;
  private store: GlobalSearchStore | null = null;
  private off: (() => void) | null = null;
  private timer: number = -1;
  private pendingSearch: boolean = false;

  @Styles
  clearNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  clearPressedStyle() {
    .opacity(0.68)
    .scale({ x: 0.9, y: 0.9 })
  }

  aboutToAppear(): void {
    const store = new GlobalSearchStore(getTdClient()); this.store = store;
    this.off = store.subscribe((): void => {
      this.rows = (this.query.trim() === '' ? store.joinedChannels : store.results)
        .filter((row: SearchRow): boolean => row.isChannel && row.title !== '');
      this.busy = this.query.trim() === '' ? !store.joinedLoaded :
        (this.pendingSearch || store.searching || store.results.some((row: SearchRow): boolean => row.title === ''));
      this.failed = this.query.trim() === '' ? store.joinedFailed : store.searchFailed;
    });
    store.open();
  }
  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    this.pendingSearch = false;
    this.off?.(); this.store?.close(); this.store = null;
  }
  private search(value: string): void {
    this.query = value;
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    if (value.trim() === '') {
      this.pendingSearch = false;
      this.failed = false;
      this.store?.searchChats('');
      return;
    }
    this.pendingSearch = true;
    this.rows = [];
    this.busy = true;
    this.failed = false;
    this.store?.searchChats('');
    this.timer = setTimeout((): void => {
      this.timer = -1;
      this.pendingSearch = false;
      this.store?.searchChats(value, 'channel');
    }, 300);
  }
  build() {
    Column({ space: 12 }) {
      Text($r('app.string.gs_choose_channel'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY)
        .padding({ left: 18, right: 18 });

      Row({ space: 8 }) {
        if (this.busy) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(COLOR_PRIMARY);
        } else {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(18)
            .fontColor([this.searchFocused ? COLOR_PRIMARY : $r('app.color.home_preview_text')]);
        }
        TextInput({ text: this.query, placeholder: str('gs_search_names') })
          .layoutWeight(1)
          .height(39)
          .fontSize(15.5)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor($r('app.color.home_preview_text'))
          .caretColor(COLOR_PRIMARY)
          .backgroundColor(Color.Transparent)
          .padding(0)
          .borderRadius(0)
          .enterKeyType(EnterKeyType.Search)
          .onFocus((): void => { this.searchFocused = true; })
          .onBlur((): void => { this.searchFocused = false; })
          .onChange((value: string): void => this.search(value));

        if (this.query !== '') {
          Row() {
            SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
              .fontSize(18)
              .fontColor([$r('app.color.home_meta_text')]);
          }
          .width(34)
          .height(34)
          .borderRadius(17)
          .justifyContent(FlexAlign.Center)
          .stateStyles({
            normal: this.clearNormalStyle,
            pressed: this.clearPressedStyle
          })
          .accessibilityText($r('app.string.clear_search'))
          .onClick((): void => { this.search(''); });
        }
      }
      .width('calc(100% - 36vp)')
      .height(45)
      .margin({ left: 18, right: 18 })
      .padding({ left: 14, right: 8 })
      .backgroundColor($r('app.color.home_search_fill'))
      .borderRadius(22.5)
      .border({
        width: this.searchFocused ? 1.2 : 0.8,
        color: this.searchFocused ? COLOR_PRIMARY : $r('app.color.home_search_border')
      })
      .alignItems(VerticalAlign.Center)
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.FastOutSlowIn
      });

      if (this.failed) {
        Text($r('app.string.gs_channel_search_failed'))
          .fontSize(13)
          .fontColor($r('app.color.home_preview_text'))
          .padding({ left: 20, right: 20 });
      }

      if (this.query.trim() === '' && this.rows.length > 0) {
        Row({ space: 12 }) {
          Text($r('app.string.gs_joined_channels'))
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.home_preview_text'));
          Row()
            .layoutWeight(1)
            .height(0.65)
            .backgroundColor($r('app.color.home_row_divider'));
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 2 })
        .alignItems(VerticalAlign.Center);
      }

      List() {
        ForEach(this.rows, (row: SearchRow) => {
          ListItem() {
            SearchChatRow({
              continuousPanel: true,
              chatId: row.chatId,
              title: row.title,
              subtitle: row.subtitle,
              avatarPath: row.avatarPath,
              initials: row.initials,
              query: this.query,
              identity: row.identity
            });
          }.onClick((): void => this.onPick(row.chatId, row.title, row.avatarPath, row.initials));
        }, (row: SearchRow): string => `${row.chatId}:${row.title}:${row.avatarPath}`);
        if ((!this.failed && !this.busy && this.rows.length === 0) || this.rows.length > 0) {
          ListItem() {
            Text(this.rows.length === 0 && !this.busy && !this.failed ? str('gs_no_channels') : str('gs_public_name_limit'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .fontSize(12)
              .lineHeight(18)
              .fontColor($r('app.color.home_meta_text'))
              .padding({ left: 24, right: 24, top: 18, bottom: 16 });
          }
        }
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(4)
      .divider({ strokeWidth: 0.5, color: $r('app.color.home_row_divider'), startMargin: 81, endMargin: 20 })
      .contentEndOffset(this.bottomSafe + 20);
    }
    .padding({ top: 16 })
    .width('100%')
    .height('100%');
  }
}
