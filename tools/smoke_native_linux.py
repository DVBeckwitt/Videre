#!/usr/bin/env python3
import argparse
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import time

from smoke_linux import APP_ID, SAMPLE_HEIGHT, SAMPLE_WIDTH, has_test_bars, media_session, visible_window


NATIVE_TITLE = r"^Videre \(Beta\)$"


def wait_for(app, check, description, timeout=20):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if app.poll() is not None:
            raise RuntimeError(f"Videre exited with {app.returncode} during {description}")
        value = check()
        if value:
            return value
        time.sleep(0.08)
    raise TimeoutError(description)


def call(app, method, *args):
    return subprocess.check_output([
        "gdbus", "call", "--session", "--timeout", "4",
        "--dest", f"org.mpris.MediaPlayer2.Videre.instance{app.pid}",
        "--object-path", "/org/mpris/MediaPlayer2", "--method", method, *args
    ], text=True, timeout=6)


def player(app, name):
    return call(app, "org.freedesktop.DBus.Properties.Get", "org.mpris.MediaPlayer2.Player", name)


def position(app):
    return int(re.search(r"int64 (\d+)", player(app, "Position")).group(1))


def assert_playing(app, title):
    wait_for(app, lambda: "Playing" in player(app, "PlaybackStatus")
             and title in player(app, "Metadata"), "playback of " + title)
    start = position(app)
    wait_for(app, lambda: position(app) > start + 600000, "advancing position")
    print(f"{title} advanced from {start} to {position(app)} microseconds", flush=True)


def bars(window):
    frame = subprocess.check_output([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-probesize", "32",
        "-f", "x11grab", "-draw_mouse", "0", "-window_id", window,
        "-i", os.environ["DISPLAY"], "-frames:v", "1",
        "-vf", f"scale={SAMPLE_WIDTH}:{SAMPLE_HEIGHT}:flags=area",
        "-f", "rawvideo", "-pix_fmt", "rgb24", "-threads", "1", "-"
    ], timeout=5)
    return has_test_bars(frame)


def fixture(directory):
    video = directory / "Test bars.mp4"
    audio = directory / "Sample #2.flac"
    generate = ["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi"]
    subprocess.run([*generate, "-i", "testsrc2=size=480x270:rate=24", "-f", "lavfi",
                    "-i", "sine=frequency=440", "-t", "24", "-c:v", "mpeg4",
                    "-threads", "1", "-c:a", "aac", video], check=True, timeout=30)
    subprocess.run([*generate, "-i", "sine=frequency=659", "-t", "24", "-c:a", "flac", audio],
                   check=True, timeout=20)
    return video, audio


def check(executable, env, wayland, path, second=None):
    started = time.monotonic()
    with subprocess.Popen([executable, path], env=env) as app:
        try:
            wait_for(app, lambda: media_session(app.pid), "MPRIS player")
            window = None
            if not wayland:
                window = wait_for(app, lambda: visible_window(app.pid, NATIVE_TITLE), "visible X11 window")
            print(f"Ready in {time.monotonic() - started:.3f} seconds", flush=True)
            assert_playing(app, path.stem)
            if second:
                if window:
                    wait_for(app, lambda: bars(window), "visible video test pattern")
                call(app, "org.mpris.MediaPlayer2.Player.Pause")
                wait_for(app, lambda: "Paused" in player(app, "PlaybackStatus"), "pause")
                paused = position(app)
                seek_us = 3_000_000
                call(app, "org.mpris.MediaPlayer2.Player.Seek", str(seek_us))
                wait_for(app, lambda: abs(position(app) - paused - seek_us) <= 500_000, "relative seek")
                if "Paused" not in player(app, "PlaybackStatus"):
                    raise RuntimeError("Seeking unexpectedly resumed playback")
                subprocess.run([executable, second.as_uri()], env=env, check=True, timeout=10)
                assert_playing(app, second.stem)
                if window and visible_window(app.pid, NATIVE_TITLE) != window:
                    raise RuntimeError("Secondary launch changed the primary window")
            call(app, "org.mpris.MediaPlayer2.Quit")
            if app.wait(timeout=12):
                raise RuntimeError(f"Videre did not exit normally ({app.returncode})")
        finally:
            if app.poll() is None:
                app.kill()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("executable", type=Path)
    parser.add_argument("--wayland", action="store_true")
    args = parser.parse_args()
    executable = args.executable.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="videre-native-") as tmp:
        root = Path(tmp)
        env = os.environ.copy()
        for key in ("HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
            folder = root / key
            folder.mkdir(mode=0o700)
            env[key] = str(folder)
        env.update(QT_QPA_PLATFORM="wayland" if args.wayland else "xcb", LANG="C.UTF-8")
        video, audio = fixture(root)
        check(executable, env, args.wayland, video, audio)
        check(executable, env, args.wayland, audio)
        database = root / "XDG_DATA_HOME" / APP_ID / "native" / "videre.sqlite"
        if database.stat().st_mode & 0o077:
            raise RuntimeError("Profile permissions are not private")
        with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as db:
            if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
                raise RuntimeError("Profile failed SQLite quick_check")
            if db.execute("SELECT count(*) FROM media WHERE bucket IN ('history','playbackQueue')").fetchone()[0]:
                raise RuntimeError("Opening a temporary file persisted local paths")
        print("Verified playback, activation, restart, privacy and clean shutdown", flush=True)


if __name__ == "__main__":
    main()
