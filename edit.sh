#!/bin/bash
# One-click talking-head editor — ./edit.sh input.mp4 [--title "..."] [--script s.txt]
#   [--music m.mp3] [--watermark "text"] [--out output.mp4]
exec "$(dirname "$0")/../remotion-test/.venv-whisper/bin/python" "$(dirname "$0")/edit.py" "$@"
