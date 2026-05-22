#!/bin/bash

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$PROJECT_DIR/package/root"
SCRIPTS_DIR="$PROJECT_DIR/package/scripts"
DIST_DIR="$PROJECT_DIR/dist"
VERSION="${1:-0.1.0}"
PKG_PATH="$DIST_DIR/Transcribe-Media-to-TXT-$VERSION-unsigned.pkg"

mkdir -p "$DIST_DIR"
find "$ROOT_DIR" -type d -name __pycache__ -prune -exec rm -rf {} +
xattr -cr "$ROOT_DIR" 2>/dev/null || true
chmod +x \
  "$ROOT_DIR/Library/Application Support/Transcribe Media to TXT/bin/"*.sh \
  "$ROOT_DIR/Library/Application Support/Transcribe Media to TXT/bin/transcribe_with_mlx.py" \
  "$SCRIPTS_DIR/postinstall"

COPYFILE_DISABLE=1 pkgbuild \
  --root "$ROOT_DIR" \
  --scripts "$SCRIPTS_DIR" \
  --identifier com.maxschollum.transcribe-media-to-txt \
  --version "$VERSION" \
  --install-location / \
  "$PKG_PATH"

printf '%s\n' "$PKG_PATH"
