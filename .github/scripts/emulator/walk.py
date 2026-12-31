"""Walk the release app on an emulator: guest, room, chat, background, leave.

Taps are found by their accessibility labels, as a screen reader finds them.
Usage: walk.py APK OUTPUT_DIR
"""
import json
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGE = "app.watchparty.watch_party"
NAME = re.escape(PACKAGE)
HERE = Path(__file__).resolve().parent
SERVER = HERE.parents[2] / "server"
apk, out = sys.argv[1], Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)


def adb(*args, check=True):
    done = subprocess.run(["adb", *args], capture_output=True, text=True, timeout=120)
    if check and done.returncode:
        raise SystemExit(f"adb {' '.join(args)}: {done.stderr or done.stdout}")
    return done.stdout


def shot(name):
    with (out / f"{name}.png").open("wb") as file:
        subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=file, timeout=60)


def nodes():
    # A failed dump must not leave the previous screen to read.
    adb("shell", "rm", "-f", "/sdcard/ui.xml", check=False)
    adb("shell", "uiautomator", "dump", "/sdcard/ui.xml", check=False)
    xml = adb("shell", "cat", "/sdcard/ui.xml", check=False)
    try:
        return list(ET.fromstring(xml[xml.index("<?xml"):]).iter("node"))
    except (ValueError, ET.ParseError):
        return []


def label(node):
    return " ".join(filter(None, (node.get("text"), node.get("content-desc"), node.get("hint"))))


def running():
    return bool(adb("shell", "pidof", PACKAGE, check=False).strip())


def find(pattern, seconds=60, kind=None):
    """The last match wins: it is the one on top or lowest on the page."""
    end = time.time() + seconds
    seen = []
    while time.time() < end:
        seen = nodes()
        hits = [n for n in seen if re.search(pattern, label(n)) and (kind is None or kind in n.get("class", ""))]
        if hits:
            return hits[-1]
        if not running():
            fail(f"The app stopped while looking for {pattern!r}")
        # A system dialog (a slow launcher, say) can sit on top of the app.
        wait = [n for n in seen if n.get("text") in ("Wait", "Close app") and "Button" in n.get("class", "")]
        if wait:
            tap(wait[0])
        time.sleep(1)
    fail(f"Never saw {pattern!r}. On screen: {[label(n) for n in seen if label(n)]}")


def fail(message):
    shot("failure")
    raise SystemExit(message)


def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
    adb("shell", "input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))
    time.sleep(1)


def write(text):
    adb("shell", "input", "text", text.replace(" ", "%s"))
    time.sleep(1)


def newest_room():
    sql = "SELECT id FROM party ORDER BY created_at DESC LIMIT 1"
    done = subprocess.run(
        ["npx", "wrangler", "d1", "execute", "watch-party", "--local", "--json", "--command", sql],
        cwd=SERVER, capture_output=True, text=True, timeout=120, check=True)
    return json.loads(done.stdout)[0]["results"][0]["id"]


def step(name):
    print(f"ok: {name}", flush=True)
    shot(name.replace(" ", "-"))


for port in ("8787", "9099"):
    adb("reverse", f"tcp:{port}", f"tcp:{port}")
adb("shell", "media", "volume", "--stream", "3", "--set", "0", check=False)
adb("install", "-r", apk)
adb("logcat", "-c")
adb("shell", "am", "start", "-W", "-n", f"{PACKAGE}/.MainActivity")

find("^Continue as guest", 120)
tap(find("", kind="EditText"))  # The dump leaves out field hints.
write("Asha")
tap(find("^Continue as guest"))
start = find("^Start party")
step("signed in as a guest")

tap(start)
tap(find("^Launch watch room"))
find("Leave room", 90)
step("room opened")

code = newest_room()
friend = subprocess.Popen(["node", HERE / "friend.mjs", code, "hello from a friend", "hello from the phone"])
find("hello from a friend")
step("friend's message arrived")
tap(find("", kind="EditText"))
write("hello from the phone")
tap(find("^Send$"))
if friend.wait(timeout=200):
    fail("The friend never got the reply")
step("reply reached the friend")

adb("shell", "input", "keyevent", "3")  # Home.
time.sleep(5)
adb("shell", "am", "start", "-W", "-n", f"{PACKAGE}/.MainActivity")
find("hello from the phone")
step("room survived the background")

log = adb("logcat", "-d")
(out / "logcat.txt").write_text(log)
crashes = [line for line in log.splitlines()
           if re.search(rf"Process: {NAME}, PID|ANR in {NAME}|>>> {NAME} <<<|E flutter *(\(|:)", line)]
if crashes:
    fail("Errors in the log:\n" + "\n".join(crashes[:20]))
print("ok: no crash or unhandled error in the log")
