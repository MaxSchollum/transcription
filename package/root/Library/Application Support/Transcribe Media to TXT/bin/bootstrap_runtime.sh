#!/bin/bash

set -u

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

APP_ROOT="/Library/Application Support/Transcribe Media to TXT"
RUNTIME_DIR="$APP_ROOT/runtime"
LOG_FILE="/var/log/transcribe-media-to-txt-install.log"
PYTHON_VERSION="3.13.12"
PYTHON_PKG_URL="https://www.python.org/ftp/python/$PYTHON_VERSION/python-$PYTHON_VERSION-macos11.pkg"
FFMPEG_RELEASE="b6.1.1"
FFMPEG_RELEASE_URL="https://github.com/eugeneware/ffmpeg-static/releases/download/$FFMPEG_RELEASE"

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG_FILE"
}

python_is_supported() {
  "$1" - <<'PY' >/dev/null 2>&1
import sys
raise SystemExit(not ((3, 9) <= sys.version_info[:2] < (3, 14)))
PY
}

find_python() {
  local candidate
  for candidate in \
    /Library/Frameworks/Python.framework/Versions/3.13/bin/python3.13 \
    /opt/homebrew/opt/python@3.9/bin/python3.9 \
    /usr/local/opt/python@3.9/bin/python3.9 \
    /opt/homebrew/bin/python3 \
    /usr/local/bin/python3 \
    /usr/bin/python3
  do
    if [ -x "$candidate" ] && python_is_supported "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

download_file() {
  local url="$1"
  local output="$2"

  log "Downloading $url."
  /usr/bin/curl --fail --location --silent --show-error "$url" --output "$output" >>"$LOG_FILE" 2>&1
}

install_python() {
  local pkg_path="$1"

  download_file "$PYTHON_PKG_URL" "$pkg_path" || return 1
  log "Installing Python $PYTHON_VERSION."
  /usr/sbin/installer -pkg "$pkg_path" -target / >>"$LOG_FILE" 2>&1
}

install_ffmpeg_tools() {
  local ffmpeg_arch="$1"
  local tool
  local output

  for tool in ffmpeg ffprobe; do
    output="$APP_ROOT/bin/$tool"
    if [ -x "$output" ]; then
      continue
    fi

    download_file "$FFMPEG_RELEASE_URL/$tool-darwin-$ffmpeg_arch" "$output" || return 1
    chmod 755 "$output"
  done
}

case "$(uname -m)" in
  arm64)
    FFMPEG_ARCH="arm64"
    ;;
  x86_64)
    FFMPEG_ARCH="x64"
    ;;
  *)
    log "Unsupported Mac architecture: $(uname -m)."
    exit 1
    ;;
esac

if ! install_ffmpeg_tools "$FFMPEG_ARCH"; then
  log "Could not install ffmpeg tools."
  exit 1
fi

PYTHON_BIN="$(find_python || true)"
if [ -z "$PYTHON_BIN" ]; then
  python_pkg="${TMPDIR:-/tmp}/transcribe-media-python-$PYTHON_VERSION.pkg"
  if ! install_python "$python_pkg"; then
    log "Could not install Python $PYTHON_VERSION."
    rm -f "$python_pkg"
    exit 1
  fi
  rm -f "$python_pkg"
  PYTHON_BIN="$(find_python || true)"
fi

if [ -z "$PYTHON_BIN" ]; then
  log "No supported Python 3.9-3.13 interpreter is available after bootstrap."
  exit 1
fi

log "Creating Python runtime with $PYTHON_BIN."
rm -rf "$RUNTIME_DIR"
if ! "$PYTHON_BIN" -m venv "$RUNTIME_DIR" >>"$LOG_FILE" 2>&1; then
  log "Could not create Python runtime."
  exit 1
fi

if ! "$RUNTIME_DIR/bin/python" -m pip install --upgrade pip >>"$LOG_FILE" 2>&1; then
  log "Could not upgrade pip."
  exit 1
fi

if [ -f /etc/ssl/cert.pem ]; then
  export PIP_CERT=/etc/ssl/cert.pem
fi

"$RUNTIME_DIR/bin/python" -m pip install \
  lightning-whisper-mlx openai-whisper >>"$LOG_FILE" 2>&1 || {
  log "Could not install Whisper Python dependencies."
  exit 1
}

log "Whisper Python runtime is ready."
