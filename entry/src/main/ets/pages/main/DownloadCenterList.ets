import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { DownloadCenterRow } from './DownloadCenterRow';
import { formatBytes } from '../../store/StorageApi';
import { guardKey } from '../../util/keyGuard';
import { str } from '../../util/strings';
import { accentSoft, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { DC_SECTION_ACTIVE, DC_SORT_SIZE } from '../../util/downloadCenterModel';
import { DC_ACTION_MORE, DC_LAYOUT_GROUP, DC_LAYOUT_HEADER } from '../../util/downloadCenterRows';
import { DcRowVM } from '../../util/downloadCenterRowVM';
import { DownloadDeleteEffects } from '../../util/downloadDeleteEffects';
import { isRightClickContextTrigger } from '../../util/mouseInteraction';

// 下载中心一个页签的列表（V2 组件，托管 @ReusableV2 行与 LazyForEach）。
// 行末「...」、长按、右键统一报 DC_ACTION_MORE，由页面弹出单条操作抽屉；
// 断网时在列表顶部展示离线提醒；搜索空态提供清除关键词和切回全部类型按钮。

const PAGE_INSET: number = 16;
const SECTION_GAP: number = 18;
const ROW_RADIUS: number = 18;
const HAIRLINE: string = '1px';

@ComponentV2
export struct DownloadCenterList {
  @Require @Param deleteEffects: DownloadDeleteEffects;
  @Require @Param listIndex: number;
  @Param query: string = '';
  @Require @Param source: KeyedListDataSource<DcRowVM>;
  @Param batch: boolean = false;
  @Param loading: boolean = false;
  @Param loadingMore: boolean = false;
  @Param loadFailed: boolean = false;
  @Param hasCache: boolean = false;
  @Param empty: boolean = false;
  @Param offline: boolean = false;
  @Param endSpace: number = 32;
  @Event onRowTap: (itemId: string) => void = (_itemId: string): void => {};
  @Event onRowAction: (itemId: string, action: string) => void = (_itemId: string, _action: string): void => {};
  @Event onToggleAll: (pauseAll: boolean) => void = (_pauseAll: boolean): void => {};
  @Event onToggleSort: () => void = (): void => {};
  @Event onToggleGroup: () => void = (): void => {};
  @Event onListEnd: () => void = (): void => {};
  @Event onRetry: () => void = (): void => {};
  @Event onOpenStorageUsage: () => void = (): void => {};
  @Event onClearSearch: () => void = (): void => {};
  @Event onShowAllTab: () => void = (): void => {};

  build() {
    List() {
      if (this.offline) {
        ListItem() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
              .fontSize(15).fontColor([$r('app.color.dc_warn')]);
            Text($r('app.string.dc_offline_banner'))
              .fontSize(12.5).fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .backgroundColor($r('app.color.dc_warn_soft'))
          .borderRadius(12);
        }
        .width('100%')
        .padding({ left: PAGE_INSET, right: PAGE_INSET, bottom: 10 });
      }

      LazyForEach(this.source, (vm: DcRowVM) => {
        ListItem() {
          if (vm.layout === DC_LAYOUT_HEADER) {
            DownloadCenterSectionHeader({
              row: vm,
              onToggleAll: (pauseAll: boolean): void => { this.onToggleAll(pauseAll); },
              onToggleSort: (): void => { this.onToggleSort(); }
            });
          } else if (vm.layout === DC_LAYOUT_GROUP) {
            DownloadCenterGroupRow({ row: vm });
          } else {
            Column() {
              DownloadCenterRow({
                deleteEffects: this.deleteEffects, listIndex: this.listIndex,
                row: vm, query: this.query,
                batch: this.batch,
                onAction: (itemId: string, action: string): void => { this.onRowAction(itemId, action); }
              })
                .reuse({ reuseId: (): string => vm.layout });
            }
            .width('100%')
            .hoverEffect(HoverEffect.Highlight)
            .parallelGesture(
              LongPressGesture({ fingers: 1, repeat: false, duration: 420 })
                .onAction((): void => {
                  if (!this.batch) {
                    this.onRowAction(vm.itemId, DC_ACTION_MORE);
                  }
                })
            )
            .onMouse((event: MouseEvent): void => {
              if (!this.batch && isRightClickContextTrigger(
                event.button === MouseButton.Right, event.action === MouseAction.Release
              )) {
                event.stopPropagation();
                this.onRowAction(vm.itemId, DC_ACTION_MORE);
              }
            });
          }
        }
        .width('100%')
        .padding({ left: PAGE_INSET, right: PAGE_INSET, bottom: vm.last ? SECTION_GAP : 0 })
        .onClick((): void => {
          if (vm.layout === DC_LAYOUT_GROUP) {
            this.onToggleGroup();
          } else if (vm.layout !== DC_LAYOUT_HEADER) {
            this.onRowTap(vm.itemId);
          }
        });
      }, (vm: DcRowVM, index: number): string => guardKey(this.source.keyTableId, index, `${vm.rowId}|${vm.layout}`))

      if (this.loadingMore) {
        ListItem() {
          Row() {
            LoadingProgress().width(24).height(24).color(COLOR_PRIMARY);
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 8, bottom: 16 });
        }
      }
      if (this.loadFailed && !this.loading && !this.loadingMore) {
        ListItem() {
          Column({ space: 8 }) {
            Text($r('app.string.load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
            Button($r('app.string.dc_action_retry')).onClick((): void => { this.onRetry(); });
          }
          .width('100%')
          .padding(16);
        }
      } else if (this.empty && !this.loadingMore) {
        ListItem() {
          this.emptyState();
        }
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .nestedScroll({
      scrollForward: NestedScrollMode.PARENT_FIRST,
      scrollBackward: NestedScrollMode.SELF_FIRST
    })
    .cachedCount(4)
    .maintainVisibleContentPosition(true)
    .contentEndOffset(this.endSpace)
    .onReachEnd((): void => { this.onListEnd(); });
  }

  @Builder
  emptyState() {
    Column({ space: 6 }) {
      if (this.loading) {
        LoadingProgress().width(32).height(32).color(COLOR_PRIMARY);
        Text($r('app.string.dc_loading')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY).margin({ top: 8 });
      } else {
        SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(44).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.45);
        if (this.listIndex === 0 && this.query.trim() === '') {
          Text($r('app.string.gs_no_downloads')).fontSize(14.5).fontWeight(500).fontColor(COLOR_TEXT_SECONDARY).margin({ top: 8 });
          if (this.hasCache) {
            Text($r('app.string.dc_cache_without_downloads'))
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
            Row({ space: 4 }) {
              Text($r('app.string.storage_title'))
                .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([COLOR_PRIMARY]);
            }
            .padding({ left: 14, right: 12, top: 8, bottom: 8 })
            .margin({ top: 10 })
            .borderRadius(18)
            .backgroundColor(accentSoft())
            .hoverEffect(HoverEffect.Highlight)
            .onClick((): void => { this.onOpenStorageUsage(); });
          }
        } else {
          Text($r('app.string.dc_empty_title')).fontSize(14.5).fontWeight(500).fontColor(COLOR_TEXT_SECONDARY).margin({ top: 8 });
          Text($r('app.string.dc_empty_sub')).fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).opacity(0.8);
          Row({ space: 8 }) {
            if (this.query.trim() !== '') {
              Button($r('app.string.dc_clear_search'))
                .height(34).padding({ left: 14, right: 14 })
                .fontSize(13).fontWeight(600)
                .fontColor(COLOR_PRIMARY)
                .backgroundColor(accentSoft())
                .onClick((): void => { this.onClearSearch(); });
            }
            if (this.listIndex !== 0) {
              Button($r('app.string.dc_view_all_types'))
                .height(34).padding({ left: 14, right: 14 })
                .fontSize(13).fontWeight(600)
                .fontColor(COLOR_TEXT_PRIMARY)
                .backgroundColor($r('app.color.dc_chip'))
                .onClick((): void => { this.onShowAllTab(); });
            }
          }
          .margin({ top: 8 });
        }
      }
    }
    .width('100%')
    .padding({ left: 30, right: 30, top: 56, bottom: 56 });
  }
}

@ComponentV2
struct DownloadCenterSectionHeader {
  @Require @Param row: DcRowVM;
  @Event onToggleAll: (pauseAll: boolean) => void = (_pauseAll: boolean): void => {};
  @Event onToggleSort: () => void = (): void => {};

  build() {
    Row() {
      Text(this.row.section === DC_SECTION_ACTIVE
        ? str('dc_section_active_count', this.row.count) : str('dc_section_done_count', this.row.count))
        .fontSize(13).fontWeight(600).fontColor(COLOR_TEXT_SECONDARY)
        .layoutWeight(1);
      if (this.row.section === DC_SECTION_ACTIVE) {
        Text(this.row.anyDownloading ? $r('app.string.dc_pause_all') : $r('app.string.dc_start_all'))
          .fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY)
          .onClick((): void => { this.onToggleAll(this.row.anyDownloading); });
      } else if (this.row.sort !== '') {
        Text(this.row.sort === DC_SORT_SIZE ? $r('app.string.dc_sort_size') : $r('app.string.dc_sort_time'))
          .fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY)
          .onClick((): void => { this.onToggleSort(); });
      }
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 2, bottom: 8 });
  }
}

@ComponentV2
struct DownloadCenterGroupRow {
  @Require @Param row: DcRowVM;

  build() {
    Column() {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.folder')).fontSize(22).fontColor(['#6B7A89']);
        }
        .width(52).height(52).borderRadius(13)
        .backgroundColor('#226B7A89')
        .justifyContent(FlexAlign.Center);
        Column({ space: 3 }) {
          Text(str('dc_group_unsourced', this.row.groupCount))
            .width('100%')
            .fontSize(14.5).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(str('dc_group_unsourced_sub', formatBytes(this.row.groupBytes)))
            .width('100%')
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start);
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(16).fontColor([COLOR_TEXT_SECONDARY])
          .rotate({ angle: this.row.expanded ? 180 : 0 });
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .alignItems(VerticalAlign.Center);
      if (!this.row.last) {
        Divider().strokeWidth(HAIRLINE).color($r('app.color.dc_line'));
      }
    }
    .width('100%')
    .backgroundColor(COLOR_SURFACE)
    .borderWidth({
      left: HAIRLINE, right: HAIRLINE, top: this.row.first ? HAIRLINE : 0, bottom: this.row.last ? HAIRLINE : 0
    })
    .borderColor($r('app.color.dc_line'))
    .borderRadius({
      topLeft: this.row.first ? ROW_RADIUS : 0, topRight: this.row.first ? ROW_RADIUS : 0,
      bottomLeft: this.row.last ? ROW_RADIUS : 0, bottomRight: this.row.last ? ROW_RADIUS : 0
    })
    .clip(true);
  }
}
