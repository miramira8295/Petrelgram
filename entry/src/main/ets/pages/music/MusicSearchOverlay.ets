import { MusicTrack, trackKeyOf } from '../../util/musicTrackModel';
import { musicDividerColor, musicPageBg, musicSoftFill } from '../../util/musicCenterStyle';
import { MUSIC_ROW_FORMAT, MusicTrackRow, musicRowKey } from './MusicTrackRow';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { str } from '../../util/strings';

// 搜索层 V8：连续不透明底面（去掉全屏玻璃雾白）、清空按钮、
// 严格保留三段顺序（@music_v1bot 手动 → @LyBot 自动 → 聊天曲库分页）。

@Component
struct MusicChatBotRow {
  @Prop index: number;
  @Prop label: string;
  @Prop fetching: boolean;
  onTap: () => void = (): void => {};

  build() {
    Column() {
      Row({ space: 10 }) {
        Text(`${this.index + 1}`)
          .width(22).fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        Text(this.label)
          .fontSize(14.5).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1);
        if (this.fetching) {
          LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
        } else {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
        }
      }
      .width('100%').constraintSize({ minHeight: 50 })
      .padding({ top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onTap(); });
      Column().width('100%').height(0.5).backgroundColor(musicDividerColor());
    }
    .width('100%');
  }
}

@Component
export struct MusicSearchOverlay {
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @Prop query: string;
  @Prop tracks: MusicTrack[];
  @Prop loading: boolean;
  @Prop botTracks: MusicTrack[];
  @Prop botLoading: boolean;
  @Prop botName: string;
  @Prop chatBotName: string;
  @Prop chatLabels: string[];
  @Prop chatBusy: boolean;
  @Prop chatError: string;
  @Prop chatFetching: number;
  @Prop playingKey: string;
  @Prop playing: boolean;
  @Prop topInset: number;
  @Prop bottomInset: number;
  onQueryChange: (query: string) => void = (): void => {};
  onClose: () => void = (): void => {};
  onPlay: (index: number) => void = (): void => {};
  onPlayBot: (index: number) => void = (): void => {};
  onChatSearch: () => void = (): void => {};
  onChatPick: (index: number) => void = (): void => {};
  onLoadMore: () => void = (): void => {};

  private chatActionLabel(): Resource {
    if (this.chatError !== '') {
      return $r('app.string.mc_search_chatbot_retry');
    }
    if (this.chatLabels.length > 0) {
      return $r('app.string.mc_search_chatbot_again');
    }
    return $r('app.string.mc_search_chatbot_btn');
  }

  @Builder
  sectionHeader(title: string, showSpinner: boolean) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY);
      if (showSpinner) {
        LoadingProgress().width(14).height(14).color(COLOR_TEXT_SECONDARY);
      }
      Column().layoutWeight(1).height(0.5).backgroundColor(musicDividerColor());
    }
    .width('100%')
    .padding({ top: 16, bottom: 6 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  chatBotBlock() {
    Column({ space: 6 }) {
      Row({ space: 12 }) {
        Stack() {
          Column()
            .width('100%').height('100%')
            .borderRadius(14)
            .backgroundColor(COLOR_PRIMARY)
            .opacity(0.14);
          SymbolGlyph($r('sys.symbol.robot')).fontSize(20).fontColor([COLOR_PRIMARY]);
        }
        .width(43).height(43).borderRadius(14);

        Column({ space: 2 }) {
          Text(this.chatBotName)
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
          Text($r('app.string.mc_search_chatbot_note'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(2).width('100%');
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start);

        Row() {
          if (this.chatBusy) {
            LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
          } else {
            Text(this.chatActionLabel())
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
          }
        }
        .height(44)
        .padding({ left: 10, right: 4 })
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          if (!this.chatBusy) {
            this.onChatSearch();
          }
        });
      }
      .width('100%')
      .padding({ top: 10, bottom: 8 })
      .alignItems(VerticalAlign.Center);

      if (this.chatError !== '') {
        Text(this.chatError)
          .fontSize(12.5).fontColor($r('app.color.dc_err'))
          .lineHeight(18).width('100%')
          .padding({ bottom: 6 });
      }
    }
    .width('100%');
  }

  build() {
    Column() {
      // 顶部搜索栏
      Row({ space: 10 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(18).fontColor([COLOR_TEXT_SECONDARY]);
          TextInput({ text: this.query, placeholder: $r('app.string.mc_search_placeholder') })
            .layoutWeight(1).height(44)
            .backgroundColor(Color.Transparent)
            .borderRadius(0)
            .padding(0)
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
            .enterKeyType(EnterKeyType.Search)
            .defaultFocus(true)
            .onChange((value: string): void => { this.onQueryChange(value); });
          if (this.query !== '') {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                .fontSize(17).fontColor([COLOR_TEXT_SECONDARY]);
            }
            .width(40).height(44)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .onClick((): void => { this.onQueryChange(''); });
          }
        }
        .layoutWeight(1).height(46)
        .borderRadius(23)
        .backgroundColor(musicSoftFill())
        .padding({ left: 14, right: 6 })
        .alignItems(VerticalAlign.Center);

        Row() {
          Text($r('app.string.cancel'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .constraintSize({ minHeight: 44 })
        .padding({ left: 6, right: 6 })
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .onClick((): void => { this.onClose(); });
      }
      .width('100%')
      .padding({ left: 18, right: 16, top: this.topInset + 8, bottom: 8 });

      // 列表主体
      List() {
        if (this.query.trim() === '') {
          ListItem() {
            Text(str('mc_search_intro', this.botName, this.chatBotName))
              .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
              .lineHeight(20).width('100%')
              .padding({ top: 6, bottom: 4 });
          }
          ListItem() {
            this.sectionHeader(str('mc_search_all_count', this.tracks.length), this.loading);
          }
          if (this.tracks.length === 0 && !this.loading) {
            ListItem() {
              Column({ space: 10 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.music_fill'))
                    .fontSize(26).fontColor([$r('app.color.icon_secondary')]);
                }
                .width(56).height(56).borderRadius(18)
                .backgroundColor(musicSoftFill())
                .justifyContent(FlexAlign.Center);
                Text($r('app.string.mc_library_empty'))
                  .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                  .margin({ top: 4 });
                Text($r('app.string.mc_search_library_empty_sub'))
                  .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
                  .textAlign(TextAlign.Center);
              }
              .width('100%')
              .padding({ top: 48, bottom: 32 })
              .alignItems(HorizontalAlign.Center);
            }
          }
          ForEach(this.tracks, (track: MusicTrack, index: number): void => {
            ListItem() {
              MusicTrackRow({
                track: track,
                index: -1,
                active: trackKeyOf(track) === this.playingKey,
                playing: this.playing,
                trailing: MUSIC_ROW_FORMAT,
                showDivider: index > 0,
                onTap: (): void => { this.onPlay(index); }
              });
            }
          }, musicRowKey);
        } else {
          // ── 一、会话式机器人（手点才搜）──
          ListItem() {
            this.chatBotBlock();
          }
          ForEach(this.chatLabels, (label: string, index: number): void => {
            ListItem() {
              MusicChatBotRow({
                index: index,
                label: label,
                fetching: this.chatFetching === index,
                onTap: (): void => { this.onChatPick(index); }
              });
            }
          }, (label: string, index: number): string => `cb_${index}_${label}`);

          // ── 二、LyBot（内联，随输入自动搜）──
          if (this.botLoading || this.botTracks.length > 0) {
            ListItem() {
              this.sectionHeader(str('mc_search_bot_section', this.botName), this.botLoading);
            }
            ListItem() {
              Text($r('app.string.mc_search_bot_note'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                .lineHeight(19).width('100%')
                .padding({ bottom: 4 });
            }
          }
          ForEach(this.botTracks, (track: MusicTrack, index: number): void => {
            ListItem() {
              MusicTrackRow({
                track: track,
                index: -1,
                active: trackKeyOf(track) === this.playingKey,
                playing: this.playing,
                trailing: MUSIC_ROW_FORMAT,
                showDivider: index > 0,
                onTap: (): void => { this.onPlayBot(index); }
              });
            }
          }, musicRowKey);

          // ── 三、聊天曲库（唯一分页段）──
          ListItem() {
            this.sectionHeader(str('mc_search_library_count', this.tracks.length), this.loading);
          }
          if (this.tracks.length === 0 && !this.loading) {
            ListItem() {
              Text(str('mc_search_empty', this.query))
                .fontSize(14).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center)
                .width('100%').padding({ top: 20, bottom: 20 });
            }
          }
          ForEach(this.tracks, (track: MusicTrack, index: number): void => {
            ListItem() {
              MusicTrackRow({
                track: track,
                index: -1,
                active: trackKeyOf(track) === this.playingKey,
                playing: this.playing,
                trailing: MUSIC_ROW_FORMAT,
                showDivider: index > 0,
                onTap: (): void => { this.onPlay(index); }
              });
            }
          }, musicRowKey);
        }
      }
      .width('100%').layoutWeight(1)
      .padding({ left: 20, right: 20, bottom: this.bottomInset + 20 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onReachEnd((): void => { this.onLoadMore(); });
    }
    .width('100%').height('100%')
    .backgroundColor(musicPageBg(this.appDark));
  }
}
