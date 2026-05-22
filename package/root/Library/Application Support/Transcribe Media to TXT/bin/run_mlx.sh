#!/bin/bash

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RUNTIME_PYTHON="/Library/Application Support/Transcribe Media to TXT/runtime/bin/python"

if [ ! -x "$RUNTIME_PYTHON" ]; then
  exit 127
fi

exec "$RUNTIME_PYTHON" "$SCRIPT_DIR/transcribe_with_mlx.py" "$@"
