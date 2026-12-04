#!/usr/bin/env bash
set -euo pipefail

# Big Buck Bunny (c) Blender Foundation, CC-BY 3.0 - www.bigbuckbunny.org
# O acervo da demo precisa de video REAL: quadros sinteticos (testsrc) comprimem muito
# melhor que filmagem, e o tamanho do zip e o tempo de ffmpeg sairiam otimistas.
SOURCE_URL="https://download.blender.org/peach/bigbuckbunny_movies/big_buck_bunny_720p_h264.mov.zip"
FFMPEG_IMAGE="mwader/static-ffmpeg:9.1"

OUT_DIR="${1:-$PWD/demo-clips}"
WORK_DIR="${2:-$PWD/.demo-source}"
SOURCE_FILE="$WORK_DIR/big_buck_bunny_720p_h264.mov"

CLIP_SECONDS=25
CLIP_STARTS=(60 110 160 210 260 310 360 410 460 510)
LONG_START=120
LONG_SECONDS=90

mkdir -p "$OUT_DIR" "$WORK_DIR"

if [ ! -f "$SOURCE_FILE" ]; then
  echo "baixando fonte CC-BY..."
  curl -fsSL "$SOURCE_URL" -o "$WORK_DIR/source.zip"
  unzip -o -q "$WORK_DIR/source.zip" -d "$WORK_DIR"
  rm -f "$WORK_DIR/source.zip"
fi

ffmpeg_run() {
  MSYS_NO_PATHCONV=1 docker run --rm \
    -v "$WORK_DIR:/in:ro" -v "$OUT_DIR:/out" \
    --entrypoint /ffmpeg "$FFMPEG_IMAGE" "$@"
}

cut_clip() {
  local start="$1" duration="$2" scale="$3" name="$4"
  ffmpeg_run -nostdin -hide_banner -loglevel error -y \
    -ss "$start" -i "/in/$(basename "$SOURCE_FILE")" -t "$duration" \
    -vf "scale=$scale" -c:v libx264 -preset veryfast -crf 23 -an \
    -movflags +faststart "/out/$name"
}

i=1
for start in "${CLIP_STARTS[@]}"; do
  name=$(printf "clip%02d-480p-%ds.mp4" "$i" "$CLIP_SECONDS")
  echo "  -> $name (t=${start}s)"
  cut_clip "$start" "$CLIP_SECONDS" "854:480" "$name"
  i=$((i + 1))
done

echo "  -> long01-720p-${LONG_SECONDS}s.mp4 (t=${LONG_START}s)"
cut_clip "$LONG_START" "$LONG_SECONDS" "1280:720" "long01-720p-${LONG_SECONDS}s.mp4"

echo
echo "acervo em $OUT_DIR:"
ls -la "$OUT_DIR"
du -sh "$OUT_DIR"
