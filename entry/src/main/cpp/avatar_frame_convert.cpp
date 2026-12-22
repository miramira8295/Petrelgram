#include "avatar_frame_convert.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <vector>

namespace {

constexpr int32_t kMaxSourceDim = 4096;
constexpr int32_t kMinMaxSide = 32;
constexpr int32_t kMaxMaxSide = 512;

constexpr int32_t kPixelFormatRgba8888 = 3;   // PIXEL_FORMAT_RGBA_8888
constexpr int32_t kAlphaTypeOpaque = 1;       // PIXELMAP_ALPHA_TYPE_OPAQUE

// OH_NativeBuffer_Format values (buffer_common.h)
constexpr int32_t kFmtRgbx8888 = 11;
constexpr int32_t kFmtRgba8888 = 12;
constexpr int32_t kFmtBgrx8888 = 19;
constexpr int32_t kFmtBgra8888 = 20;
constexpr int32_t kFmtYcbcr420Sp = 24; // NV12
constexpr int32_t kFmtYcrcb420Sp = 25; // NV21
constexpr int32_t kFmtYcbcr420P = 28;  // I420
constexpr int32_t kFmtYcrcb420P = 29;  // YV12
constexpr int32_t kFmtImageJpegTag = 2000;

inline uint8_t Clamp255(int32_t v) {
    return v < 0 ? 0 : (v > 255 ? 255 : static_cast<uint8_t>(v));
}

inline int32_t AlignUp(int32_t value, int32_t align) {
    return ((value + align - 1) / align) * align;
}

inline void YuvToRgba(uint8_t yRaw, uint8_t uRaw, uint8_t vRaw, uint8_t *dst) {
    // BT.601 limited-range (16..235 luma, 16..240 chroma)
    const int32_t c = static_cast<int32_t>(yRaw) - 16;
    const int32_t d = static_cast<int32_t>(uRaw) - 128;
    const int32_t e = static_cast<int32_t>(vRaw) - 128;
    const int32_t yScaled = c < 0 ? 0 : c * 298;
    dst[0] = Clamp255((yScaled + 409 * e + 128) >> 8);
    dst[1] = Clamp255((yScaled - 100 * d - 208 * e + 128) >> 8);
    dst[2] = Clamp255((yScaled + 516 * d + 128) >> 8);
    dst[3] = 255;
}

bool ConvertSemiPlanar420(const uint8_t *src, size_t byteLen,
                          int32_t width, int32_t height, int32_t rowStride,
                          int32_t dstW, int32_t dstH, bool isNv21,
                          std::vector<uint8_t> &rgba) {
    if (rowStride < width) {
        return false;
    }
    const size_t stride = static_cast<size_t>(rowStride);
    int32_t sliceHeight = height;
    const int32_t aligns[] = {16, 32, 64};
    for (int32_t a : aligns) {
        const int32_t aligned = AlignUp(height, a);
        if (aligned > height) {
            const size_t expected = stride * static_cast<size_t>(aligned) * 3 / 2;
            if (byteLen == expected) {
                sliceHeight = aligned;
                break;
            }
        }
    }
    const size_t uvBase = stride * static_cast<size_t>(sliceHeight);
    const size_t uvRows = static_cast<size_t>((height + 1) / 2);
    if (uvBase + stride * uvRows > byteLen) {
        return false;
    }

    rgba.resize(static_cast<size_t>(dstW) * static_cast<size_t>(dstH) * 4);
    for (int32_t dy = 0; dy < dstH; ++dy) {
        const int32_t sy = static_cast<int32_t>((static_cast<int64_t>(dy) * height) / dstH);
        const size_t yRow = static_cast<size_t>(sy) * stride;
        const size_t uvRow = uvBase + static_cast<size_t>(sy >> 1) * stride;
        uint8_t *outRow = rgba.data() + static_cast<size_t>(dy) * static_cast<size_t>(dstW) * 4;
        for (int32_t dx = 0; dx < dstW; ++dx) {
            const int32_t sx = static_cast<int32_t>((static_cast<int64_t>(dx) * width) / dstW);
            const size_t uvIdx = uvRow + static_cast<size_t>(sx & ~1);
            const uint8_t y = src[yRow + static_cast<size_t>(sx)];
            const uint8_t u = isNv21 ? src[uvIdx + 1] : src[uvIdx];
            const uint8_t v = isNv21 ? src[uvIdx] : src[uvIdx + 1];
            YuvToRgba(y, u, v, outRow + static_cast<size_t>(dx) * 4);
        }
    }
    return true;
}

bool ConvertPlanar420(const uint8_t *src, size_t byteLen,
                      int32_t width, int32_t height, int32_t rowStride,
                      int32_t dstW, int32_t dstH, bool isYv12,
                      std::vector<uint8_t> &rgba) {
    if (rowStride < width) {
        return false;
    }
    const size_t yStride = static_cast<size_t>(rowStride);
    const size_t uvStride = static_cast<size_t>((rowStride + 1) / 2);
    const size_t chromaH = static_cast<size_t>((height + 1) / 2);
    const size_t yBytes = yStride * static_cast<size_t>(height);
    const size_t uvBytes = uvStride * chromaH;
    if (yBytes + uvBytes * 2 > byteLen) {
        return false;
    }
    const size_t uBase = isYv12 ? (yBytes + uvBytes) : yBytes;
    const size_t vBase = isYv12 ? yBytes : (yBytes + uvBytes);

    rgba.resize(static_cast<size_t>(dstW) * static_cast<size_t>(dstH) * 4);
    for (int32_t dy = 0; dy < dstH; ++dy) {
        const int32_t sy = static_cast<int32_t>((static_cast<int64_t>(dy) * height) / dstH);
        const size_t yRow = static_cast<size_t>(sy) * yStride;
        const size_t uvRow = static_cast<size_t>(sy >> 1) * uvStride;
        uint8_t *outRow = rgba.data() + static_cast<size_t>(dy) * static_cast<size_t>(dstW) * 4;
        for (int32_t dx = 0; dx < dstW; ++dx) {
            const int32_t sx = static_cast<int32_t>((static_cast<int64_t>(dx) * width) / dstW);
            const size_t uvX = static_cast<size_t>(sx >> 1);
            const uint8_t y = src[yRow + static_cast<size_t>(sx)];
            const uint8_t u = src[uBase + uvRow + uvX];
            const uint8_t v = src[vBase + uvRow + uvX];
            YuvToRgba(y, u, v, outRow + static_cast<size_t>(dx) * 4);
        }
    }
    return true;
}

bool ConvertRgb32(const uint8_t *src, size_t byteLen,
                  int32_t width, int32_t height, int32_t rowStride,
                  int32_t dstW, int32_t dstH, bool swapRb,
                  std::vector<uint8_t> &rgba) {
    if (rowStride < width * 4) {
        return false;
    }
    const size_t stride = static_cast<size_t>(rowStride);
    if (stride * static_cast<size_t>(height) > byteLen) {
        return false;
    }
    rgba.resize(static_cast<size_t>(dstW) * static_cast<size_t>(dstH) * 4);
    for (int32_t dy = 0; dy < dstH; ++dy) {
        const int32_t sy = static_cast<int32_t>((static_cast<int64_t>(dy) * height) / dstH);
        const uint8_t *inRow = src + static_cast<size_t>(sy) * stride;
        uint8_t *outRow = rgba.data() + static_cast<size_t>(dy) * static_cast<size_t>(dstW) * 4;
        if (dstW == width && !swapRb) {
            std::memcpy(outRow, inRow, static_cast<size_t>(dstW) * 4);
            for (int32_t dx = 0; dx < dstW; ++dx) {
                outRow[static_cast<size_t>(dx) * 4 + 3] = 255;
            }
        } else {
            for (int32_t dx = 0; dx < dstW; ++dx) {
                const int32_t sx = static_cast<int32_t>((static_cast<int64_t>(dx) * width) / dstW);
                const uint8_t *px = inRow + static_cast<size_t>(sx) * 4;
                uint8_t *out = outRow + static_cast<size_t>(dx) * 4;
                out[0] = swapRb ? px[2] : px[0];
                out[1] = px[1];
                out[2] = swapRb ? px[0] : px[2];
                out[3] = 255;
            }
        }
    }
    return true;
}

napi_value VideoFrameToPixelMap(napi_env env, napi_callback_info info) {
    napi_value nullVal = nullptr;
    napi_get_null(env, &nullVal);

    size_t argc = 7;
    napi_value args[7] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 7) {
        return nullVal;
    }

    bool isBuffer = false;
    if (napi_is_arraybuffer(env, args[0], &isBuffer) != napi_ok || !isBuffer) {
        return nullVal;
    }
    void *rawData = nullptr;
    size_t byteLen = 0;
    if (napi_get_arraybuffer_info(env, args[0], &rawData, &byteLen) != napi_ok ||
        rawData == nullptr || byteLen == 0) {
        return nullVal;
    }

    int32_t width = 0;
    int32_t height = 0;
    int32_t rowStride = 0;
    int32_t pixelStride = 0;
    int32_t format = 0;
    int32_t maxSide = 0;
    if (napi_get_value_int32(env, args[1], &width) != napi_ok ||
        napi_get_value_int32(env, args[2], &height) != napi_ok ||
        napi_get_value_int32(env, args[3], &rowStride) != napi_ok ||
        napi_get_value_int32(env, args[4], &pixelStride) != napi_ok ||
        napi_get_value_int32(env, args[5], &format) != napi_ok ||
        napi_get_value_int32(env, args[6], &maxSide) != napi_ok) {
        return nullVal;
    }
    (void)pixelStride;

    if (width <= 0 || height <= 0 || width > kMaxSourceDim || height > kMaxSourceDim || rowStride <= 0) {
        return nullVal;
    }

    const int32_t clampedMax = std::max(kMinMaxSide, std::min(kMaxMaxSide, maxSide));
    const int32_t srcMax = std::max(width, height);
    int32_t dstW = width;
    int32_t dstH = height;
    if (srcMax > clampedMax) {
        dstW = std::max(1, static_cast<int32_t>((static_cast<int64_t>(width) * clampedMax + srcMax / 2) / srcMax));
        dstH = std::max(1, static_cast<int32_t>((static_cast<int64_t>(height) * clampedMax + srcMax / 2) / srcMax));
    }

    const uint8_t *src = static_cast<const uint8_t *>(rawData);
    std::vector<uint8_t> rgba;
    bool ok = false;

    if (format == kFmtYcbcr420Sp || format == kFmtYcrcb420Sp) {
        ok = ConvertSemiPlanar420(src, byteLen, width, height, rowStride, dstW, dstH,
                                  format == kFmtYcrcb420Sp, rgba);
    } else if (format == kFmtYcbcr420P || format == kFmtYcrcb420P) {
        ok = ConvertPlanar420(src, byteLen, width, height, rowStride, dstW, dstH,
                              format == kFmtYcrcb420P, rgba);
    } else if (format == kFmtRgba8888 || format == kFmtRgbx8888) {
        ok = ConvertRgb32(src, byteLen, width, height, rowStride, dstW, dstH, false, rgba);
    } else if (format == kFmtBgra8888 || format == kFmtBgrx8888) {
        ok = ConvertRgb32(src, byteLen, width, height, rowStride, dstW, dstH, true, rgba);
    } else if (format == kFmtImageJpegTag || format == 0) {
        if (rowStride >= width * 4 && byteLen >= static_cast<size_t>(rowStride) * static_cast<size_t>(height)) {
            ok = ConvertRgb32(src, byteLen, width, height, rowStride, dstW, dstH, false, rgba);
        } else if (rowStride >= width &&
                   byteLen >= static_cast<size_t>(rowStride) * static_cast<size_t>(height) * 3 / 2) {
            ok = ConvertSemiPlanar420(src, byteLen, width, height, rowStride, dstW, dstH, false, rgba);
        }
    }

    if (!ok || rgba.empty()) {
        return nullVal;
    }

    OH_Pixelmap_InitializationOptions *options = nullptr;
    if (OH_PixelmapInitializationOptions_Create(&options) != IMAGE_SUCCESS || options == nullptr) {
        return nullVal;
    }
    OH_PixelmapInitializationOptions_SetWidth(options, static_cast<uint32_t>(dstW));
    OH_PixelmapInitializationOptions_SetHeight(options, static_cast<uint32_t>(dstH));
    OH_PixelmapInitializationOptions_SetPixelFormat(options, kPixelFormatRgba8888);
    OH_PixelmapInitializationOptions_SetSrcPixelFormat(options, kPixelFormatRgba8888);
    OH_PixelmapInitializationOptions_SetRowStride(options, static_cast<uint32_t>(dstW) * 4);
    OH_PixelmapInitializationOptions_SetAlphaType(options, kAlphaTypeOpaque);

    OH_PixelmapNative *pixelmap = nullptr;
    const Image_ErrorCode created =
        OH_PixelmapNative_CreatePixelmap(rgba.data(), rgba.size(), options, &pixelmap);
    OH_PixelmapInitializationOptions_Release(options);
    if (created != IMAGE_SUCCESS || pixelmap == nullptr) {
        return nullVal;
    }

    napi_value jsPixelmap = nullptr;
    const Image_ErrorCode conv =
        OH_PixelmapNative_ConvertPixelmapNativeToNapi(env, pixelmap, &jsPixelmap);
    OH_PixelmapNative_Release(pixelmap);
    if (conv != IMAGE_SUCCESS || jsPixelmap == nullptr) {
        return nullVal;
    }
    return jsPixelmap;
}

} // namespace

void AvatarFrameConvertRegister(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"videoFrameToPixelMap", nullptr, VideoFrameToPixelMap, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}
