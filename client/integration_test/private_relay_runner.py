"""Run from client/: python3 integration_test/private_relay_runner.py emulator-5554
For mobile touch + AVPlayer: python3 integration_test/private_relay_runner.py --ios <booted-simulator-UDID>
For desktop libmpv: python3 integration_test/private_relay_runner.py macos

Requires Flutter, FFmpeg (libx264), and a macOS desktop, Android TV AVD with adb
or booted iPhone simulator with Xcode. All HTTP traffic for the test stays
local; no media download, NAS account or changes to the app asset bundle are needed.
"""

import argparse
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


AUTH = "Bearer streambox-fixture-only"
MIB = 1024 * 1024


def handler_for(directory, *, webdav=False):
    history = []
    lock = threading.Lock()
    auth = ("Basic " + base64.b64encode(b"fixture-reader:fixture-password").decode()
            if webdav else AUTH)

    class Handler(BaseHTTPRequestHandler):
        def do_PROPFIND(self):
            if not webdav or self.path != "/fixture/":
                return self.send_error(404)
            if self.headers.get("Authorization") != auth:
                return self.send_error(401)
            depth = self.headers.get("Depth")
            if depth not in ("0", "1"):
                return self.send_error(400)
            children = [("", "<d:collection/>", "Fixture")]
            if depth == "1":
                children.append(("movie.mp4", "", "iOS fixture movie"))
            items = "".join(
                f"<d:response><d:href>/fixture/{path}</d:href><d:propstat><d:prop>"
                f"<d:displayname>{name}</d:displayname><d:resourcetype>{kind}</d:resourcetype>"
                "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
                for path, kind, name in children)
            body = f'<d:multistatus xmlns:d="DAV:">{items}</d:multistatus>'.encode()
            self.send_response(207)
            self.send_header("Content-Type", "application/xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            self.serve(head=False)

        def do_HEAD(self):
            self.serve(head=True)

        def log_message(self, fmt, *args):
            pass

        def serve(self, head):
            if self.headers.get("Authorization") != auth:
                self.send_error(401)
                return
            if self.path == "/fixture/observations":
                with lock:
                    body = json.dumps(history).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            movie = self.path == "/fixture/movie.mp4"
            if not movie and (webdav or self.path != "/fixture/large.bin"):
                self.send_error(404)
                return
            file = directory / ("movie.mp4" if movie else "large.bin")
            size = file.stat().st_size
            start, end = 0, size - 1
            raw_range = self.headers.get("Range")
            if raw_range:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", raw_range)
                if match:
                    start = int(match[1])
                    end = min(end, int(match[2]) if match[2] else end)
                if not match or start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.end_headers()
                    return
            status = 206 if raw_range else 200
            if movie:
                event = dict(method=self.command, start=start, end=end,
                             range=raw_range, status=status, size=size)
                with lock:
                    history.append(event)
                print("FIXTURE", json.dumps(event), flush=True)
            self.send_response(status)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Type", "video/mp4" if movie else "application/octet-stream")
            if raw_range:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Content-Length", str(end - start + 1))
            self.end_headers()
            if head:
                return
            left = end - start + 1
            try:
                with file.open("rb") as stream:
                    stream.seek(start)
                    while left:
                        chunk = stream.read(min(left, 16384 if movie else 262144))
                        if not chunk:
                            raise IOError("fixture shorter than advertised")
                        self.wfile.write(chunk)
                        left -= len(chunk)
                        if movie:
                            # Prevent the native player from prefetching the seek target.
                            time.sleep(0.04)
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                pass  # Seeking/closing correctly interrupts the previous GET.

    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ios", action="store_true", help="use a booted iPhone simulator")
    parser.add_argument("device", help="macos, Android TV adb serial or iOS simulator UDID")
    args = parser.parse_args()
    desktop = args.device == "macos" and not args.ios
    android = not (desktop or args.ios)
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
               or Path.home() / "Library/Android/sdk")
    adb = [shutil.which("adb") or str(sdk / "platform-tools/adb"), "-s", args.device]
    if args.ios:
        subprocess.run(["xcrun", "simctl", "getenv", args.device, "HOME"],
                       check=True, stdout=subprocess.DEVNULL)
    elif android:
        features = subprocess.check_output(adb + ["shell", "pm", "list", "features"], text=True)
        if "feature:android.software.leanback" not in features:
            parser.error("device does not advertise Android TV leanback")
    with tempfile.TemporaryDirectory(prefix="streambox-relay-") as temp:
        directory = Path(temp)
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                        "-i", "testsrc2=size=320x180:rate=12", "-t", "128", "-an",
                        "-c:v", "libx264", "-preset", "ultrafast", "-b:v", "512k",
                        "-g", "12", "-sc_threshold", "0", "-pix_fmt", "yuv420p",
                        "-movflags", "+faststart", str(directory / "movie.mp4")], check=True)
        # A real sparse file, not a 256 MiB array in the client or fixture.
        if android:
            with (directory / "large.bin").open("wb") as file:
                file.truncate(256 * MIB)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(directory, webdav=not android)) as server:
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            device_port = port if not android else int(subprocess.check_output(
                adb + ["reverse", "tcp:0", f"tcp:{port}"], text=True).strip())
            test = "private_ios_touch_playback_test.dart" if args.ios else "private_relay_android_tv_test.dart"
            if desktop:
                test = "private_relay_macos_test.dart"
            try:
                subprocess.run([
                    "flutter", "test", "--no-pub", "--reporter", "expanded", "-d", args.device,
                    f"--dart-define=PRIVATE_RELAY_FIXTURE=http://127.0.0.1:{device_port}/fixture/",
                    f"integration_test/{test}",
                ], cwd=Path(__file__).resolve().parents[1], check=True)
            finally:
                if android:
                    subprocess.run(adb + ["reverse", "--remove", f"tcp:{device_port}"], check=False)
                server.shutdown()


if __name__ == "__main__":
    main()
