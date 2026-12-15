#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
source scripts/release_env.sh

[[ $# == 1 ]] || release_fail "Usage: scripts/verify_app.sh <EndlessLo.app>"
APP_DIR="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
[[ -x "$APP_DIR/Contents/MacOS/EndlessLo" ]] || release_fail "Missing EndlessLo executable."

python3 - "$APP_DIR" "$ROOT_DIR" <<'PY'
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

app = Path(sys.argv[1])
root_dir = sys.argv[2]

with (app / "Contents/Info.plist").open("rb") as f:
    info = plistlib.load(f)

expected = {
    "CFBundleIdentifier": "studio.endlesslo.macos",
    "CFBundleExecutable": "EndlessLo",
    "CFBundleShortVersionString": os.environ["VERSION"].split("-")[0],
    "CFBundleVersion": os.environ["BUILD_NUMBER"],
    "EndlessLoReleaseVersion": os.environ["VERSION"],
}
for key, value in expected.items():
    if info.get(key) != value:
        sys.exit(f"{key}: expected {value!r}, found {info.get(key)!r}. Rebuild the app before packaging.")

min_os = info.get("LSMinimumSystemVersion", "")
if not re.fullmatch(r"[0-9]+(\.[0-9]+){1,2}", min_os):
    sys.exit(f"Invalid LSMinimumSystemVersion: {min_os!r}")

binary = app / "Contents/MacOS/EndlessLo"
frameworks = app / "Contents/Frameworks"
resources = app / "Contents/Resources"

archs = subprocess.check_output(["lipo", "-archs", str(binary)], text=True).split()
if archs != ["arm64"]:
    sys.exit(f"Expected arm64-only executable, found {archs!r}")

for required in [
    frameworks / "libendlesslo_core.dylib",
    frameworks / "libmlx.dylib",
    resources / "mlx.metallib",
    resources / "Assets.car",
    resources / "EndlessLo.icns",
    resources / "LICENSE",
    resources / "NOTICE",
]:
    if not required.is_file() or required.stat().st_size == 0:
        sys.exit(f"Missing or empty bundle file: {required}")

metallib_link = frameworks / "mlx.metallib"
if not metallib_link.is_symlink() or os.readlink(metallib_link) != "../Resources/mlx.metallib":
    sys.exit("Contents/Frameworks/mlx.metallib must be a relative symlink to ../Resources/mlx.metallib.")

# Verify no forbidden model files are bundled.
for path in app.rglob("*"):
    if path.name.endswith(".safetensors") or path.name == "tokenizer.json":
        sys.exit(f"Model file must remain outside app bundle: {path}")

# Verify no Homebrew, /usr/local, or workspace rpaths/links leaked into shipped binaries.
machos = [binary] + sorted(frameworks.glob("*.dylib"))
for macho in machos:
    links = subprocess.check_output(["otool", "-L", str(macho)], text=True)
    for line in links.splitlines()[1:]:
        if any(bad in line for bad in ("/opt/homebrew/", "/usr/local/", root_dir, "/Users/")):
            sys.exit(f"Non-relocated dependency in {macho.name}: {line.strip()}")
    load_cmds = subprocess.check_output(["otool", "-l", str(macho)], text=True)
    for match in re.finditer(r"cmd LC_RPATH.*?path (\S+)", load_cmds, re.S):
        rpath = match.group(1)
        if any(bad in rpath for bad in ("/opt/homebrew/", "/usr/local/", root_dir, "/Users/")):
            sys.exit(f"Leaked development rpath in {macho.name}: {rpath}")

# Verify the binary runs cleanly without DYLD_* overrides and reports matching metadata.
clean_env = {k: v for k, v in os.environ.items() if not k.startswith("DYLD_")}
raw = subprocess.check_output([str(binary), "--build-info"], text=True, env=clean_env)
build_info = json.loads(raw)
if build_info.get("version") != os.environ["VERSION"]:
    sys.exit(f"--build-info version mismatch: {build_info!r}")
if build_info.get("buildNumber") != os.environ["BUILD_NUMBER"]:
    sys.exit(f"--build-info buildNumber mismatch: {build_info!r}")
if build_info.get("bundleIdentifier") != "studio.endlesslo.macos":
    sys.exit(f"--build-info bundleIdentifier mismatch: {build_info!r}")
PY

verify_signature "$APP_DIR" app
if [[ "$NOTARIZE" == "1" ]]; then
    xcrun stapler validate "$APP_DIR"
    spctl --assess --type execute --verbose=4 "$APP_DIR"
fi

echo "Verified app bundle: $APP_DIR (version $VERSION, build $BUILD_NUMBER)"
