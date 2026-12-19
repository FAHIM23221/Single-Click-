#!/bin/bash
# One-click talking-head editor — ./edit.sh input.mp4 [--title "..."] [--script s.txt]
#   [--music m.mp3] [--watermark "text"] [--out output.mp4]
# Local dev uses the remotion-test venv if present; on a server/Docker the
# system python3 (with faster-whisper installed) is used.
DIR="$(cd "$(dirname "$0")" && pwd)"
VENV_PY="$DIR/../remotion-test/.venv-whisper/bin/python"
if [ -x "$VENV_PY" ]; then
  exec "$VENV_PY" "$DIR/edit.py" "$@"
else
  exec python3 "$DIR/edit.py" "$@"
fi
