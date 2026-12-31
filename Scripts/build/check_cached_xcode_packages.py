"""Check that an existing Xcode SourcePackages directory matches Package.resolved.

Run from the repository root, passing the SourcePackages path as the argument.
"""
import json
from pathlib import Path
import subprocess
import sys

packages = Path(sys.argv[1])
resolved = Path("Maccy.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
checkouts = {path.name.lower(): path for path in (packages / "checkouts").iterdir() if path.is_dir()}
for pin in json.loads(resolved.read_text())["pins"]:
    checkout = checkouts.get(pin["identity"].lower(), packages / "missing")
    result = subprocess.run(["git", "-C", str(checkout), "rev-parse", "HEAD"],
                            capture_output=True, text=True)
    if result.returncode or result.stdout.strip() != pin["state"]["revision"]:
        sys.exit("Required pinned checkout missing or stale: " + pin["identity"])
if not (packages / "artifacts/sparkle/Sparkle/Sparkle.xcframework").is_dir():
    sys.exit("Existing Sparkle artifact required; downloads are disabled")
