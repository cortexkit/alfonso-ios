#!/usr/bin/env bash
# Turns a screen recording into still frames that can be read directly.
#
# Video cannot be read here; images can. A UI complaint is usually about motion —
# how the keyboard leaves, whether a control jumps, where a gesture starts — and
# stills at a fixed rate preserve that where a single screenshot does not.
#
# usage: video-frames.sh <video> [frames-per-second] [max-frames]
#
# Defaults extract 2 frames a second, capped at 40, scaled to 600px wide. The cap
# matters: a two-minute recording at 2fps is 240 images, which is worse than
# useless to read through. When a recording is longer than the cap allows, the
# rate is lowered so the frames still span the WHOLE video rather than stopping
# partway — a truncated sample would silently answer a question about the first
# twenty seconds while looking like an answer about the recording.
set -euo pipefail

VIDEO="${1:?usage: video-frames.sh <video> [fps] [max-frames]}"
WANT_FPS="${2:-2}"
MAX_FRAMES="${3:-40}"

[ -f "$VIDEO" ] || { echo "no such file: $VIDEO" >&2; exit 1; }

DURATION=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$VIDEO" | cut -d. -f1)
DURATION=${DURATION:-0}
[ "$DURATION" -gt 0 ] || { echo "could not read a duration from $VIDEO" >&2; exit 1; }

SIZE=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height \
    -of csv=p=0:s=x "$VIDEO")

# Lower the rate rather than truncating, so the frames still cover the whole clip.
FPS="$WANT_FPS"
EXPECTED=$(python3 -c "print(int($DURATION * $WANT_FPS))")
if [ "$EXPECTED" -gt "$MAX_FRAMES" ]; then
    FPS=$(python3 -c "print(round($MAX_FRAMES / $DURATION, 3))")
    echo "==> ${DURATION}s at ${WANT_FPS}fps would be ${EXPECTED} frames; using ${FPS}fps to stay under ${MAX_FRAMES}"
fi

OUT=$(mktemp -d "/tmp/frames-$(date +%H%M%S)-XXXX")
ffmpeg -loglevel error -i "$VIDEO" -vf "fps=${FPS},scale=600:-1" "$OUT/f%03d.png"

COUNT=$(find "$OUT" -name 'f*.png' | wc -l | tr -d ' ')
echo "==> ${COUNT} frames from ${DURATION}s (${SIZE}) in $OUT"
find "$OUT" -name 'f*.png' | sort | sed 's/^/    /'
