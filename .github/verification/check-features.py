"""Exercise the exact signed package against synthetic media on hosted Android."""

from contextlib import ExitStack
import json
from pathlib import Path
import re
from runpy import run_path
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit
import xml.etree.ElementTree as ET


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "tools"))
import audio_loop_fixture as fixture

onboarding = run_path(str(HERE / "check-onboarding.py"))
adb = onboarding["adb"]
node_labels = onboarding["node_labels"]
PACKAGE = onboarding["PACKAGE"]
EVIDENCE = onboarding["EVIDENCE"]
PRIMARY = 18864
BACKUP = 18865
FAILED = fixture.CLIP_ID
DENIED = "FxtAudio002"
ALLOWED = "FxtAudio003"
TITLES = {FAILED: fixture.TITLE, DENIED: "Fixture Download Denied", ALLOWED: "Fixture Download Allowed"}
PODCAST = "Fixture Podcast"
EPISODE = "Fixture Episode"
RECEIPTS = EVIDENCE / "media-requests.ndjson"
PERMISSION = "android.permission.POST_NOTIFICATIONS"


class MediaFixture(fixture.FixtureServer):
    def video(self, clip, details=False):
        row = super().video(clip, details)
        if clip in TITLES:
            row["title"] = TITLES[clip]
        return row


class MediaHandler(fixture.FixtureHandler):
    def do_GET(self):
        parsed = urlsplit(self.path)
        path = parsed.path
        if path == "/api/v1/search":
            query = parse_qs(parsed.query)
            phrase = query.get("q", [""])[0].casefold()
            first_page = query.get("page", ["1"])[0] == "1"
            rows = [self.server.video(clip) for clip, title in TITLES.items() if
                    phrase in title.casefold() and first_page]
            return self.document(rows)
        if path.startswith("/api/v1/videos/"):
            clip = path.rsplit("/", 1)[-1]
            if clip in TITLES:
                status = 503 if clip == FAILED and self.server.server_port == PRIMARY else 200
                self.server.record("details", clip=clip, status=status)
                body = self.server.video(clip, details=True) if status == 200 else {"error": "Fixture unavailable"}
                return self.document(body, status)
        if path == "/videoplayback":
            query = parse_qs(parsed.query)
            clip = query.get("id", [""])[0]
            tag = query.get("itag", [""])[0]
            if clip in TITLES and tag in self.server.media:
                return self.stream(clip, tag)
        if path == "/feed.xml":
            self.publisher_receipt("feed")
            return self.send(200, f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
  <channel><title>{PODCAST}</title><description>Synthetic publisher feed.</description>
    <item><title>{EPISODE}</title><guid>fixture-episode</guid>
      <description>Synthetic RSS episode for native acceptance.</description>
      <enclosure url="{self.server.origin}/episode.m4a" type="audio/mp4" length="{len(self.server.media['140'])}"/>
      <podcast:transcript url="{self.server.origin}/transcript.txt" type="text/plain" />
    </item>
  </channel>
</rss>""".encode(), "application/rss+xml")
        if path == "/episode.m4a":
            self.publisher_receipt("episode")
            return self.stream("fixture-episode", "140")
        if path == "/transcript.txt":
            self.publisher_receipt("transcript")
            return self.send(200, b"Synthetic RSS transcript for Android acceptance.\n", "text/plain")
        return super().do_GET()

    do_HEAD = do_GET

    def publisher_receipt(self, endpoint):
        secret_headers = {"authorization", "cookie", "proxy-authorization", "x-invidious-companion-key"}
        self.server.record("publisher", endpoint=endpoint, method=self.command,
                           credential_header=any(name.lower() in secret_headers for name in self.headers))


def read_window():
    adb("shell", "rm", "-f", "/sdcard/videre-features.xml")
    adb("shell", "uiautomator", "dump", "/sdcard/videre-features.xml")
    xml = adb("exec-out", "cat", "/sdcard/videre-features.xml")
    (EVIDENCE / "feature-current.xml").write_bytes(xml)
    return list(ET.fromstring(xml).iter("node"))


def labels(node):
    return [line.strip().replace("’", "'")
            for label in node_labels(node) for line in label.splitlines() if line.strip()]


def matches(node, label, exact, android):
    if not android and node.get("package") != PACKAGE:
        return False
    return any(label == text if exact else label in text for text in labels(node))


def wait_for(message, check, seconds=30):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        try:
            result = check()
            if result is not None and result is not False:
                return result
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.5)
    raise RuntimeError(message)


def find(label, *, exact=True, android=False, seconds=30, actionable=False):
    return wait_for(f"Expected {label!r} in Android accessibility hierarchy",
                    lambda: next((node for node in read_window() if matches(node, label, exact, android)
                                  and (not actionable or node.get("clickable") == "true")), None),
                    seconds)


def coordinates(node):
    bounds = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    if not bounds:
        raise RuntimeError(f"No usable bounds for {labels(node)}")
    return tuple(map(int, bounds.groups()))


def touch(node, *, left_side=False):
    x0, y0, x1, y1 = coordinates(node)
    x = x0 + (x1 - x0) // (8 if left_side else 2)
    adb("shell", "input", "tap", str(x), str((y0 + y1) // 2))


def click(label, **options):
    touch(find(label, actionable=True, **options))


def key(*keys):
    adb("shell", "input", "keyevent", *keys)


def type_text(text):
    adb("shell", "input", "text", text.replace(" ", "%s"))


def fill(text, *, index=0, clear=0):
    def edit_fields():
        return [node for node in read_window() if node.get("package") == PACKAGE
                and node.get("class") == "android.widget.EditText"] or None
    field = wait_for("Expected app-owned editable field",
                     lambda: fields[index] if (fields := edit_fields()) and len(fields) > index else None)
    if field.get("focused") != "true":
        touch(field)
        wait_for("Expected the editable field to receive focus", lambda: (
            fields[index] if (fields := edit_fields()) and len(fields) > index
            and fields[index].get("focused") == "true" else None))
    if clear:
        key("KEYCODE_MOVE_END", *["KEYCODE_DEL"] * clear)
    type_text(text)


def capture(name):
    read_window()
    (EVIDENCE / "feature-current.xml").replace(EVIDENCE / f"{name}.xml")
    (EVIDENCE / f"{name}.png").write_bytes(adb("exec-out", "screencap", "-p"))
    print(f"Captured {name}", flush=True)


def new_profile():
    click("Profiles")
    click("Add profile")
    fill("AndroidSmoke")
    find("AndroidSmoke")
    click("Save")
    find("Choose how to connect")


def check_optional_services():
    click("Optional video services")
    sponsor = "Skip segments marked by the community"
    dislikes = "Show estimated dislike counts"
    for text, checked in ((sponsor, "false"), (dislikes, "false")):
        node = find(text, exact=False)
        if node.get("checkable") != "true" or node.get("checked") != checked:
            raise RuntimeError(f"{text} should start disabled")
    find("selected segment categories", exact=False)
    find("your chosen dislike API", exact=False)
    capture("privacy-defaults")
    click(sponsor, exact=False)
    wait_for("SponsorBlock did not turn on", lambda: find(sponsor, exact=False).get("checked") == "true")
    if find(dislikes, exact=False).get("checked") != "false":
        raise RuntimeError("Enabling SponsorBlock also enabled Return YouTube Dislike")
    click(sponsor, exact=False)
    click(dislikes, exact=False)
    wait_for("Return YouTube Dislike did not turn on", lambda: find(dislikes, exact=False).get("checked") == "true")
    if find(sponsor, exact=False).get("checked") != "false":
        raise RuntimeError("Enabling Return YouTube Dislike also enabled SponsorBlock")
    click(dislikes, exact=False)
    capture("privacy-restored")
    click("OK")


def add_instance(label, port):
    fill(f"http://127.0.0.1:{port}", clear=len("https://"))
    fill(label, index=1)
    key("KEYCODE_BACK")
    checkbox = next((node for node in read_window() if
                     matches(node, "Also test server configuration", False, False)
                     and node.get("checked") == "true"), None)
    if checkbox is not None:
        touch(checkbox)
    click("Test and add server")

    def result():
        nodes = read_window()
        for node in nodes:
            if node.get("package") == PACKAGE and any(
                text in {"AI content filters", "YouTube channel filters"} for text in labels(node)
            ):
                return "filters"
        if any(node.get("class") == "android.widget.EditText" and node.get("package") == PACKAGE for node in nodes):
            return None
        return next((text for node in nodes for text in labels(node)
                     if text in {label, "Start using Videre", "Settings"} and node.get("package") == PACKAGE), None)

    outcome = wait_for(f"Expected {label} to finish server setup", result, 45)
    if outcome == "filters":
        click("Continue")
        wait_for(f"Expected {label} to save after confirming the filters", lambda: (
            state if (state := result()) and state != "filters" else None), 45)


def configure_instances():
    click("Enter an instance address")
    add_instance("Smoke Primary", PRIMARY)
    first = wait_for("Expected welcome finish or Home", lambda: next((
        node for node in read_window() if node.get("enabled") == "true" and (
            matches(node, "Start using Videre", True, False) or matches(node, "Settings", True, False))
    ), None))
    if matches(first, "Start using Videre", True, False):
        touch(first)
    click("Settings")
    click("Instances")
    click("Manage saved accounts")
    click("Add instance")
    add_instance("Smoke Backup", BACKUP)
    key("KEYCODE_BACK")
    click("Music")
    click("First choice")
    click("Smoke Primary", exact=False)
    click("Add backup")
    click("Smoke Backup", exact=False)
    click("Save")
    find("Smoke Backup", exact=False)
    capture("music-instances")
    key("KEYCODE_BACK", "KEYCODE_BACK")


def music_section(name):
    def tab():
        return next((node for node in read_window()
                     if matches(node, name, True, False)
                     and any(re.fullmatch(r"Tab \d+ of 3", text) for text in labels(node))), None)
    touch(wait_for(f"Expected Music navigation tab {name}", tab))


def music_category(name):
    categories = ("Playlists", "Songs", "On this device", "Channels", "Downloads", "Podcasts", "Cached songs")
    for _ in range(4):
        nodes = read_window()
        chips = [node for node in nodes if node.get("clickable") == "true"
                 and any(matches(node, label, True, False) for label in categories)]
        if not chips:
            time.sleep(0.75)
            continue
        _, top, _, bottom = min(map(coordinates, chips), key=lambda bounds: bounds[1])
        target = next((node for node in chips if matches(node, name, True, False)
                       and coordinates(node)[1] == top), None)
        if target is not None:
            if target.get("selected") != "true" and target.get("checked") != "true":
                touch(target)
            return
        width = coordinates(nodes[0])[2]
        middle = str((top + bottom) // 2)
        adb("shell", "input", "swipe", str(width * 9 // 10), middle, str(width // 6), middle, "400")
    raise RuntimeError(f"Expected Music Library category {name}")


def open_search(title, *, first=False):
    if first:
        click("Music")
    def text_field():
        return next((node for node in read_window() if node.get("package") == PACKAGE
                     and node.get("class") == "android.widget.EditText"), None)
    if text_field() is None:
        music_section("Search")
    field = wait_for("Expected the Music search field", text_field)
    touch(field)
    key("KEYCODE_MOVE_END", *["KEYCODE_DEL"] * len(field.get("text", "")))
    type_text(title)
    click("Search")
    return wait_for(f"Expected a Music result titled {title}", lambda: next((node for node in read_window()
                    if matches(node, title, True, False) and node.get("class") != "android.widget.EditText"
                    and node.get("clickable") == "true"), None))


def media_state(title, *, playing=True):
    state = r"(?:PLAYING\(3\)|3)" if playing else r"(?:PAUSED\(2\)|2)"
    snapshot = adb("shell", "dumpsys", "media_session").decode(errors="replace")
    for section in re.split(r"(?=\s+package=)", snapshot):
        if f"package={PACKAGE}" not in section or title not in section:
            continue
        playback = re.search(rf"PlaybackState\s*\{{state={state}, position=(\d+)", section)
        if playback:
            return int(playback.group(1)), section
    return None


def check_playing(title, name):
    wait_for(f"Expected Android media session to play {title}", lambda: media_state(title), 45)
    # dumpsys reports the position last published to Android. Pause broadcasts
    # a fresh position, so compare two native paused snapshots around playback.
    key("KEYCODE_MEDIA_PAUSE")
    first, before = wait_for(f"Expected Android media session to pause {title}",
                             lambda: media_state(title, playing=False), 15)
    key("KEYCODE_MEDIA_PLAY")
    wait_for(f"Expected Android media session to resume {title}", lambda: media_state(title), 15)
    time.sleep(3)
    key("KEYCODE_MEDIA_PAUSE")
    final, after = wait_for(f"Expected Android playhead to advance for {title}", lambda: (
        state if (state := media_state(title, playing=False)) and state[0] > first + 1200 else None), 15)
    (EVIDENCE / f"{name}.txt").write_text(before + after, encoding="utf-8")
    print(f"{name}: Android media session advanced from {first} to {final} ms", flush=True)
    return first, final


def request_seen(*, event, **conditions):
    if not RECEIPTS.exists():
        return False
    lines = RECEIPTS.read_text(encoding="utf-8").splitlines()
    for line in lines:
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if row.get("event") == event and all(row.get(key) == value for key, value in conditions.items()):
            return True
    return False


def check_failover():
    title = TITLES[FAILED]
    touch(open_search(title, first=True), left_side=True)
    check_playing(title, "music-backup-playback")
    if not request_seen(event="details", clip=FAILED, status=503, origin=f"http://127.0.0.1:{PRIMARY}"):
        raise RuntimeError("The configured primary did not fail as designed")
    if not any(request_seen(event="media", clip=FAILED, status=status, origin=f"http://127.0.0.1:{BACKUP}")
               for status in (200, 206)):
        raise RuntimeError("Playback did not obtain media from the configured backup")
    key("KEYCODE_BACK")


def posted_download(title):
    snapshot = adb("shell", "dumpsys", "notification", "--noredact").decode(errors="replace")
    return next((section for section in snapshot.split("NotificationRecord(") if title in section
                 and "music-downloads" in section and "Download complete" in section
                 and f"pkg={PACKAGE}" in section), None)


def start_download(clip):
    title = TITLES[clip]
    open_search(title)
    click("Music actions")
    for _ in range(4):
        nodes = read_window()
        option = next((node for node in nodes
                       if matches(node, "Download audio", True, False) and node.get("clickable") == "true"), None)
        if option is not None:
            touch(option)
            break
        menu = next((node for node in nodes if node.get("class") == "android.widget.ScrollView"
                     and node.get("scrollable") == "true" and node.get("package") == PACKAGE), None)
        if menu is None:
            raise RuntimeError("Music actions did not show the Download audio option")
        x0, y0, x1, y1 = coordinates(menu)
        x = str((x0 + x1) // 2)
        adb("shell", "input", "swipe", x, str(y1 - 35), x, str(y0 + 35), "380")
    else:
        raise RuntimeError("Expected Download audio in the scrollable Music actions menu")
    action = find("Download", actionable=True)
    choice = next((node for node in read_window() if matches(node, "Remove SponsorBlock segments", True, False)
                   and node.get("checked") == "true"), None)
    if choice is not None:
        touch(choice)
        action = find("Download", actionable=True)
    touch(action)
    return title


def check_downloads():
    denied = start_download(DENIED)
    click("Don't allow", android=True)
    app_package = adb("shell", "dumpsys", "package", PACKAGE).decode()
    if f"{PERMISSION}: granted=false" not in app_package:
        raise RuntimeError("Android granted POST_NOTIFICATIONS during the denial test")
    wait_for("Expected actual media transfer without permission", lambda: any(
        request_seen(event="media", clip=DENIED, status=status, method="GET") for status in (200, 206)), 45)
    if posted_download(denied):
        raise RuntimeError("Android posted a download notification after permission was denied")
    capture("notification-denied")
    music_section("Library")
    music_category("Downloads")
    touch(find(denied, actionable=True), left_side=True)
    check_playing(denied, "music-download-without-notifications")
    key("KEYCODE_BACK")
    music_section("Search")
    adb("shell", "pm", "grant", PACKAGE, PERMISSION)
    allowed = start_download(ALLOWED)
    notification = wait_for("Expected Android's download completion notification", lambda: posted_download(allowed), 50)
    (EVIDENCE / "notification-allowed.txt").write_text(notification, encoding="utf-8")
    music_section("Library")
    if not any(matches(node, allowed, True, False) for node in read_window()):
        music_category("Downloads")
    find(allowed)
    capture("music-downloads")


def check_podcast():
    music_section("Library")
    music_category("Podcasts")
    click("Add podcast")
    fill(f"http://127.0.0.1:{PRIMARY}/feed.xml")
    key("KEYCODE_BACK")
    click("Add")
    find(PODCAST)
    find(EPISODE)
    click("Copy transcript")
    find("Transcript copied")
    click("Download")
    find("On this device")
    capture("podcast-downloaded")
    click("Back")
    click("Downloaded episodes")
    before = sum(1 for line in RECEIPTS.read_text().splitlines() if '"endpoint": "episode"' in line)
    touch(find(EPISODE), left_side=True)
    check_playing(EPISODE, "podcast-offline-playback")
    after = sum(1 for line in RECEIPTS.read_text().splitlines() if '"endpoint": "episode"' in line)
    if before != after:
        raise RuntimeError("Downloaded episode playback fetched publisher media again")
    for endpoint in ("feed", "episode", "transcript"):
        if not request_seen(event="publisher", endpoint=endpoint, method="GET", credential_header=False):
            raise RuntimeError(f"Expected a credential-free Android request for the publisher {endpoint}")
    if request_seen(event="publisher", credential_header=True):
        raise RuntimeError("Publisher requests contained an account credential header")


def check_permissions():
    package = adb("shell", "dumpsys", "package", PACKAGE).decode()
    (EVIDENCE / "installed-package.txt").write_text(package, encoding="utf-8")
    requested = package.split("requested permissions:", 1)[1].split("install permissions:", 1)[0]
    for unused in ("android.permission.SCHEDULE_EXACT_ALARM", "android.permission.BROADCAST_CLOSE_SYSTEM_DIALOGS",
                   "com.majeur.launcher.permission.UPDATE_BADGE"):
        if unused in requested:
            raise RuntimeError(f"The installed manifest still requests {unused}")
    if f"{PERMISSION}: granted=false" not in package:
        raise RuntimeError("Android must start the download permission test ungranted")


def main():
    version, runtime_dir = sys.argv[1:]
    if version == "1.22.69":
        check_permissions()
    new_profile()
    if version == "1.22.69":
        check_optional_services()
    directory = Path(runtime_dir)
    fixture.DURATION = 95
    fixture.generate(directory)
    with ExitStack() as cleanup:
        for port in (PRIMARY, BACKUP):
            server = cleanup.enter_context(MediaFixture(directory, port, False, RECEIPTS))
            server.RequestHandlerClass = MediaHandler
            threading.Thread(target=server.serve_forever, daemon=True).start()
            cleanup.callback(server.shutdown)
            adb("reverse", f"tcp:{port}", f"tcp:{port}")
            cleanup.callback(adb, "reverse", "--remove", f"tcp:{port}")
        configure_instances()
        failures = []
        for check in (check_failover, check_downloads, check_podcast):
            try:
                check()
            except (RuntimeError, subprocess.SubprocessError) as error:
                failures.append(f"{check.__name__}: {error}")
                capture(check.__name__ + "-failed")
                (EVIDENCE / f"{check.__name__}-session.txt").write_bytes(adb("shell", "dumpsys", "media_session"))
                adb("shell", "am", "force-stop", PACKAGE)
                adb("shell", "am", "start", "-n", f"{PACKAGE}/.MainActivity")
                click("Music")
        if failures:
            raise RuntimeError("\n".join(failures))


if __name__ == "__main__":
    main()
