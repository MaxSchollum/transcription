#!/usr/bin/env python3

import argparse
from pathlib import Path

from lightning_whisper_mlx import LightningWhisperMLX


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("audio")
    parser.add_argument("--model", default="small")
    parser.add_argument("--output_dir", required=True)
    parser.add_argument("--output_path")
    parser.add_argument("--language", default="auto")
    parser.add_argument("--batch_size", type=int, default=12)
    parser.add_argument("--quant", default=None)
    args = parser.parse_args()

    # The package downloads MLX model weights relative to the current working
    # directory, so keep them in a stable per-user Application Support folder.
    model_root = (
        Path.home()
        / "Library"
        / "Application Support"
        / "Transcribe Media to TXT"
        / "mlx_models"
    )
    model_root.mkdir(parents=True, exist_ok=True)

    cwd = Path.cwd()
    try:
        import os

        os.chdir(model_root)
        whisper = LightningWhisperMLX(
            model=args.model,
            batch_size=args.batch_size,
            quant=args.quant,
        )
        result = whisper.transcribe(
            audio_path=args.audio,
            language=None if args.language == "auto" else args.language,
        )
    finally:
        os.chdir(cwd)

    if args.output_path:
      output_path = Path(args.output_path)
      output_path.parent.mkdir(parents=True, exist_ok=True)
    else:
      output_dir = Path(args.output_dir)
      output_dir.mkdir(parents=True, exist_ok=True)
      output_path = output_dir / f"{Path(args.audio).stem}.txt"
    output_path.write_text(result["text"].strip() + "\n", encoding="utf-8")
    print(output_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
