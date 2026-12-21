import { SearchHitText } from './SearchHitText';
import { SearchIdentity, MessageMatch, searchHit, searchExcerpt } from '../../util/searchPresentation';
import { AvatarView } from '../chatlist/AvatarView';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, mainCardFill
} from '../../util/theme';
import { isOnlineStatusText } from '../../util/formatUserStatus';
import { str } from '../../util/strings';

// 全局搜索页的结果行（原 GlobalSearchPage 里的 chatRow / msgRow / 媒体格 / downloadRow builder）。
//
// 都是 @Reusable 组件，配 LazyForEach 用：只画。点击、长按菜单、无障碍文本挂在页面的
// ListItem / GridItem 上，闭包随行 key 重建。行内按钮的回调只报 id——回调是普通成员，
// 跟着节点进出复用池、不随新的一行更新，攥行对象就会拿到上一行。
//
// 按压态留在行里：原来就是行自己的 stateStyles 叠在卡片 / ListItem 的底色之上，保持同样的叠法。

function membershipLabel(joined: boolean | undefined): string {
  if (joined === undefined) { return ''; }
  return str(joined ? 'gs_member_joined' : 'gs_member_not_joined');
}

// 会话 / 频道结果的一行。
@Reusable
@Component
export struct SearchChatRow {
  @Require @Prop query: string = '';
  @Prop identity: SearchIdentity | undefined = undefined;
  @Prop chatId: number = 0;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop avatarPath: string = '';
  @Prop initials: string = '';
  @Prop savedMessages: boolean = false;
  @Prop opening: boolean = false;
  @Prop wallpaperOn: boolean = false;
  @Prop continuousPanel: boolean = false;
  @Prop compactPaddingRight: boolean = false;

  @Styles
  normalStyle() {
    .backgroundColor(this.continuousPanel ? Color.Transparent : mainCardFill(this.wallpaperOn, false))
  }

  @Styles
  pressedStyle() {
    .backgroundColor(mainCardFill(this.wallpaperOn, true))
  }

  build() {
    Row({ space: 13 }) {
      AvatarView({
        avatarPath: this.avatarPath, initials: this.initials, colorSeed: this.chatId, avatarSize: 48,
        savedMessages: this.savedMessages
      });
      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Row({ space: 5 }) {
            SearchHitText({
              text: this.title !== '' ? this.title : '…',
              query: this.query,
              textSize: 16,
              lines: 1,
              baseWeight: FontWeight.Medium,
              highlightBg: true
            })
              .flexShrink(1);
            if (this.identity?.kind === 'channel') {
              SymbolGlyph($r('sys.symbol.speaker_wave_2'))
                .fontSize(14)
                .fontColor([$r('app.color.home_preview_text')]);
            } else if (this.identity?.kind === 'group') {
              SymbolGlyph($r('sys.symbol.person_2'))
                .fontSize(14)
                .fontColor([$r('app.color.home_preview_text')]);
            }
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center);

          if (this.identity?.joined !== undefined && (this.query ?? '').trim() !== '') {
            Text(membershipLabel(this.identity?.joined))
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        if ((this.identity?.usernames.length ?? 0) > 0 && (this.query ?? '').trim() !== '') {
          SearchHitText({
            text: this.identity?.usernames.map((name: string): string => '@' + name).join(' · ') ?? '',
            query: this.query,
            textSize: 13.5,
            lines: 2,
            color: COLOR_TEXT_SECONDARY,
            highlightBg: true,
            lineHeightVp: 19
          });
        }

        if (this.subtitle !== '' && ((this.query ?? '').trim() === '' ||
          (this.identity?.usernames.length ?? 0) === 0 || this.identity?.kind === 'user')) {
          if (isOnlineStatusText(this.subtitle)) {
            Row({ space: 5 }) {
              Circle({ width: 6, height: 6 })
                .fill($r('app.color.home_online_dot'));
              Text(this.subtitle)
                .fontSize(13.5)
                .fontColor($r('app.color.home_online_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .alignItems(VerticalAlign.Center);
          } else {
            Text(this.subtitle)
              .fontSize(13.5)
              .fontColor($r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      if (this.opening) {
        LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 20, right: this.compactPaddingRight ? 4 : 20, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle });
  }
}

// 消息结果的一行。时间标签由页面算好传进来（页面持有「现在」的基准秒）。
@Reusable
@Component
export struct SearchMessageRow {
  @Require @Prop query: string = '';
  @Prop match: MessageMatch | undefined = undefined;
  @Prop chatId: number = 0;
  @Prop chatTitle: string = '';
  @Prop chatKind: string = '';
  @Prop avatarPath: string = '';
  @Prop initials: string = '';
  @Prop preview: string = '';
  @Prop timeLabel: string = '';
  @Prop opening: boolean = false;
  @Prop wallpaperOn: boolean = false;
  @Prop continuousPanel: boolean = false;

  private matchReasonLabel(): string {
    const q: string = (this.query ?? '').trim();
    if (q === '') {
      return '';
    }
    const bodyHit: boolean = searchHit(this.match?.body ?? '', q);
    const fileHit: boolean = searchHit(this.match?.fileName ?? '', q);
    if (fileHit) {
      return [bodyHit ? str('gs_hit_message') : '', str('gs_hit_filename')]
        .filter((label: string): boolean => label !== '').join(' · ');
    }
    if (!bodyHit) {
      return str('gs_hit_message');
    }
    return '';
  }

  @Styles
  normalStyle() {
    .backgroundColor(this.continuousPanel ? Color.Transparent : mainCardFill(this.wallpaperOn, false))
  }

  @Styles
  pressedStyle() {
    .backgroundColor(mainCardFill(this.wallpaperOn, true))
  }

  build() {
    Row({ space: 13 }) {
      AvatarView({ avatarPath: this.avatarPath, initials: this.initials, colorSeed: this.chatId, avatarSize: 44 })
        .margin({ top: 2 });
      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Row({ space: 5 }) {
            Text(this.chatTitle !== '' ? this.chatTitle : '...')
              .fontSize(15.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1);
            if (this.chatKind === 'channel') {
              SymbolGlyph($r('sys.symbol.speaker_wave_2'))
                .fontSize(13.5)
                .fontColor([$r('app.color.home_preview_text')]);
            } else if (this.chatKind === 'group') {
              SymbolGlyph($r('sys.symbol.person_2'))
                .fontSize(13.5)
                .fontColor([$r('app.color.home_preview_text')]);
            }
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center);

          if (this.opening) {
            LoadingProgress().width(16).height(16).color(COLOR_PRIMARY);
          } else {
            Text(this.timeLabel)
              .fontSize(12)
              .fontColor($r('app.color.home_meta_text'));
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        SearchHitText({
          text: searchExcerpt(this.match?.body || this.preview, this.query, 22),
          query: this.match?.body ? this.query : '',
          textSize: 14,
          color: $r('app.color.home_preview_text'),
          highlightBg: true,
          lineHeightVp: 20
        });

        if (this.match !== undefined && this.match.fileName !== '') {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.doc_text'))
              .fontSize(14)
              .fontColor([COLOR_PRIMARY]);
            SearchHitText({
              text: searchExcerpt(this.match.fileName, this.query, 18),
              query: this.query,
              textSize: 13,
              lines: 2,
              color: $r('app.color.home_preview_text'),
              highlightBg: true,
              lineHeightVp: 18
            })
              .layoutWeight(1);
          }
          .width('100%')
          .alignItems(VerticalAlign.Center);
        }

        if (this.matchReasonLabel() !== '') {
          Text(this.matchReasonLabel())
            .fontSize(11.5)
            .fontColor(COLOR_PRIMARY);
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 20, right: 20, top: 13, bottom: 13 })
    .constraintSize({ minHeight: 68 })
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle });
  }
}

// 媒体 tab 宫格的一格。
@Reusable
@Component
export struct SearchMediaCell {
  @Prop thumbPath: string = '';
  @Prop isVideo: boolean = false;
  @Prop duration: string = '';
  @Prop wallpaperOn: boolean = false;

  @Styles
  normalStyle() {
    .opacity(1)
  }

  @Styles
  pressedStyle() {
    .opacity(0.82)
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.thumbPath !== '') {
        Image(`file://${this.thumbPath}`).draggable(false)
          .width('100%').height('100%').objectFit(ImageFit.Cover);
      } else {
        Column().width('100%').height('100%').backgroundColor(mainCardFill(this.wallpaperOn, true));
      }
      if (this.isVideo) {
        Row({ space: 3 }) {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(10).fontColor([Color.White]);
          Text(this.duration).fontSize(11).fontColor(Color.White);
        }
        .backgroundColor('#00000066').borderRadius(8)
        .padding({ left: 5, right: 5, top: 1, bottom: 1 })
        .margin({ right: 4, bottom: 4 });
      }
    }
    .width('100%').aspectRatio(1)
    .clip(true)
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle });
  }
}

// 应用（小程序机器人）结果的一行。「打开」键只是样式，点击在页面的 ListItem 上。
@Reusable
@Component
export struct SearchAppRow {
  @Require @Prop query: string = '';
  @Prop identity: SearchIdentity | undefined = undefined;
  @Prop userId: number = 0;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop avatarPath: string = '';
  @Prop initials: string = '';
  @Prop opening: boolean = false;
  @Prop wallpaperOn: boolean = false;
  @Prop continuousPanel: boolean = false;

  @Styles
  normalStyle() {
    .backgroundColor(this.continuousPanel ? Color.Transparent : mainCardFill(this.wallpaperOn, false))
  }

  @Styles
  pressedStyle() {
    .backgroundColor(mainCardFill(this.wallpaperOn, true))
  }

  build() {
    Row({ space: 13 }) {
      AvatarView({ avatarPath: this.avatarPath, initials: this.initials, colorSeed: this.userId, avatarSize: 48 });
      Column({ space: 3 }) {
        SearchHitText({
          text: this.title !== '' ? this.title : '…',
          query: this.query,
          textSize: 16,
          lines: 1,
          baseWeight: FontWeight.Medium,
          highlightBg: true
        });
        if ((this.identity?.usernames.length ?? 0) > 0 && (this.query ?? '').trim() !== '') {
          SearchHitText({
            text: this.identity?.usernames.map((name: string): string => '@' + name).join(' · ') ?? '',
            query: this.query,
            textSize: 13.5,
            lines: 2,
            color: COLOR_TEXT_SECONDARY,
            highlightBg: true,
            lineHeightVp: 19
          });
        }
        if (this.identity?.joined !== undefined && (this.query ?? '').trim() !== '') {
          Text(membershipLabel(this.identity?.joined))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
        }
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontSize(13.5)
            .fontColor($r('app.color.home_preview_text'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      Row() {
        if (this.opening) {
          LoadingProgress().width(16).height(16).color(COLOR_PRIMARY);
        } else {
          Text($r('app.string.open'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
      }
      .width(61)
      .height(32)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.search_chip_bg'))
      .borderRadius(16);
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 20, right: 20, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle });
  }
}

// 搜索首页「常用联系人」横排的一格。点击和按压态在页面的 ListItem 上。
@Reusable
@Component
export struct SearchFrequentCell {
  @Prop chatId: number = 0;
  @Prop title: string = '';
  @Prop avatarPath: string = '';
  @Prop initials: string = '';
  @Prop savedMessages: boolean = false;
  @Prop opening: boolean = false;

  build() {
    Column({ space: 7 }) {
      Stack({ alignContent: Alignment.Center }) {
        AvatarView({
          avatarPath: this.avatarPath,
          initials: this.initials,
          colorSeed: this.chatId,
          avatarSize: 58,
          savedMessages: this.savedMessages
        });
        if (this.opening) {
          Row()
            .width(58)
            .height(58)
            .borderRadius(58 / 3)
            .backgroundColor('#66000000');
          LoadingProgress().width(20).height(20).color(Color.White);
        }
      }
      Text(this.title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width(66)
        .textAlign(TextAlign.Center);
    }
    .width(68)
    .height(90)
    .padding({ top: 4 });
  }
}
