import { AVCastPicker } from '@kit.AVSessionKit';
import { MusicCastRow } from '../../util/musicCastDevices';
import { musicDividerColor, musicSoftFill } from '../../util/musicCenterStyle';
import { MusicSheetShell } from './MusicSheetShell';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';

// 音频流转弹层 V8：扁平设备状态行（无嵌套玻璃、无虚线框）、
// 图标徽章由 tagKey 映射、保留系统 AVCastPicker 作为「更多设备」入口。

const LIST_MAX_HEIGHT: number = 380;

function castDeviceSymbol(tagKey: string): Resource {
  if (tagKey === 'mc_dev_earpiece') {
    return $r('sys.symbol.phone');
  }
  if (tagKey === 'mc_dev_speaker') {
    return $r('sys.symbol.speaker_wave_2');
  }
  if (tagKey === 'mc_dev_bluetooth' || tagKey === 'mc_dev_wired' || tagKey === 'mc_dev_usb') {
    return $r('sys.symbol.headphones');
  }
  return $r('sys.symbol.superdevice');
}

@Component
struct MusicCastDeviceRow {
  @Prop row: MusicCastRow;
  @Prop showDivider: boolean = false;

  build() {
    Column() {
      if (this.showDivider) {
        Row() {
          Column().width('100%').height(0.5).backgroundColor(musicDividerColor());
        }
        .width('100%').padding({ left: 56 });
      }
      Row({ space: 12 }) {
        Stack() {
          Column()
            .width('100%').height('100%')
            .borderRadius(14)
            .backgroundColor(this.row.active ? COLOR_PRIMARY : musicSoftFill())
            .opacity(this.row.active ? 0.14 : 1);
          SymbolGlyph(castDeviceSymbol(this.row.tagKey))
            .fontSize(20)
            .fontColor([this.row.active ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY]);
        }
        .width(44).height(44).borderRadius(14);

        Text(this.row.name !== '' ? this.row.name : str(this.row.tagKey))
          .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1);

        Text(str(this.row.descKey))
          .fontSize(13)
          .fontWeight(this.row.active ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.row.active ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY);
      }
      .width('100%').height(68)
      .alignItems(VerticalAlign.Center);
    }
    .width('100%');
  }
}

@Component
export struct MusicCastSheet {
  @Prop rows: MusicCastRow[];
  @Prop bottomInset: number;
  onClose: () => void = (): void => {};

  @Builder
  pickerRow() {
    Row({ space: 12 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.superdevice')).fontSize(20).fontColor([COLOR_TEXT_SECONDARY]);
      }
      .width(44).height(44).borderRadius(14)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(musicSoftFill());
      Column({ space: 2 }) {
        Text($r('app.string.mc_cast_more'))
          .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');
        Text($r('app.string.mc_cast_more_sub'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).width('100%');
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start);
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
    }
    .width('100%').height(68)
    .alignItems(VerticalAlign.Center);
  }

  build() {
    MusicSheetShell({
      title: $r('app.string.mc_cast_title'),
      subTitle: str('mc_cast_subtitle'),
      bottomInset: this.bottomInset,
      onClose: (): void => { this.onClose(); }
    }) {
      Scroll() {
        Column() {
          if (this.rows.length === 0) {
            Column({ space: 8 }) {
              Row() {
                SymbolGlyph($r('sys.symbol.superdevice'))
                  .fontSize(24).fontColor([$r('app.color.icon_secondary')]);
              }
              .width(52).height(52).borderRadius(16)
              .backgroundColor(musicSoftFill())
              .justifyContent(FlexAlign.Center);
              Text($r('app.string.mc_cast_empty'))
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                .margin({ top: 4 });
              Text($r('app.string.mc_cast_empty_sub'))
                .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
                .textAlign(TextAlign.Center);
            }
            .width('100%')
            .padding({ top: 20, bottom: 20 })
            .alignItems(HorizontalAlign.Center);
          } else {
            ForEach(this.rows, (row: MusicCastRow, index: number): void => {
              MusicCastDeviceRow({
                row: row,
                showDivider: index > 0
              });
            }, (row: MusicCastRow): string => `${row.id}_${row.active ? 1 : 0}`);
          }

          Row({ space: 10 }) {
            Text($r('app.string.mc_cast_switch_section'))
              .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
            Column().layoutWeight(1).height(0.5).backgroundColor(musicDividerColor());
          }
          .width('100%').margin({ top: 10, bottom: 2 })
          .alignItems(VerticalAlign.Center);

          AVCastPicker({ customPicker: (): void => { this.pickerRow(); } })
            .width('100%').height(68);
        }
        .width('100%').padding({ left: 22, right: 22 });
      }
      .width('100%').constraintSize({ maxHeight: LIST_MAX_HEIGHT })
      .scrollBar(BarState.Off)
      .align(Alignment.Top);
    }
  }
}
