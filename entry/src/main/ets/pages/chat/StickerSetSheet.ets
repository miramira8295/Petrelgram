import { showToast } from '../../util/toast';
import { StickerPreviewHold } from './StickerPreviewHold';
import { StickerPreviewDialog } from './StickerPreviewDialog';
// 「这张贴纸是哪一包的」——点消息里的贴纸弹出来的合集面板。
//
// 只读一屏：合集名、内容网格、底部「添加/移除贴纸」。点格子直接把那张贴纸发到
// 当前会话（和官方端一致）。动态贴纸在这里只画缩略图，不起 Lottie/视频：一屏
// 几十格，全部动起来是一次可见的掉帧；长按才在独立预览里播放当前一张。
import { getTdClient } from '../../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { parseStickerSetInfo, parseStickerSetItems, StickerSetInfo, StickerSetItem } from '../../util/stickerSetItems';
import { setStickerSetInstalled } from '../../store/StickerApi';
import { COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, COLOR_PRIMARY } from '../../util/theme';
import { str } from '../../util/strings';
import { promptAction } from '@kit.ArkUI';
import { logE } from '../../util/log';
import { mediaPanelColumns, mediaPanelTemplate } from './EmojiDrawerState';

@ComponentV2
export struct StickerSetSheet {
  @Param setId: string = '';
  @Event onPick: (item: StickerSetItem) => void = (): void => {};

  @Local items: StickerSetItem[] = [];
  @Local info: StickerSetInfo = { id: '', title: '', name: '', installed: false, count: 0 };
  @Local loading: boolean = true;
  @Local failed: boolean = false;
  @Local busy: boolean = false;
  @Local private gridWidth: number = 0;
  private disposed: boolean = false;
  private canFavorite: boolean = true;
  private previewController: CustomDialogController | null = null;
  private previewOpen: boolean = false;
  private previewGeneration: number = 0;
  private previewHold: StickerPreviewHold | null = null;

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.previewHold?.cancel();
    this.previewHold = null;
    this.previewGeneration++;
    this.previewController?.close();
    this.previewController = null;
    this.previewOpen = false;
  }

  private previewSticker(item: StickerSetItem): void {
    if (this.disposed || this.previewOpen || item.fileId === 0) { return; }
    this.previewOpen = true;
    const generation = ++this.previewGeneration;
    const hold = new StickerPreviewHold();
    this.previewHold = hold;
    hold.begin();
    hold.onFinish = (send: boolean, x: number, y: number): void => {
      if (generation !== this.previewGeneration) { return; }
      this.previewController?.close();
      this.previewController = null;
      this.previewOpen = false;
      this.previewHold = null;
      if (send && !this.disposed) {
        this.onPick(item);
      }
    };
    this.previewController = new CustomDialogController({
      builder: StickerPreviewDialog({ hold: hold, data: { fileId: item.fileId, format: item.format, emoji: item.emoji,
        thumbPath: item.thumbPath, width: item.width, height: item.height, canFavorite: this.canFavorite },
        ownerActive: (): boolean => !this.disposed && generation === this.previewGeneration,
        onClosed: (): void => {
          if (generation === this.previewGeneration) { this.previewOpen = false; this.previewController = null; }
        } }),
      autoCancel: false, customStyle: true, isModal: false, alignment: DialogAlignment.Center
    });
    this.previewController.open();
  }

  private stickerGridColumns(): number {
    const w: number = this.gridWidth > 0 ? this.gridWidth : 340;
    return Math.max(4, Math.min(7, mediaPanelColumns(w, 'sticker')));
  }

  private load(): void {
    const req: TdRequest = { '@type': 'getStickerSet' };
    req['set_id'] = this.setId;
    getTdClient().send(req, 12000).then((res: TdObject): void => {
      if (this.disposed) { return; }
      const stickerType = res['sticker_type'] as TdObject | undefined;
      this.canFavorite = stickerType?.['@type'] !== 'stickerTypeCustomEmoji';
      this.info = parseStickerSetInfo(res);
      this.items = parseStickerSetItems(res);
      this.loading = false;
      this.failed = false;
      this.downloadThumbs();
    }).catch((e: TdError): void => {
      if (this.disposed) { return; }
      this.loading = false;
      this.failed = true;
      logE(`StickerSetSheet.getStickerSet failed: ${e.message}`);
    });
  }

  // 缩略图逐张同步下载（每张几 KB），到一张补一张。
  // 不批量等全部到齐：合集可以有 120 张，等齐就是一屏空白等好几秒。
  private downloadThumbs(): void {
    for (const item of this.items) {
      if (item.thumbFileId === 0 || item.thumbPath !== '') {
        continue;
      }
      const req: TdRequest = { '@type': 'downloadFile' };
      req['file_id'] = item.thumbFileId;
      req['priority'] = 1;
      req['synchronous'] = true;
      const wanted: number = item.fileId;
      getTdClient().send(req).then((f: TdObject): void => {
        if (this.disposed) { return; }
        const local = f['local'] as TdObject | undefined;
        const path: string = local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
        if (path === '') { return; }
        this.items = this.items.map((s: StickerSetItem): StickerSetItem => s.fileId !== wanted ? s : {
          fileId: s.fileId, thumbFileId: s.thumbFileId, thumbPath: path,
          format: s.format, emoji: s.emoji, width: s.width, height: s.height
        });
      }).catch((e: TdError): void => {
        logE(`StickerSetSheet.downloadThumb failed: ${e.message}`);
      });
    }
  }

  private toggleInstalled(): void {
    if (this.busy || this.info.id === '') { return; }
    this.busy = true;
    const next: boolean = !this.info.installed;
    setStickerSetInstalled(this.info.id, next, false).then((): void => {
      if (this.disposed) { return; }
      this.busy = false;
      this.info = {
        id: this.info.id, title: this.info.title, name: this.info.name,
        installed: next, count: this.info.count
      };
      showToast(next ? $r('app.string.ss_added') : $r('app.string.ss_removed'), 1500);
    }).catch((e: TdError): void => {
      if (this.disposed) { return; }
      this.busy = false;
      logE(`StickerSetSheet.changeStickerSet failed: ${e.message}`);
      showToast($r('app.string.ss_action_failed'), 1800);
    });
  }

  build() {
    Column() {
      Column({ space: 2 }) {
        Text(this.info.title !== '' ? this.info.title : str('sticker_tab'))
          .fontSize(17).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(str('ss_count', `${this.items.length}`))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 56, bottom: 8 });

      if (this.loading) {
        Column() {
          LoadingProgress().width(36).height(36).color(COLOR_PRIMARY);
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
      } else if (this.failed) {
        Column() {
          Text($r('app.string.ss_load_failed'))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
      } else {
        Grid() {
          ForEach(this.items, (item: StickerSetItem): void => {
            GridItem() {
              Stack() {
                if (item.thumbPath !== '') {
                  Image(item.thumbPath.startsWith('/') ? `file://${item.thumbPath}` : item.thumbPath)
                    .draggable(false)
                    .width('86%').height('86%').objectFit(ImageFit.Contain);
                } else {
                  // 缩略图还没到：用贴纸自带的 emoji 顶位，格子高度不跳。
                  Text(item.emoji).fontSize(26);
                }
              }
              .width('100%').aspectRatio(1)
              .onTouch((event: TouchEvent): void => { this.previewHold?.touch(event); })
              .gesture(GestureGroup(GestureMode.Exclusive,
                LongPressGesture().onAction((): void => { this.previewSticker(item); })
                  .onActionCancel((): void => { this.previewHold?.finish(0, 0, true); }),
                TapGesture().onAction((): void => {
                  if (!this.previewOpen && !this.disposed) { this.onPick(item); }
                })
              ));
            }
            // **key 必须带上缩略图是否到位**。缩略图是逐张异步下载、到一张换
            // 一次 items 数组的；key 只有 fileId 的话，ArkUI 判定这一格没变、
            // 不重建，于是第一次打开面板全是 emoji 占位，退出再进才正常
            // （那时文件已在本地，parse 出来就带路径）。同一条教训在消息行上
            // 踩过：字段不进 key 就会被复用丢掉。
          }, (item: StickerSetItem): string => `${item.fileId}_${item.thumbPath !== '' ? 1 : 0}`);
        }
        .columnsTemplate(mediaPanelTemplate(this.stickerGridColumns()))
        .rowsGap(6).columnsGap(6)
        .width('100%').layoutWeight(1)
        .padding({ left: 12, right: 12 })
        .scrollBar(BarState.Off)
        .onAreaChange((_old: Area, area: Area): void => {
          const w: number = Number(area.width);
          if (w > 0 && Math.abs(w - this.gridWidth) > 1) {
            this.gridWidth = w;
          }
        });
      }

      if (!this.loading && !this.failed) {
        Button(this.info.installed ? $r('app.string.ss_remove') : $r('app.string.ss_add'))
          .fontSize(16)
          .fontColor(this.info.installed ? Color.Red : Color.White)
          .backgroundColor(this.info.installed ? $r('app.color.surface_alt') : COLOR_PRIMARY)
          .width('100%').height(44).borderRadius(12)
          .enabled(!this.busy)
          .margin({ top: 10 })
          .onClick((): void => { this.toggleInstalled(); });
      }
    }
    .width('100%').height('100%')
    // 顶部 44 给 bindSheet 自带的关闭按钮让位（同 diceSheet）。
    .padding({ left: 16, right: 16, top: 44, bottom: 16 });
  }
}
