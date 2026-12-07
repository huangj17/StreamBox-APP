"""Rebuild two isolated media servers and verify cross-device resume. See README.md."""

import argparse
import contextlib
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit
import uuid


HERE = Path(__file__).resolve().parent
CLIENT = HERE.parents[1]
NAME = "streambox"
PASSWORD = "streambox-fixture-only"
KINDS = ("jellyfin", "emby")
JELLY = {
    "10.8.13": "jellyfin/jellyfin@sha256:05a9734d7e83086b957c5b7a16cbb5a60b5bb8d113ffb953e57547359dd05140",
    "10.10.7": "jellyfin/jellyfin@sha256:7ae36aab93ef9b6aaff02b37f8bb23df84bb2d7a3f6054ec8fc466072a648ce2",
}
EMBY_ARM = "emby/embyserver_arm64v8@sha256:22aeef01c017467c3e41d5f735bf93bff5745b54b7366b2df951d99efdf5f9da"
EMBY_X64 = "emby/embyserver@sha256:338a17ad65a822f18d18574459046003a84d2fee82c2e234adf8645009238d0a"


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=30).strip()


def media(root):
    show = root / "StreamBox Observatory"
    season = show / "Season 01"
    season.mkdir(parents=True)
    (show / "tvshow.nfo").write_text("<tvshow><title>StreamBox Observatory</title></tvshow>")
    previous = None
    for n, title in enumerate(("First Light", "Second Light"), 1):
        episode = season / f"StreamBox Observatory - S01E0{n} - {title}.mp4"
        episode.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{n}</episode></episodedetails>")
        if previous:
            shutil.copyfile(previous, episode)
        else:
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                            "color=c=navy:s=160x96:r=12:d=600", "-f", "lavfi", "-i",
                            "anullsrc=r=16000:cl=mono", "-t", "600", "-c:v", "libx264",
                            "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "12",
                            "-c:a", "aac", "-movflags", "+faststart", str(episode)], check=True)
        previous = episode
    return hashlib.sha256(previous.read_bytes()).hexdigest()  # identical synthetic MP4s


def api(port, method, path, body=None, headers=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        entity = None if body is None else json.dumps(body).encode()
        conn.request(method, path, body=entity,
                     headers={"Content-Type": "application/json", **(headers or {})})
        res = conn.getresponse()
        data = res.read()
        require(200 <= res.status < 300, f"{method} {path.split('?')[0]} returned {res.status}")
        return json.loads(data) if data else None
    finally:
        conn.close()


def until(description, predicate, timeout=100):
    deadline = time.monotonic() + timeout
    while True:
        if predicate():
            return
        if time.monotonic() > deadline:
            raise RuntimeError("Timed out: " + description)
        time.sleep(0.35)


def provision(stack, kind, image, expected_version, root):
    name = f"streambox-protocol-{kind}-{uuid.uuid4().hex[:10]}"
    subprocess.run(["docker", "run", "--rm", "-d", "--name", name,
                    "-p", "127.0.0.1::8096", "-v", f"{root}:/media:ro",
                    image], stdout=subprocess.DEVNULL, check=True, timeout=240)
    stack.callback(subprocess.run, ["docker", "rm", "-f", name], stdout=subprocess.DEVNULL, check=False)
    port = int(output("docker", "port", name, "8096/tcp").rsplit(":", 1)[1])
    prefix = "/emby" if kind == "emby" else ""

    def public():
        try:
            return api(port, "GET", prefix + "/System/Info/Public")
        except (OSError, http.client.HTTPException, RuntimeError):
            return None

    until(kind + " startup", public)
    version = public()["Version"]
    require(version == expected_version, f"{kind}: expected {expected_version}, got {version}")
    # Jellyfin creates its initial wizard user when this endpoint is first read.
    api(port, "GET", prefix + "/Startup/User")
    api(port, "POST", prefix + "/Startup/User", {"Name": NAME, "Password": PASSWORD})
    api(port, "POST", prefix + "/Startup/Complete")
    header = "X-Emby-Authorization" if kind == "emby" else "Authorization"
    admin = api(port, "POST", prefix + "/Users/AuthenticateByName", {"Username": NAME, "Pw": PASSWORD}, {
        header: 'MediaBrowser Client="Fixture", Device="Provisioner", DeviceId="bootstrap", Version="1"'})
    auth = {"X-Emby-Token": admin["AccessToken"]}
    api(port, "POST", prefix + "/Library/VirtualFolders?name=StreamBox%20TV&collectionType=tvshows&refreshLibrary=true", {
        "Name": "StreamBox TV", "CollectionType": "tvshows",
        "LibraryOptions": {"PathInfos": [{"Path": "/media"}], "EnableRealtimeMonitor": False,
                           "EnableInternetProviders": False, "TypeOptions": [
                               {"Type": x, "MetadataFetchers": [], "ImageFetchers": []}
                               for x in ("Series", "Season", "Episode")]}}, auth)
    uid = admin["User"]["Id"]
    path = (f"/emby/Users/{uid}/Items?" if prefix else f"/Items?UserId={uid}&")
    until(kind + " indexing both episodes", lambda:
          len(api(port, "GET", path + "Recursive=true&IncludeItemTypes=Episode", headers=auth)["Items"]) == 2)
    print(f"{kind} {version}: indexed 2 episodes", flush=True)
    return port


class Observation:
    """Only allowlisted facts from actual client/server traffic; do not log raw requests."""

    def __init__(self):
        self.logins = {}
        self.info = []
        self.negotiated = {}
        self.reports = []
        self.static = set()
        self.lock = threading.Lock()

    def record(self, method, url, headers, request, status, response):
        if status not in (200, 204, 206):
            return
        path = url.split("?")[0]
        identity = headers.get("Authorization") or headers.get("X-Emby-Authorization", "")
        match = re.search(r'DeviceId="([^"]+)"', identity)
        if not match:
            return
        device = match[1]
        with self.lock:
            if path.endswith("/AuthenticateByName"):
                dto = json.loads(response)
                require(dto["SessionInfo"]["DeviceId"] == device, "Server disagrees with login DeviceId")
                require(device not in self.logins, "Client reauthenticated with the same DeviceId")
                self.logins[device] = (dto["User"]["Id"], hashlib.sha256(dto["AccessToken"].encode()).digest())
            elif path.endswith("/PlaybackInfo") and method == "POST":
                info = json.loads(response)
                src = info["MediaSources"][0]
                item_id = path.split("/")[-2]
                self.negotiated[device] = (item_id, src["Id"], info["PlaySessionId"])
                self.info.append((device, src["Protocol"], src["Container"], src["SupportsDirectPlay"],
                                  src["SupportsDirectStream"], src["SupportsTranscoding"], src["Id"] == item_id))
            elif "/Sessions/Playing" in path:
                body = json.loads(request)
                require(self.negotiated[device] == (body["ItemId"], body["MediaSourceId"], body["PlaySessionId"]),
                        "Report did not use this client's negotiated source and session")
                self.reports.append((device, path.split("/Playing")[1], body["PositionTicks"]))
            elif "/Videos/" in path and path.endswith("/stream") and method == "GET":
                q = parse_qs(urlsplit(url).query)
                item, source, session = self.negotiated[device]
                if (q.get("Static") == ["true"] and q.get("MediaSourceId") == [source]
                        and q.get("PlaySessionId") == [session] and path.split("/")[-2] == item):
                    self.static.add(device)

    def verify(self, kind, position_us):
        require(len(self.logins) == 2, "Did not see two independent production device logins")
        b, a = self.logins  # B finished its pre-play browse before A started.
        au, at = self.logins[a]
        bu, bt = self.logins[b]
        require(au == bu and at != bt, "Different users or reused token")
        require({row[0] for row in self.info} == {a, b} and self.static == {a, b},
                "Not both devices negotiated and fetched the static resource")
        require(self.reports == [(a, "", 0), (a, "/Progress", position_us * 10), (a, "/Stopped", position_us * 10)],
                "Start/progress/stop not reported by A with the expected media clock")
        for _, protocol, container, direct, stream, transcode, same_id in self.info:
            require(protocol == "File" and direct and not transcode, "Server did not return a local direct-play source")
        print(f"{kind}: independent DeviceIds/tokens, same User.Id. PlaybackInfo: Protocol={protocol}, "
              f"Container={container}, DirectPlay={direct}, DirectStream={stream}, "
              f"Transcoding={transcode}, sourceId==itemId:{same_id}", flush=True)


def observe(stack, ports):
    observations = {kind: Observation() for kind in KINDS}

    class Proxy(BaseHTTPRequestHandler):
        # A fixed loopback destination; no mocks, redirects or user-provided upstreams.
        def do_GET(self):
            self.forward()

        def do_POST(self):
            self.forward()

        def do_HEAD(self):
            self.forward()

        def log_message(self, fmt, *args):
            pass

        def forward(self):
            route = self.path.split("/", 2)
            if len(route) != 3 or route[1] not in ports:
                self.send_error(404)
                return
            kind = route[1]
            # Jellyfin runs at / behind the fixture's /jellyfin proxy prefix;
            # Emby itself serves its REST API at /emby.
            target = "/" + route[2] if kind == "jellyfin" else self.path
            conn = http.client.HTTPConnection("127.0.0.1", ports[kind], timeout=20)
            try:
                body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("host", "connection", "accept-encoding")}
                conn.request(self.command, target, body or None, headers)
                res = conn.getresponse()
                data = res.read()  # The only served media are the two small generated MP4s.
                observations[kind].record(self.command, self.path, self.headers, body, res.status, data)
                self.send_response(res.status)
                for k, v in res.getheaders():
                    if k.lower() not in ("transfer-encoding", "connection", "content-length"):
                        self.send_header(k, v)
                self.send_header("Content-Length", res.getheader("Content-Length", "0")
                                 if self.command == "HEAD" else str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                conn.close()

    proxy = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Proxy))
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    stack.callback(proxy.shutdown)
    return proxy.server_port, observations


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--tv", metavar="ADB_SERIAL", help="Android TV writer instead of host FFmpeg")
    mode.add_argument("--jellyfin-auth", action="store_true", help="Jellyfin-only credential rotation and logout")
    parser.add_argument("--jellyfin-version", choices=JELLY, default="10.10.7", help="pinned Jellyfin image")
    args = parser.parse_args()
    arch = output("docker", "info", "--format", "{{.Architecture}}")
    require(arch in ("aarch64", "arm64", "x86_64", "amd64"), "Unsupported Docker architecture")
    images = {"jellyfin": (JELLY[args.jellyfin_version], args.jellyfin_version),
              "emby": (EMBY_ARM if arch in ("aarch64", "arm64") else EMBY_X64, "4.9.3.0")}
    with contextlib.ExitStack() as stack:
        temp = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="streambox-two-clients-")))
        root = temp / "media"
        env = os.environ.copy()
        env["SB_FIXTURE_ORIGINAL_SHA"] = media(root)
        ready = temp / "reader-ready"
        env["SB_FIXTURE_READY"] = str(ready)
        defines = []
        if args.tv:
            sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
                       or Path.home() / "Library/Android/sdk")
            adb = [shutil.which("adb") or str(sdk / "platform-tools/adb"), "-s", args.tv]
            require("feature:android.software.leanback" in output(*adb, "shell", "pm", "list", "features"),
                    "Selected device is not Android TV")
        kinds = ("jellyfin",) if args.jellyfin_auth else KINDS
        ports = {kind: provision(stack, kind, *images[kind], root) for kind in kinds}
        port, observers = observe(stack, ports)
        env["SB_FIXTURE_PORT"] = str(port)
        if args.jellyfin_auth:
            subprocess.run(["dart", str(HERE / "jellyfin_auth.dart")], cwd=CLIENT, env=env, check=True, timeout=90)
            issued = observers["jellyfin"].logins  # Server-confirmed DeviceId -> (User.Id, token digest)
            legacy = hashlib.sha256(b"auth-fixture-library").hexdigest()[:32]
            require(set(issued) == {legacy, "auth-fixture-trial", "auth-fixture-committed"}
                    and len({u for u, _ in issued.values()}) == 1
                    and len({t for _, t in issued.values()}) == 3, "Unexpected Jellyfin credential/device generations")
            print("Jellyfin: same user, three distinct server-confirmed devices/tokens. "
                  "Discarded trial: 401, legacy: readable. Retired legacy: 401, committed: readable. "
                  "Final logout: 401.", flush=True)
            return
        if args.tv:
            if output(*adb, "shell", "getprop", "ro.boot.qemu") == "1":
                # The emulator's documented alias for the host's loopback.
                defines = [f"--dart-define=SB_FIXTURE_PORT={port}", "--dart-define=SB_TV_EMULATOR=true"]
            else:
                device_port = output(*adb, "reverse", "tcp:0", f"tcp:{port}")
                stack.callback(subprocess.run, adb + ["reverse", "--remove", f"tcp:{device_port}"], check=False)
                defines = [f"--dart-define=SB_FIXTURE_PORT={device_port}"]

        dart = ["dart", str(HERE / "clients.dart")]
        reader = subprocess.Popen(dart + ["read"], cwd=CLIENT, env=env, stdin=subprocess.PIPE, text=True)
        try:
            def reader_ready():
                require(reader.poll() is None, "Reader failed before loading stale episode")
                return ready.exists()
            until("reader login and initial browse", reader_ready, timeout=60)
            print("B cached both unplayed episodes; starting "
                  + ("Android TV / ExoPlayer" if args.tv else "host / FFmpeg") + " writer A", flush=True)
            writer = (["flutter", "test", "--no-pub", "--reporter", "expanded", "-d", args.tv,
                       *defines, str(HERE / "tv_writer_test.dart")] if args.tv else dart + ["write"])
            result = subprocess.run(writer, cwd=CLIENT, env=env, text=True, capture_output=True, timeout=600)
            print(result.stdout, flush=True)
            if result.returncode:
                raise RuntimeError("Writer failed: " + result.stderr)
            positions = {k: int(p) for k, p in re.findall(r"WRITTEN (jellyfin|emby) (\d+)", result.stdout)}
            require(positions.keys() == set(KINDS), "Missing decoded playback positions")
            reader.communicate(json.dumps(positions) + "\n", timeout=60)
            require(reader.returncode == 0, "Reader failed")
            for kind, observation in observers.items():
                observation.verify(kind, positions[kind])
        finally:
            if reader.poll() is None:
                reader.kill()
                reader.wait()


if __name__ == "__main__":
    main()
