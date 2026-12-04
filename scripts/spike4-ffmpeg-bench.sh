#!/usr/bin/env bash
set -euo pipefail

# Spike 4: custo de ffprobe+ffmpeg por clipe dentro do cgroup do worker.
# Os PNGs vao para um VOLUME docker, nunca bind mount do Windows: bind mount tem I/O
# lento o bastante para dominar a medicao, e o pod real escreve em emptyDir (disco do no).
FFMPEG_IMAGE="mwader/static-ffmpeg:9.1"
CPUS="${CPUS:-0.8}"
MEMORY="${MEMORY:-512m}"
VOLUME="fiapx-spike4"
SRC_DIR="${1:?uso: $0 <dir-dos-fontes-da-matriz>}"

docker volume create "$VOLUME" >/dev/null

run_ffmpeg() {
  MSYS_NO_PATHCONV=1 docker run --rm --cpus="$CPUS" --memory="$MEMORY" \
    -v "$SRC_DIR:/in:ro" -v "$VOLUME:/work" \
    --entrypoint /ffmpeg "$FFMPEG_IMAGE" "$@"
}
run_ffprobe() {
  MSYS_NO_PATHCONV=1 docker run --rm --cpus="$CPUS" --memory="$MEMORY" \
    -v "$SRC_DIR:/in:ro" \
    --entrypoint /ffprobe "$FFMPEG_IMAGE" "$@"
}
work_sh() {
  MSYS_NO_PATHCONV=1 docker run --rm -v "$VOLUME:/work" busybox:1.37 sh -c "$1"
}

rtime_of() { sed -n 's/.*rtime=\([0-9.]*\).*/\1/p' <<<"$1" | tail -1; }
now_ms() { date +%s%3N; }

# ffprobe NAO tem -benchmark: ele consome o proximo argumento como valor e falha. Entao o
# tempo dele e medido de fora e descontado do custo de criar container, que no pod nao existe.
t0=$(now_ms); run_ffprobe -version >/dev/null 2>&1; t1=$(now_ms)
OVERHEAD_MS=$((t1 - t0))
echo "_overhead de criacao de container: ${OVERHEAD_MS} ms (descontado da coluna ffprobe)_"
echo
echo "| fonte | compression_level | ffprobe ms | ffmpeg rtime s | frames | PNG bytes | PNG MB |"
echo "|---|---|---|---|---|---|---|"

for src in "$SRC_DIR"/m-*.mp4; do
  name=$(basename "$src")
  p0=$(now_ms)
  run_ffprobe -v error -select_streams v:0 \
      -show_entries stream=width,height -show_entries format=duration \
      -of default=nw=1 "/in/$name" >/dev/null 2>&1
  p1=$(now_ms)
  probe_ms=$(( p1 - p0 - OVERHEAD_MS )); [ "$probe_ms" -lt 0 ] && probe_ms=0

  for cl in 0 1; do
    work_sh "rm -rf /work/* 2>/dev/null; true"
    out=$(run_ffmpeg -nostdin -hide_banner -loglevel info -benchmark -y \
        -i "/in/$name" -vf fps=1 -threads 1 -filter_threads 1 \
        -compression_level "$cl" /work/frame_%04d.png 2>&1)
    rtime=$(rtime_of "$out")
    stats=$(work_sh "find /work -name '*.png' | wc -l; du -sb /work | cut -f1")
    frames=$(echo "$stats" | head -1 | tr -d ' \r')
    bytes=$(echo "$stats" | tail -1 | tr -d ' \r')
    mb=$(awk -v b="$bytes" 'BEGIN{printf "%.1f", b/1048576}')
    echo "| $name | $cl | $probe_ms | $rtime | $frames | $bytes | $mb |"
  done
done

work_sh "rm -rf /work/* 2>/dev/null; true"
