#!/usr/bin/env bash
# Shared by the packaging, notarization, and verification scripts (run from repo root).

release_fail() {
    echo "Error: $*" >&2
    exit 1
}

read_cargo_version() {
    python3 - <<'PY'
import pathlib, re, sys
text = pathlib.Path("Cargo.toml").read_text(encoding="utf-8")
match = re.search(r'(?ms)^\[workspace\.package\]\s*.*?^version\s*=\s*"([^"]+)"', text)
if not match:
    sys.exit("Unable to read [workspace.package].version from Cargo.toml")
print(match.group(1))
PY
}

VERSION="${VERSION:-$(read_cargo_version)}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
RELEASE="${RELEASE:-0}"
NOTARIZE="${NOTARIZE:-${NOTARY_PROFILE:+1}}"
NOTARIZE="${NOTARIZE:-$RELEASE}"
export VERSION BUILD_NUMBER RELEASE NOTARIZE

[[ "$RELEASE" == "0" || "$RELEASE" == "1" ]] || release_fail "RELEASE must be 0 or 1."
[[ "$NOTARIZE" == "0" || "$NOTARIZE" == "1" ]] || release_fail "NOTARIZE must be 0 or 1."
[[ "$RELEASE" != "1" || "$NOTARIZE" == "1" ]] || release_fail "Release builds require notarization."

python3 - <<'PY'
import os, re, sys
version = os.environ["VERSION"]
if not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?", version):
    sys.exit("VERSION must use X.Y.Z or X.Y.Z-beta.N, e.g. 0.1.0 or 0.1.0-beta.1.")
if not re.fullmatch(r"[1-9][0-9]*(\.[0-9]+){0,2}", os.environ["BUILD_NUMBER"]):
    sys.exit("BUILD_NUMBER must contain one to three numeric components, starting with a positive integer.")
PY

if [[ "$RELEASE" == "1" || "$NOTARIZE" == "1" ]]; then
    [[ -n "${APPLE_TEAM_ID:-}" ]] || release_fail "APPLE_TEAM_ID is required for release/notarized builds."
fi

configure_signing() {
    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    SIGN_IDENTITY="${SIGN_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}"
    if [[ -z "$SIGN_IDENTITY" ]]; then
        if [[ "$RELEASE" == "1" || "$NOTARIZE" == "1" ]]; then
            SIGN_IDENTITY="$(printf '%s\n' "$identities" | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)"
            SIGN_IDENTITY="${SIGN_IDENTITY:--}"
        else
            SIGN_IDENTITY="-"
        fi
    fi
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        [[ "$RELEASE" != "1" && "$NOTARIZE" != "1" ]] || release_fail "A Developer ID Application certificate is required; ad-hoc signing is not allowed."
    else
        [[ "$SIGN_IDENTITY" == "Developer ID Application: "* ]] || release_fail "SIGN_IDENTITY must be a Developer ID Application certificate name."
        [[ "$identities" == *"\"$SIGN_IDENTITY\""* ]] || release_fail "The requested signing identity is not available in the keychain."
        if [[ -n "${APPLE_TEAM_ID:-}" ]]; then
            [[ "$SIGN_IDENTITY" == *" (${APPLE_TEAM_ID})" ]] || release_fail "Signing identity does not match APPLE_TEAM_ID."
        fi
    fi
    export SIGN_IDENTITY
}

configure_notary() {
    NOTARY_ARGS=()
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
        if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then
            NOTARY_ARGS+=(--keychain "$NOTARY_KEYCHAIN")
        fi
    elif [[ -n "${APPLE_API_KEY_PATH:-}" && -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
        NOTARY_ARGS=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY" --issuer "$APPLE_API_ISSUER")
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
        NOTARY_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID")
    else
        release_fail "Configure App Store Connect API key (APPLE_API_KEY_PATH/APPLE_API_KEY/APPLE_API_ISSUER), Apple ID (APPLE_ID/APPLE_PASSWORD/APPLE_TEAM_ID), or local NOTARY_PROFILE."
    fi
}

verify_signature() {
    local target="$1" kind="$2" details
    codesign --verify --deep --strict --verbose=2 "$target"
    details="$(codesign --display --verbose=4 "$target" 2>&1)"
    if [[ "$RELEASE" == "1" || "$NOTARIZE" == "1" || -n "${APPLE_TEAM_ID:-}" ]]; then
        [[ "$details" == *$'\nAuthority=Developer ID Application: '* ]] || release_fail "Missing Developer ID signature: $target"
        [[ "$details" == *$'\nTeamIdentifier='"${APPLE_TEAM_ID}"$'\n'* ]] || release_fail "Signature TeamIdentifier does not match APPLE_TEAM_ID: $target"
        [[ "$details" == *$'\nTimestamp='* ]] || release_fail "Missing secure signing timestamp: $target"
        if [[ "$kind" == "app" ]]; then
            [[ "$details" == *"(runtime)"* ]] || release_fail "Hardened Runtime is not enabled: $target"
        fi
    fi
}
