import { fileIo } from '@kit.CoreFileKit';
import { image, sendableImage } from '@kit.ImageKit';
import { logE } from './log';

// Off-UI-thread WebP tile decoder. Returns a sendable PixelMap that the caller
// converts on the UI thread via sendableImage.convertToPixelMap().
@Concurrent
export async function decodeEmojiTileSendable(tilePath: string): Promise<sendableImage.PixelMap | undefined> {
  let source: sendableImage.ImageSource | undefined = undefined;
  try {
    source = sendableImage.createImageSource(tilePath);
    const opts: image.DecodingOptions = {
      editable: false,
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    };
    return await source.createPixelMap(opts);
  } catch (e) {
    logE(`decodeEmojiTileSendable(${tilePath}) failed: ${e}`);
    return undefined;
  } finally {
    if (source !== undefined) {
      try {
        source.release();
      } catch (_e) {
        // Ignore release errors on torn-down decode.
      }
    }
  }
}

// Off-UI-thread batch slicer: crops [startTile, endTile) from the downloaded
// Apple sprite sheet PNG and packs each 8x8-cell tile to lossless WebP on disk.
// Returns total encoded bytes for this batch, or -1 on failure.
@Concurrent
export async function sliceEmojiSheetBatch(
  pngPath: string,
  outDir: string,
  startTile: number,
  endTile: number,
  columns: number,
  rows: number,
  cellStride: number,
  tileCells: number,
  tilesPerRow: number
): Promise<number> {
  let source: image.ImageSource | undefined = undefined;
  let packer: image.ImagePacker | undefined = undefined;
  let batchBytes: number = 0;
  try {
    source = image.createImageSource(pngPath);
    const info: image.ImageInfo = await source.getImageInfo();
    const sheetW: number = info.size.width;
    const sheetH: number = info.size.height;
    const minW: number = columns * cellStride;
    const minH: number = rows * cellStride;
    if (sheetW < minW || sheetH < minH) {
      logE(`sliceEmojiSheetBatch invalid sheet size ${sheetW}x${sheetH}, expected >= ${minW}x${minH}`);
      return -1;
    }
    packer = image.createImagePacker();
    const formats: Array<string> = packer.supportedFormats;
    const mime: string = formats.indexOf('image/webp') >= 0 ? 'image/webp' : 'image/png';
    const tilePx: number = tileCells * cellStride;

    for (let tileId: number = startTile; tileId < endTile; tileId++) {
      const tileRow: number = Math.floor(tileId / tilesPerRow);
      const tileCol: number = tileId % tilesPerRow;
      const rx: number = tileCol * tilePx;
      const ry: number = tileRow * tilePx;
      const rw: number = Math.min(sheetW - rx, tilePx);
      const rh: number = Math.min(sheetH - ry, tilePx);
      if (rw <= 0 || rh <= 0) { continue; }

      const region: image.Region = { x: rx, y: ry, size: { width: rw, height: rh } };
      let pm: image.PixelMap = await source.createPixelMap({
        editable: false,
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
        desiredRegion: region
      });
      try {
        const pmInfo: image.ImageInfo = pm.getImageInfoSync();
        if (pmInfo.size.width !== rw || pmInfo.size.height !== rh) {
          await pm.release();
          pm = await source.createPixelMap({
            editable: true,
            desiredPixelFormat: image.PixelMapFormat.RGBA_8888
          });
          await pm.crop(region);
        }
        const tilePath: string = `${outDir}/tile_${tileId}.webp`;
        const fdFile: fileIo.File = fileIo.openSync(
          tilePath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
        );
        try {
          const packOpts: image.PackingOption = { format: mime, quality: 90 };
          await packer.packToFile(pm, fdFile.fd, packOpts);
        } finally {
          fileIo.closeSync(fdFile);
        }
        batchBytes += fileIo.statSync(tilePath).size;
      } finally {
        try {
          await pm.release();
        } catch (_releaseErr) {
          // Ignore release failure.
        }
      }
    }
    return batchBytes;
  } catch (e) {
    logE(`sliceEmojiSheetBatch(${startTile}..${endTile}) failed: ${e}`);
    return -1;
  } finally {
    if (packer !== undefined) {
      try {
        await packer.release();
      } catch (_e) {}
    }
    if (source !== undefined) {
      try {
        await source.release();
      } catch (_e) {}
    }
  }
}
