import {
  KEY_POWER_CALL_ANIMATIONS, powerAnimationDuration
} from '../../store/AppSettings';
import { LiveInteractionEntry } from '../../util/liveInteractionPresentation';
import { linkifyRuns } from '../../util/linkify';
import { RichRun } from '../../util/richText';
import { KEY_APP_DARK } from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';
import {
  LV_AVATAR_INTERACTION, lvAccent, lvAccentWash, lvBlue, lvRed, lvSky,
  lvTextPrimary, lvTextSecondary
} from './LiveV8Shared';

function interactionMessageTime(timestamp: number): string {
  const value = new Date(timestamp * 1000);
  const hour = value.getHours().toString().padStart(2, '0');
  const minute = value.getMinutes().toString().padStart(2, '0');
  return `${hour}:${minute}`;
}

// 只有刚到的消息播入场动画。气泡放在 LazyForEach 里，滑动时按需创建的节点同样是新插入的，
// 带自身动画参数的 transition 会跟着播；不是新到的用 IDENTITY 直接出现。
function bubbleTransition(animateIn: boolean): TransitionEffect {
  if (!animateIn) {
    return TransitionEffect.IDENTITY;
  }
  return TransitionEffect.translate({ y: 8 })
    .combine(TransitionEffect.OPACITY)
    .animation({
      duration: powerAnimationDuration(KEY_POWER_CALL_ANIMATIONS, 180), curve: Curve.EaseOut
    });
}

// 复用组件（两个直播页的互动列表都走 LazyForEach）。
@Reusable
@Component
export struct LiveInteractionBubble {
  @Prop message: LiveInteractionEntry;
  // 这条是不是刚到的数据（页面用 KeyedListDataSource.isFresh 判定）。
  @Prop animateIn: boolean = false;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  onLinkTap: (url: string) => void = (_url: string): void => {};

  @Builder
  interactionText() {
    Text() {
      ForEach(linkifyRuns(this.message.text, []), (run: RichRun) => {
        Span(run.text)
          .fontColor(run.link ? lvAccent(this.appDark) : lvTextPrimary(this.appDark))
          .decoration({
            type: run.link ? TextDecorationType.Underline : TextDecorationType.None,
            color: lvAccent(this.appDark)
          })
          .onClick((): void => {
            if (run.link) { this.onLinkTap(run.url); }
          });
      }, (run: RichRun, index: number): string => `interaction_${index}_${run.offset}_${run.text}`);
    }
    .fontSize(15.5)
    .fontColor(lvTextPrimary(this.appDark))
    .lineHeight(22)
    .wordBreak(WordBreak.BREAK_WORD)
    .width('100%');
  }

  private senderColor(): string {
    if (this.message.isFromOwner) { return lvAccent(this.appDark); }
    return lvTextSecondary(this.appDark);
  }

  build() {
    Row({ space: 11 }) {
      AvatarView({
        avatarPath: this.message.senderAvatarPath,
        animPath: '',
        animationPaused: true,
        initials: this.message.senderInitials || '?',
        colorSeed: this.message.colorSeed,
        avatarSize: LV_AVATAR_INTERACTION
      });

      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(this.message.senderName)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.senderColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '62%' });
          if (this.message.isFromOwner) {
            Text($r('app.string.live_host'))
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(lvAccent(this.appDark))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .backgroundColor(lvAccentWash(this.appDark))
              .borderRadius(6);
          } else if (this.message.source === 'channel') {
            Text($r('app.string.lv_channel_post_tag'))
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(lvBlue(this.appDark))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .backgroundColor(lvSky(this.appDark))
              .borderRadius(6);
          }
          Blank();
          Text(interactionMessageTime(this.message.date))
            .fontSize(11)
            .fontColor(lvTextSecondary(this.appDark));
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        if (this.message.emojiOnly) {
          Text(this.message.text)
            .fontSize(26)
            .lineHeight(32)
            .margin({ top: 1 });
        } else {
          if (this.message.photoPath !== '') {
            Image(this.message.photoPath.startsWith('/')
              ? `file://${this.message.photoPath}` : this.message.photoPath)
              .draggable(false)
              .width(149)
              .height(87)
              .borderRadius(14)
              .objectFit(ImageFit.Cover)
              .margin({ top: 3, bottom: 2 });
          }
          if (this.message.text !== '') {
            this.interactionText();
          }
        }

        if (this.message.sendState === 'pending') {
          Text($r('app.string.sending'))
            .fontSize(11)
            .fontColor(lvTextSecondary(this.appDark));
        } else if (this.message.sendState === 'failed') {
          Text($r('app.string.send_failed'))
            .fontSize(11)
            .fontColor(lvRed(this.appDark));
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);
    }
    .width('100%')
    .padding({ top: 9, bottom: 9 })
    .alignItems(VerticalAlign.Top)
    .transition(bubbleTransition(this.animateIn));
  }
}
