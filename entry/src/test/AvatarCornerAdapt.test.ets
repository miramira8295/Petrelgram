import { describe, expect, it } from '@ohos/hypium';
import { adaptCircularAvatarRgba } from '../main/ets/util/avatarCornerAdapt';
import { pixelCacheKey } from '../main/ets/util/pixelCacheKey';

function fillPixel(buf: Uint8Array, w: number, x: number, y: number, r: number, g: number, b: number, a: number): void {
  const off: number = (y * w + x) * 4;
  buf[off] = r;
  buf[off + 1] = g;
  buf[off + 2] = b;
  buf[off + 3] = a;
}

function makeCircularAvatar(
  size: number,
  radiusScale: number,
  matte: number[],
  multiColorRim: boolean
): Uint8Array {
  const buf: Uint8Array = new Uint8Array(size * size * 4);
  const cx: number = (size - 1) * 0.5;
  const cy: number = (size - 1) * 0.5;
  const rCircle: number = (size * 0.5) * radiusScale;
  for (let y: number = 0; y < size; y++) {
    for (let x: number = 0; x < size; x++) {
      const d: number = Math.hypot(x - cx, y - cy);
      if (d <= rCircle) {
        if (multiColorRim) {
          const isLeft: boolean = x < cx;
          fillPixel(buf, size, x, y, isLeft ? 220 : 30, isLeft ? 60 : 120, isLeft ? 50 : 230, 255);
        } else {
          // 纯绿圆标，中心带白色图形模拟 Logo
          const inLogo: boolean = d < rCircle * 0.45;
          fillPixel(buf, size, x, y, inLogo ? 255 : 28, inLogo ? 255 : 168, inLogo ? 255 : 112, 255);
        }
      } else {
        fillPixel(buf, size, x, y, matte[0], matte[1], matte[2], matte[3]);
      }
    }
  }
  return buf;
}

export default function avatarCornerAdaptTest(): void {
  describe('AvatarCornerAdapt', (): void => {
    it('fills_white_corners_of_solid_circular_badge_into_full_squircle', 0, (): void => {
      const size: number = 96;
      const buf: Uint8Array = makeCircularAvatar(size, 0.96, [255, 255, 255, 255], false);
      const res = adaptCircularAvatarRgba(buf, size, size);
      expect(res.kind).assertEqual('filled_squircle');
      expect(res.modified).assertTrue();
      // 左上角 (0, 0) 已被替换成内圆边缘主色（绿色）而非白色
      expect(buf[0]).assertEqual(28);
      expect(buf[1]).assertEqual(168);
      expect(buf[2]).assertEqual(112);
      expect(buf[3]).assertEqual(255);
      // 中心白色 Logo 像素完全未被破坏
      const centerOff: number = (48 * size + 48) * 4;
      expect(buf[centerOff]).assertEqual(255);
      expect(buf[centerOff + 1]).assertEqual(255);
      expect(buf[centerOff + 2]).assertEqual(255);
    });

    it('fills_transparent_corners_of_solid_png_circular_emblem', 0, (): void => {
      const size: number = 96;
      const buf: Uint8Array = makeCircularAvatar(size, 0.95, [0, 0, 0, 0], false);
      const res = adaptCircularAvatarRgba(buf, size, size);
      expect(res.kind).assertEqual('filled_squircle');
      expect(res.modified).assertTrue();
      expect(buf[3]).assertEqual(255);
      expect(buf[1]).assertEqual(168);
    });

    it('falls_back_to_pure_circle_for_multicolor_photo_circular_avatar', 0, (): void => {
      const size: number = 96;
      const buf: Uint8Array = makeCircularAvatar(size, 0.97, [0, 0, 0, 255], true);
      const res = adaptCircularAvatarRgba(buf, size, size);
      expect(res.kind).assertEqual('circle_fallback');
      expect(res.modified).assertFalse();
      // 原缓冲保持未改写
      expect(buf[0]).assertEqual(0);
      expect(buf[1]).assertEqual(0);
      expect(buf[2]).assertEqual(0);
    });

    it('leaves_normal_photos_and_white_background_small_icons_untouched', 0, (): void => {
      const size: number = 96;
      // 1) 普通彩色满幅图
      const photo: Uint8Array = new Uint8Array(size * size * 4);
      for (let i: number = 0; i < size * size; i++) {
        photo[i * 4] = 60; photo[i * 4 + 1] = 140; photo[i * 4 + 2] = 210; photo[i * 4 + 3] = 255;
      }
      expect(adaptCircularAvatarRgba(photo, size, size).kind).assertEqual('normal');

      // 2) 白底中间小圆标（直径仅 50%，四周有大片留白）：不应误判为预裁全幅圆头像
      const smallIcon: Uint8Array = makeCircularAvatar(size, 0.5, [255, 255, 255, 255], false);
      expect(adaptCircularAvatarRgba(smallIcon, size, size).kind).assertEqual('normal');

      // 3) 缓存键区分头像适配与普通解码
      expect(pixelCacheKey('/a/av.jpg', 120, 120, false, true)).assertEqual('/a/av.jpg@120x120#av');
      expect(pixelCacheKey('/a/av.jpg', 120, 120, false, false)).assertEqual('/a/av.jpg@120x120');
    });
  });
}
