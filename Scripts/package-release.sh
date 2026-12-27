#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXPECTED_VERSION=""
OUTPUT_DIR="$REPO_ROOT/dist"
ARCH="$(uname -m)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --expected-version)
      EXPECTED_VERSION="${2:?missing value for --expected-version}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?missing value for --output-dir}"
      shift 2
      ;;
    --arch)
      ARCH="${2:?missing value for --arch}"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

cd "$REPO_ROOT"
TARGET_ARCH="$ARCH" bash Scripts/build.sh

APP="$REPO_ROOT/.build/PocketDrop.app"
PLIST="$APP/Contents/Info.plist"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"

if [[ "$BUNDLE_ID" != "app.pocketdrop.mac" ]]; then
  echo "ERROR: Unexpected CFBundleIdentifier: $BUNDLE_ID" >&2
  exit 1
fi
if [[ ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "ERROR: CFBundleShortVersionString is not strict X.Y.Z: $VERSION" >&2
  exit 1
fi
if [[ -n "$EXPECTED_VERSION" && "$VERSION" != "$EXPECTED_VERSION" ]]; then
  echo "ERROR: Info.plist version ($VERSION) does not match expected version ($EXPECTED_VERSION)" >&2
  exit 1
fi

BIN="$APP/Contents/MacOS/PocketDrop"
HELPER="$APP/Contents/Helpers/DBIBridge"
for target in "$BIN" "$HELPER"; do
  if [[ "$(lipo -archs "$target")" != "$ARCH" ]]; then
    echo "ERROR: Architecture mismatch for $target: expected $ARCH, got $(lipo -archs "$target")" >&2
    exit 1
  fi
done

codesign --verify --deep --strict "$APP"

TMP_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/pocketdrop-dmg.XXXXXX")"
trap 'rm -rf "$TMP_STAGE"' EXIT
ditto "$APP" "$TMP_STAGE/PocketDrop.app"
ln -s /Applications "$TMP_STAGE/Applications"

mkdir -p "$OUTPUT_DIR"
DMG_NAME="PocketDrop-${VERSION}-${ARCH}.dmg"
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
rm -f "$DMG_PATH" "$DMG_PATH.sha256"

hdiutil create -volname "PocketDrop ${VERSION} ${ARCH}" \
  -srcfolder "$TMP_STAGE" -ov -format ULMO "$DMG_PATH" >/dev/null
(cd "$OUTPUT_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

echo "==> Packaged $DMG_PATH ($ARCH)"
