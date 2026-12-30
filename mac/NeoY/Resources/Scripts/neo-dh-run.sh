#!/bin/zsh
# Digital-human playground runner (Neo 小程序 /digital-human/).
# Neo.app starts one of these per run with the run folder as the working
# directory; it writes result.mp4 (the given OUT) and, when it knows,
# gpu_seconds.txt. Every method calls a remote service: no model runs here.
#   neo-dh-run.sh METHOD VIDEO VOICE OUT RUN_DIR PROMPT_FILE BUDGET_USD
set -euo pipefail
method=$1 video=$2 voice=$3 out=$4 dir=$5 prompt_file=$6 budget=${7:-1}
here=${0:A:h}
cd "$dir"
log() { print -r -- "[$(date +%H:%M:%S)] $*"; }
need() { command -v "$1" >/dev/null || { log "missing $1 on PATH"; exit 127; }; }
need ffmpeg; need ffprobe

duration() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" | head -1; }
portrait() { local wh; wh=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$1" | head -1); local w=${wh%x*} h=${wh#*x}; (( h > w )); }

# Voice: 16 kHz mono WAV. Video: short side 720, 25 fps, H.264, no audio.
prep_voice() { ffmpeg -nostdin -y -loglevel error -i "$voice" -ac 1 -ar 16000 "$dir/voice.wav"; log "voice $(duration $dir/voice.wav)s"; }
prep_video() {
  if [[ "$video" == *.(png|jpg|jpeg|webp) ]]; then
    ffmpeg -nostdin -y -loglevel error -loop 1 -t 5 -i "$video" -vf "scale='if(gt(ih,iw),720,-2)':'if(gt(ih,iw),-2,720)',format=yuv420p" -r 25 -c:v libx264 "$dir/video.mp4"
  else
    ffmpeg -nostdin -y -loglevel error -i "$video" -an -vf "scale='if(gt(ih,iw),720,-2)':'if(gt(ih,iw),-2,720)'" -r 25 -c:v libx264 -pix_fmt yuv420p "$dir/video.mp4"
  fi
  log "video $(duration $dir/video.mp4)s"
}

case "$method" in
  musetalk-hf)
    need neo; prep_voice; prep_video
    # The lip-sync front end prepares 24 kHz speech and forward/reverse source motion,
    # which looked better than calling the lip-sync-video service directly.
    neo compute lip-sync "$dir/video.mp4" "$voice" "$out" --allow-spend --allow-upload --budget "$budget"
    ;;
  videoretalk-bailian)
    need bl; need python3; prep_voice; prep_video
    # This process owns a single durable async receipt. Re-querying a
    # known task or downloading its result must never generate again.
    exec python3 "$here/neo-dh-videoretalk.py" "$dir" "$out"
    ;;
  happywan-r2v)
    need bl; need python3; prep_voice; prep_video
    secs=$(printf '%.0f' "$(duration "$dir/voice.wav")"); (( secs < 2 )) && secs=2; (( secs > 45 )) && secs=45
    ratio=16:9; portrait "$dir/video.mp4" && ratio=9:16
    exec python3 "$here/neo-dh-providers.py" happywan "$dir" "$out" "$secs" "$ratio"
    ;;
  infinitetalk-kaggle)
    need kaggle; need python3; prep_voice; prep_video
    exec python3 "$here/neo-dh-providers.py" kaggle "$dir" "$out"
    ;;
  *) log "unknown method $method"; exit 2 ;;
esac
[[ -s "$out" ]] || { log "no result.mp4"; exit 7; }
log "done $(duration $out)s"
