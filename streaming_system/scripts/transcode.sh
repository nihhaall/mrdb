#!/usr/bin/env bash
set -euo pipefail

# Portable FFmpeg HLS transcoding wrapper (Linux/macOS/Docker).
# Generates 2-second keyframe-aligned segments across 360p, 480p, and 720p.
#
# Usage:
#   ./scripts/transcode.sh <input-video> [video-id] [h264|hevc|av1]

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <input-video> [video-id] [h264|hevc|av1]" >&2
  exit 1
fi

INPUT_FILE="$1"
VIDEO_ID="${2:-$(basename "${INPUT_FILE%.*}")}"
CODEC="${3:-h264}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec node "${SCRIPT_DIR}/transcode.js" "${INPUT_FILE}" "${VIDEO_ID}" "--codec=${CODEC}"
