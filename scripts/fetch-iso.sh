#!/bin/bash
# Downloads the latest Alpine Linux "virt" ISO for THIS Mac's architecture and verifies its checksum.
# Alpine is tiny (~60 MB) and has ARM64 and x86_64 builds, so the same flow works on M-series and Intel.
set -euo pipefail

case "$(uname -m)" in
  arm64)  ARCH=aarch64 ;;
  x86_64) ARCH=x86_64 ;;
  *) echo "Unsupported architecture: $(uname -m)"; exit 1 ;;
esac

BASE="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/$ARCH"
DEST="$HOME/Library/Application Support/MacBox/images"
mkdir -p "$DEST"

INDEX="$(curl -fsSL "$BASE/latest-releases.yaml")"
FILE="$(printf '%s\n' "$INDEX" | grep -oE "alpine-virt-[0-9.]+-$ARCH\.iso" | sort -uV | tail -1 || true)"
[ -n "$FILE" ] || { echo "Could not find the Alpine virt ISO name"; exit 1; }

echo "Downloading $FILE ..."
curl -fL --progress-bar -o "$DEST/$FILE" "$BASE/$FILE"
curl -fsSL -o "$DEST/$FILE.sha256" "$BASE/$FILE.sha256"

EXPECTED="$(awk '{print $1}' "$DEST/$FILE.sha256")"
ACTUAL="$(shasum -a 256 "$DEST/$FILE" | awk '{print $1}')"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "Checksum mismatch! Deleting download."
  rm -f "$DEST/$FILE"
  exit 1
fi

echo "Verified. ISO saved to:"
echo "  $DEST/$FILE"
