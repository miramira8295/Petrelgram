import { AvatarView } from '../chatlist/AvatarView';
import { SearchHitText } from '../search/SearchHitText';
import { inboxExcerptLeadChars } from '../../util/directMessagesInbox';
import { COLOR_TEXT_PRIMARY } from '../../util/theme';
import { unreadBadgeText } from '../../util/unreadBadge';

function mediaSymbolOf(kind: string): Resource | undefined {
  if (kind === 'photo') {
    return $r('sys.symbol.picture');
  }
  if (kind === 'video') {
    return $r('sys.symbol.video');
  }
  if (kind === 'file') {
    return $r('sys.symbol.paperclip');
  }
  if (kind === 'voice') {
    return $r('sys.symbol.mic');
  }
  if (kind === 'audio') {
    return $r('sys.symbol.speaker_wave_2');
  }
  return undefined;
}

// V1 @Reusable row component (hosts V1 AvatarView & SearchHitText safely).
@Reusable
@Component
export struct DirectMessagesTopicRowView {
  @Prop senderId: number = 0;
  @Prop title: string = '';
  @Prop initials: string = '';
  @Prop avatarPath: string = '';
  @Prop previewText: string = '';
  @Prop mediaKind: string = '';
  @Prop timeText: string = '';
  @Prop unreadCount: number = 0;
  @Prop isMarkedUnread: boolean = false;
  @Prop query: string = '';
  @Prop avatarSize: number = 50;
  @Prop sidePadding: number = 22;
  @Prop paneWidthVp: number = 402;
  @Prop appDark: boolean = false;
  @Prop appearanceEpoch: number = 0;

  @Styles
  normalStyle() {
    .backgroundColor(Color.Transparent);
  }

  @Styles
  pressedStyle() {
    .backgroundColor(this.appDark ? '#202926' : '#F0F4F2');
  }

  private hasQuery(): boolean {
    return (this.query ?? '').trim() !== '';
  }

  private displayPreview(): ResourceStr {
    return this.previewText !== '' ? this.previewText : $r('app.string.ft_no_messages');
  }

  private unreadTextColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_TEXT_PRIMARY;
  }

  private titleLeadChars(): number {
    const rightReserve = this.timeText !== '' ? 58 : 0;
    return inboxExcerptLeadChars(
      this.paneWidthVp, this.sidePadding, this.avatarSize, 16.5, rightReserve, this.query
    );
  }

  private previewLeadChars(): number {
    const badgeReserve = this.unreadCount > 0 ? 44 : (this.isMarkedUnread ? 20 : 0);
    const iconReserve = mediaSymbolOf(this.mediaKind) !== undefined ? 19 : 0;
    return inboxExcerptLeadChars(
      this.paneWidthVp, this.sidePadding, this.avatarSize, 14, badgeReserve + iconReserve, this.query
    );
  }

  build() {
    Row({ space: 13 }) {
      AvatarView({
        avatarPath: this.avatarPath,
        initials: this.initials,
        colorSeed: this.senderId,
        avatarSize: this.avatarSize
      });

      Column({ space: 4 }) {
        Row({ space: 10 }) {
          if (this.hasQuery()) {
            SearchHitText({
              text: this.title,
              query: this.query,
              textSize: 16.5,
              lines: 1,
              color: COLOR_TEXT_PRIMARY,
              highlightBg: true,
              baseWeight: this.unreadCount > 0 ? FontWeight.Bold : FontWeight.Medium,
              lineHeightVp: 23,
              maxLeadChars: this.titleLeadChars()
            })
              .layoutWeight(1);
          } else {
            Text(this.title)
              .fontSize(16.5)
              .lineHeight(23)
              .fontWeight(this.unreadCount > 0 ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
          }

          if (this.timeText !== '') {
            Text(this.timeText)
              .fontSize(12)
              .lineHeight(19)
              .fontColor($r('app.color.home_meta_text'))
              .flexShrink(0);
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        Row({ space: 10 }) {
          Row({ space: 5 }) {
            if (mediaSymbolOf(this.mediaKind) !== undefined) {
              SymbolGlyph(mediaSymbolOf(this.mediaKind) as Resource)
                .fontSize(14)
                .fontColor([$r('app.color.home_meta_text')])
                .flexShrink(0);
            }
            if (this.hasQuery() && this.previewText !== '') {
              SearchHitText({
                text: this.previewText,
                query: this.query,
                textSize: 14,
                lines: 1,
                color: $r('app.color.home_preview_text'),
                highlightBg: true,
                lineHeightVp: 20,
                maxLeadChars: this.previewLeadChars()
              })
                .layoutWeight(1);
            } else {
              Text(this.displayPreview())
                .fontSize(14)
                .lineHeight(20)
                .fontColor($r('app.color.home_preview_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
            }
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center);

          if (this.unreadCount > 0) {
            Row({ space: 5 }) {
              Text(unreadBadgeText(this.unreadCount))
                .fontSize(12.5)
                .lineHeight(20)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.unreadTextColor());
              Circle({ width: 6, height: 6 })
                .fill($r('app.color.home_unread_dot'));
            }
            .flexShrink(0)
            .alignItems(VerticalAlign.Center);
          } else if (this.isMarkedUnread) {
            Circle({ width: 8, height: 8 })
              .fill(this.appDark ? '#A7B6B1' : '#899496')
              .flexShrink(0);
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .constraintSize({ minHeight: 72 })
    .padding({ left: this.sidePadding, right: this.sidePadding, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({
      normal: this.normalStyle,
      pressed: this.pressedStyle
    });
  }
}
