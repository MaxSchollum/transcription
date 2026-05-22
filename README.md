# Transcribe Media to TXT

This project packages the macOS Finder Quick Action for transcribing media files
to plain `.txt` output next to the source file.

The Quick Action accepts common audio and video files, prompts for:

1. Fast MLX or accurate OpenAI Whisper transcription
2. Full run or a two-minute test
3. English or German

## Build The Unsigned Installer

```bash
./build_pkg.sh
```

The output `.pkg` is written to `dist/`. It installs:

- scripts and workflow templates in `/Library/Application Support/Transcribe Media to TXT`
- the Finder Quick Action in the installing user's `~/Library/Services`
- a Python runtime in `/Library/Application Support/Transcribe Media to TXT/runtime`
- native `ffmpeg` and `ffprobe` binaries in the package install directory

## Runtime Bootstrap

The installer needs an internet connection. It bootstraps its own runtime:

- it downloads native `ffmpeg` and `ffprobe` binaries for the Mac architecture
- it downloads and installs Python.org Python 3.13.12 if no supported Python
  3.9 through 3.13 interpreter is already available
- it creates a private Python virtual environment for the Quick Action
- it installs `lightning-whisper-mlx` and `openai-whisper` into that runtime

Installer diagnostics are written to:

```text
/var/log/transcribe-media-to-txt-install.log
```

## Unsigned Distribution

This build is intentionally unsigned. macOS may warn before opening an unsigned
installer downloaded from the internet.
