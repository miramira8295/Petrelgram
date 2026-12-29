import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { HandwriteComponent, HandwriteController, PenType } from '@kit.Penkit';
import { showToast } from '../../util/toast';
import {
  handwriteDraftFilePath, handwriteImageFilePath, isValidHandwriteRect
} from '../../util/handwriteExport';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { logE } from '../../util/log';

// 三折叠 / 平板手写笔涂鸦与速记弹层（基于华为 Pen Kit HandwriteComponent）。
// 支持钢笔/圆珠笔/马克笔/荧光笔/马赛克笔及一笔成形，完成后导出 JPEG 图片直接加入待发送列表。
@Component
export struct HandwriteSketchSheet {
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  onExported: (imagePath: string, width: number, height: number) => void =
    (): void => {};
  onClose: () => void = (): void => {};

  @State private canvasReady: boolean = false;
  @State private exporting: boolean = false;
  private controller: HandwriteController = new HandwriteController();
  private draftPath: string = '';

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.draftPath = handwriteDraftFilePath(ctx.cacheDir, Date.now());
    this.controller.onLoad((err: BusinessError, _path: string): void => {
      if (err !== undefined && err !== null && err.code !== 0) {
        logE(`HandwriteSketchSheet onLoad error: code=${err.code} msg=${err.message}`);
      }
    });
  }

  aboutToDisappear(): void {
    if (this.draftPath !== '') {
      try {
        if (fs.accessSync(this.draftPath)) {
          fs.unlinkSync(this.draftPath);
        }
      } catch (_e) {
      }
    }
  }

  private async exportSketch(): Promise<void> {
    if (this.exporting || !this.canvasReady) {
      return;
    }
    this.exporting = true;
    let pixelMap: image.PixelMap | null = null;
    let outFile: fs.File | null = null;
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      await this.controller.save(this.draftPath);
      const rect = this.controller.getContentRange();
      if (rect === undefined || rect === null ||
        !isValidHandwriteRect(rect.left, rect.top, rect.right, rect.bottom)) {
        showToast($r('app.string.hw_empty_canvas'), 1600);
        this.exporting = false;
        return;
      }
      pixelMap = await this.controller.getThumbnail(rect);
      const info: image.ImageInfo = await pixelMap.getImageInfo();
      const packer: image.ImagePacker = image.createImagePacker();
      const packed: ArrayBuffer = await packer.packToData(pixelMap, {
        format: 'image/jpeg',
        quality: 92
      });
      await packer.release();
      const destPath: string = handwriteImageFilePath(ctx.cacheDir, Date.now());
      outFile = fs.openSync(destPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE);
      fs.writeSync(outFile.fd, packed);
      fs.closeSync(outFile);
      outFile = null;
      const width: number = info.size.width > 0 ? info.size.width : 1080;
      const height: number = info.size.height > 0 ? info.size.height : 1080;
      this.exporting = false;
      this.onExported(destPath, width, height);
    } catch (e) {
      logE(`HandwriteSketchSheet.exportSketch failed: ${(e as Error).message}`);
      showToast($r('app.string.hw_export_failed'), 1800);
      this.exporting = false;
    } finally {
      if (outFile !== null) {
        try {
          fs.closeSync(outFile);
        } catch (_closeErr) {
        }
      }
      if (pixelMap !== null) {
        try {
          await pixelMap.release();
        } catch (_relErr) {
        }
      }
    }
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(20).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(40).height(40).borderRadius(20)
        .backgroundColor($r('app.color.surface'))
        .justifyContent(FlexAlign.Center)
        .accessibilityText($r('app.string.cancel'))
        .onClick((): void => { this.onClose(); });

        Text($r('app.string.cp_handwrite'))
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .maxLines(1);

        Row() {
          if (this.exporting) {
            LoadingProgress().width(20).height(20).color(Color.White);
          } else {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(20).fontColor([Color.White]);
          }
        }
        .width(40).height(40).borderRadius(20)
        .backgroundColor(COLOR_PRIMARY)
        .opacity(this.canvasReady && !this.exporting ? 1 : 0.45)
        .justifyContent(FlexAlign.Center)
        .enabled(this.canvasReady && !this.exporting)
        .accessibilityText($r('app.string.hw_done'))
        .onClick((): void => {
          this.exportSketch();
        });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.topSafe + 10, bottom: 10 })
      .alignItems(VerticalAlign.Center);

      Stack() {
        HandwriteComponent({
          handwriteController: this.controller,
          defaultPenType: PenType.PEN,
          widthRatio: 1,
          heightRatio: 1,
          onInit: (): void => {
            this.canvasReady = true;
            if (this.draftPath !== '') {
              try {
                this.controller.load(this.draftPath);
              } catch (e) {
                logE(`HandwriteSketchSheet.load failed: ${(e as Error).message}`);
              }
            }
          }
        });
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ bottom: this.bottomSafe });
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'));
  }
}
