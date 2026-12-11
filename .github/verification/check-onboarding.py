"""Exercise the signed APK's first-run UI using Android's accessibility hierarchy."""

from pathlib import Path
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET


PACKAGE = "com.github.dvbeckwitt.videre"
EVIDENCE = Path("smoke-evidence")


def adb(*args):
    return subprocess.check_output(["adb", *args], timeout=15)


def node_labels(node):
    return [node.get("text", ""), node.get("content-desc", "")]


def wait_for_screen(name, labels):
    deadline = time.monotonic() + 80
    while time.monotonic() < deadline:
        try:
            adb("shell", "rm", "-f", "/sdcard/videre-window.xml")
            adb("shell", "uiautomator", "dump", "/sdcard/videre-window.xml")
            xml = adb("exec-out", "cat", "/sdcard/videre-window.xml")
            (EVIDENCE / f"{name}-observed.xml").write_bytes(xml)
            nodes = [
                node for node in ET.fromstring(xml).iter("node")
                if node.get("package") == PACKAGE
            ]
            items = [label for node in nodes for label in node_labels(node) if label]
            if all(any(expected in item for item in items) for expected in labels):
                (EVIDENCE / f"{name}.xml").write_bytes(xml)
                (EVIDENCE / f"{name}.png").write_bytes(adb("exec-out", "screencap", "-p"))
                print(name, "accessibility labels:", items, flush=True)
                return nodes
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(1)
    raise RuntimeError(f"{name}: expected app-owned accessibility labels {labels}")


def tap_label(nodes, target):
    for node in nodes:
        if not any(target == label.strip() for label in node_labels(node)):
            continue
        bounds = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
        if bounds:
            left, top, right, bottom = map(int, bounds.groups())
            if right > left and bottom > top:
                adb("shell", "input", "tap", str((left + right) // 2), str((top + bottom) // 2))
                return
    raise RuntimeError(f"No tappable bounds for {target}")


def main():
    phase = sys.argv[1]
    if phase not in ("old", "updated"):
        raise ValueError(phase)
    marker = "FDroidUpgradeCheck"
    welcome = ["Profiles", "Choose how to connect"]
    nodes = wait_for_screen(f"{phase}-welcome", welcome)
    tap_label(nodes, "Profiles")
    if phase == "old":
        nodes = wait_for_screen("old-profiles", ["Add profile", "Rename profile"])
        tap_label(nodes, "Rename profile")
        wait_for_screen("old-rename", ["Rename profile", "Default", "Save"])
        adb("shell", "input", "keyevent", "KEYCODE_MOVE_END")
        adb("shell", "input", "text", marker)
        nodes = wait_for_screen("old-rename-edited", [marker, "Save"])
        tap_label(nodes, "Save")
    wait_for_screen(f"{phase}-profile-state", [marker, "Add profile"])
    adb("shell", "input", "keyevent", "4")
    wait_for_screen(f"{phase}-welcome-return", welcome)


if __name__ == "__main__":
    main()
