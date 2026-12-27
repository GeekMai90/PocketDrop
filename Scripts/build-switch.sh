#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/PocketDrop.app
out="$app/Contents/Helpers"
license="$app/Contents/Resources/Licenses"
mkdir -p "$out" "$license" .build/mtpdeps
usb="$(brew --prefix libusb)"
if brew --prefix libmtp >/dev/null 2>&1 && [[ -f "$(brew --prefix libmtp)/include/libmtp.h" ]]; then
  mtp="$(brew --prefix libmtp)"
else
  mtp=.build/mtpdeps/libmtp/1.1.23
  if [[ ! -f "$mtp/include/libmtp.h" ]]; then
    export HOMEBREW_NO_AUTO_UPDATE=1
    brew fetch --force-bottle libmtp
    archive="$(brew --cache --force-bottle libmtp)"
    if [[ "$(uname -m)" == "arm64" ]]; then
      echo "6bd6b1027d7491cce853f34578cfecad1645e95c5002619c51f28e261122b7ba  $archive" | shasum -a 256 -c -
    fi
    tar xzf "$archive" -C .build/mtpdeps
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
clang -O2 -Wall -Werror Switch/DBIBridge.c -I"$mtp/include" -I"$usb/include/libusb-1.0" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" -o "$out/DBIBridge"
if otool -L "$out/DBIBridge" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" | grep -E '/opt/homebrew|/usr/local|@@HOMEBREW_PREFIX@@' >/dev/null; then
  echo "ERROR: Helper binaries still reference Homebrew paths" >&2
  otool -L "$out/DBIBridge" "$out/libmtp.9.dylib" "$out/libusb-1.0.0.dylib" >&2
  exit 1
fi
SIGN_IDENTITY="${SIGN_IDENTITY:-F0567A5781CBC16064B94B0F714B2E495BF90D8A}"
for f in "$out/"*.dylib "$out/DBIBridge"; do codesign --force --sign "$SIGN_IDENTITY" "$f"; done
