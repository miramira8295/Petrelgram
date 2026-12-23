import { AvatarView } from '../chatlist/AvatarView';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

// 转发 / 分享选择器里的一格：头像 + 最多两行名字，可多选。
//
// 原来只长在 ForwardSheet 的网格里（issue #200）；2026-09-17 用户要系统分享抽屉也改成
// 同样的头像网格，于是收成一个组件，两边长得一样、改一处两边一起变。
//
// 【头像描边】两层叠在头像上的空心圆（带圆角的 border 容器），不用 outline：
// 第一版用 outline(radius = 头像半径)，真机上选中圈断成上下左右四段弧（45° 方向缺角）
// ——outline 的圆角没算进描边自身宽度、外层盒子又是方的，角上的弧接不上。border 圆
// 容器是底部页签头像选中圈的现成写法，真机上是完整的圆。
// - 未选中：0.7vp 分隔线色的细边，压在头像边缘上——白底头像（很多频道图标）和白色面板
//   原来糊成一片；
// - 选中：2vp 主色圈，画在头像外面一圈，和右下角的勾一起表达选中（勾太小、换个头像就看不清）。
// 外框恒为 头像 + 2×圈宽，选中与否不改变格子尺寸。

export const TARGET_AVATAR_SIZE: number = 56;
const HAIRLINE_WIDTH: number = 0.7;
const SELECTED_RING_WIDTH: number = 2;
const CHECK_BADGE_SIZE: number = 20;
const NAME_LINE_HEIGHT: number = 16;

@Component
export struct TargetAvatarCell {
  @Prop avatarPath: string = '';
  @Prop initials: string = '';
  @Prop colorSeed: number = 0;
  @Prop savedMessages: boolean = false;
  @Prop title: string = '';
  @Prop selected: boolean = false;
  // 同群多话题选中数（>1 时右下角显示数字角标而非对勾，对齐 UED Overview/Topics）。
  @Prop selectedCount: number = 0;
  // 非选中态角标：'forum' 显示 #，'dm' 显示信封图标。
  @Prop badgeKind: string = '';
  // 正在往这个会话发：头像上压一层转圈。
  @Prop busy: boolean = false;
  @Prop avatarSize: number = TARGET_AVATAR_SIZE;
  // 名字最多几行。网格里两行（行与行对齐），横排的「常用」一行。
  @Prop titleLines: number = 2;

  private ringBox(): number {
    return this.avatarSize + SELECTED_RING_WIDTH * 2;
  }

  @Styles
  pressNormalStyle() {
    .backgroundColor(Color.Transparent)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  pressActiveStyle() {
    .backgroundColor($r('app.color.press_overlay'))
    .scale({ x: 0.94, y: 0.94 })
  }

  build() {
    Column() {
      Column({ space: 6 }) {
        Stack() {
          AvatarView({
            avatarPath: this.avatarPath,
            initials: this.initials,
            colorSeed: this.colorSeed,
            savedMessages: this.savedMessages,
            avatarSize: this.avatarSize
          });
          // 细边：贴着头像边缘。
          Column()
            .width(this.avatarSize).height(this.avatarSize).borderRadius(this.avatarSize / 3)
            .border({ width: this.selected ? 0 : HAIRLINE_WIDTH, color: $r('app.color.divider') })
            .hitTestBehavior(HitTestMode.None);
          // 选中圈：头像外面一圈。
          Column()
            .width(this.ringBox()).height(this.ringBox()).borderRadius(this.avatarSize / 3 + SELECTED_RING_WIDTH)
            .border({ width: this.selected ? SELECTED_RING_WIDTH : 0, color: COLOR_PRIMARY })
            .hitTestBehavior(HitTestMode.None);
          if (this.busy) {
            Column().width(this.avatarSize).height(this.avatarSize)
              .borderRadius(this.avatarSize / 3).backgroundColor('#66000000')
              .hitTestBehavior(HitTestMode.None);
            LoadingProgress().width(24).height(24).color(Color.White)
              .hitTestBehavior(HitTestMode.None);
          } else if (this.selectedCount > 1) {
            Row() {
              Text(`${this.selectedCount}`)
                .fontSize(11)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White);
            }
            .width(CHECK_BADGE_SIZE)
            .height(CHECK_BADGE_SIZE)
            .borderRadius(CHECK_BADGE_SIZE / 2)
            .backgroundColor(COLOR_PRIMARY)
            .border({ width: 1.5, color: $r('app.color.surface') })
            .justifyContent(FlexAlign.Center)
            .offset({ x: (this.avatarSize - CHECK_BADGE_SIZE) / 2 + 2, y: (this.avatarSize - CHECK_BADGE_SIZE) / 2 + 2 })
            .hitTestBehavior(HitTestMode.None);
          } else if (this.selected) {
            // 勾选圈压在头像右下角。
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(CHECK_BADGE_SIZE).fontColor([COLOR_PRIMARY, Color.White])
              .offset({ x: (this.avatarSize - CHECK_BADGE_SIZE) / 2 + 2, y: (this.avatarSize - CHECK_BADGE_SIZE) / 2 + 2 })
              .hitTestBehavior(HitTestMode.None);
          } else if (this.badgeKind === 'forum' || this.badgeKind === 'dm') {
            Row() {
              if (this.badgeKind === 'forum') {
                Text('#')
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Color.White);
              } else {
                SymbolGlyph($r('sys.symbol.envelope_fill'))
                  .fontSize(10)
                  .fontColor([Color.White]);
              }
            }
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor('#55606E')
            .border({ width: 1.5, color: $r('app.color.surface') })
            .justifyContent(FlexAlign.Center)
            .offset({ x: (this.avatarSize - 18) / 2 + 2, y: (this.avatarSize - 18) / 2 + 2 })
            .hitTestBehavior(HitTestMode.None);
          }
        }
        .width(this.ringBox()).height(this.ringBox());
        Text(this.title)
          .fontSize(12).lineHeight(NAME_LINE_HEIGHT).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(this.titleLines).textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center).width('100%').height(NAME_LINE_HEIGHT * this.titleLines);
      }
      .width('100%').padding({ top: 6, bottom: 4, left: 2, right: 2 })
      .borderRadius(12)
      .stateStyles({
        normal: this.pressNormalStyle,
        pressed: this.pressActiveStyle
      });
    }
    .width('100%')
    .borderRadius(12)
    .backgroundColor(this.selected ? $r('app.color.selected_pill') : Color.Transparent);
  }
}
