"""Check startup or synthetic video playback under dbus-run-session and Xvfb."""

import argparse
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import time


APP_ID = "com.github.dvbeckwitt.videre"
SAMPLE_WIDTH, SAMPLE_HEIGHT = 96, 54
BOOT_FAILURE = re.compile(
    r"Startup failed during|Unhandled [Ee]xception|MissingPluginException|"
    r"ERROR:flutter/runtime|Could not load Videre icon|"
    r"threw an error:|error while loading shared libraries"
)


def visible_window(pid, title_pattern="^Videre$"):
    result = subprocess.run(
        ["xdotool", "search", "--onlyvisible", "--all", "--pid", str(pid),
         "--name", title_pattern],
        capture_output=True, text=True, timeout=3,
    )
    if result.returncode == 0:
        return result.stdout.splitlines()[0]
    return None


def has_test_bars(frame):
    # The testsrc2 clip contains large, saturated red, green and blue bars.
    # Require each primary across at least 1% of the sampled window.
    if len(frame) != SAMPLE_WIDTH * SAMPLE_HEIGHT * 3:
        return False
    counts = [0, 0, 0]
    for pixel in zip(frame[0::3], frame[1::3], frame[2::3]):
        strongest = max(pixel)
        if strongest >= 160 and sum(pixel) - strongest < 100:
            counts[pixel.index(strongest)] += 1
    return min(counts) * 100 >= SAMPLE_WIDTH * SAMPLE_HEIGHT


def check_playback(bundle):
    with subprocess.Popen([bundle / "videre"]) as app:
        try:
            deadline = time.monotonic() + 50
            while app.poll() is None and time.monotonic() < deadline:
                window = visible_window(app.pid)
                if not window:
                    time.sleep(0.1)
                    continue
                frame = subprocess.run(
                    ["ffmpeg", "-nostdin", "-loglevel", "error", "-probesize", "32",
                     "-f", "x11grab", "-draw_mouse", "0", "-window_id", window,
                     "-i", os.environ["DISPLAY"], "-frames:v", "1",
                     "-vf", f"scale={SAMPLE_WIDTH}:{SAMPLE_HEIGHT}:flags=area",
                     "-pix_fmt", "rgb24",
                     "-f", "rawvideo", "pipe:1"],
                    stdout=subprocess.PIPE, check=True, timeout=5,
                )
                if has_test_bars(frame.stdout):
                    print("Verified rendered video colors in the Videre window.", flush=True)
                    if app.wait(timeout=deadline - time.monotonic()) != 0:
                        raise RuntimeError("The playback test failed after rendering")
                    return
            raise RuntimeError("Playback stopped or timed out without rendering the test colors")
        finally:
            if app.poll() is None:
                app.kill()


def media_session(pid):
    result = subprocess.run(
        ["gdbus", "call", "--session", "--timeout", "2",
         "--dest", f"org.mpris.MediaPlayer2.Videre.instance{pid}",
         "--object-path", "/org/mpris/MediaPlayer2",
         "--method", "org.freedesktop.DBus.Properties.Get",
         "org.mpris.MediaPlayer2", "Identity"],
        capture_output=True, text=True, timeout=3,
    )
    return result.returncode == 0 and "Videre" in result.stdout


def check_boot(app, home, log):
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        if app.poll() is not None:
            raise RuntimeError(f"Videre exited during startup ({app.returncode})")
        output = log.read_text(errors="replace")
        if failure := BOOT_FAILURE.search(output):
            raise RuntimeError(f"Startup error detected ({failure.group()})")
        # Storage recovery also renders a frame. Only the main app emits this.
        if "Videre Linux ready" not in output:
            pending = "the main Flutter frame"
        elif not visible_window(app.pid):
            pending = "a visible Videre window"
        elif not media_session(app.pid):
            pending = "the Videre MPRIS identity"
        else:
            libraries = list((home / "data").glob("*/clipious.db"))
            if len(libraries) != 1 or not libraries[0].stat().st_size:
                raise RuntimeError("Expected a fresh Videre SQLite library")
            database = libraries[0]
            if any(path.stat().st_mode & 0o077 for path in (database.parent, database)):
                raise RuntimeError("The new Videre profile must be owner-only")
            connection = sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)
            try:
                if connection.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                    raise RuntimeError("The local SQLite database failed quick_check")
            finally:
                connection.close()
            return
        time.sleep(0.15)
    raise RuntimeError(f"Timed out waiting for {pending}")


def smoke(bundle, home):
    launcher = bundle / "share/applications" / f"{APP_ID}.desktop"
    subprocess.run(["desktop-file-validate", launcher], check=True)
    icon = bundle / "share/icons/hicolor/512x512/apps" / f"{APP_ID}.png"
    if not icon.is_file():
        raise RuntimeError("Bundle is missing the launcher icon")
    env = dict(
        os.environ, HOME=str(home), XDG_DATA_HOME=str(home / "data"),
        XDG_CONFIG_HOME=str(home / "config"), XDG_CACHE_HOME=str(home / "cache"),
        XDG_STATE_HOME=str(home / "state"), VIDERE_LINUX_SMOKE="1",
    )
    log = home / "boot.log"
    with log.open("wb") as stream:
        app = subprocess.Popen(
            [bundle / "videre"], env=env, cwd=home,
            stdout=stream, stderr=subprocess.STDOUT,
        )
        try:
            check_boot(app, home, log)
            subprocess.run(
                [bundle / "videre"], env=env, cwd=home,
                stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=10,
            )
            if app.poll() is not None or not visible_window(app.pid):
                raise RuntimeError("Relaunch did not preserve the original window")
            if BOOT_FAILURE.search(log.read_text(errors="replace")):
                raise RuntimeError("Videre failed during the startup checks")
        finally:
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--playback", action="store_true")
    parser.add_argument("bundle", type=Path)
    args = parser.parse_args()
    bundle = args.bundle.resolve(strict=True)
    if args.playback:
        check_playback(bundle)
    else:
        with tempfile.TemporaryDirectory(prefix="videre-linux-") as directory:
            smoke(bundle, Path(directory))
        print("Videre launched and reactivated with a private SQLite library and MPRIS session.")
