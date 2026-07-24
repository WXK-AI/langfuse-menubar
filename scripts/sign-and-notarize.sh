#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

: "${APP_SOURCE_PATH:?APP_SOURCE_PATH is required}"
: "${SIGNING_IDENTITY:?SIGNING_IDENTITY is required}"
: "${APPLE_ID:?APPLE_ID is required}"
: "${APPLE_TEAM_ID:?APPLE_TEAM_ID is required}"
: "${APPLE_APP_SPECIFIC_PASSWORD:?APPLE_APP_SPECIFIC_PASSWORD is required}"

VERSION="${VERSION:-0.1.0}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/build/release}"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "VERSION must use numeric semantic versioning, for example 0.1.0." >&2
    exit 2
fi

if [[ ! -d "$APP_SOURCE_PATH" ]]; then
    echo "APP_SOURCE_PATH does not contain an application bundle: $APP_SOURCE_PATH" >&2
    exit 2
fi

for command_name in codesign ditto shasum xcrun; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Required command is unavailable: $command_name" >&2
        exit 127
    fi
done

mkdir -p "$OUTPUT_DIR"
stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/langfuse-menubar-notarize.XXXXXX")"
cleanup() {
    rm -rf "$stage_dir"
}
trap cleanup EXIT

staged_app="$stage_dir/LangfuseMenubar.app"
submission_zip="$stage_dir/LangfuseMenubar-notarization.zip"
ditto "$APP_SOURCE_PATH" "$staged_app"

codesign \
    --force \
    --deep \
    --sign "$SIGNING_IDENTITY" \
    --options runtime \
    --timestamp \
    --entitlements "$ROOT_DIR/LangfuseMenubar/Resources/LangfuseMenubar.entitlements" \
    "$staged_app"
codesign --verify --deep --strict --verbose=2 "$staged_app"

ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$submission_zip"
xcrun notarytool submit "$submission_zip" \
    --apple-id "$APPLE_ID" \
    --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_SPECIFIC_PASSWORD" \
    --wait
xcrun stapler staple "$staged_app"
xcrun stapler validate "$staged_app"

archive_name="LangfuseMenubar-$VERSION-macos.zip"
archive_path="$OUTPUT_DIR/$archive_name"
checksum_path="$archive_path.sha256"

rm -f "$archive_path" "$checksum_path"
ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$archive_path"
(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$archive_name" > "$(basename "$checksum_path")"
)

echo "Created signed and notarized archive: $archive_path"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "archive_path=$archive_path"
        echo "checksum_path=$checksum_path"
        echo "archive_name=$archive_name"
    } >> "$GITHUB_OUTPUT"
fi
