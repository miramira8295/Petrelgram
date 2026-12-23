import { image } from '@kit.ImageKit';
import { sendableImage } from '@kit.ImageKit';
import { DecodeSize, decodeDesiredSize } from './decodeSize';
import { adaptCircularAvatarRgba, AvatarCornerAdaptResult } from './avatarCornerAdapt';
import { AvatarDecodeOutput } from './avatarDecodeOutput';
import { logE } from './log';

// Image decoding, off the UI thread.
//
// The decode itself was never the problem — 11–20ms per photo is normal for a
// 700×1280 JPEG. The problem was WHERE it ran: a device capture showed every
// CreatePixelMap on the process's main tid, because `await` in ArkTS yields the
// call stack without leaving the thread. Two or three photos entering the
// viewport in the same frame therefore spent 40ms of that frame decoding, which
// is exactly the dropped frames the jank monitor reported while scrolling a
// media-heavy chat.
//
// TaskPool runs this on a worker. PixelMap is not transferable across the
// concurrency boundary, which is what sendableImage exists for: decode to a
// sendable PixelMap here, and the caller converts it back on its own thread.
//
// desiredSize is an exact output size, NOT a bounding box: handing it the
// display box squeezes the photo into that shape, because the PixelMap itself
// comes out distorted and ImageFit.Cover has nothing left to crop. Scale the
// SOURCE dimensions so the result still covers the box at the original aspect
// ratio, and let Cover do the cropping.
//
// 缩不缩、缩多少由 util/decodeSize 决定——小幅缩放不走这条路，它的采样质量
// 不如渲染阶段的 interpolation(High)（issue #92 的头像斜边锯齿）。
// opaque=true 时按 RGB_565 出图（见 pixelCache.PixelRequest.opaque 的说明）：
// 每像素省一半字节，代价是平滑渐变上的色阶，且会丢掉 alpha 通道。
@Concurrent
export async function decodeSendable(
  path: string, targetW: number, targetH: number, opaque: boolean
): Promise<sendableImage.PixelMap | undefined> {
  let source: sendableImage.ImageSource | undefined = undefined;
  try {
    // sendableImage.ImageSource only exposes createPixelMap/release, so the
    // dimensions come from a plain ImageSource — that call just parses the
    // header, and it runs on this worker too.
    const opts: image.DecodingOptions = {};
    const probe: image.ImageSource = image.createImageSource(path);
    try {
      const info: image.ImageInfo = await probe.getImageInfo();
      const want: DecodeSize | undefined =
        decodeDesiredSize(info.size.width, info.size.height, targetW, targetH);
      // undefined = 原样解码。**不是所有缩放都值得交给解码器**：见 decodeSize
      // 里的说明，小幅缩放换来的是斜边锯齿，而省不下什么。
      if (want !== undefined) {
        opts.desiredSize = { width: want.width, height: want.height };
      }
      if (opaque) {
        opts.desiredPixelFormat = image.PixelMapFormat.RGB_565;
      }
    } finally {
      // 路径失效时 createImageSource 给的是 undefined（见 pixelCache）。
      probe?.release();
    }
    source = sendableImage.createImageSource(path);
    return await source.createPixelMap(opts);
  } catch (e) {
    logE(`pixelDecodeTask(${path}) failed: ${e}`);
    return undefined;
  } finally {
    if (source !== undefined) {
      try {
        source.release();
      } catch (e) {
        logE(`pixelDecodeTask release failed: ${e}`);
      }
    }
  }
}

// 头像专用离线解码通道：在 TaskPool 工作线程内完成 RGBA_8888 解码，并顺手执行
// 预裁圆头像检测与单色圆标原位补角（复杂多色圆图则标记 circleFallback 交由渲染层切纯圆）。
// 仅首次解码执行一次，结果随 pixelCache LRU 复用，主线程滑动零开销。
@Concurrent
export async function decodeAvatarSendable(
  path: string, targetW: number, targetH: number
): Promise<AvatarDecodeOutput> {
  const out: AvatarDecodeOutput = new AvatarDecodeOutput();
  let source: sendableImage.ImageSource | undefined = undefined;
  try {
    const opts: image.DecodingOptions = {
      editable: true,
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    };
    const probe: image.ImageSource = image.createImageSource(path);
    try {
      const info: image.ImageInfo = await probe.getImageInfo();
      const want: DecodeSize | undefined =
        decodeDesiredSize(info.size.width, info.size.height, targetW, targetH);
      if (want !== undefined) {
        opts.desiredSize = { width: want.width, height: want.height };
      }
    } finally {
      probe?.release();
    }
    source = sendableImage.createImageSource(path);
    const pm: sendableImage.PixelMap = await source.createPixelMap(opts);
    try {
      const pmInfo: image.ImageInfo = pm.getImageInfoSync();
      const w: number = pmInfo.size.width;
      const h: number = pmInfo.size.height;
      const byteCount: number = pm.getPixelBytesNumber();
      if (w >= 24 && h >= 24 && byteCount === w * h * 4) {
        const buf: ArrayBuffer = new ArrayBuffer(byteCount);
        pm.readPixelsToBufferSync(buf);
        const adapt: AvatarCornerAdaptResult = adaptCircularAvatarRgba(new Uint8Array(buf), w, h);
        if (adapt.modified) {
          pm.writeBufferToPixelsSync(buf);
        } else if (adapt.kind === 'circle_fallback') {
          out.circleFallback = true;
        }
      }
    } catch (_e) {
      // 像素采样/补角失败时回退原图显示，绝不影响头像出图。
    }
    out.pixelMap = pm;
    return out;
  } catch (e) {
    logE(`decodeAvatarSendable(${path}) failed: ${e}`);
    return out;
  } finally {
    if (source !== undefined) {
      try {
        source.release();
      } catch (e) {
        logE(`decodeAvatarSendable release failed: ${e}`);
      }
    }
  }
}
