#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
source scripts/release_env.sh
configure_signing
if [[ "$NOTARIZE" == "1" ]]; then
    configure_notary
fi

if [[ ! -f vendor/acemusic-mlx/crates/acemusic-mlx/Cargo.toml ]]; then
    echo "Missing acemusic-mlx. Run git submodule update --init --recursive first." >&2
    exit 1
fi

if [[ "${SKIP_CARGO:-0}" != "1" ]]; then
    echo "==> [1/4] Building Rust endlesslo-core (--release)..."
    cargo build --release --locked
fi
CORE_LIB="$ROOT_DIR/target/release/libendlesslo_core.dylib"
[[ -f "$CORE_LIB" ]] || release_fail "Missing $CORE_LIB"

# Use the exact SDK selected by acemusic-mlx and recorded by the core's build.rs.
MLX_LIB_DIR="$(otool -l "$CORE_LIB" | sed -n 's/^ *path \(\/.*\) (offset [0-9]*)$/\1/p' |
    while IFS= read -r dir; do
        if [[ -f "$dir/libmlx.dylib" ]]; then
            echo "$dir"
            break
        fi
    done)"
if [[ -z "$MLX_LIB_DIR" || ! -f "$MLX_LIB_DIR/mlx.metallib" ]]; then
    echo "Set ACEMUSIC_MLX_DIR to an MLX SDK with headers, lib/libmlx.dylib and lib/mlx.metallib." >&2
    exit 1
fi

if [[ "${SKIP_SWIFT:-0}" != "1" ]]; then
    echo "==> [2/4] Building Swift EndlessLo (-c release)..."
    swift build -c release
fi
SWIFT_BIN_DIR="$(swift build -c release --show-bin-path)"
SWIFT_EXEC="$SWIFT_BIN_DIR/EndlessLo"
[[ -x "$SWIFT_EXEC" ]] || release_fail "Missing $SWIFT_EXEC"

mkdir -p "$ROOT_DIR/dist" "$ROOT_DIR/.build"
STAGE_PARENT="$(mktemp -d "$ROOT_DIR/dist/.package.XXXXXX")"
trap 'rm -rf "$STAGE_PARENT"' EXIT

STAGE_APP="$STAGE_PARENT/EndlessLo.app"
CONTENTS_DIR="$STAGE_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> [3/4] Packaging macOS bundle (version $VERSION, build $BUILD_NUMBER)..."
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

cp "$SWIFT_EXEC" "$MACOS_DIR/EndlessLo"
cp "$CORE_LIB" "$MLX_LIB_DIR/libmlx.dylib" "$FRAMEWORKS_DIR/"
# Keep mlx.metallib in Resources so codesign seals it in CodeResources without
# fragile xattr-based generic signatures in Contents/Frameworks, while preserving
# MLX's lookup beside libmlx.dylib via a relative symlink.
cp "$MLX_LIB_DIR/mlx.metallib" "$RESOURCES_DIR/mlx.metallib"
ln -s "../Resources/mlx.metallib" "$FRAMEWORKS_DIR/mlx.metallib"
# Homebrew ships read-only files. Only modify our copies for relocation and signing.
chmod u+w "$FRAMEWORKS_DIR"/*.dylib "$RESOURCES_DIR/mlx.metallib"
cp LICENSE NOTICE "$RESOURCES_DIR/"

# Keep development search paths out of the signed bundle.
install_name_tool -delete_rpath "$ROOT_DIR/target/release" "$MACOS_DIR/EndlessLo"
install_name_tool -delete_rpath "$MLX_LIB_DIR" "$FRAMEWORKS_DIR/libendlesslo_core.dylib"

# Some SDKs use absolute install names, and recent MLX builds also link JACCL.
mlx_install_name="$(otool -D "$MLX_LIB_DIR/libmlx.dylib" | tail -1)"
install_name_tool -id "@rpath/libmlx.dylib" "$FRAMEWORKS_DIR/libmlx.dylib"
install_name_tool -change "$mlx_install_name" "@rpath/libmlx.dylib" "$FRAMEWORKS_DIR/libendlesslo_core.dylib"
jaccl_path="$(otool -L "$MLX_LIB_DIR/libmlx.dylib" | sed -n 's/^[[:space:]]*\(.*\/libjaccl\.dylib\) (.*$/\1/p')"
if [[ -n "$jaccl_path" ]]; then
    cp "$MLX_LIB_DIR/libjaccl.dylib" "$FRAMEWORKS_DIR/"
    chmod u+w "$FRAMEWORKS_DIR/libjaccl.dylib"
    install_name_tool -id "@rpath/libjaccl.dylib" "$FRAMEWORKS_DIR/libjaccl.dylib"
    install_name_tool -change "$jaccl_path" "@loader_path/libjaccl.dylib" "$FRAMEWORKS_DIR/libmlx.dylib"
fi

# A prebuilt MLX SDK can target a newer macOS release than the Swift package.
# Report the actual floor to Launch Services, including native dependencies.
MIN_OS="$(otool -arch arm64 -l "$MACOS_DIR/EndlessLo" "$FRAMEWORKS_DIR"/*.dylib |
    awk '$1 == "minos" { print $2 }' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
if [[ -z "$MIN_OS" ]]; then
    release_fail "Cannot determine the minimum macOS version for this build."
fi

ICON_PARTIAL_PLIST="$STAGE_PARENT/icon-info.plist"
xcrun actool apps/macos/EndlessLo.icon --compile "$RESOURCES_DIR" \
    --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --app-icon EndlessLo --output-partial-info-plist "$ICON_PARTIAL_PLIST" \
    --output-format human-readable-text --warnings --notices

SHORT_VERSION="${VERSION%%-*}"
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>ja</string>
        <string>en</string>
        <string>ko</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>EndlessLo</string>
    <key>CFBundleExecutable</key>
    <string>EndlessLo</string>
    <key>CFBundleIdentifier</key>
    <string>studio.endlesslo.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>EndlessLo</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${SHORT_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>EndlessLoReleaseVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_OS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
/usr/libexec/PlistBuddy -c "Merge $ICON_PARTIAL_PLIST" "$CONTENTS_DIR/Info.plist"

if [[ -n "$(find "$STAGE_APP" \( -name '*.safetensors' -o -name 'tokenizer.json' \) -print -quit)" ]]; then
    release_fail "Model files must remain outside the app bundle."
fi

echo "==> [4/4] Signing EndlessLo.app ($SIGN_IDENTITY)..."
xattr -cr "$STAGE_APP"

SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_ARGS=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
fi

# Sign nested Mach-O libraries bottom-up before signing the enclosing app bundle.
for lib in "$FRAMEWORKS_DIR/libjaccl.dylib" "$FRAMEWORKS_DIR/libmlx.dylib" "$FRAMEWORKS_DIR/libendlesslo_core.dylib"; do
    if [[ -f "$lib" ]]; then
        codesign "${SIGN_ARGS[@]}" "$lib"
    fi
done
codesign "${SIGN_ARGS[@]}" "$STAGE_APP"

verify_signature "$STAGE_APP" app

if [[ "$NOTARIZE" == "1" ]]; then
    scripts/notarize.sh "$STAGE_APP"
fi

scripts/verify_app.sh "$STAGE_APP"

APP_DIR="$ROOT_DIR/dist/EndlessLo.app"
BACKUP_APP="$STAGE_PARENT/EndlessLo.previous.app"
if [[ -e "$APP_DIR" ]]; then
    mv "$APP_DIR" "$BACKUP_APP"
fi
if ! mv "$STAGE_APP" "$APP_DIR"; then
    if [[ -e "$BACKUP_APP" ]]; then mv "$BACKUP_APP" "$APP_DIR"; fi
    exit 1
fi

echo "Done! Built: $APP_DIR (version $VERSION, build $BUILD_NUMBER, macOS $MIN_OS+)"
echo "  Signed with:     $SIGN_IDENTITY"
echo "  Tray mode:       open \"$APP_DIR\""
echo "  Standalone mode: \"$APP_DIR/Contents/MacOS/EndlessLo\" --window"
