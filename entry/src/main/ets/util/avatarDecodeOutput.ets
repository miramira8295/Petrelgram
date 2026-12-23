import { sendableImage } from '@kit.ImageKit';

// 独立导出给 @Concurrent decodeAvatarSendable 使用（ArkTS 规定并发函数只能引用 import 或局部变量）。
@Sendable
export class AvatarDecodeOutput {
  pixelMap: sendableImage.PixelMap | undefined = undefined;
  circleFallback: boolean = false;
}
