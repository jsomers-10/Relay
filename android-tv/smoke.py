"""Run against an installed debug build on a dedicated Android TV emulator."""
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

package = "local.relay.iptv.tv"
dump = "/sdcard/relay-focus.xml"


def shell(*args):
    return subprocess.check_output(["adb", "-e", "shell", *args], text=True)


def expect(label, *keys):
    for key in keys:
        shell("input", "keyevent", "KEYCODE_" + key)
        time.sleep(0.35)
    shell("uiautomator", "dump", dump)
    root = ET.fromstring(shell("cat", dump))
    focused = root.find(f".//node[@package='{package}'][@focused='true']")
    labels = [n.get("text") for n in focused.iter()] if focused is not None else []
    if label not in labels:
        raise AssertionError(f"Expected focus on {label}, got {labels}")
    print(label, flush=True)


populated = "--populated" in sys.argv
action = "View guide" if populated else "View playlists"
shell("am", "start", "-S", "-W", "-n", package + "/.MainActivity")
try:
    expect("Live TV")
    expect("Movies", "DPAD_RIGHT")
    expect("TV shows", "DPAD_RIGHT")
    expect("Guide", "DPAD_RIGHT")
    expect(action, "DPAD_DOWN")
    if populated:
        expect("Search", "DPAD_RIGHT")
        expect("My library", "DPAD_RIGHT")
        expect("Playlists", "DPAD_RIGHT")
        expect("Add playlist", "DPAD_CENTER")
    expect("✓  M3U / HLS", "DPAD_CENTER")
    expect("Xtream Codes", "DPAD_RIGHT")
    expect("Direct stream", "DPAD_RIGHT")
    if populated:
        shell("input", "keyevent", "KEYCODE_BACK")
        time.sleep(0.6)
    expect(action, "BACK")
    expect("Guide", "DPAD_UP")
    expect("TV shows", "DPAD_LEFT")
    expect("Browse shows" if populated else action, "DPAD_CENTER")
    expect("TV shows", "BACK")
    expect("Live TV", "BACK")
finally:
    shell("rm", "-f", dump)
