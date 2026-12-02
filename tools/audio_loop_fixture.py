"""Generate and serve a loopback-only Invidious fixture for Android audio checks."""

import argparse
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit

DURATION = 750
CLIP_ID = "FxtAudio001"
VALIDATION_ID = "dQw4w9WgXcQ"  # Videre's advanced instance check can ask for this ID.
TITLE = "Fixture Audio Loop"
ARTIST = "Fixture Ensemble"
CHANNEL = "UC" + "F" * 22
FORMATS = {
    "18": ("combined.mp4", "video/mp4", "h264"),
    "134": ("video.mp4", "video/mp4", "h264"),
    "140": ("audio.m4a", "audio/mp4", "aac"),
}
THUMBNAIL = "thumb.jpg"
BYTE_RANGE = re.compile(r"bytes=(\d*)-(\d*)")


def ffmpeg(*args):
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-n", *args],
        check=True,
        timeout=180,
    )


def generate(directory):
    directory.mkdir(parents=True, exist_ok=True)
    if any(directory.iterdir()):
        raise ValueError("Generate into a new or empty directory.")

    with TemporaryDirectory(dir=directory) as scratch:
        scratch = Path(scratch)
        combined = scratch / FORMATS["18"][0]
        # Each whole second has a unique pair of tones. The short fades suppress clicks
        # where the frequency pair changes and leave most of each second at full amplitude.
        audio = (
            r"aevalsrc=0.23*(sin(2*PI*(320+20*mod(floor(t)\,32))*t)"
            r"+sin(2*PI*(1120+25*floor(t/32))*t))"
            rf"*min(1\,min(mod(t\,1)\,1-mod(t\,1))*50):s=24000:d={DURATION}"
        )
        font = "font=monospace"
        if os.name == "nt":
            arial = Path(os.environ.get("WINDIR", "C:/Windows")) / "Fonts" / "arial.ttf"
            if arial.is_file():
                font = "fontfile='" + arial.as_posix().replace(":", r"\:") + "'"
        clock = (
            f"drawtext={font}:text='Fixture %{{pts}}':fontsize=24:fontcolor=white"
            ":x=(w-tw)/2:y=(h-th)/2"
        )
        ffmpeg(
            "-f", "lavfi", "-i", f"color=c=0x152136:size=320x180:rate=1:d={DURATION}",
            "-f", "lavfi", "-i", audio, "-vf", clock,
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-g", "4",
            "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart", combined,
        )
        ffmpeg("-i", combined, "-map", "0:v:0", "-c", "copy",
               "-movflags", "+faststart", scratch / FORMATS["134"][0])
        ffmpeg("-i", combined, "-map", "0:a:0", "-c", "copy",
               "-movflags", "+faststart", scratch / FORMATS["140"][0])
        ffmpeg("-i", combined, "-frames:v", "1", "-update", "1", scratch / THUMBNAIL)
        for file in scratch.iterdir():
            file.rename(directory / file.name)

    print(f"Generated {DURATION} seconds of AAC audio and a video clock in {directory}.")


def requested_span(value, size):
    if value is None:
        return 0, size - 1
    match = BYTE_RANGE.fullmatch(value)
    if not match or not any(match.groups()):
        return None
    first, last = match.groups()
    # Protect the fixture from integer-conversion errors on malformed requests.
    if len(first) > 20 or len(last) > 20:
        return None
    if first:
        start = int(first)
        end = min(size - 1, int(last)) if last else size - 1
    else:
        start, end = max(0, size - int(last)), size - 1
    return (start, end) if 0 <= start <= end < size else None


class FixtureServer(ThreadingHTTPServer):
    def __init__(self, directory, port, stale_range_once, receipts):
        self.media = {tag: (directory / filename).read_bytes()
                      for tag, (filename, _, _) in FORMATS.items()}
        if not all(self.media.values()):
            raise ValueError("Fixture media files must be nonempty.")
        self.thumbnail = (directory / THUMBNAIL).read_bytes()
        self.receipts = receipts
        self.lock = Lock()
        self.faults_left = {"18", "140"} if stale_range_once else set()
        super().__init__(("127.0.0.1", port), FixtureHandler)
        self.origin = f"http://127.0.0.1:{self.server_port}"

    def record(self, event, **values):
        row = {"utc": datetime.now(timezone.utc).isoformat(),
               "origin": self.origin, "event": event, **values}
        with self.lock, self.receipts.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(row) + "\n")

    def inject_stale(self, method, tag, start, no_cache):
        with self.lock:
            if method == "GET" and start > 0 and not no_cache and tag in self.faults_left:
                self.faults_left.remove(tag)
                return True
        return False

    def video(self, clip, details=False):
        row = {
            "type": "video", "videoId": clip, "title": TITLE, "lengthSeconds": DURATION,
            "author": ARTIST + " - Topic", "authorId": CHANNEL, "authorUrl": f"/channel/{CHANNEL}",
            "genre": "Music", "isListed": True, "isFamilyFriendly": True,
            "liveNow": False, "viewCount": 0,
            "description": "Synthetic timecoded audio and video for device verification.",
            "videoThumbnails": [{"quality": "medium", "url": f"{self.origin}/{THUMBNAIL}",
                                 "width": 320, "height": 180}],
        }
        if details:
            row.update(adaptiveFormats=[self.format(clip, "134"), self.format(clip, "140")],
                       formatStreams=[self.format(clip, "18")])
        return row

    def format(self, clip, tag):
        _, mime, encoding = FORMATS[tag]
        size = len(self.media[tag])
        row = {
            "url": f"{self.origin}/videoplayback?id={clip}&itag={tag}",
            "itag": tag, "type": mime, "encoding": encoding, "container": "mp4",
            "clen": str(size), "lmt": "1796000000000", "bitrate": str(size * 8 // DURATION),
            "projectionType": "RECTANGULAR", "quality": "small",
        }
        if tag != "140":
            row.update(qualityLabel="180p", resolution="180p", size="320x180", fps=1)
        return row


class FixtureHandler(BaseHTTPRequestHandler):
    # Receipts only contain generated IDs, approved fields, and synthetic byte positions.
    def log_message(self, *_):
        pass

    def send(self, code, body, mime, headers=None):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", mime)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                pass

    def document(self, data, code=200):
        self.send(code, json.dumps(data).encode(), "application/json")

    def stream(self, clip, tag):
        data = self.server.media[tag]
        _, mime, _ = FORMATS[tag]
        range_value = self.headers.get("Range")
        span = requested_span(range_value, len(data))
        headers = {"Accept-Ranges": "bytes"}
        if span is None:
            self.server.record("media", clip=clip, itag=tag, method=self.command, status=416)
            headers["Content-Range"] = f"bytes */{len(data)}"
            return self.send(416, b"", mime, headers)
        start, end = span
        no_cache = any(value.strip().lower() == "no-cache"
                       for header in self.headers.get_all("Cache-Control", [])
                       for value in header.split(","))
        stale = clip == CLIP_ID and self.server.inject_stale(self.command, tag, start, no_cache)
        first, last = (0, end - start) if stale else (start, end)
        status = 200 if range_value is None else 206
        if status == 206:
            headers["Content-Range"] = f"bytes {first}-{last}/{len(data)}"
        self.server.record("media", clip=clip, itag=tag, method=self.command,
                           status=status, requested_start=start, requested_end=end,
                           response_start=first, response_end=last,
                           no_cache=no_cache, stale=stale)
        self.send(status, memoryview(data)[first:last + 1], mime, headers)

    def do_GET(self):
        parsed = urlsplit(self.path)
        path = parsed.path.rstrip("/")
        query = parse_qs(parsed.query)
        clip = path.rsplit("/", 1)[-1]
        if path in ("", "/feed/trending", "/watch"):
            return self.send(200, b"<title>Videre audio fixture</title>", "text/html")
        if path == "/api/v1/stats":
            return self.document({"software": {"name": "invidious", "version": "fixture"}})
        if path.startswith("/api/v1/videos/") and clip in (CLIP_ID, VALIDATION_ID):
            self.server.record("details", clip=clip, status=200)
            return self.document(self.server.video(clip, details=True))
        if path == "/videoplayback":
            clip, tag = query.get("id", [""])[0], query.get("itag", [""])[0]
            if clip in (CLIP_ID, VALIDATION_ID) and tag in self.server.media:
                return self.stream(clip, tag)
        if path == "/" + THUMBNAIL or path.startswith("/vi/"):
            return self.send(200, self.server.thumbnail, "image/jpeg")
        if path in ("/api/v1/search", "/api/v1/popular", "/api/v1/trending"):
            phrase = query.get("q", [""])[0].casefold()
            kind = query.get("type", ["all"])[0].casefold()
            first_page = query.get("page", ["1"])[0] == "1"
            matches = phrase in TITLE.casefold() or phrase == CLIP_ID.casefold()
            rows = [self.server.video(CLIP_ID)] if (
                matches and first_page and kind in ("all", "video", "music")
            ) else []
            return self.document(rows)
        if path == "/api/v1/search/suggestions":
            return self.document({"query": query.get("q", [""])[0], "suggestions": [TITLE]})
        if path.startswith("/api/v1/comments/"):
            return self.document({"commentCount": 0, "comments": []})
        if path == f"/api/v1/channels/{CHANNEL}":
            return self.document({"author": ARTIST + " - Topic", "authorId": CHANNEL,
                                  "authorThumbnails": [], "authorBanners": [], "subCount": 0,
                                  "totalViews": 0, "joined": 0, "latestVideos": []})
        if path == f"/api/v1/channels/{CHANNEL}/videos":
            return self.document({"videos": [self.server.video(CLIP_ID)]})
        return self.document({"error": "Unknown fixture endpoint."}, 404)

    do_HEAD = do_GET


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    make = commands.add_parser("generate", help="Generate fixture media with FFmpeg.")
    make.add_argument("directory", type=Path)
    serve = commands.add_parser("serve", help="Serve on host loopback until interrupted.")
    serve.add_argument("directory", type=Path)
    serve.add_argument("--port", type=int, default=18864)
    serve.add_argument("--receipts", type=Path,
                       help="Append request receipts here (default: directory/receipts.ndjson).")
    serve.add_argument("--stale-range-once", action="store_true",
                       help="Return one wrong nonzero range per audio-carrying rendition.")
    args = parser.parse_args()
    try:
        if args.command == "generate":
            generate(args.directory)
            return
        if not 0 <= args.port <= 65535:
            raise ValueError("Port must be between 0 and 65535.")
        receipts = args.receipts or args.directory / "receipts.ndjson"
        asset_names = [filename for filename, _, _ in FORMATS.values()] + [THUMBNAIL]
        if receipts.resolve() in {(args.directory / name).resolve() for name in asset_names}:
            raise ValueError("Choose a receipts path separate from the generated media.")
        with FixtureServer(args.directory, args.port, args.stale_range_once, receipts) as server:
            server.record("started", stale_range_once=args.stale_range_once)
            print(f"Serving {TITLE} at {server.origin}/watch?v={CLIP_ID}", flush=True)
            print(f"Appending request receipts to {receipts}", flush=True)
            server.serve_forever()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Audio fixture failed. {error}\n")


if __name__ == "__main__":
    main()
