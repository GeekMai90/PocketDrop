#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
HOST_ARCH="$(uname -m)"
TARGET_ARCH="${TARGET_ARCH:-$HOST_ARCH}"
app=.build/PocketDrop.app
out="$app/Contents/Helpers"
license="$app/Contents/Resources/Licenses"
mkdir -p "$out" "$license"

fetch_bottle() {
  local pkg="$1"
  local arch="$2"
  local dest="$3"
  mkdir -p "$dest"
  python3 - "$pkg" "$arch" "$dest" <<'PY'
import hashlib, json, os, sys, tarfile, urllib.request

pkg, arch, dest = sys.argv[1], sys.argv[2], sys.argv[3]
api_url = f"https://formulae.brew.sh/api/formula/{pkg}.json"
data = json.loads(urllib.request.urlopen(api_url, timeout=30).read())
files = data["bottle"]["stable"]["files"]
candidates = (
    ["arm64_tahoe", "arm64_sequoia", "arm64_sonoma", "arm64_golden_gate"]
    if arch == "arm64"
    else ["tahoe", "sequoia", "sonoma", "ventura"]
)
chosen = next((files[t] for t in candidates if t in files), None)
if not chosen:
    sys.exit(f"ERROR: No Homebrew bottle for {pkg} ({arch}) in {list(files.keys())}")

token_url = f"https://ghcr.io/token?service=ghcr.io&scope=repository:homebrew/core/{pkg}:pull"
token = json.loads(urllib.request.urlopen(token_url, timeout=30).read())["token"]
req = urllib.request.Request(chosen["url"], headers={"Authorization": f"Bearer {token}"})
blob = urllib.request.urlopen(req, timeout=120).read()
digest = hashlib.sha256(blob).hexdigest()
if digest != chosen["sha256"]:
    sys.exit(f"ERROR: SHA-256 mismatch for {pkg}: expected {chosen['sha256']}, got {digest}")

archive = os.path.join(dest, f"{pkg}-{arch}.tar.gz")
with open(archive, "wb") as f:
    f.write(blob)
with tarfile.open(archive, "r:gz") as tf:
    tf.extractall(dest, filter="tar")
os.remove(archive)
PY
}

if [[ "$TARGET_ARCH" == "$HOST_ARCH" ]]; then
  usb="$(brew --prefix libusb)"
  if brew --prefix libmtp >/dev/null 2>&1 && [[ -f "$(brew --prefix libmtp)/include/libmtp.h" ]]; then
    mtp="$(brew --prefix libmtp)"
  else
    mtp=.build/mtpdeps/libmtp/1.1.23
    if [[ ! -f "$mtp/include/libmtp.h" ]]; then
      mkdir -p .build/mtpdeps
      export HOMEBREW_NO_AUTO_UPDATE=1
      brew fetch --force-bottle libmtp
      archive="$(brew --cache --force-bottle libmtp)"
      if [[ "$TARGET_ARCH" == "arm64" ]]; then
        echo "6bd6b1027d7491cce853f34578cfecad1645e95c5002619c51f28e261122b7ba  $archive" | shasum -a 256 -c -
      fi
      tar xzf "$archive" -C .build/mtpdeps
    fi
  fi
else
  deps=".build/mtpdeps-${TARGET_ARCH}"
  usb="$(find "$deps/libusb" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | head -n 1 || true)"
  if [[ -z "$usb" || ! -f "$usb/lib/libusb-1.0.0.dylib" ]]; then
    fetch_bottle libusb "$TARGET_ARCH" "$deps"
    usb="$(find "$deps/libusb" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  fi
  mtp="$(find "$deps/libmtp" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | head -n 1 || true)"
  if [[ -z "$mtp" || ! -f "$mtp/include/libmtp.h" ]]; then
    fetch_bottle libmtp "$TARGET_ARCH" "$deps"
    mtp="$(find "$deps/libmtp" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  fi
fi

cp -f "$mtp/lib/libmtp.9.dylib" "$usb/lib/libusb-1.0.0.dylib" "$out/"
cp -f "$mtp/COPYING" "$license/libmtp.txt"
cp -f "$usb/COPYING" "$license/libusb.txt"
cp -f Switch/NOTICE.txt "$license/"
chmod u+w "$out/"*.dylib
install_name_tool -id @loader_path/libusb-1.0.0.dylib "$out/libusb-1.0.0.dylib"
install_name_tool -id @loader_path/libmtp.9.dylib "$out/libmtp.9.dylib"
while IFS= read -r dep; do
  if [[ "$dep" == *libusb-1.0*.dylib ]]; then
    install_name_tool -change "$dep" @loader_path/libusb-1.0.0.dylib "$out/libmtp.9.dylib"
  fi
done < <(otool -L "$out/libmtp.9.dylib" | awk 'NR>1 {print $1}')
clang -arch "$TARGET_ARCH" -O2 -Wall -Werror Switch/DBIBridge.c \
  -I"$mtp/include" -I"$usb/include/libusb-1.0" \
  "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" -o "$out/DBIBridge"
if otool -L "$out/DBIBridge" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" | grep -E '/opt/homebrew|/usr/local|@@HOMEBREW_PREFIX@@' >/dev/null; then
  echo "ERROR: Helper binaries still reference Homebrew paths" >&2
  otool -L "$out/DBIBridge" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" >&2
  exit 1
fi
for f in "$out/DBIBridge" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib"; do
  if [[ "$(lipo -archs "$f")" != "$TARGET_ARCH" ]]; then
    echo "ERROR: Helper arch mismatch for $f: expected $TARGET_ARCH, got $(lipo -archs "$f")" >&2
    exit 1
  fi
done
SIGN_IDENTITY="${SIGN_IDENTITY:-F0567A5781CBC16064B94B0F714B2E495BF90D8A}"
for f in "$out/"*.dylib "$out/DBIBridge"; do codesign --force --sign "$SIGN_IDENTITY" "$f"; done
