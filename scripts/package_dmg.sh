#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
source scripts/release_env.sh
configure_signing
if [[ "$NOTARIZE" == "1" ]]; then
    configure_notary
fi

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
    scripts/build_app.sh
fi

APP_DIR="$ROOT_DIR/dist/EndlessLo.app"
scripts/verify_app.sh "$APP_DIR"

# Pin the small Finder-layout toolchain; no Finder automation permission is needed.
DMG_VENV="$ROOT_DIR/.build/dmg-tools"
if [[ ! -x "$DMG_VENV/bin/dmgbuild" ]]; then
    python3 -m venv "$DMG_VENV"
    "$DMG_VENV/bin/pip" install --quiet -r scripts/dmg-requirements.txt
fi
export DMG_TOOLS_PYTHON="$DMG_VENV/bin/python"

DMG_NAME="EndlessLo-${VERSION}-arm64.dmg"
DMG_PATH="$ROOT_DIR/dist/${DMG_NAME}"
STAGE_DIR="$(mktemp -d "$ROOT_DIR/dist/.dmg-package.XXXXXX")"
MNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/endlesslo-dmg-rw.XXXXXX")"
MNT_ACTIVE=0
cleanup() {
    local result=$?
    trap - EXIT INT TERM
    if [[ "$MNT_ACTIVE" == "1" ]]; then
        hdiutil detach "$MNT_DIR" -quiet || hdiutil detach "$MNT_DIR" -force || true
    fi
    rmdir "$MNT_DIR" 2>/dev/null || true
    rm -rf "$STAGE_DIR"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

BG_DIR="$STAGE_DIR/bg"
swift scripts/generate_dmg_background.swift "$BG_DIR"

RAW_DMG="$STAGE_DIR/raw.dmg"
"$DMG_VENV/bin/dmgbuild" -s scripts/dmg_settings.py \
    -D "app=$APP_DIR" \
    -D "background=$BG_DIR/background.png" \
    -D "icon=$APP_DIR/Contents/Resources/EndlessLo.icns" \
    "EndlessLo" "$RAW_DMG"

# dmgbuild can leave Finder metadata xattrs (e.g. com.apple.FinderInfo) on the
# copied .app, which `codesign --verify --strict` rejects as detritus.
# Roundtrip via UDRW to strip xattrs off EndlessLo.app before final compression.
RW_DMG="$STAGE_DIR/rw.dmg"
hdiutil convert "$RAW_DMG" -format UDRW -o "$RW_DMG" >/dev/null
hdiutil attach "$RW_DMG" -nobrowse -noautoopen -mountpoint "$MNT_DIR" >/dev/null
MNT_ACTIVE=1
xattr -cr "$MNT_DIR/EndlessLo.app"
hdiutil detach "$MNT_DIR" -quiet || hdiutil detach "$MNT_DIR" -force
MNT_ACTIVE=0

STAGED_DMG="$STAGE_DIR/${DMG_NAME}"
hdiutil convert "$RW_DMG" -format UDZO -o "$STAGED_DMG" >/dev/null

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$STAGED_DMG"
fi

if [[ "$NOTARIZE" == "1" ]]; then
    scripts/notarize.sh "$STAGED_DMG"
else
    echo "Local DMG only (not notarized), app signed with: $SIGN_IDENTITY"
fi

scripts/verify_dmg.sh "$STAGED_DMG"

(cd "$STAGE_DIR" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")
if [[ "$RELEASE" == "1" ]]; then
    python3 scripts/generate_update_manifest.py "$APP_DIR" "$STAGED_DMG" \
        --team "$APPLE_TEAM_ID" --output "$STAGE_DIR/EndlessLo-update.json"
fi

mv "$STAGED_DMG" "$DMG_PATH"
mv "$STAGE_DIR/${DMG_NAME}.sha256" "$DMG_PATH.sha256"
if [[ "$RELEASE" == "1" ]]; then
    mv "$STAGE_DIR/EndlessLo-update.json" "$ROOT_DIR/dist/EndlessLo-update.json"
fi

echo "DMG: $DMG_PATH"
