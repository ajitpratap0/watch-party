"""Embed NetflixShare in a disposable build checkout after App Group approval."""

from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


IOS = Path(__file__).resolve().parents[1]
PROJECT = IOS / "Runner.xcodeproj/project.pbxproj"
RELEASE = IOS / "Runner/Runner.entitlements"
GROUP_ENTITLEMENTS = "NetflixShare/Group.entitlements"


def enable(group):
    if not re.fullmatch(r"group\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*", group):
        raise SystemExit("Expected an approved group identifier starting with group.")
    project = PROJECT.read_text()
    requested = f'NETFLIX_SHARE_GROUP = "{group}";'
    if "NETFLIX_SHARE_GROUP =" in project:
        if project.count(requested) == 6:
            return
        raise SystemExit("Already configured or incomplete. Use a clean build checkout.")

    def replace(anchor, value, count=1):
        nonlocal project
        if project.count(anchor) != count:
            raise SystemExit("Unexpected Runner project layout. Review the extension setup.")
        project = project.replace(anchor, value)

    # Flutter requires the extension copy before its Run Script phase.
    run = "9740EEB61CF901F6004384FC /* Run Script */,"
    replace(run, "D44AE12FD8F14A51B5CB0050 /* Embed App Extensions */,\n\t\t\t\t" + run)
    replace("dependencies = (\n\t\t\t);\n\t\t\tname = Runner;",
            "dependencies = (\n\t\t\t\tD44AE12FD8F14A51B5CB0052,\n\t\t\t);\n\t\t\tname = Runner;")
    for section, definition in {
        "PBXCopyFilesBuildPhase": '''		D44AE12FD8F14A51B5CB0050 /* Embed App Extensions */ = {
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 13;
			files = (D44AE12FD8F14A51B5CB0051,);
			name = "Embed App Extensions";
			runOnlyForDeploymentPostprocessing = 0;
		};''',
        "PBXBuildFile": '''		D44AE12FD8F14A51B5CB0051 = {
			isa = PBXBuildFile;
			fileRef = D44AE12FD8F14A51B5CB0013 /* NetflixShare.appex */;
			settings = {ATTRIBUTES = (RemoveHeadersOnCopy,); };
		};''',
        "PBXTargetDependency": '''		D44AE12FD8F14A51B5CB0052 = {
			isa = PBXTargetDependency;
			target = D44AE12FD8F14A51B5CB0030 /* NetflixShare */;
			targetProxy = D44AE12FD8F14A51B5CB0053;
		};''',
        "PBXContainerItemProxy": '''		D44AE12FD8F14A51B5CB0053 = {
			isa = PBXContainerItemProxy;
			containerPortal = 97C146E61CF9000F007C117D /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = D44AE12FD8F14A51B5CB0030;
			remoteInfo = NetflixShare;
		};''',
    }.items():
        end = f"/* End {section} section */"
        replace(end, definition + "\n" + end)

    # Only Runner Release has existing entitlements. Keep push and invite
    # domains there and give the other configurations only the App Group.
    original = "CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;"
    replace(original + "\n\t\t\t\t", "")
    anchor = 'CURRENT_PROJECT_VERSION = "$(FLUTTER_BUILD_NUMBER)";'
    sign = f"CODE_SIGN_ENTITLEMENTS = {GROUP_ENTITLEMENTS};"
    replace(anchor, f"{sign}\n\t\t\t\t{requested}\n\t\t\t\t{anchor}", 6)
    release = "97C147071CF9000F007C117D /* Release */ = {"
    if project.count(release) != 1:
        raise SystemExit("Expected the original Runner Release configuration.")
    prefix, suffix = project.split(release)
    project = prefix + release + suffix.replace(sign, original, 1)
    entitlements = plistlib.loads(RELEASE.read_bytes())
    addition = plistlib.loads((IOS / GROUP_ENTITLEMENTS).read_bytes())
    if entitlements.keys() & addition.keys():
        raise SystemExit("Review existing Runner App Group before enabling.")
    entitlements.update(addition)

    with tempfile.NamedTemporaryFile(dir=PROJECT.parent) as temp:
        temp.write(project.encode())
        temp.flush()
        subprocess.run(["plutil", "-lint", "-s", temp.name], check=True)
        RELEASE.write_bytes(plistlib.dumps(entitlements))
        PROJECT.write_text(project)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 enable.py APPROVED_GROUP_ID")
    enable(sys.argv[1])
