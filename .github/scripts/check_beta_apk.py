"""Verify an externally signed Watch Party beta APK offline. Never sign or upload."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile

from check_android_telemetry import (
    ANDROID,
    check_backup_contents,
    check_firebase_app_id,
    check_manifest,
    check_resources,
    resource_index,
)


PACKAGE = "app.watchparty.watch_party"
ISOLATED_PACKAGE = PACKAGE + ".beta"
ISOLATED_APP_ID = "1:330479406942:android:ffdd9eb90c5537cbd9c9cf"
# Public certificate digests from the two phone-test builds. Keep these pins
# independent of assetlinks.json, which may also list approved beta signers.
PHONE_TEST_SIGNERS = {
    "593c8bd421f41b446c96645e06c72de9537125b4ef6835e8e3b2ffb29274b242",
    "da73fe985d6c8b1610d8845953e472b26ad0d6dda43e071bafc1d7e0f1068c1c",
}
INVITE_DATA = {
    PACKAGE: "watch-party.watchparty-f3678.workers.dev",
    ISOLATED_PACKAGE: "watch-party-beta.watchparty-f3678.workers.dev",
}


class Parser(argparse.ArgumentParser):
    def error(self, message):
        # argparse normally repeats invalid arguments, including private paths.
        raise SystemExit("Invalid beta APK arguments. See --help.")


def parse_args(argv):
    parser = Parser(description=__doc__, allow_abbrev=False, prog="check_beta_apk.py")
    for flag, help_text in (
        ("--apk", "Owner-supplied signed APK"),
        ("--signer-sha256", "Expected certificate SHA-256, hex or colon separated"),
        ("--version-code", "Expected positive version code"),
        ("--previous-version-code", "Last distributed build code, 0 for the first build"),
    ):
        parser.add_argument(flag, required=True, action="append", help=help_text)
    parser.add_argument(
        "--isolated-beta", action="append_const", const=ISOLATED_PACKAGE,
        help="Require the separate SyncRoom Beta package and staging configuration",
    )
    args = parser.parse_args(argv)
    if any(values is not None and len(values) != 1 for values in vars(args).values()):
        raise SystemExit("Supply each beta APK argument once.")
    fingerprint = args.signer_sha256[0]
    pattern = r"[a-fA-F0-9]{64}|(?:[a-fA-F0-9]{2}:){31}[a-fA-F0-9]{2}"
    if not re.fullmatch(pattern, fingerprint):
        raise SystemExit("Invalid expected certificate fingerprint.")
    fingerprint = fingerprint.replace(":", "").lower()
    if fingerprint in PHONE_TEST_SIGNERS:
        raise SystemExit("Phone-test certificate supplied. Use the approved beta signer.")
    code, previous = args.version_code[0], args.previous_version_code[0]
    if (
        not re.fullmatch(r"[1-9][0-9]{0,9}", code)
        or not re.fullmatch(r"0|[1-9][0-9]{0,9}", previous)
        or not int(previous) < int(code) <= 2_147_483_647
    ):
        raise SystemExit("Expected an increasing Android version code.")
    package = args.isolated_beta[0] if args.isolated_beta else PACKAGE
    return Path(args.apk[0]), fingerprint, code, package


def inspect(tool, *args):
    try:
        return subprocess.run(
            [tool, *args],
            capture_output=True,
            check=True,
            encoding="utf-8",
            timeout=90,
        ).stdout
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise SystemExit(f"APK inspection failed with {tool.name}.") from None


def check_signer(report, expected):
    # Exclude source stamps and public-key hashes. Reject multi-signer and
    # SDK-dependent rotation reports rather than picking the first certificate.
    stripped = map(str.strip, report.splitlines())
    lines = [line for line in stripped if line.startswith("Signer ")]
    subjects = [line for line in lines if line.startswith("Signer #1 certificate DN")]
    digests = [line for line in lines if line.startswith("Signer #1 certificate SHA-256")]
    if (
        any(not line.startswith("Signer #1 certificate ") for line in lines)
        or len(subjects) != 1
        or not subjects[0].startswith("Signer #1 certificate DN: ")
        or not subjects[0].partition("=")[2].strip()
        or "debug" in subjects[0].lower()
        or len(digests) != 1
        or digests[0].lower() != f"signer #1 certificate sha-256 digest: {expected}"
    ):
        raise SystemExit("Expected one approved non-debug APK signer.")


def check_entry_points(app, package):
    # The Kotlin namespace stays fixed when the application ID changes.
    names = {PACKAGE + ".MainActivity"}
    if package == PACKAGE:
        names.add(".MainActivity")
    activities = [a for a in app.findall("activity") if a.get(ANDROID + "name") in names]
    if (
        len(activities) != 1
        or app.get(ANDROID + "enabled", "true") != "true"
        or activities[0].get(ANDROID + "enabled", "true") != "true"
        or activities[0].get(ANDROID + "exported") != "true"
    ):
        raise SystemExit("Expected an enabled, exported main activity.")

    expected = {
        (ANDROID + "scheme", "https"),
        (ANDROID + "host", INVITE_DATA[package]),
        (ANDROID + "pathPrefix", "/j/"),
    }
    if package == ISOLATED_PACKAGE:
        label = app.get(ANDROID + "label")
        overrides = [activities[0], *activities[0].findall("intent-filter")]
        if label != "SyncRoom Beta" or any(
            node.get(ANDROID + "label", label) != label for node in overrides
        ):
            raise SystemExit("Unexpected isolated beta application label.")

    # A correct invite filter must not mask a route to the other channel.
    # Firebase Auth also registers non-web callback schemes.
    for intent in app.iter("intent-filter"):
        nodes = intent.findall("data")
        if any(node.get(ANDROID + "scheme") in ("http", "https") for node in nodes):
            if {item for node in nodes for item in node.attrib.items()} != expected:
                raise SystemExit("Unexpected web route for this package.")

    launcher = invite = False
    for intent in activities[0].findall("intent-filter"):
        actions = {a.get(ANDROID + "name") for a in intent.findall("action")}
        categories = {c.get(ANDROID + "name") for c in intent.findall("category")}
        if (
            "android.intent.action.MAIN" in actions
            and "android.intent.category.LAUNCHER" in categories
            and intent.find("data") is None
        ):
            launcher = True
        # Android combines data elements within one filter. Never assemble a
        # matching route from attributes belonging to different filters.
        data = {item for node in intent.findall("data") for item in node.attrib.items()}
        if (
            intent.get(ANDROID + "autoVerify") == "true"
            and "android.intent.action.VIEW" in actions
            and {"android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"} <= categories
            and data == expected
        ):
            invite = True
    if not launcher or not invite:
        raise SystemExit("Expected a launcher and an HTTPS invite filter with autoVerify.")


def check_package(xml, code, table, package=PACKAGE):
    root = check_manifest(xml, table, isolated_beta=package == ISOLATED_PACKAGE)
    if (
        root.get("package") != package
        or root.get(ANDROID + "versionCode") != code
        or root.get(ANDROID + "versionCodeMajor", "0") != "0"
    ):
        raise SystemExit("Unexpected APK package or version code.")
    app = root.find("application")
    # The beta channel delivers one file. A standalone ABI build can offer
    # splitTypes, but it must not be a split or depend on another APK.
    if (
        "split" in root.attrib
        or "configForSplit" in root.attrib
        or root.get(ANDROID + "isFeatureSplit", "false") != "false"
        or root.get(ANDROID + "isSplitRequired", "false") != "false"
        or ANDROID + "requiredSplitTypes" in root.attrib
        or root.find("uses-split") is not None
        or app.get(ANDROID + "isSplitRequired", "false") != "false"
    ):
        raise SystemExit("Expected a standalone APK with no required splits.")
    flags = ("debuggable", "testOnly")
    if any(app.get(ANDROID + key, "false") != "false" for key in flags):
        raise SystemExit("Expected a non-debuggable, non-test-only application.")
    check_entry_points(app, package)


def check_isolated_app_id(resources):
    check_firebase_app_id(resources, ISOLATED_APP_ID)


def verify(snapshot, fingerprint, code, package):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise SystemExit("Android SDK location unavailable.")
    analyzer = Path(sdk) / "cmdline-tools/latest/bin/apkanalyzer"
    tools = {
        tuple(map(int, path.name.split("."))): path
        for path in Path(sdk).glob("build-tools/*")
        if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", path.name)
        and (path / "apksigner").is_file()
        and (path / "aapt2").is_file()
    }
    if not tools:
        raise SystemExit("Android SDK Build Tools unavailable.")
    build = tools[max(tools)]
    report = inspect(build / "apksigner", "verify", "--print-certs", snapshot)
    check_signer(report, fingerprint)
    xml = inspect(analyzer, "manifest", "print", snapshot)
    resources = inspect(build / "aapt2", "dump", "resources", snapshot)
    if package == ISOLATED_PACKAGE:
        check_isolated_app_id(resources)
    else:
        check_firebase_app_id(resources)
    table, policies = resource_index(resources)
    check_package(xml, code, table, package)
    check_resources(table)
    check_backup_contents(
        policies, lambda path: inspect(analyzer, "resources", "xml", "--file", path, snapshot)
    )


def file_identity(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def preflight(apk, fingerprint, code, package):
    # Give all three tools the same private snapshot. Keep the original open
    # to detect replacement or modification while the checks are in progress.
    digest = hashlib.sha256()
    with tempfile.TemporaryDirectory() as directory:
        snapshot = Path(directory) / "candidate.apk"
        fd = os.open(apk, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as source:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or not info.st_size:
                raise SystemExit("Expected a non-empty regular APK file.")
            with snapshot.open("xb") as target:
                while chunk := source.read(1024 * 1024):
                    target.write(chunk)
                    digest.update(chunk)
            snapshot.chmod(0o400)
            staged = file_identity(snapshot.stat())
            verify(snapshot, fingerprint, code, package)
            if (
                staged != file_identity(snapshot.lstat())
                or file_identity(info) != file_identity(apk.lstat())
                or file_identity(info) != file_identity(os.fstat(fd))
            ):
                raise SystemExit("APK changed during verification.")
    return digest.hexdigest()


def main(argv=None):
    apk, fingerprint, code, package = parse_args(argv)
    try:
        digest = preflight(apk, fingerprint, code, package)
    except (OSError, ValueError, LookupError):
        raise SystemExit("Could not inspect beta APK.") from None
    print(f"PASS package={package} versionCode={code} sha256={digest}")


if __name__ == "__main__":
    main()
