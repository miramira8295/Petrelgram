"""Run with a built pg.14 HAR. All fetches, build outputs and caches are isolated."""
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
from threading import Thread


ROOT = Path(__file__).resolve().parents[1]
VERSION = "2.0.14-pg.14"
NAME = f"ijkplayer-{VERSION}.har"
GOOD = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "libs" / NAME


def file_hash(path):
    with path.open("rb") as stream:
        return hashlib.sha256(stream.read()).digest()


def old_native_code(source, dest):
    """Keep the real pg.14 manifest but remove the fix's entry point from the ELF."""
    symbol = b"ffpipeline_acquire_surface"
    with tarfile.open(source) as src, tarfile.open(dest, "w:gz", compresslevel=1) as out:
        for member in src:
            data = src.extractfile(member) if member.isfile() else None
            if member.name == "package/libs/arm64-v8a/libijkplayer.so":
                image = data.read()
                assert symbol in image
                data = io.BytesIO(image.replace(symbol, b"x" * len(symbol)))
            out.addfile(member, data)


class Fetch:
    def __init__(self, work):
        self.cwd = work
        self.cache = work / "libs" / NAME
        self.asset = work / "release" / "releases" / "download" / f"v{VERSION}" / NAME
        self.asset.parent.mkdir(parents=True)
        self.cache.parent.mkdir()
        (work / "scripts").mkdir()
        shutil.copy2(ROOT / "scripts" / "fetch-ijkplayer.sh", work / "scripts")
        (work / "oh-package.json5").write_text(f'{{"dependencies":{{"@ohos/ijkplayer":"file:./libs/{NAME}"}}}}')
        player = work / "fork" / "ijkplayer"
        (player / "src/main/cpp/third_party/ffmpeg/ffmpeg").mkdir(parents=True)
        (player / "oh-package.json5").write_text(f'{{"version": "{VERSION}"}}')
        self.built = player / "build/default/outputs/default/ijkplayer.har"
        self.built.parent.mkdir(parents=True)
        for binary in ("ohpm/bin/ohpm", "hvigor/bin/hvigorw"):
            stub = work / "deveco" / "tools" / binary
            stub.parent.mkdir(parents=True)
            stub.write_text("#!/bin/sh\nexit 0\n")
            stub.chmod(0o755)

    def run(self, success=True, release_url=None):
        env = dict(os.environ, IJKPLAYER_REPO_URL=release_url or (self.cwd / "release").as_uri(),
                   IJKPLAYER_FORK_DIR=str(self.cwd / "fork"), DEVECO_HOME=str(self.cwd / "deveco"))
        res = subprocess.run(["bash", "scripts/fetch-ijkplayer.sh"], cwd=self.cwd, env=env,
                             capture_output=True, text=True)
        assert (res.returncode == 0) == success, res.stdout + res.stderr
        assert not list(self.cache.parent.glob(".fetch-ijkplayer.*"))
        if success:
            assert file_hash(self.cache) == file_hash(GOOD)
        return res.stdout + res.stderr


def test_cache(work):
    fetch = Fetch(work)
    # Preserve every tar member but truncate the final gzip length.
    fetch.cache.write_bytes(GOOD.read_bytes()[:-4])
    shutil.copyfile(GOOD, fetch.asset)
    assert "下载 " in fetch.run()
    fetch.asset.unlink()
    mtime = fetch.cache.stat().st_mtime_ns
    assert "已有 " in fetch.run()
    assert fetch.cache.stat().st_mtime_ns == mtime


def test_download(work):
    fetch = Fetch(work)
    old_native_code(GOOD, fetch.asset)
    shutil.copyfile(GOOD, fetch.built)
    result = fetch.run()
    assert "missing pg.14 native window code" in result and "从 fork 源码编" in result
    assert "已有 " in fetch.run()


def test_source(work):
    fetch = Fetch(work)
    with GOOD.open("rb") as stream:
        partial = stream.read(4096)
    fetch.built.write_bytes(partial)

    class InterruptedDownload(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", str(GOOD.stat().st_size))
            self.end_headers()
            self.wfile.write(partial)

        def log_message(self, *args):
            pass

    with HTTPServer(("127.0.0.1", 0), InterruptedDownload) as server:
        responder = Thread(target=server.handle_request, daemon=True)
        responder.start()
        result = fetch.run(success=False, release_url=f"http://127.0.0.1:{server.server_port}")
        responder.join(5)
    assert "curl: (18)" in result and "Invalid ijkplayer HAR" in result
    assert not fetch.cache.exists()
    shutil.copyfile(GOOD, fetch.built)
    assert "从 fork 源码编" in fetch.run()
    assert "已有 " in fetch.run()


for test in (test_cache, test_download, test_source):
    with tempfile.TemporaryDirectory() as tmp:
        test(Path(tmp))
    print("PASS", test.__name__)
