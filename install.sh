#!/bin/bash
# Installs the latest MacBox release from GitHub into /Applications.
#   curl -fsSL https://raw.githubusercontent.com/OWNER/MacBox/main/install.sh | bash
set -euo pipefail

REPO="${MACBOX_REPO:-OWNER/MacBox}"
if [ "$REPO" = "OWNER/MacBox" ]; then
  echo "Set MACBOX_REPO=<github-user>/MacBox or edit REPO in this script."; exit 1
fi
[ "$(uname -s)" = "Darwin" ] || { echo "MacBox only runs on macOS."; exit 1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BASE="https://github.com/$REPO/releases/latest/download"

echo "Downloading MacBox from $REPO ..."
curl -fL --progress-bar -o "$TMP/MacBox.zip" "$BASE/MacBox.zip"
curl -fsSL -o "$TMP/MacBox.zip.sha256" "$BASE/MacBox.zip.sha256"
( cd "$TMP" && shasum -a 256 -c MacBox.zip.sha256 )

ditto -x -k "$TMP/MacBox.zip" "$TMP"
rm -rf /Applications/MacBox.app
mv "$TMP/MacBox.app" /Applications/MacBox.app

# The app is ad-hoc signed (not notarized), so clear the download quarantine flag.
xattr -dr com.apple.quarantine /Applications/MacBox.app || true

echo "Installed to /Applications/MacBox.app"

echo
echo "Done. Opening MacBox. It will download its ready-made Linux desktop the first time (about 1 GB)."
open /Applications/MacBox.app
