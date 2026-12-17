#!/bin/bash
# 取自编的 ijkplayer har（2026-10-10 起不用 ohpm 上的 @ohos/ijkplayer，见 fork：
# https://gitcode.com/shaoewn/ohos_ijkplayer 的 petrelgram 分支）。har 13MB 级，不进版本库。
#
# 版本以 oh-package.json5 里 "file:./libs/ijkplayer-<版本>.har" 为准：
#   1. libs/ 下已有且通过完整性、版本及原生库检查 → 复用；
#   2. 从 fork 的 Release（标签 v<版本>）下载；
#   3. 下载不到且隔壁有 fork 源码（../ohos_ijkplayer）→ 就地编一份（要求 fork 当前版本号一致）。
# 用法：bash scripts/fetch-ijkplayer.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
REPO_URL="${IJKPLAYER_REPO_URL:-https://gitcode.com/shaoewn/ohos_ijkplayer}"
FORK_DIR="${IJKPLAYER_FORK_DIR:-$ROOT/../ohos_ijkplayer}"
DEVECO="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"

HAR_REL="$(grep -o 'file:./libs/ijkplayer-[^"]*\.har' "$ROOT/oh-package.json5" | sed 's|file:./||')"
[ -n "$HAR_REL" ] || { echo "oh-package.json5 里没有 file:./libs/ijkplayer-*.har 依赖"; exit 1; }
HAR="$ROOT/$HAR_REL"
VERSION="$(basename "$HAR" .har | sed 's/^ijkplayer-//')"

verify_har() {
  python3 - "$1" "$VERSION" <<'PY'
import gzip
import json
import sys
import tarfile
import zlib

path, version = sys.argv[1:]
manifest = "package/oh-package.json5"
native_dir = "package/libs/arm64-v8a/"
player = native_dir + "libijkplayer.so"
required = {manifest, player}
if version in ("2.0.14-pg.14", "2.0.14-pg.15", "2.0.16-pg.16"):
    required.update(native_dir + name for name in (
        "libijkplayer_napi.so", "libijkplayer_audio_napi.so", "libijksdl.so", "libc++_shared.so",
        "libavcodec.so", "libavformat.so", "libavfilter.so", "libavdevice.so", "libavutil.so",
        "libswresample.so", "libswscale.so", "libssl.so.3", "libcrypto.so.3",
    ))
seen = set()
try:
    with gzip.open(path, "rb") as stream, tarfile.open(fileobj=stream, mode="r|") as archive:
        for member in archive:
            if member.name not in required:
                continue
            if not member.isfile() or member.name in seen:
                raise ValueError("invalid or duplicate " + member.name)
            seen.add(member.name)
            data = archive.extractfile(member)
            if member.name == manifest:
                metadata = json.load(data)
                if metadata["name"] != "@ohos/ijkplayer" or metadata["version"] != version:
                    raise ValueError("unexpected package name or version")
            else:
                header = data.read(64)
                if len(header) != 64 or header[:7] != b"\x7fELF\x02\x01\x01" or header[16:20] != b"\x03\x00\xb7\x00":
                    raise ValueError("invalid arm64 shared library " + member.name)
                if member.name == player and version in ("2.0.14-pg.14", "2.0.14-pg.15", "2.0.16-pg.16"):
                    image = data.read()
                    for symbol in (b"ffpipeline_acquire_surface\0", b"ffpipeline_release_surface\0"):
                        if symbol not in image:
                            raise ValueError("missing pg.14 native window code")
                if member.name == native_dir + "libijkplayer_audio_napi.so" and version in ("2.0.14-pg.15", "2.0.16-pg.16"):
                    image = data.read()
                    for symbol in (b"_setSurfaceId\0", b"_setSurfaceSize\0"):
                        if symbol not in image:
                            raise ValueError("missing pg.15 surface id exports")
        # A tar reader can stop at its end marker before validating the gzip CRC and length.
        while stream.read(65536):
            pass
    if required != seen:
        raise ValueError("missing " + ", ".join(sorted(required - seen)))
except (OSError, EOFError, tarfile.TarError, ValueError, KeyError, TypeError, zlib.error) as error:
    sys.exit("Invalid ijkplayer HAR: " + str(error))
PY
}

if [ -f "$HAR" ] && verify_har "$HAR"; then
  echo "已有 $HAR_REL"
  exit 0
fi
mkdir -p "$(dirname "$HAR")"
STAGE="$(mktemp -d "$(dirname "$HAR")/.fetch-ijkplayer.XXXXXX")"
IJK_BUILD_TMP=""
cleanup() {
  rm -rf -- "$STAGE"
  if [ -n "$IJK_BUILD_TMP" ]; then rm -rf -- "$IJK_BUILD_TMP"; fi
}
trap cleanup EXIT

URL="$REPO_URL/releases/download/v$VERSION/ijkplayer-$VERSION.har"
echo "下载 $URL"
if curl -fsSL -o "$STAGE/ijkplayer.har" "$URL" && verify_har "$STAGE/ijkplayer.har"; then
  mv -f "$STAGE/ijkplayer.har" "$HAR"
  echo "完成：$HAR_REL"
  exit 0
fi

# Until pg.14/pg.15 is available as a published HAR, rebuild the pg.13 source plus
# local patches. Leave an existing developer checkout untouched.
if ( [ "$VERSION" = "2.0.14-pg.14" ] || [ "$VERSION" = "2.0.14-pg.15" ] ) && ! grep -q "\"version\": \"$VERSION\"" "$FORK_DIR/ijkplayer/oh-package.json5" 2>/dev/null; then
  PREVIOUS_FORK="$FORK_DIR"
  mkdir -p "$ROOT/build"
  IJK_BUILD_TMP="$(mktemp -d "$ROOT/build/ijk-pg14.XXXXXX")"
  FORK_DIR="$IJK_BUILD_TMP/ohos_ijkplayer"
  PG13_COMMIT="fef466e0a8224e700151bbbfc59261cbdb861142"
  if git -C "$PREVIOUS_FORK" cat-file -e "$PG13_COMMIT^{commit}" 2>/dev/null; then
    git clone --quiet --no-checkout "$PREVIOUS_FORK" "$FORK_DIR"
  else
    git clone --quiet --no-checkout "$REPO_URL.git" "$FORK_DIR"
  fi
  git -C "$FORK_DIR" checkout --quiet --detach "$PG13_COMMIT"
  git -C "$FORK_DIR" apply "$ROOT/scripts/ijkplayer-pg14-window-lifetime.patch"
  if [ "$VERSION" = "2.0.14-pg.15" ]; then
    git -C "$FORK_DIR" apply "$ROOT/scripts/ijkplayer-pg15-surface-id.patch"
  fi
  THIRD_PARTY="ijkplayer/src/main/cpp/third_party"
  if [ -f "$PREVIOUS_FORK/.deps/full-codecs/manifest.json" ] &&
      [ -d "$PREVIOUS_FORK/$THIRD_PARTY/ffmpeg/ffmpeg" ]; then
    cp -R "$PREVIOUS_FORK/$THIRD_PARTY/." "$FORK_DIR/$THIRD_PARTY/"
  else
    (cd "$FORK_DIR" && bash scripts/fetch-deps.sh && python3 scripts/build-full-ffmpeg.py &&
        python3 scripts/build-full-ffmpeg.py install)
  fi
fi

if [ ! -d "$FORK_DIR/ijkplayer" ]; then
  echo "下载失败，且 $FORK_DIR 下没有 fork 源码。先 git clone -b petrelgram $REPO_URL.git $FORK_DIR"
  exit 1
fi
FORK_VERSION="$(grep -o '"version": "[^"]*"' "$FORK_DIR/ijkplayer/oh-package.json5" | cut -d'"' -f4)"
if [ "$VERSION" = "2.0.13-pg.10" ] && [ "$FORK_VERSION" = "2.0.13-pg.9" ]; then
  # Local pg.10 adds owned asynchronous teardown on top of the pg.9 fork.
  # --check refuses to overwrite conflicting source edits.
  PATCH="$ROOT/scripts/ijkplayer-pg10-async-release.patch"
  git -C "$FORK_DIR" apply --check "$PATCH"
  git -C "$FORK_DIR" apply "$PATCH"
  FORK_VERSION="2.0.13-pg.10"
fi
if [ "$FORK_VERSION" != "$VERSION" ]; then
  echo "fork 当前版本是 $FORK_VERSION，需要 $VERSION：先在 fork 里切到 v$VERSION 再编"
  exit 1
fi
echo "从 fork 源码编 $VERSION"
(
  cd "$FORK_DIR"
  [ -d ijkplayer/src/main/cpp/third_party/ffmpeg/ffmpeg ] || bash scripts/fetch-deps.sh
  export DEVECO_SDK_HOME="$DEVECO/sdk" PATH="$DEVECO/tools/node/bin:$PATH"
  "$DEVECO/tools/ohpm/bin/ohpm" install >/dev/null
  "$DEVECO/tools/hvigor/bin/hvigorw" assembleHar --mode module -p module=ijkplayer@default \
    -p product=default -p buildMode=release --no-daemon >/dev/null
)
cp "$FORK_DIR/ijkplayer/build/default/outputs/default/ijkplayer.har" "$STAGE/ijkplayer.har"
verify_har "$STAGE/ijkplayer.har"
mv -f "$STAGE/ijkplayer.har" "$HAR"
echo "完成：$HAR_REL"
