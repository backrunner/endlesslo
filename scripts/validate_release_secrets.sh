#!/usr/bin/env bash
# Validate GitHub release secrets without printing or writing their values.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
source scripts/release_env.sh

for name in APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_SIGNING_IDENTITY APPLE_TEAM_ID; do
    if [[ -z "${!name:-}" ]]; then
        release_fail "Missing GitHub secret: $name"
    fi
done

if [[ "$APPLE_SIGNING_IDENTITY" != "Developer ID Application: "*" (${APPLE_TEAM_ID})" ]]; then
    release_fail "APPLE_SIGNING_IDENTITY must be a Developer ID Application identity for APPLE_TEAM_ID."
fi

api_key_count=0
for name in APPLE_API_KEY_ID APPLE_API_ISSUER APPLE_API_KEY_BASE64; do
    [[ -z "${!name:-}" ]] || ((api_key_count += 1))
done

password_count=0
for name in APPLE_ID APPLE_PASSWORD; do
    [[ -z "${!name:-}" ]] || ((password_count += 1))
done

if (( api_key_count == 3 )); then
    echo "Release signing secrets and App Store Connect API key notarization credentials are configured."
elif (( password_count == 2 )); then
    echo "Release signing secrets and Apple ID notarization credentials are configured."
else
    (( api_key_count == 0 )) || echo "::error::APPLE_API_KEY_ID, APPLE_API_ISSUER, and APPLE_API_KEY_BASE64 must be configured together." >&2
    (( password_count == 0 )) || echo "::error::APPLE_ID and APPLE_PASSWORD must be configured together." >&2
    release_fail "Configure either App Store Connect API key credentials or Apple ID credentials for notarization."
fi
