#!/bin/zsh
# Digital-human playground runner (Neo 小程序 /digital-human/).
# Neo.app starts one of these per run with the run folder as the working
# directory; it writes result.mp4 (the given OUT) and a normalization receipt.
# Every method calls a remote service: no model runs here.
#   neo-dh-run.sh METHOD VIDEO VOICE OUT RUN_DIR PROMPT_FILE BUDGET_USD
set -euo pipefail
method=$1 video=$2 voice=$3 out=$4 dir=$5 prompt_file=$6 budget=${7:-1}
here=${0:A:h}
cd "$dir"
log() { print -r -- "[$(date +%H:%M:%S)] $*"; }
need() { command -v "$1" >/dev/null || { log "missing $1 on PATH"; exit 127; }; }
case "$method" in musetalk-hf|videoretalk-bailian|happywan-r2v|infinitetalk-kaggle) ;; *) log "unknown method"; exit 2;; esac
need ffmpeg; need ffprobe

duration() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" | head -1; }
portrait() { local wh; wh=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$1" | head -1); local w=${wh%x*} h=${wh#*x}; (( h > w )); }

# Shared private, validated H.264+MP3 pair. No provider sees original
# paths or oversized WAV; no downstream adapter re-compresses this upload.
need python3
python3 "$here/neo_dh_media.py" "$video" "$voice" "$dir"
video="$dir/normalized/video.mp4"
voice="$dir/normalized/voice.mp3"

case "$method" in
  musetalk-hf)
    need neo
    # The lip-sync front end prepares 24 kHz speech and forward/reverse source motion,
    # which looked better than calling the lip-sync-video service directly.
    neo compute lip-sync "$video" "$voice" "$out" --allow-spend --allow-upload --budget "$budget"
    ;;
  videoretalk-bailian)
    need bl
    # This process owns a single durable async receipt. Re-querying a
    # known task or downloading its result must never generate again.
    exec python3 "$here/neo-dh-videoretalk.py" "$dir" "$out"
    ;;
  happywan-r2v)
    need bl
    secs=$(printf '%.0f' "$(duration "$voice")"); (( secs < 2 )) && secs=2; (( secs > 45 )) && secs=45
    ratio=16:9; portrait "$video" && ratio=9:16
    exec python3 "$here/neo-dh-providers.py" happywan "$dir" "$out" "$secs" "$ratio"
    ;;
  infinitetalk-kaggle)
    need kaggle
    exec python3 "$here/neo-dh-providers.py" kaggle "$dir" "$out"
    ;;
  *) log "unknown method $method"; exit 2 ;;
esac
[[ -s "$out" ]] || { log "no result.mp4"; exit 7; }
log "done $(duration $out)s"
