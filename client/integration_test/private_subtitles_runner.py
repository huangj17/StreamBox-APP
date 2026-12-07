"""Run from client/: python3 integration_test/private_subtitles_runner.py emulator-5554 [--shots DIR]
For iOS (AVPlayer): python3 integration_test/private_subtitles_runner.py --ios <booted-simulator-UDID>

Android: a 90 s MKV with four embedded text subtitle tracks (Chinese SRT marked
default, Chinese ASS, English ASS with a track title, Japanese SRT) on an Android
TV device or AVD. iOS: the same Chinese / English / Japanese lines as MP4 timed
text (mov_text), since AVPlayer cannot open MKV. The media is served over a local
Range-capable HTTP fixture with a bearer token and private_subtitles_test.dart
plays it in the real private player. With --shots the screen is captured
whenever the test asks.

Requires Flutter, FFmpeg (libx264) and adb or Xcode. Nothing is downloaded and
the fixture only listens on 127.0.0.1 (Android reaches it through `adb reverse`).
"""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

AUTH = "Bearer streambox-fixture-only"
SECONDS = 90


def srt(lines):
    def ts(s):
        return f"00:{s // 60:02d}:{s % 60:02d},000"
    return "".join(f"{i + 1}\n{ts(i * 3)} --> {ts(i * 3 + 3)}\n{text}\n\n"
                   for i, text in enumerate(lines))


def ass(lines, colour):
    # Full V4+ Format lines: Matroska and Media3 both expect the standard columns.
    def ts(s):
        return f"0:{s // 60:02d}:{s % 60:02d}.00"
    head = ("[Script Info]\nScriptType: v4.00+\nPlayResX: 640\nPlayResY: 360\n\n"
            "[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, "
            "OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, "
            "Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, "
            "MarginV, Encoding\n"
            f"Style: Default,Arial,24,{colour},&H000000FF,&H00000000,&H00000000,"
            "0,0,0,0,100,100,0,0,1,2,0,2,10,10,20,1\n\n"
            "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, "
            "Effect, Text\n")
    return head + "".join(f"Dialogue: 0,{ts(i * 3)},{ts(i * 3 + 3)},Default,,0,0,0,,{text}\n"
                          for i, text in enumerate(lines))


def make_movie(directory, ios):
    n = SECONDS // 3
    files = {
        "zh.srt": srt([f"中文字幕 第 {i + 1} 句" for i in range(n)]),
        "zh.ass": ass([f"简体特效 第 {i + 1} 句" for i in range(n)], "&H0000FFFF"),
        "en.ass": ass([f"English line {i + 1} {{\\i1}}italic{{\\i0}}" for i in range(n)],
                      "&H00FFFFFF"),
        "ja.srt": srt([f"日本語字幕 {i + 1}" for i in range(n)]),
    }
    for name, text in files.items():
        (directory / name).write_text(text, encoding="utf-8")
    if ios:
        subprocess.run([
            "ffmpeg", "-nostdin", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
            "-i", str(directory / "zh.srt"), "-i", str(directory / "en.ass"),
            "-i", str(directory / "ja.srt"),
            "-t", str(SECONDS), "-map", "0:v", "-map", "1", "-map", "2", "-map", "3",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24",
            "-c:s", "mov_text", "-metadata:s:s:0", "language=chi",
            "-metadata:s:s:1", "language=eng", "-metadata:s:s:2", "language=jpn",
            "-movflags", "+faststart", str(directory / "movie.mp4"),
        ], check=True)
        return
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
        *[arg for name in files for arg in ("-i", str(directory / name))],
        "-t", str(SECONDS), "-map", "0:v", "-map", "1", "-map", "2", "-map", "3", "-map", "4",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24",
        "-c:s:0", "srt", "-c:s:1", "ass", "-c:s:2", "ass", "-c:s:3", "srt",
        "-metadata:s:s:0", "language=chi", "-metadata:s:s:1", "language=chi",
        "-metadata:s:s:2", "language=eng", "-metadata:s:s:2", "title=English Styled",
        "-metadata:s:s:3", "language=jpn",
        "-disposition:s:0", "default", "-disposition:s:1", "0",
        "-disposition:s:2", "0", "-disposition:s:3", "0",
        str(directory / "movie.mkv"),
    ], check=True)


def handler_for(directory):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.serve(head=False)

        def do_HEAD(self):
            self.serve(head=True)

        def log_message(self, fmt, *args):
            pass

        def serve(self, head):
            if self.headers.get("Authorization") != AUTH:
                return self.send_error(401)
            if self.path not in ("/fixture/movie.mkv", "/fixture/movie.mp4"):
                return self.send_error(404)
            file = directory / self.path.rsplit("/", 1)[1]
            if not file.exists():
                return self.send_error(404)
            size = file.stat().st_size
            start, end = 0, size - 1
            raw_range = self.headers.get("Range")
            if raw_range:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", raw_range)
                if not match or int(match[1]) >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.end_headers()
                    return
                start = int(match[1])
                end = min(end, int(match[2]) if match[2] else end)
            self.send_response(206 if raw_range else 200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Type",
                             "video/mp4" if file.suffix == ".mp4" else "video/x-matroska")
            if raw_range:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Content-Length", str(end - start + 1))
            self.end_headers()
            if head:
                return
            try:
                with file.open("rb") as stream:
                    stream.seek(start)
                    left = end - start + 1
                    while left:
                        chunk = stream.read(min(left, 65536))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        left -= len(chunk)
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                pass
    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ios", action="store_true", help="use a booted iPhone simulator")
    parser.add_argument("device", help="Android TV adb serial or iOS simulator UDID")
    parser.add_argument("--shots", help="directory for screenshots")
    args = parser.parse_args()
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
               or Path.home() / "Library/Android/sdk")
    adb = [shutil.which("adb") or str(sdk / "platform-tools/adb"), "-s", args.device]
    if args.ios:
        subprocess.run(["xcrun", "simctl", "getenv", args.device, "HOME"],
                       check=True, stdout=subprocess.DEVNULL)
    else:
        features = subprocess.check_output(adb + ["shell", "pm", "list", "features"], text=True)
        if "feature:android.software.leanback" not in features:
            parser.error("device does not advertise Android TV leanback")
    shots = Path(args.shots) if args.shots else None
    if shots:
        shots.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="streambox-subtitles-") as temp:
        directory = Path(temp)
        make_movie(directory, args.ios)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(directory)) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            port = server.server_address[1]
            device_port = port if args.ios else int(subprocess.check_output(
                adb + ["reverse", "tcp:0", f"tcp:{port}"], text=True).strip())
            try:
                test = subprocess.Popen([
                    "flutter", "test", "--no-pub", "--reporter", "expanded", "-d", args.device,
                    f"--dart-define=PRIVATE_SUBTITLE_FIXTURE=http://127.0.0.1:{device_port}/fixture/",
                    "integration_test/private_subtitles_test.dart",
                ], cwd=Path(__file__).resolve().parents[1], stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT, text=True, bufsize=1)
                for line in test.stdout:
                    print(line, end="", flush=True)
                    match = re.search(r"SUBTITLE_SCREENSHOT (\w+)", line)
                    if match and shots:
                        out = shots / f"{match[1]}.png"
                        if args.ios:
                            subprocess.run(["xcrun", "simctl", "io", args.device, "screenshot",
                                            str(out)], capture_output=True, timeout=30)
                        else:
                            png = subprocess.run(adb + ["exec-out", "screencap", "-p"],
                                                 capture_output=True, timeout=30).stdout
                            out.write_bytes(png)
                if test.wait():
                    raise SystemExit(test.returncode)
            finally:
                if not args.ios:
                    subprocess.run(adb + ["reverse", "--remove", f"tcp:{device_port}"],
                                   check=False)
                server.shutdown()


if __name__ == "__main__":
    main()
