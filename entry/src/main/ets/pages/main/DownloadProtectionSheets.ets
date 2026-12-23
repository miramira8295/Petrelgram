import { curves } from '@kit.ArkUI';
import { formatBytes } from '../../store/StorageApi';
import { CACHE_LIMIT_OPTIONS, CACHE_LIMIT_UNLIMITED } from '../../store/CacheLimit';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { str } from '../../util/strings';
import {
  accentSoft, COLOR_DIVIDER, COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import {
  DC_SORT_SIZE, DC_SORT_TIME, DC_STATE_COMPLETE, DC_STATE_DOWNLOADING, DC_STATE_FAILED,
  DC_STATE_PARTIAL, DC_STATE_PAUSED, DC_STATE_WAITING_WIFI
} from '../../util/downloadCenterModel';

// 下载中心 / 存储使用情况 / 例外群管理共享的底部抽屉组件集。
// 所有抽屉统一带顶部拖拽把手（PanGesture 阻尼跟手 + interpolatingSpring 回弹）、
// 省电模式门控动画以及深浅色语义资源，零常驻动画。

const SHEET_TOP_RADIUS: number = 22;
const DISMISS_DRAG_VP: number = 84;
const DANGER_COLOR: string = '#D9534F';

@Component
export struct DownloadSheetShell {
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @State private dragY: number = 0;
  onDismiss: () => void = (): void => {};
  @BuilderParam content: () => void;

  private motionMs(ms: number): number {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, ms);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick((): void => { this.onDismiss(); });

      Column() {
        Column() {
          Row()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor($r('app.color.dc_line'));
        }
        .width('100%')
        .height(22)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .gesture(
          PanGesture({ direction: PanDirection.Vertical })
            .onActionUpdate((event: GestureEvent): void => {
              if (event.offsetY > 0) {
                this.dragY = event.offsetY;
              } else {
                this.dragY = Math.max(-18, event.offsetY * 0.25);
              }
            })
            .onActionEnd((event: GestureEvent): void => {
              if (this.dragY >= DISMISS_DRAG_VP || event.velocityY > 900) {
                this.dragY = 0;
                this.onDismiss();
              } else {
                const dur: number = this.motionMs(240);
                if (dur > 0) {
                  this.getUIContext().animateTo(
                    { curve: curves.interpolatingSpring(0, 1, 260, 28) },
                    (): void => { this.dragY = 0; }
                  );
                } else {
                  this.dragY = 0;
                }
              }
            })
        );

        Column() {
          this.content();
        }
        .width('100%')
        .padding({ left: 18, right: 18, bottom: 16 + this.bottomSafe });
      }
      .width('100%')
      .constraintSize({ maxWidth: 520 })
      .backgroundColor(COLOR_SURFACE)
      .borderRadius({ topLeft: SHEET_TOP_RADIUS, topRight: SHEET_TOP_RADIUS })
      .clip(true)
      .translate({ y: this.dragY })
      .transition(
        this.motionMs(220) > 0
          ? TransitionEffect.move(TransitionEdge.BOTTOM).animation({
            duration: this.motionMs(220),
            curve: Curve.EaseOut
          })
          : TransitionEffect.IDENTITY
      );
    }
    .width('100%')
    .height('100%')
    .zIndex(50);
  }
}

// —— 1. 清理缓存确认抽屉（含「清理范围已更新」复核态） ——

@Component
export struct ClearCacheConfirmSheet {
  @Prop title: string = '';
  @Prop clearSummary: string = '';
  @Prop protectedCount: number = 0;
  @Prop showLocalKeep: boolean = true;
  @Prop scopeChanged: boolean = false;
  @Prop busy: boolean = false;
  onDismiss: () => void = (): void => {};
  onOpenProtected: () => void = (): void => {};
  onReverify: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { if (!this.busy) { this.onDismiss(); } } }) {
      Column({ space: 14 }) {
        if (this.scopeChanged) {
          Row({ space: 10 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
                .fontSize(20).fontColor([$r('app.color.dc_warn')]);
            }
            .width(38).height(38).borderRadius(19)
            .backgroundColor($r('app.color.dc_warn_soft'))
            .justifyContent(FlexAlign.Center)
            Column({ space: 2 }) {
              Text($r('app.string.dc_clear_scope_changed_title'))
                .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.dc_clear_scope_changed_sub'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start);
          }
          .width('100%');

          Row({ space: 10 }) {
            Button($r('app.string.cancel'))
              .layoutWeight(1)
              .height(44)
              .fontSize(15).fontWeight(600)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor($r('app.color.dc_chip'))
              .onClick((): void => { this.onDismiss(); });
            Button($r('app.string.dc_clear_reverify'))
              .layoutWeight(1)
              .height(44)
              .fontSize(15).fontWeight(600)
              .fontColor(COLOR_ON_PRIMARY)
              .backgroundColor(COLOR_PRIMARY)
              .onClick((): void => { this.onReverify(); });
          }
          .width('100%')
          .margin({ top: 4 });
        } else {
          Text(this.title !== '' ? this.title : str('dc_clear_cache'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .width('100%');

          // 本次清理
          Column({ space: 6 }) {
            Text($r('app.string.dc_clear_group_remove'))
              .fontSize(12).fontWeight(600).fontColor(COLOR_TEXT_SECONDARY);
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.trash'))
                .fontSize(17).fontColor([DANGER_COLOR]);
              Column({ space: 2 }) {
                Text(this.clearSummary !== '' ? this.clearSummary : str('dc_clear_ordinary_desc'))
                  .fontSize(14).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.dc_clear_skip_active'))
                  .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start);
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor($r('app.color.surface_alt'))
            .borderRadius(14);
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start);

          // 始终保留
          Column({ space: 6 }) {
            Text($r('app.string.dc_clear_group_keep'))
              .fontSize(12).fontWeight(600).fontColor(COLOR_TEXT_SECONDARY);
            Column() {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.checkmark_shield'))
                  .fontSize(18).fontColor([$r('app.color.dc_ok')]);
                Text($r('app.string.pg_title'))
                  .fontSize(14).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY)
                  .layoutWeight(1);
                Text(this.protectedCount > 0
                  ? str('pg_count_short', this.protectedCount) : str('pg_none_short'))
                  .fontSize(13).fontColor(COLOR_PRIMARY);
                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 11, bottom: 11 })
              .onClick((): void => {
                if (!this.busy) { this.onOpenProtected(); }
              });

              if (this.showLocalKeep) {
                Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 40 });
                Row({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.folder_fill'))
                    .fontSize(17).fontColor([COLOR_PRIMARY]);
                  Text($r('app.string.dc_clear_keep_local'))
                    .fontSize(14).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY)
                    .layoutWeight(1);
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 11, bottom: 11 });
              }
            }
            .width('100%')
            .backgroundColor($r('app.color.surface_alt'))
            .borderRadius(14)
            .clip(true);
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start);

          Row({ space: 10 }) {
            Button($r('app.string.cancel'))
              .layoutWeight(1)
              .height(44)
              .fontSize(15).fontWeight(600)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor($r('app.color.dc_chip'))
              .enabled(!this.busy)
              .onClick((): void => { this.onDismiss(); });
            Button() {
              Row({ space: 6 }) {
                if (this.busy) {
                  LoadingProgress().width(16).height(16).color(Color.White);
                }
                Text($r('app.string.dc_clear_cache_action'))
                  .fontSize(15).fontWeight(600).fontColor(Color.White);
              }
            }
            .layoutWeight(1)
            .height(44)
            .backgroundColor(DANGER_COLOR)
            .enabled(!this.busy)
            .onClick((): void => { this.onConfirm(); });
          }
          .width('100%')
          .margin({ top: 4 });
        }
      }
      .width('100%');
    }
  }
}

// —— 2. 清理完成结果抽屉 ——

@Component
export struct ClearCacheResultSheet {
  @Prop freedBytes: number = 0;
  @Prop freedKnown: boolean = true;
  @Prop protectedCount: number = 0;
  onDismiss: () => void = (): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(28).fontColor([$r('app.color.dc_ok')]);
        }
        .width(52).height(52).borderRadius(26)
        .backgroundColor($r('app.color.dc_ok_soft'))
        .justifyContent(FlexAlign.Center)
        .margin({ top: 4 });

        Text($r('app.string.dc_clear_done_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);

        Text(this.freedKnown
          ? str('dc_clear_done_freed', formatBytes(this.freedBytes))
          : str('dc_clear_done_recounting'))
          .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
          .textAlign(TextAlign.Center);

        Text(this.protectedCount > 0
          ? str('dc_clear_done_kept_protected', this.protectedCount)
          : str('dc_clear_done_kept_local'))
          .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
          .textAlign(TextAlign.Center)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor($r('app.color.surface_alt'))
          .borderRadius(12)
          .width('100%');

        Button($r('app.string.dc_batch_done'))
          .width('100%')
          .height(44)
          .fontSize(15).fontWeight(600)
          .fontColor(COLOR_ON_PRIMARY)
          .backgroundColor(COLOR_PRIMARY)
          .margin({ top: 4 })
          .onClick((): void => { this.onDismiss(); });
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center);
    }
  }
}

// —— 3. 单任务使用移动数据确认抽屉 ——

@Component
export struct CellularOnceSheet {
  @Prop fileName: string = '';
  @Prop sizeBytes: number = 0;
  onDismiss: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Text($r('app.string.dc_cellular_once_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');
        Text(this.sizeBytes > 0
          ? `${this.fileName} · ${formatBytes(this.sizeBytes)}`
          : this.fileName)
          .fontSize(14).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%');
        Text($r('app.string.dc_cellular_once_desc'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');

        Row({ space: 10 }) {
          Button($r('app.string.cancel'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor($r('app.color.dc_chip'))
            .onClick((): void => { this.onDismiss(); });
          Button($r('app.string.dc_cellular_once_confirm'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_ON_PRIMARY)
            .backgroundColor(COLOR_PRIMARY)
            .onClick((): void => { this.onConfirm(); });
        }
        .width('100%')
        .margin({ top: 4 });
      }
      .width('100%');
    }
  }
}

// —— 4. 多源共享冲突拦截抽屉 ——

@Component
export struct MultiSourceConflictSheet {
  @Prop fileName: string = '';
  @Prop otherGroupTitle: string = '';
  onDismiss: () => void = (): void => {};
  onManageGroup: () => void = (): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.checkmark_shield'))
              .fontSize(20).fontColor([$r('app.color.dc_ok')]);
          }
          .width(40).height(40).borderRadius(20)
          .backgroundColor($r('app.color.dc_ok_soft'))
          .justifyContent(FlexAlign.Center)
          Text($r('app.string.dc_conflict_title'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
        }
        .width('100%');

        Text(str('dc_conflict_desc', this.otherGroupTitle !== '' ? this.otherGroupTitle : str('pg_title')))
          .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');

        if (this.fileName !== '') {
          Text(this.fileName)
            .fontSize(13).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor($r('app.color.surface_alt'))
            .borderRadius(10)
            .width('100%');
        }

        Row({ space: 10 }) {
          Button($r('app.string.dc_got_it'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor($r('app.color.dc_chip'))
            .onClick((): void => { this.onDismiss(); });
          Button($r('app.string.dc_conflict_manage'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_ON_PRIMARY)
            .backgroundColor(COLOR_PRIMARY)
            .onClick((): void => { this.onManageGroup(); });
        }
        .width('100%')
        .margin({ top: 4 });
      }
      .width('100%');
    }
  }
}

// —— 5. 下载选项抽屉（右上角「...」） ——

@Component
export struct DownloadOptionsSheet {
  @Prop wifiOnly: boolean = true;
  @Prop protectedCount: number = 0;
  @Prop sortMode: string = DC_SORT_TIME;
  onDismiss: () => void = (): void => {};
  onBatchSelect: () => void = (): void => {};
  onWifiOnlyChange: (on: boolean) => void = (_on: boolean): void => {};
  onOpenProtected: () => void = (): void => {};
  onOpenStorageUsage: () => void = (): void => {};
  onSelectSort: (mode: string) => void = (_mode: string): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Text($r('app.string.dc_options_title'))
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');

        Column() {
          // 批量选择
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(19).fontColor([COLOR_PRIMARY]);
            Text($r('app.string.dc_batch_select'))
              .fontSize(15).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick((): void => { this.onBatchSelect(); });

          Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 45 });

          // 仅在 Wi-Fi 下后台缓存
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.wifi')).fontSize(19).fontColor([COLOR_PRIMARY]);
            Column({ space: 2 }) {
              Text($r('app.string.dc_wifi_only_title'))
                .fontSize(15).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.dc_wifi_only_sub'))
                .fontSize(11.5).fontColor(COLOR_TEXT_SECONDARY).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start);
            Toggle({ type: ToggleType.Switch, isOn: this.wifiOnly })
              .selectedColor(COLOR_PRIMARY)
              .onChange((on: boolean): void => { this.onWifiOnlyChange(on); });
          }
          .width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 });

          Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 45 });

          // 例外群
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(19).fontColor([$r('app.color.dc_ok')]);
            Text($r('app.string.pg_title'))
              .fontSize(15).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
            Text(this.protectedCount > 0 ? str('pg_count_short', this.protectedCount) : str('pg_none_short'))
              .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick((): void => { this.onOpenProtected(); });

          Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 45 });

          // 存储使用情况
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(19).fontColor([COLOR_PRIMARY]);
            Text($r('app.string.storage_title'))
              .fontSize(15).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick((): void => { this.onOpenStorageUsage(); });
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(16)
        .clip(true);

        // 排序方式
        Column() {
          Row({ space: 12 }) {
            Text($r('app.string.dc_sort_time'))
              .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
            if (this.sortMode !== DC_SORT_SIZE) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([COLOR_PRIMARY]);
            }
          }
          .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .onClick((): void => { this.onSelectSort(DC_SORT_TIME); });

          Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 14 });

          Row({ space: 12 }) {
            Text($r('app.string.dc_sort_size'))
              .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
            if (this.sortMode === DC_SORT_SIZE) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([COLOR_PRIMARY]);
            }
          }
          .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .onClick((): void => { this.onSelectSort(DC_SORT_SIZE); });
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(16)
        .clip(true);
      }
      .width('100%');
    }
  }
}

// —— 6. 单条文件操作抽屉（行末「...」/ 长按 / 右键） ——

@Component
export struct DownloadItemActionSheet {
  @Prop fileName: string = '';
  @Prop sessionTitle: string = '';
  @Prop sizeBytes: number = 0;
  @Prop state: string = '';
  @Prop savedLocal: boolean = false;
  @Prop canJump: boolean = false;
  @Prop canProtectGroup: boolean = false;
  @Prop protectedByRule: boolean = false;
  @Prop otherProtectedChatId: number = 0;
  onDismiss: () => void = (): void => {};
  onOpen: () => void = (): void => {};
  onSaveLocal: () => void = (): void => {};
  onPause: () => void = (): void => {};
  onResume: () => void = (): void => {};
  onAllowCellular: () => void = (): void => {};
  onJump: () => void = (): void => {};
  onForward: () => void = (): void => {};
  onQuickProtect: () => void = (): void => {};
  onManageProtection: () => void = (): void => {};
  onDeleteOrCancel: () => void = (): void => {};

  private isComplete(): boolean {
    return this.state === DC_STATE_COMPLETE;
  }

  private subtitle(): string {
    const parts: string[] = [];
    if (this.sessionTitle !== '') { parts.push(this.sessionTitle); }
    if (this.sizeBytes > 0) { parts.push(formatBytes(this.sizeBytes)); }
    return parts.join(' · ');
  }

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.fileName)
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Row({ space: 6 }) {
            if (this.protectedByRule) {
              SymbolGlyph($r('sys.symbol.checkmark_shield'))
                .fontSize(13).fontColor([$r('app.color.dc_ok')]);
            }
            Text(this.subtitle())
              .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
          }
          .width('100%');
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start);

        Column() {
          if (this.isComplete()) {
            this.sheetRow($r('sys.symbol.arrow_up_right'), $r('app.string.dc_action_open'), '',
              COLOR_TEXT_PRIMARY, (): void => { this.onOpen(); });
            Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 46 });
            if (this.savedLocal) {
              this.sheetRow($r('sys.symbol.checkmark_circle_fill'), $r('app.string.dc_badge_saved_local'), '',
                $r('app.color.dc_ok'), (): void => { this.onDismiss(); });
            } else {
              this.sheetRow($r('sys.symbol.square_and_arrow_down'), $r('app.string.dc_action_save'), '',
                COLOR_PRIMARY, (): void => { this.onSaveLocal(); });
            }
          } else {
            if (this.state === DC_STATE_DOWNLOADING) {
              this.sheetRow($r('sys.symbol.pause'), $r('app.string.dc_action_pause'), '',
                COLOR_TEXT_PRIMARY, (): void => { this.onPause(); });
            } else if (this.state === DC_STATE_WAITING_WIFI) {
              this.sheetRow($r('sys.symbol.arrow_down_circle'), $r('app.string.dc_allow_cellular'), '',
                COLOR_PRIMARY, (): void => { this.onAllowCellular(); });
            } else if (this.state === DC_STATE_PAUSED || this.state === DC_STATE_PARTIAL ||
              this.state === DC_STATE_FAILED) {
              this.sheetRow($r('sys.symbol.play_fill'),
                this.state === DC_STATE_FAILED ? $r('app.string.dc_action_retry') : $r('app.string.dc_action_resume'),
                '', COLOR_PRIMARY, (): void => { this.onResume(); });
            }
          }

          if (this.canJump) {
            Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 46 });
            this.sheetRow($r('sys.symbol.message'), $r('app.string.dc_jump_to_message'), '',
              COLOR_TEXT_PRIMARY, (): void => { this.onJump(); });
            Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 46 });
            this.sheetRow($r('sys.symbol.arrowshape_turn_up_right'), $r('app.string.fw_forward_original'), '',
              COLOR_TEXT_PRIMARY, (): void => { this.onForward(); });
          }

          if (this.protectedByRule) {
            Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 46 });
            this.sheetRow($r('sys.symbol.checkmark_shield'), $r('app.string.dc_manage_protected_group'),
              this.sessionTitle, $r('app.color.dc_ok'), (): void => { this.onManageProtection(); });
          } else if (this.canProtectGroup) {
            Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 46 });
            this.sheetRow($r('sys.symbol.checkmark_shield'), $r('app.string.dc_quick_protect_group'),
              this.sessionTitle, COLOR_PRIMARY, (): void => { this.onQuickProtect(); });
          }
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(16)
        .clip(true);

        // 删除 / 取消区（受保护时说明不可删并指向管理入口）
        Column() {
          if (this.protectedByRule && this.otherProtectedChatId === 0) {
            Row({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(18).fontColor([COLOR_TEXT_SECONDARY]);
              Column({ space: 2 }) {
                Text($r('app.string.dc_cannot_delete_protected'))
                  .fontSize(14.5).fontWeight(500).fontColor(COLOR_TEXT_SECONDARY);
                Text($r('app.string.dc_cannot_delete_protected_sub'))
                  .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);
            }
            .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .opacity(0.8)
            .onClick((): void => { this.onManageProtection(); });
          } else {
            Row({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor([DANGER_COLOR]);
              Text(this.isComplete() ? $r('app.string.dc_delete_cache') : $r('app.string.dc_action_cancel'))
                .fontSize(15).fontWeight(600).fontColor(DANGER_COLOR)
                .layoutWeight(1);
            }
            .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
            .onClick((): void => { this.onDeleteOrCancel(); });
          }
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(16)
        .clip(true);
      }
      .width('100%');
    }
  }

  @Builder
  private sheetRow(icon: Resource, title: ResourceStr, trailing: string, tint: ResourceColor,
    action: () => void) {
    Row({ space: 12 }) {
      SymbolGlyph(icon).fontSize(18).fontColor([tint]);
      Text(title).fontSize(15).fontWeight(500).fontColor(tint).layoutWeight(1);
      if (trailing !== '') {
        Text(trailing).fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 120 });
      }
    }
    .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
    .onClick(action);
  }
}

// —— 7. 混合批量删除确认抽屉 ——

@Component
export struct BatchDeleteConfirmSheet {
  @Prop completeCount: number = 0;
  @Prop activeCount: number = 0;
  @Prop skippedProtectedCount: number = 0;
  onDismiss: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  private deletableTotal(): number {
    return this.completeCount + this.activeCount;
  }

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Text(str('dc_batch_confirm_title', this.deletableTotal()))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');

        Column({ space: 6 }) {
          if (this.completeCount > 0) {
            Text(str('dc_batch_confirm_done', this.completeCount))
              .fontSize(13.5).fontColor(COLOR_TEXT_PRIMARY);
          }
          if (this.activeCount > 0) {
            Text(str('dc_batch_confirm_active', this.activeCount))
              .fontSize(13.5).fontColor(COLOR_TEXT_PRIMARY);
          }
          if (this.skippedProtectedCount > 0) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.checkmark_shield'))
                .fontSize(14).fontColor([$r('app.color.dc_ok')]);
              Text(str('dc_batch_confirm_skip_protected', this.skippedProtectedCount))
                .fontSize(13).fontWeight(500).fontColor($r('app.color.dc_ok'))
                .layoutWeight(1);
            }
            .width('100%')
            .margin({ top: 2 });
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(14);

        Row({ space: 10 }) {
          Button($r('app.string.cancel'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor($r('app.color.dc_chip'))
            .onClick((): void => { this.onDismiss(); });
          Button(str('dc_batch_delete_n', this.deletableTotal()))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(Color.White)
            .backgroundColor(DANGER_COLOR)
            .onClick((): void => { this.onConfirm(); });
        }
        .width('100%')
        .margin({ top: 4 });
      }
      .width('100%');
    }
  }
}

// —— 8. 普通缓存上限选择抽屉 ——

@Component
export struct CacheLimitPickerSheet {
  @Prop currentLimit: number = 0;
  onDismiss: () => void = (): void => {};
  onSelect: (limitBytes: number) => void = (_limitBytes: number): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { this.onDismiss(); } }) {
      Column({ space: 12 }) {
        Column({ space: 3 }) {
          Text($r('app.string.pg_ordinary_limit_title'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.pg_ordinary_limit_sub'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start);

        Column() {
          ForEach(CACHE_LIMIT_OPTIONS, (opt: number, idx: number) => {
            if (idx > 0) {
              Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 14 });
            }
            Row() {
              Text(opt === CACHE_LIMIT_UNLIMITED ? str('ms_cache_unlimited') : formatBytes(opt))
                .fontSize(15).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
              if (this.currentLimit === opt) {
                SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([COLOR_PRIMARY]);
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 13, bottom: 13 })
            .backgroundColor(this.currentLimit === opt ? accentSoft() : Color.Transparent)
            .onClick((): void => { this.onSelect(opt); });
          }, (opt: number): string => `${opt}`);
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_alt'))
        .borderRadius(16)
        .clip(true);
      }
      .width('100%');
    }
  }
}

// —— 9. 移出例外群确认抽屉 ——

@Component
export struct RemoveProtectionConfirmSheet {
  @Prop groupTitle: string = '';
  @Prop busy: boolean = false;
  onDismiss: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  build() {
    DownloadSheetShell({ onDismiss: (): void => { if (!this.busy) { this.onDismiss(); } } }) {
      Column({ space: 12 }) {
        Text(str('pg_remove_confirm_title', this.groupTitle))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .width('100%');
        Text($r('app.string.pg_remove_confirm_desc'))
          .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');

        Row({ space: 10 }) {
          Button($r('app.string.pg_keep_protected'))
            .layoutWeight(1).height(44)
            .fontSize(15).fontWeight(600)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor($r('app.color.dc_chip'))
            .enabled(!this.busy)
            .onClick((): void => { this.onDismiss(); });
          Button() {
            Row({ space: 6 }) {
              if (this.busy) {
                LoadingProgress().width(16).height(16).color(Color.White);
              }
              Text($r('app.string.pg_remove_confirm_action'))
                .fontSize(15).fontWeight(600).fontColor(Color.White);
            }
          }
          .layoutWeight(1).height(44)
          .backgroundColor(DANGER_COLOR)
          .enabled(!this.busy)
          .onClick((): void => { this.onConfirm(); });
        }
        .width('100%')
        .margin({ top: 4 });
      }
      .width('100%');
    }
  }
}
