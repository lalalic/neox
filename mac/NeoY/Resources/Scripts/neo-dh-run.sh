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
    started=$(date +%s)
    # The lip-sync front end prepares 24 kHz speech and forward/reverse source motion,
    # which looked better than calling the lip-sync-video service directly.
    neo compute lip-sync "$dir/video.mp4" "$voice" "$out" --allow-spend --allow-upload --budget "$budget"
    print $(( $(date +%s) - started )) > "$dir/gpu_seconds.txt"
    ;;
  videoretalk-bailian)
    need bl; need python3; prep_voice; prep_video
    # This process owns a single durable async receipt. Re-querying a
    # known task or downloading its result must never generate again.
    exec python3 "$here/neo-dh-videoretalk.py" "$dir" "$out"
    ;;
  happywan-r2v)
    need bl; prep_voice; prep_video
    secs=$(printf '%.0f' "$(duration $dir/voice.wav)"); (( secs < 2 )) && secs=2; (( secs > 45 )) && secs=45
    ratio=16:9; portrait "$dir/video.mp4" && ratio=9:16
    prompt=$(cat "$prompt_file")
    bl video ref --model happywan --prompt "$prompt" --ref-video "$dir/video.mp4" --video-voice "$dir/voice.wav" \
      --resolution 720P --ratio "$ratio" --duration "$secs" --watermark false \
      --download "$out" --biz-from neo-digital-human
    ;;
  infinitetalk-kaggle)
    need kaggle; prep_voice; prep_video
    lock="${dir:h:h}/kaggle.lock"
    if [[ -f "$lock" ]] && kill -0 "$(cat $lock)" 2>/dev/null; then log "another Kaggle run is going ($(cat $lock)); one at a time"; exit 3; fi
    print $$ > "$lock"; trap 'rm -f "$lock"' EXIT
    user=$(kaggle config view 2>/dev/null | awk '/username/ {print $3}')
    [[ -n "$user" ]] || { log "Kaggle is not signed in: run kaggle auth login on this Mac"; exit 4; }
    ds="$user/neo-dh-input" kernel="$user/neo-dh-infinitetalk"
    mkdir -p kaggle/data kaggle/kernel kaggle/out
    cp video.mp4 kaggle/data/ref_video.mp4; cp voice.wav kaggle/data/voice.wav
    print -r -- "{\"title\": \"neo-dh-input\", \"id\": \"$ds\", \"licenses\": [{\"name\": \"other\"}]}" > kaggle/data/dataset-metadata.json
    if kaggle datasets status "$ds" >/dev/null 2>&1; then
      kaggle datasets version -p kaggle/data -m "run ${dir:t}"
    else
      kaggle datasets create -p kaggle/data   # private by default
    fi
    for i in {1..40}; do [[ "$(kaggle datasets status $ds 2>&1 | tail -1)" == *ready* ]] && break; sleep 15; done
    cp "$here/neo-dh-infinitetalk-kernel.py" kaggle/kernel/run.py
    print -r -- "{\"id\": \"$kernel\", \"title\": \"neo-dh-infinitetalk\", \"code_file\": \"run.py\", \"language\": \"python\", \"kernel_type\": \"script\", \"is_private\": true, \"enable_gpu\": true, \"enable_internet\": true, \"machine_shape\": \"NvidiaTeslaT4\", \"dataset_sources\": [\"$ds\"], \"competition_sources\": [], \"kernel_sources\": []}" > kaggle/kernel/kernel-metadata.json
    kaggle kernels push -p kaggle/kernel --accelerator NvidiaTeslaT4
    queued=$(date +%s); running=""
    while true; do
      sleep 60
      st=$(kaggle kernels status "$kernel" 2>&1 | tail -1)
      if [[ "$st" == *RUNNING* && -z "$running" ]]; then running=$(date +%s); log "GPU started after $(( running - queued ))s in the queue"; fi
      [[ "$st" == *COMPLETE* || "$st" == *ERROR* || "$st" == *CANCEL* ]] && break
      (( $(date +%s) - queued > 50400 )) && { log "gave up after 14 h"; exit 5; }
    done
    log "$st"
    kaggle kernels output "$kernel" -p kaggle/out >/dev/null
    [[ -f kaggle/out/timing.txt ]] && { tail -3 kaggle/out/timing.txt; awk 'END {print int($1)}' kaggle/out/timing.txt > gpu_seconds.txt; }
    [[ -f kaggle/out/generate.log ]] && tail -5 kaggle/out/generate.log
    result=$(ls -t kaggle/out/*.mp4 2>/dev/null | head -1 || true)
    [[ -n "$result" ]] || { log "no video came back"; exit 6; }
    mv "$result" "$out"
    ;;
  *) log "unknown method $method"; exit 2 ;;
esac
[[ -s "$out" ]] || { log "no result.mp4"; exit 7; }
log "done $(duration $out)s"
