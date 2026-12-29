// 小折叠外屏圆形卡片 & 桌面 2×2 未读速览卡片（ArkTS Card）。
// 内容区采用中心对称安全内边距，保证在 Pocket / Nova Flip 圆形外屏上不被圆弧裁切。

const cardStorage: LocalStorage = new LocalStorage();

@Entry(cardStorage)
@Component
struct ExternalUnreadCard {
  @LocalStorageProp('unreadTotal') unreadTotal: number = 0;
  @LocalStorageProp('unreadBadge') unreadBadge: string = '0';
  @LocalStorageProp('topChatId') topChatId: number = 0;
  @LocalStorageProp('topChatTitle') topChatTitle: string = '';
  @LocalStorageProp('topChatPreview') topChatPreview: string = '';

  build() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text('Petrelgram')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#B8D8F8')
          .maxLines(1);
      }
      .justifyContent(FlexAlign.Center);

      Text(this.unreadBadge)
        .fontSize(this.unreadTotal > 99 ? 28 : 34)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .maxLines(1);

      if (this.topChatTitle !== '') {
        Text(this.topChatTitle)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#E8F1FA')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .width('100%');
      }
      if (this.topChatPreview !== '') {
        Text(this.topChatPreview)
          .fontSize(10.5)
          .fontColor('#9BB5CE')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .width('100%');
      } else {
        Text($r('app.string.widget_unread_label'))
          .fontSize(11)
          .fontColor('#9BB5CE')
          .maxLines(1);
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 16, bottom: 16 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .linearGradient({
      direction: GradientDirection.RightBottom,
      colors: [['#1B3B5F', 0.0], ['#12263D', 1.0]]
    })
    .onClick((): void => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: {
          notifyChatId: this.topChatId
        }
      });
    });
  }
}
