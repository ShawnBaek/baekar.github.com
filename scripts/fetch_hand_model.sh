#!/bin/sh
# Downloads Google's MediaPipe hand model (Apache-2.0) and converts it for
# HandTracker. Does nothing when the file is already there.
#
#   scripts/fetch_hand_model.sh hand.baekarnet
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
out=$1
[ -s "$out" ] && exit 0
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
curl -fsSL --retry 3 -o "$work/hand_landmarker.task" \
    https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task
sum=$( (sha256sum "$work/hand_landmarker.task" 2>/dev/null || shasum -a 256 "$work/hand_landmarker.task") | cut -d' ' -f1)
if [ "$sum" != fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1 ]; then
    echo "The downloaded hand model is not the expected file (SHA-256 $sum)." >&2
    exit 1
fi
python3 -I "$root/tools/models/convert_hand.py" "$work/hand_landmarker.task" "$work/model"
mv "$work/model" "$out"
