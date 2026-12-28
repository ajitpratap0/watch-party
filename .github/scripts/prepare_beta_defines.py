"""Extract Flutter build settings from the isolated Android SDK registration."""

import argparse
import json
import os
from pathlib import Path
import re
import stat


def prepare(source, output):
    checkout = Path(__file__).resolve().parents[2]
    for path in (source, output):
        if not path.is_absolute() or path.is_symlink() or path.resolve().is_relative_to(checkout):
            raise ValueError("Use absolute paths outside this checkout.")
    metadata = source.stat()
    if not stat.S_ISREG(metadata.st_mode) or stat.S_IMODE(metadata.st_mode) != 0o600:
        raise ValueError("Use a private 0600 file for the Firebase Android configuration.")

    try:
        document = json.loads(source.read_text(encoding="utf-8"))
        project = document["project_info"]
        client, = document["client"]
        info = client["client_info"]
        api_key, = client["api_key"]
        key = api_key["current_key"]
        if (
            project["project_id"] != "watch-party-beta-f3678"
            or project["project_number"] != "330479406942"
            or info["mobilesdk_app_id"] != "1:330479406942:android:ffdd9eb90c5537cbd9c9cf"
            or info["android_client_info"]["package_name"] != "app.watchparty.watch_party.beta"
            or not re.fullmatch(r"AIza[-_A-Za-z0-9]{35}", key)
        ):
            raise ValueError
    except (ValueError, KeyError, TypeError):
        raise ValueError("Expected one matching Android beta client and SDK key.") from None

    # Gradle checks the registered key digest before compiling Android.
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        json.dump({"WP_ANDROID_BETA": "true", "WP_BETA_FIREBASE_API_KEY": key}, stream)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        prepare(args.source, args.output)
    except ValueError as error:
        parser.error(str(error))
    except OSError:
        parser.error("Check input access and choose an unused output path.")
