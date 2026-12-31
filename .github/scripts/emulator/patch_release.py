"""Point a throwaway checkout's release build at the servers on this machine.

Release builds refuse local addresses, so these edits allow them. Never commit
the result. Each edit must match exactly once, so a drifted line fails here
rather than quietly testing something else.
"""
from pathlib import Path

APP = Path(__file__).resolve().parents[3] / "app"
EDITS = [
    ("android/app/src/main/AndroidManifest.xml", "<application\n",
     '<application\n        android:usesCleartextTraffic="true"\n'),
    ("android/app/build.gradle.kts", 'manifestPlaceholders["inviteHost"] = linkHost',
     'manifestPlaceholders["inviteHost"] = "localhost"'),
    ("android/app/build.gradle.kts", "    buildTypes {\n",
     "    lint { checkReleaseBuilds = false }\n    buildTypes {\n"),
    ("lib/build_config.dart", "  return !releaseMode ||\n", "  return true ||\n      !releaseMode ||\n"),
    # adb reverse maps the phone's own localhost, so keep the address as it is.
    ("lib/main.dart", "useAuthEmulator(host, int.parse(port))",
     "useAuthEmulator(host, int.parse(port), automaticHostMapping: false)"),
    # The test sign-in can't register for push.
    ("lib/main.dart", "final push = _mobile && !androidBeta\n",
     "final push = _mobile && !androidBeta && _authEmulator.isEmpty\n"),
]

for name, old, new in EDITS:
    path = APP / name
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"{name}: expected one match for {old!r}")
    path.write_text(text.replace(old, new))
