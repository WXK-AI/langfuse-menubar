#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/build/release}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT_DIR/build/DerivedData}"
RUN_TESTS="${RUN_TESTS:-1}"
BUNDLE_IDENTIFIER="${BUNDLE_IDENTIFIER:-com.local.LangfuseMenubar}"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "VERSION must use numeric semantic versioning, for example 1.0.0." >&2
    exit 2
fi

if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "BUILD_NUMBER must be a positive integer." >&2
    exit 2
fi

for command_name in xcodegen xcodebuild codesign ditto shasum; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Required command is unavailable: $command_name" >&2
        exit 127
    fi
done

mkdir -p "$OUTPUT_DIR" "$DERIVED_DATA_PATH"

cd "$ROOT_DIR"
xcodegen generate

common_overrides=(
    "MARKETING_VERSION=$VERSION"
    "CURRENT_PROJECT_VERSION=$BUILD_NUMBER"
    "PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_IDENTIFIER"
    "CODE_SIGNING_ALLOWED=NO"
)

if [[ "$RUN_TESTS" == "1" ]]; then
    xcodebuild \
        -scheme LangfuseMenubar \
        -destination "platform=macOS" \
        -derivedDataPath "$DERIVED_DATA_PATH" \
        "${common_overrides[@]}" \
        test
fi

xcodebuild \
    -scheme LangfuseMenubar \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    "ONLY_ACTIVE_ARCH=NO" \
    "ARCHS=arm64 x86_64" \
    "${common_overrides[@]}" \
    build

source_app="$DERIVED_DATA_PATH/Build/Products/Release/LangfuseMenubar.app"
if [[ ! -d "$source_app" ]]; then
    echo "Release application was not produced at $source_app" >&2
    exit 1
fi

stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/langfuse-menubar-package.XXXXXX")"
cleanup() {
    rm -rf "$stage_dir"
}
trap cleanup EXIT

staged_app="$stage_dir/LangfuseMenubar.app"
ditto "$source_app" "$staged_app"

# Ad-hoc signing makes the downloadable CI artifact runnable for local testing.
# Launch at login still requires a stable Developer ID–signed application.
codesign \
    --force \
    --deep \
    --sign - \
    --options runtime \
    --entitlements "$ROOT_DIR/LangfuseMenubar/Resources/LangfuseMenubar.entitlements" \
    "$staged_app"
codesign --verify --deep --strict --verbose=2 "$staged_app"

archive_name="LangfuseMenubar-$VERSION-adhoc.zip"
archive_path="$OUTPUT_DIR/$archive_name"
checksum_path="$archive_path.sha256"

rm -f "$archive_path" "$checksum_path"
ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$archive_path"
(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$archive_name" > "$(basename "$checksum_path")"
)

echo "Created $archive_path"
echo "Created $checksum_path"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "archive_path=$archive_path"
        echo "checksum_path=$checksum_path"
        echo "archive_name=$archive_name"
    } >> "$GITHUB_OUTPUT"
fi
