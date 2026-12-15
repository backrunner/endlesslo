#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
source scripts/release_env.sh

[[ "${GITHUB_ACTIONS:-}" == "true" && "$RELEASE" == "1" ]] || release_fail "Installation smoke tests require a disposable release runner."

# Preserve the exact public release bundle and artifacts. The older fixture is
# private to this job and contains the updater from the same source revision.
SMOKE_DIR="$(mktemp -d "$ROOT_DIR/dist/.update-install.XXXXXX")"
mv dist/EndlessLo.app "$SMOKE_DIR/Release.app"
restore_release_app() {
    if [[ -d "$SMOKE_DIR/Release.app" ]]; then
        rm -rf dist/EndlessLo.app
        mv "$SMOKE_DIR/Release.app" dist/EndlessLo.app
    fi
    rm -rf "$SMOKE_DIR"
}
trap restore_release_app EXIT

VERSION=0.0.0-beta.1 BUILD_NUMBER=1 SKIP_CARGO=1 SKIP_SWIFT=1 scripts/build_app.sh
mv dist/EndlessLo.app "$SMOKE_DIR/Fixture.app"
mv "$SMOKE_DIR/Release.app" dist/EndlessLo.app

ENDLESSLO_UPDATE_INSTALL_FIXTURE="$SMOKE_DIR/Fixture.app" \
ENDLESSLO_UPDATE_INSTALL_DMG="$ROOT_DIR/dist/EndlessLo-${VERSION}-arm64.dmg" \
ENDLESSLO_UPDATE_INSTALL_MANIFEST="$ROOT_DIR/dist/EndlessLo-update.json" \
    swift test --filter testNotarizedUpdateInstallation
