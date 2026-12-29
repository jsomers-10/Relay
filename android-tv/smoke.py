"""Run against an installed debug build on a dedicated Android TV emulator."""
import subprocess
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


shell("am", "start", "-S", "-W", "-n", package + "/.MainActivity")
try:
    expect("Live TV")
    expect("Movies", "DPAD_RIGHT")
    expect("TV shows", "DPAD_RIGHT")
    expect("Guide", "DPAD_RIGHT")
    expect("View playlists", "DPAD_DOWN")
    expect("Back to Guide", "DPAD_CENTER")
    expect("View playlists", "BACK")
    expect("Guide", "DPAD_UP")
    expect("TV shows", "DPAD_LEFT")
    expect("View playlists", "DPAD_CENTER")
    expect("TV shows", "BACK")
    expect("Live TV", "BACK")
finally:
    shell("rm", "-f", dump)
