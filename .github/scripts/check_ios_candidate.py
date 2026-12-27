"""Check an exported iOS app locally. Does not establish provisioning or distribution."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess


BUNDLE = "app.watchparty.watchParty"
FLAGS = {
    "FlutterDeepLinkingEnabled": False,
    "FIREBASE_ANALYTICS_COLLECTION_DEACTIVATED": True,
    "FirebaseAutomaticScreenReportingEnabled": False,
    "GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED": False,
    "GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS": False,
    "FirebaseCrashlyticsCollectionEnabled": False,
    "firebase_performance_collection_deactivated": True,
}


def invite_host(origin):
    # Associated Domains uses a DNS host, without a port, path or user info.
    label = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    match = re.fullmatch(
        rf"https://({label}(?:\.{label})+)(?::443)?/?", origin, re.ASCII | re.I
    )
    if not match or len(match[1]) > 253:
        raise SystemExit("Expected an HTTPS invite origin on a DNS host and default port.")
    return match[1].lower()


def codesign(app, *options):
    try:
        return subprocess.run(
            ["/usr/bin/codesign", *options, app],
            capture_output=True, check=True, timeout=90,
        ).stdout
    except (OSError, subprocess.SubprocessError):
        raise SystemExit(f"Candidate inspection failed at codesign {options[0]}.") from None


def read_plist(data):
    try:
        result = plistlib.loads(data)
    except Exception:
        # Malformed fields (e.g. dates) can raise parser-specific errors with input.
        raise SystemExit("Could not decode the app metadata or entitlements.") from None
    if not isinstance(result, dict):
        raise SystemExit("Expected a plist dictionary.")
    return result


def contains(values, item):
    return isinstance(values, list) and item in values


def check_info(info):
    if (
        info.get("CFBundleIdentifier") != BUNDLE
        or info.get("CFBundleExecutable") != "Runner"
        or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]
    ):
        raise SystemExit("Expected the Runner bundle for physical iOS devices.")
    if not all(contains(info.get("UIBackgroundModes"), mode)
               for mode in ("fetch", "remote-notification")):
        raise SystemExit("Missing Firebase messaging background modes.")
    for key, expected in FLAGS.items():
        if info.get(key) is not expected:
            raise SystemExit(f"Missing or incorrect packaged flag: {key}.")
    for key in ("GIDClientID", "GIDServerClientID"):
        if not isinstance(info.get(key), str) or not info[key].strip():
            raise SystemExit("Missing Google sign-in configuration.")
    callback = ".".join(reversed(info["GIDClientID"].split(".")))
    routes = info.get("CFBundleURLTypes")
    if not isinstance(routes, list) or not any(
        isinstance(entry, dict) and contains(entry.get("CFBundleURLSchemes"), callback)
        for entry in routes
    ):
        raise SystemExit("Missing Google sign-in callback.")


def check_entitlements(ent, team, host):
    if (
        ent.get("com.apple.developer.team-identifier") != team
        or ent.get("application-identifier") != f"{team}.{BUNDLE}"
    ):
        raise SystemExit("Signed application or team identifier mismatch.")
    if ent.get("get-task-allow", False) is not False:
        raise SystemExit("Unexpected debugging entitlement.")
    if ent.get("aps-environment") != "production":
        raise SystemExit("Expected production APNs.")
    if not contains(ent.get("com.apple.developer.associated-domains"), f"applinks:{host}"):
        raise SystemExit("Missing the expected invite domain entitlement.")


def export_identity(app):
    paths = (app, app / "Info.plist", app / "Runner")
    try:
        result = []
        for path in paths:
            if path.is_symlink() or (path != app and not path.is_file()):
                raise SystemExit("Expected a regular Runner export.")
            st = path.stat()
            result.append((st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns))
        return result
    except OSError:
        raise SystemExit("Could not inspect the Runner export.") from None


class Parser(argparse.ArgumentParser):
    def error(self, message):
        # Keep invalid arguments and private paths out of logs.
        raise SystemExit("Invalid iOS candidate arguments. See --help.")


def main(argv=None):
    parser = Parser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--app", required=True, type=Path, action="append")
    parser.add_argument("--team-id", required=True, action="append")
    parser.add_argument("--invite-origin", required=True, action="append")
    args = parser.parse_args(argv)
    if any(len(values) != 1 for values in vars(args).values()):
        raise SystemExit("Supply each iOS candidate argument once.")
    app = args.app[0].absolute()
    team = args.team_id[0]
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise SystemExit("Expected a ten-character Apple team ID.")
    host = invite_host(args.invite_origin[0])
    if app.suffix != ".app" or not app.is_dir():
        raise SystemExit("Expected an exported .app directory.")

    # Integrity alone would accept ad hoc signatures. Bind the signer as well.
    requirement = (
        f'=anchor apple generic and identifier "{BUNDLE}" '
        f'and certificate leaf[subject.OU] = "{team}"'
    )
    initial = export_identity(app)
    verify = ("--verify", "--deep", "--strict", "--test-requirement", requirement)
    codesign(app, *verify)
    ent = read_plist(codesign(app, "--display", "--entitlements", "-", "--xml"))
    check_entitlements(ent, team, host)
    try:
        info = (app / "Info.plist").read_bytes()
    except OSError:
        raise SystemExit("Could not read the packaged Info.plist.") from None
    check_info(read_plist(info))
    if (app / "Frameworks/App.framework/flutter_assets/kernel_blob.bin").exists():
        raise SystemExit("Unexpected Flutter debug payload.")
    codesign(app, *verify)
    if export_identity(app) != initial:
        raise SystemExit("The exported app changed during inspection.")


if __name__ == "__main__":
    main()
    print("Local iOS signature and configuration checks passed.")
