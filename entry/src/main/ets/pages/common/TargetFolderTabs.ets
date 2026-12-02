import { LengthMetrics } from '@kit.ArkUI';
import { FolderInfo } from '../../store/FolderStore';
import { navigationHaptics } from '../../services/NavigationHaptics';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { forwardFolderChips, ForwardFolderChip } from '../../util/forwardFolders';
import { COLOR_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

@Component
export struct TargetFolderTabs {
  @Prop folders: FolderInfo[] = [];
  @Prop folderId: number = 0;
  onSelect: (id: number) => void = (): void => {};

  @Styles
  chipNormalStyle() {
    .scale({ x: 1, y: 1 })
    .opacity(1)
  }

  @Styles
  chipPressedStyle() {
    .scale({ x: 0.95, y: 0.95 })
    .opacity(0.78)
  }

  build() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(forwardFolderChips(this.folders), (chip: ForwardFolderChip) => {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(chip.isAll ? $r('app.string.filter_all') : chip.title)
              .fontSize(13)
              .fontWeight(chip.id === this.folderId ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(chip.id === this.folderId ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 140 });
          }
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(16)
          .backgroundColor(chip.id === this.folderId ? $r('app.color.selected_pill') : $r('app.color.surface_alt'))
          .stateStyles({
            normal: this.chipNormalStyle,
            pressed: this.chipPressedStyle
          })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 100),
            curve: Curve.EaseOut
          })
          .onClick((): void => {
            if (chip.id !== this.folderId) {
              navigationHaptics.play('folder');
            }
            this.onSelect(chip.id);
          });
        }, (chip: ForwardFolderChip): string => `chip_${chip.id}`);
      }
      .padding({ left: 2, right: 2 });
    }
    .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(16) })
    .width('100%').align(Alignment.Start);
  }
}
