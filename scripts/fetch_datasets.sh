#!/usr/bin/env bash
# Downloads the public datasets used by F2 and summarises them with
# baekar-eval.
#
#   scripts/fetch_datasets.sh [data-dir]
#
# data-dir defaults to ./data (git-ignored). Already downloaded datasets are
# skipped.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DATA=${1:-$ROOT/data}
swift build -c release --product baekar-eval --package-path "$ROOT"
EVAL="$(swift build -c release --package-path "$ROOT" --show-bin-path)/baekar-eval"
mkdir -p "$DATA"

# name|url|archive type
DATASETS=(
  "rgbd_dataset_freiburg1_xyz|https://cvg.cit.tum.de/rgbd/dataset/freiburg1/rgbd_dataset_freiburg1_xyz.tgz|tgz"
  "rgbd_dataset_freiburg2_desk|https://cvg.cit.tum.de/rgbd/dataset/freiburg2/rgbd_dataset_freiburg2_desk.tgz|tgz"
  "MH_01_easy|http://robotics.ethz.ch/~asl-datasets/ijrr_euroc_mav_dataset/machine_hall/MH_01_easy/MH_01_easy.zip|zip"
)

for entry in "${DATASETS[@]}"; do
  IFS='|' read -r name url kind <<<"$entry"
  target="$DATA/$name"
  if [ ! -d "$target" ]; then
    echo "Downloading $name"
    archive="$DATA/$name.$kind"
    curl -fL --retry 4 --retry-delay 2 -o "$archive" "$url"
    if [ "$kind" = tgz ]; then
      tar -xzf "$archive" -C "$DATA"
    else
      mkdir -p "$target" && unzip -q "$archive" -d "$target"
    fi
    rm -f "$archive"
  fi
  "$EVAL" dataset "$target"
done
