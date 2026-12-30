# InfiniteTalk video-to-video dubbing on a Kaggle T4, for the Neo digital-human playground.
# Input dataset: ref_video.mp4 + compressed voice.mp3. Writes infinitetalk.mp4, timing.txt and generate.log to /kaggle/working.
import json, os, subprocess, sys, time, glob, shutil
T0 = time.time()
W = '/kaggle/working'; TMP = '/tmp'
log = open(f'{W}/timing.txt', 'a')
def mark(s):
    line = f'{time.time()-T0:8.1f}s {s}'; print(line, flush=True); log.write(line + '\n'); log.flush()
def sh(c, check=True):
    mark('$ ' + c[:200]); return subprocess.run(c, shell=True, check=check)
sh('python -V; ls /dev/nvidia* 2>&1 | head; which nvidia-smi; nvidia-smi --query-gpu=name,memory.total,compute_cap --format=csv 2>&1; df -h /kaggle/working /tmp | cat; free -g | cat; find /kaggle/input -maxdepth 5 | head -20', check=False)
found = glob.glob('/kaggle/input/**/ref_video.mp4', recursive=True)
if not found: mark('NO INPUT'); sys.exit(1)
d = os.path.dirname(found[0]); mark(f'input {d}')
VOICE = next((f'{d}/{n}' for n in ('voice.mp3','voice.wav','voice_5s.wav') if os.path.exists(f'{d}/{n}')), None)
if not VOICE: mark('NO VOICE'); sys.exit(1)
if not glob.glob('/dev/nvidia0'): mark('NO GPU attached: verify the phone number on the Kaggle account'); sys.exit(1)
sh('curl -sS -m 20 -o /dev/null -w "internet %{http_code}\n" https://huggingface.co', check=False)
MM = f'{TMP}/mm'; PY = f'{MM}/envs/it/bin/python'
sh(f'cd {TMP} && curl -Ls https://micro.mamba.pm/api/micromamba/linux-64/latest | tar -xvj bin/micromamba >/dev/null && ./bin/micromamba create -y -q -r {MM} -n it -c conda-forge python=3.10 ffmpeg librosa >/dev/null')
# Decode the uploaded MP3 once, inside the private notebook, for model PCM.
if VOICE.endswith('.mp3'):
    local_voice=f'{TMP}/neo-dh-speech.wav'
    subprocess.run([f'{MM}/envs/it/bin/ffmpeg','-nostdin','-v','error','-i',VOICE,'-vn','-ar','16000','-ac','1','-c:a','pcm_s16le',local_voice],check=True)
    VOICE=local_voice
sh(f'{PY} -m pip install -q torch==2.4.1 torchvision==0.19.1 torchaudio==2.4.1 --index-url https://download.pytorch.org/whl/cu121')
sh(f'{PY} -m pip install -q xformers==0.0.28 --index-url https://download.pytorch.org/whl/cu121')
open(f'{TMP}/constraints.txt', 'w').write('torch==2.4.1\ntorchvision==0.19.1\ntorchaudio==2.4.1\nxformers==0.0.28\n')
sh(f'{PY} -m pip install -q -c {TMP}/constraints.txt einops soundfile kokoro "xfuser>=0.4.1" "diffusers==0.31.0" "transformers>=4.49.0,<4.52" "accelerate>=1.1.1" easydict ftfy imageio imageio-ffmpeg scikit-image loguru "numpy>=1.23.5,<2" pyloudnorm optimum-quanto==0.2.6 scenedetect moviepy==1.0.3 decord "huggingface_hub[hf_transfer,cli]<1" misaki opencv-python-headless tokenizers dashscope')
R = f'{TMP}/InfiniteTalk'
if not os.path.isdir(R):
    sh(f'git clone -q https://github.com/MeiGen-AI/InfiniteTalk.git {R} && cd {R} && git checkout -q 50aa0a9')
cap = tuple(int(x) for x in subprocess.check_output([PY,'-c','import torch;print(*torch.cuda.get_device_capability(0))']).split()); mark(f'gpu cap {cap}')
if cap[0] < 8:  # T4/P100: no bf16 tensor cores; xformers needs fp16 there
    p = f'{R}/wan/configs/shared_config.py'; s = open(p).read().replace('torch.bfloat16', 'torch.float16'); open(p, 'w').write(s); mark('patched dtypes to fp16')
WT = f'{TMP}/weights'; os.environ['HF_HUB_ENABLE_HF_TRANSFER'] = '1'
sh(f'{MM}/envs/it/bin/huggingface-cli download Wan-AI/Wan2.1-I2V-14B-480P --local-dir {WT}/Wan2.1-I2V-14B-480P --exclude "diffusion_pytorch_model*" "models_t5_umt5-xxl-enc-bf16.pth" "*.mp4" "assets/*" "examples/*"')
sh(f'{MM}/envs/it/bin/huggingface-cli download TencentGameMate/chinese-wav2vec2-base --local-dir {WT}/chinese-wav2vec2-base')
sh(f'{MM}/envs/it/bin/huggingface-cli download TencentGameMate/chinese-wav2vec2-base model.safetensors --revision refs/pr/1 --local-dir {WT}/chinese-wav2vec2-base')
sh(f'{MM}/envs/it/bin/huggingface-cli download MeiGen-AI/InfiniteTalk --local-dir {WT}/InfiniteTalk --include "quant_models/infinitetalk_single_fp8.*" "quant_models/t5_fp8.safetensors" "quant_models/t5_map_fp8.json" "single/infinitetalk.safetensors"')
sh(f'df -h {TMP} | cat; free -g | cat')
json.dump({'prompt': 'A person is talking casually to a phone camera in a room, relaxed face, natural small head movements', 'cond_video': f'{d}/ref_video.mp4', 'cond_audio': {'person1': VOICE}}, open(f'{TMP}/in.json', 'w'))
steps = os.environ.get('STEPS', '20')
secs = float(subprocess.check_output([f'{MM}/envs/it/bin/ffprobe','-v','error','-show_entries','format=duration','-of','csv=p=0',VOICE]).decode().strip() or 5)
mode = 'clip' if secs <= 5.2 else f'streaming --max_frame_num {int(secs*25)+8}'
mark(f'voice {secs:.1f}s mode {mode}')
sh(f'cd {R} && {PY} generate_infinitetalk.py --ckpt_dir {WT}/Wan2.1-I2V-14B-480P --wav2vec_dir {WT}/chinese-wav2vec2-base '
   f'--infinitetalk_dir {WT}/InfiniteTalk/single/infinitetalk.safetensors --quant fp8 --quant_dir {WT}/InfiniteTalk/quant_models/infinitetalk_single_fp8.safetensors '
   f'--input_json {TMP}/in.json --size infinitetalk-480 --sample_steps {steps} --mode {mode} --num_persistent_param_in_dit 0 --save_file {W}/infinitetalk > {W}/generate.log 2>&1')
print(open(f'{W}/generate.log').read()[-3000:])
videos = glob.glob(f'{W}/infinitetalk*.mp4')
if len(videos) != 1:
    mark('FAILED: missing or ambiguous output video')
    sys.exit(1)
sh(f'{MM}/envs/it/bin/ffmpeg -v error -xerror -nostdin -i {videos[0]} -map 0:v:0 -map 0:a:0 -f null -')
mark('verified output decode')
