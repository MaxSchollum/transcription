#!/bin/bash

set -u

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RUNTIME_DIR="/Library/Application Support/Transcribe Media to TXT/runtime"
PATH="$SCRIPT_DIR:$PATH"

LOG_FILE="$HOME/Library/Logs/whisper-transcribe-mov.log"
mkdir -p "$(dirname "$LOG_FILE")"

CAFFEINATE_PID=""

cleanup() {
  if [ -n "$CAFFEINATE_PID" ]; then
    kill "$CAFFEINATE_PID" >/dev/null 2>&1 || true
  fi
}

trap cleanup EXIT INT TERM

notify() {
  local message="$1"
  /usr/bin/osascript - "$message" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display notification (item 1 of argv) with title "Whisper Transcription"
end run
APPLESCRIPT
}

alert() {
  local message="$1"
  /usr/bin/osascript - "$message" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display alert "Whisper Transcription" message (item 1 of argv)
end run
APPLESCRIPT
}

declare -a inputs=()

if [ "$#" -gt 0 ]; then
  for item in "$@"; do
    inputs+=("$item")
  done
else
  while IFS= read -r line; do
    [ -n "$line" ] && inputs+=("$line")
  done
fi

if [ "${#inputs[@]}" -eq 0 ]; then
  alert "No input files were provided."
  exit 1
fi

WHISPER_BIN="${WHISPER_BIN:-}"
if [ -z "$WHISPER_BIN" ]; then
  if [ -x "$RUNTIME_DIR/bin/whisper" ]; then
    WHISPER_BIN="$RUNTIME_DIR/bin/whisper"
  else
  WHISPER_BIN="$(command -v whisper || true)"
  fi
fi

MLX_WHISPER_BIN="${MLX_WHISPER_BIN:-$SCRIPT_DIR/run_mlx.sh}"
MLX_AVAILABLE=0
[ -x "$MLX_WHISPER_BIN" ] && MLX_AVAILABLE=1

if [ -z "$WHISPER_BIN" ] || [ ! -x "$WHISPER_BIN" ]; then
  alert "The 'whisper' command was not found. Install it or update WHISPER_BIN in $0."
  exit 1
fi

if command -v caffeinate >/dev/null 2>&1; then
  caffeinate -dimsu -w $$ &
  CAFFEINATE_PID="$!"
fi

MODEL="${WHISPER_MODEL:-small}"
DEVICE="${WHISPER_DEVICE:-cpu}"
LANGUAGE="${WHISPER_LANGUAGE:-}"
BEAM_SIZE="${WHISPER_BEAM_SIZE:-1}"
THREADS="${WHISPER_THREADS:-5}"
MLX_BATCH_SIZE="${MLX_BATCH_SIZE:-12}"
MLX_QUANT="${MLX_QUANT:-}"

# --- Get duration of first file for time estimates ---
first_file="${inputs[0]}"
duration_secs=0
if command -v ffprobe >/dev/null 2>&1 && [ -f "$first_file" ]; then
  duration_secs=$(ffprobe -v error -show_entries format=duration \
    -of default=noprint_wrappers=1:nokey=1 "$first_file" 2>/dev/null \
    | awk '{printf "%d", $1+0.5}')
fi
duration_secs="${duration_secs:-0}"
duration_min=$(( duration_secs / 60 ))
[ "$duration_min" -lt 1 ] && duration_min=1
mlx_min=$(( duration_min / 6 + 1 ))
whisper_min=$(( duration_min * 2 ))
[ "$whisper_min" -lt 1 ] && whisper_min=1

file_label="$(basename "$first_file")"
[ "${#inputs[@]}" -gt 1 ] && file_label="${#inputs[@]} files (estimates based on first)"

# --- Dialog 1: choose backend ---
chosen_backend=$(osascript - "$file_label" "$duration_min" "$mlx_min" "$whisper_min" "$MLX_AVAILABLE" <<'APPLESCRIPT' 2>/dev/null
on run argv
  set fname  to item 1 of argv
  set dur    to item 2 of argv
  set mlx_t  to item 3 of argv
  set wsp_t  to item 4 of argv
  set mlx_ok to (item 5 of argv) as integer
  set msg to fname & return & "Duration: ~" & dur & " min" & return & return
  if mlx_ok is 1 then
    set msg to msg & "Fast (MLX)  ~" & mlx_t & " min  ⚠ may hallucinate on silence" & return
  end if
  set msg to msg & "Accurate    ~" & wsp_t & " min"
  if mlx_ok is 1 then
    set btns to {"Cancel", "Accurate", "Fast (MLX)"}
  else
    set btns to {"Cancel", "Accurate"}
  end if
  return button returned of (display dialog msg buttons btns default button "Accurate" with title "Whisper Transcription")
end run
APPLESCRIPT
)

if [ -z "$chosen_backend" ] || [ "$chosen_backend" = "Cancel" ]; then
  exit 0
fi

# --- Dialog 2: full run or test first ---
chosen_scope=$(osascript <<'APPLESCRIPT' 2>/dev/null
set dlg to display dialog "Run full transcription or test the first 2 minutes first?" buttons {"Cancel", "Test 2 min", "Full Run"} default button "Full Run" with title "Whisper Transcription"
return button returned of dlg
APPLESCRIPT
)

if [ -z "$chosen_scope" ] || [ "$chosen_scope" = "Cancel" ]; then
  exit 0
fi

TEST_MODE=0
[ "$chosen_scope" = "Test 2 min" ] && TEST_MODE=1

# --- Dialog 3: choose transcription language ---
if [ -z "$LANGUAGE" ]; then
  chosen_language=$(osascript <<'APPLESCRIPT' 2>/dev/null
set dlg to display dialog "Is this German or English?" buttons {"Cancel", "German", "English"} default button "English" with title "Whisper Transcription"
return button returned of dlg
APPLESCRIPT
  )

  case "$chosen_language" in
    English)
      LANGUAGE="en"
      ;;
    German)
      LANGUAGE="de"
      ;;
    *)
      exit 0
      ;;
  esac
fi

USE_MLX=0
ACTIVE_BACKEND="openai-whisper"
if [ "$chosen_backend" = "Fast (MLX)" ] && [ "$MLX_AVAILABLE" -eq 1 ]; then
  USE_MLX=1
  ACTIVE_BACKEND="lightning-whisper-mlx"
fi

success_count=0
skip_count=0
fail_count=0

{
  echo "=== $(date '+%Y-%m-%d %H:%M:%S') ==="
  echo "Using whisper binary: $WHISPER_BIN"
  echo "Using backend: $ACTIVE_BACKEND"
  echo "Using model: $MODEL"
  echo "Using device: $DEVICE"
  echo "Using language: $LANGUAGE"
  echo "Using beam size: $BEAM_SIZE"
  echo "Using threads: $THREADS"
  if [ "$ACTIVE_BACKEND" = "lightning-whisper-mlx" ]; then
    echo "Using MLX wrapper: $MLX_WHISPER_BIN"
    echo "Using MLX batch size: $MLX_BATCH_SIZE"
    echo "Using MLX quant: ${MLX_QUANT:-none}"
  fi
} >>"$LOG_FILE"

for input_path in "${inputs[@]}"; do
  if [ ! -f "$input_path" ]; then
    echo "Missing file: $input_path" >>"$LOG_FILE"
    fail_count=$((fail_count + 1))
    continue
  fi

  extension="${input_path##*.}"
  extension="$(printf '%s' "$extension" | tr '[:upper:]' '[:lower:]')"

  transcribe_input="$input_path"
  temp_audio=""
  needs_audio_extract=0

  case "$extension" in
    mov|mp4|m4v|mpg|mpeg|webm|mkv)
      needs_audio_extract=1
      ;;
    mp3|m4a|wav|aiff|aac|flac)
      ;;
    *)
      echo "Skipping unsupported file: $input_path" >>"$LOG_FILE"
      skip_count=$((skip_count + 1))
      continue
      ;;
  esac

  existing_whisper_pid="$(pgrep -f "whisper .*${input_path//\//\\/}" | head -n 1 || true)"
  if [ -n "$existing_whisper_pid" ]; then
    echo "Already transcribing in another process (PID $existing_whisper_pid): $input_path" >>"$LOG_FILE"
    skip_count=$((skip_count + 1))
    continue
  fi

  output_dir="$(dirname "$input_path")"
  output_base="$(basename "$input_path")"
  output_stem="${output_base%.*}"
  output_txt="$output_dir/$output_stem.txt"
  lock_hash="$(printf '%s' "$input_path" | shasum -a 256 | awk '{print $1}')"
  lock_dir="${TMPDIR:-/tmp}whisper-transcribe-${lock_hash}.lock"
  if [ "$needs_audio_extract" -eq 1 ]; then
    temp_audio="${TMPDIR:-/tmp}${output_stem}-${lock_hash}.mp3"
  fi

  if ! mkdir "$lock_dir" 2>/dev/null; then
    if [ -f "$lock_dir/pid" ]; then
      lock_pid="$(cat "$lock_dir/pid" 2>/dev/null || true)"
      if [ -n "$lock_pid" ] && ! kill -0 "$lock_pid" 2>/dev/null; then
        rm -rf "$lock_dir"
        mkdir "$lock_dir" 2>/dev/null || true
      fi
    fi
  fi

  if [ ! -d "$lock_dir" ]; then
    echo "Already running for: $input_path" >>"$LOG_FILE"
    skip_count=$((skip_count + 1))
    continue
  fi

  printf '%s\n' "$$" >"$lock_dir/pid"

  start_ts="$(date +%s)"
  echo "Transcribing: $input_path" >>"$LOG_FILE"

  if [ "$needs_audio_extract" -eq 1 ]; then
    if ! ffmpeg -nostdin -y -v error -i "$input_path" -vn -ac 1 -ar 16000 -c:a libmp3lame -b:a 64k "$temp_audio" >>"$LOG_FILE" 2>&1; then
      echo "Failed to extract audio: $input_path" >>"$LOG_FILE"
      rm -f "$temp_audio"
      rm -rf "$lock_dir" 2>/dev/null || true
      fail_count=$((fail_count + 1))
      continue
    fi

    transcribe_input="$temp_audio"

    # --- Trim leading silence (>5s) to prevent hallucination ---
    speech_start=$(ffmpeg -nostdin -i "$transcribe_input" \
      -af "silencedetect=noise=-35dB:duration=0.5" -f null - 2>&1 \
      | grep "silence_end" | head -1 \
      | sed 's/.*silence_end: \([0-9.]*\).*/\1/')
    if [ -n "$speech_start" ] && awk "BEGIN {exit !($speech_start > 5)}"; then
      trim_start=$(awk "BEGIN {t=$speech_start-1; if(t<0)t=0; printf \"%.2f\",t}")
      trimmed_audio="${temp_audio%.mp3}-trimmed.mp3"
      if ffmpeg -nostdin -y -v error -ss "$trim_start" -i "$transcribe_input" \
          "$trimmed_audio" >>"$LOG_FILE" 2>&1; then
        echo "Trimmed ${trim_start}s of leading silence before speech" >>"$LOG_FILE"
        rm -f "$transcribe_input"
        transcribe_input="$trimmed_audio"
        temp_audio="$trimmed_audio"
      fi
    fi
  fi

  # --- Test mode: transcribe first 2 min and show preview ---
  if [ "$TEST_MODE" -eq 1 ]; then
    test_audio="${TMPDIR:-/tmp}${output_stem}-testclip.mp3"
    test_txt="${TMPDIR:-/tmp}${output_stem}-testclip.txt"
    ffmpeg -nostdin -y -v error -t 120 -i "$transcribe_input" "$test_audio" >>"$LOG_FILE" 2>&1 || true
    if [ -f "$test_audio" ]; then
      if [ "$ACTIVE_BACKEND" = "lightning-whisper-mlx" ]; then
        "$MLX_WHISPER_BIN" "$test_audio" --model "$MODEL" \
          --output_dir "$(dirname "$test_txt")" --output_path "$test_txt" \
          --language "$LANGUAGE" --batch_size "$MLX_BATCH_SIZE" >>"$LOG_FILE" 2>&1 || true
      else
        t_args=("$test_audio" --model "$MODEL" --device "$DEVICE"
          --beam_size "$BEAM_SIZE" --condition_on_previous_text False
          --threads "$THREADS" --output_dir "$(dirname "$test_txt")" --output_format txt)
        [ "$LANGUAGE" != "auto" ] && t_args+=(--language "$LANGUAGE")
        "$WHISPER_BIN" "${t_args[@]}" >>"$LOG_FILE" 2>&1 || true
        # whisper names output after input stem
        generated="$(dirname "$test_txt")/${output_stem}-testclip.txt"
        [ ! -f "$test_txt" ] && [ -f "$generated" ] && mv "$generated" "$test_txt"
      fi
      preview="(no output produced)"
      [ -f "$test_txt" ] && preview="$(head -c 800 "$test_txt")"
      rm -f "$test_audio" "$test_txt"

      proceed=$(osascript - "$preview" <<'APPLESCRIPT' 2>/dev/null
on run argv
  set preview to item 1 of argv
  set msg to "First 2 minutes of transcript:" & return & return & preview & return & return & "Proceed with full transcription?"
  return button returned of (display dialog msg buttons {"Cancel", "Proceed"} default button "Proceed" with title "Whisper – Test Result")
end run
APPLESCRIPT
      )
      if [ "$proceed" != "Proceed" ]; then
        rm -f "$temp_audio"
        rm -rf "$lock_dir" 2>/dev/null || true
        continue
      fi
    fi
  fi

  if [ "$ACTIVE_BACKEND" = "lightning-whisper-mlx" ]; then
    whisper_args=(
      "$transcribe_input"
      --model "$MODEL"
      --output_dir "$output_dir"
      --output_path "$output_txt"
      --language "$LANGUAGE"
      --batch_size "$MLX_BATCH_SIZE"
    )

    if [ -n "$MLX_QUANT" ]; then
      whisper_args+=(--quant "$MLX_QUANT")
    fi

    if "$MLX_WHISPER_BIN" "${whisper_args[@]}" >>"$LOG_FILE" 2>&1; then
      transcribe_ok=1
    else
      transcribe_ok=0
    fi
  else
    whisper_args=(
      "$transcribe_input"
      --model "$MODEL"
      --device "$DEVICE"
      --beam_size "$BEAM_SIZE"
      --condition_on_previous_text False
      --threads "$THREADS"
      --output_dir "$output_dir"
      --output_format txt
    )

    if [ "$LANGUAGE" != "auto" ]; then
      whisper_args+=(--language "$LANGUAGE")
    fi

    if "$WHISPER_BIN" "${whisper_args[@]}" >>"$LOG_FILE" 2>&1; then
      transcribe_ok=1
    else
      transcribe_ok=0
    fi
  fi

  if [ "$transcribe_ok" -eq 1 ]; then
    end_ts="$(date +%s)"
    elapsed="$((end_ts - start_ts))"
    temp_txt="$output_dir/$(basename "${transcribe_input%.*}").txt"
    if [ -f "$output_txt" ]; then
      echo "Finished: $output_txt (${elapsed}s)" >>"$LOG_FILE"
      success_count=$((success_count + 1))
    elif [ -f "$temp_txt" ]; then
      if [ "$temp_txt" != "$output_txt" ]; then
        if mv -f "$temp_txt" "$output_txt" 2>>"$LOG_FILE"; then
          :
        elif cp -f "$temp_txt" "$output_txt" 2>>"$LOG_FILE"; then
          rm -f "$temp_txt"
        else
          echo "Could not finalize transcript file: $temp_txt -> $output_txt" >>"$LOG_FILE"
          fail_count=$((fail_count + 1))
          [ -n "$temp_audio" ] && rm -f "$temp_audio"
          rm -rf "$lock_dir" 2>/dev/null || true
          continue
        fi
      fi

      echo "Finished: $output_txt (${elapsed}s)" >>"$LOG_FILE"
      success_count=$((success_count + 1))
    else
      echo "Whisper exited successfully but did not produce: $output_txt" >>"$LOG_FILE"
      fail_count=$((fail_count + 1))
    fi
  else
    echo "Failed: $input_path" >>"$LOG_FILE"
    fail_count=$((fail_count + 1))
  fi

  [ -n "$temp_audio" ] && rm -f "$temp_audio"
  rm -rf "$lock_dir" 2>/dev/null || true
done

if [ "$success_count" -gt 0 ] && [ "$fail_count" -eq 0 ]; then
  notify "Created $success_count transcript file(s)."
  exit 0
fi

if [ "$success_count" -gt 0 ]; then
  alert "Created $success_count transcript file(s), skipped $skip_count, and failed $fail_count. See $LOG_FILE for details."
  exit 1
fi

alert "No transcripts were created. Skipped $skip_count and failed $fail_count. See $LOG_FILE for details."
exit 1
