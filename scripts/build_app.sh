#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"

if [[ ! -f vendor/acemusic-mlx/crates/acemusic-mlx/Cargo.toml ]]; then
    echo "Missing acemusic-mlx. Run git submodule update --init --recursive first." >&2
    exit 1
fi

echo "==> [1/4] Building Rust endlesslo-core (--release)..."
cargo build --release --locked
CORE_LIB="$ROOT_DIR/target/release/libendlesslo_core.dylib"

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

echo "==> [2/4] Building Swift EndlessLo (-c release)..."
swift build -c release
SWIFT_BIN_DIR="$(swift build -c release --show-bin-path)"
SWIFT_EXEC="$SWIFT_BIN_DIR/EndlessLo"

APP_DIR="$ROOT_DIR/dist/EndlessLo.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> [3/4] Packaging macOS bundle at $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

cp "$SWIFT_EXEC" "$MACOS_DIR/EndlessLo"
cp "$CORE_LIB" "$MLX_LIB_DIR/libmlx.dylib" "$MLX_LIB_DIR/mlx.metallib" "$FRAMEWORKS_DIR/"
# Homebrew ships read-only files. Only modify our copies for relocation and signing.
chmod u+w "$FRAMEWORKS_DIR"/*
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
    echo "Cannot determine the minimum macOS version for this build." >&2
    exit 1
fi

xcrun actool apps/macos/EndlessLo.icon --compile "$RESOURCES_DIR" \
    --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --app-icon EndlessLo --output-partial-info-plist "$ROOT_DIR/.build/icon-info.plist" \
    --output-format human-readable-text --warnings --notices

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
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
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
/usr/libexec/PlistBuddy -c "Merge .build/icon-info.plist" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_OS" "$CONTENTS_DIR/Info.plist"

echo "==> [4/4] Ad-hoc codesigning EndlessLo.app..."
if [[ -n "$(find "$APP_DIR" \( -name '*.safetensors' -o -name 'tokenizer.json' \) -print -quit)" ]]; then
    echo "Model files must remain outside the app bundle." >&2
    exit 1
fi
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Done! Built: $APP_DIR (macOS $MIN_OS or later)"
echo "  Tray mode:       open \"$APP_DIR\""
echo "  Standalone mode: \"$MACOS_DIR/EndlessLo\" --window"
