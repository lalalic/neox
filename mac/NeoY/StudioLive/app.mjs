import {createTracker,measurements} from './tracking.mjs';
import {faceRenderer} from './avatar.mjs';

const $=id=>document.getElementById(id);
const video=$('input'), frame=$('frame'), picture=$('picture'), backdrop=$('backdrop'), overlay=$('head');
const status=$('status'), indicator=$('indicator'), fps=$('fps'), start=$('start'), stop=$('stop');
const ctx=backdrop.getContext('2d',{alpha:false});
let epoch=0,live=null,mode='idle';
const set=(state,label)=>{
  if(mode!==state||status.textContent!==label){mode=state;status.textContent=label;indicator.dataset.state=state;}
  start.disabled=state!=='idle'&&state!=='error';
  stop.disabled=state==='idle'||state==='error';
};
const release=media=>media?.getTracks().forEach(t=>t.stop());
function fitStage(){
  const w=video.videoWidth,h=video.videoHeight;
  if(!w||!h)return;
  const {width,height}=frame.getBoundingClientRect(),scale=Math.min(width/w,height/h);
  picture.style.width=w*scale+'px';
  picture.style.height=h*scale+'px';
}
if('ResizeObserver' in window)new ResizeObserver(fitStage).observe(frame);
else window.addEventListener('resize',fitStage);
function halt(statusMode='idle',label='摄像头已关闭'){
  ++epoch;
  const s=live;live=null;
  if(s?.handle!=null) {
    if(s.rvfc)video.cancelVideoFrameCallback(s.handle); else cancelAnimationFrame(s.handle);
  }
  release(s?.stream);
  video.pause();video.srcObject=null;
  try{s?.engine?.close();}catch{}
  try{s?.avatar?.dispose();}catch{}
  frame.dataset.show='false';
  frame.style.removeProperty('aspect-ratio');
  fps.textContent='';
  backdrop.width=backdrop.height=1;
  overlay.width=overlay.height=1;
  set(statusMode,label);
}

function next(s){
  if(live!==s)return;
  if(s.rvfc)s.handle=video.requestVideoFrameCallback((now,meta)=>cycle(s,now,meta));
  else s.handle=requestAnimationFrame(now=>cycle(s,now));
}
function cycle(s,now,metadata){
  if(live!==s)return;
  s.handle=null;
  const w=video.videoWidth,h=video.videoHeight,clock=metadata?.mediaTime??video.currentTime;
  if(!w||!h||video.readyState<2||s.lastVideo===clock){next(s);return;}
  try{
    s.lastVideo=clock;
    const begin=performance.now();
    const result=measurements(s.engine.detectForVideo(video,Math.max(now,s.stamp+.01)));
    s.stamp=Math.max(now,s.stamp+.01);
    if(!result){
      frame.dataset.show='false';s.avatar.clear();fps.textContent='';
      set('looking','请正对摄像头');
    }else{
      if(backdrop.width!==w||backdrop.height!==h){
        backdrop.width=w;backdrop.height=h;frame.style.aspectRatio=w+'/'+h;fitStage();
      }
      ctx.drawImage(video,0,0,w,h);
      const pose=s.avatar.draw(result,w,h,now);
      if(!pose){frame.dataset.show='false';s.avatar.clear();set('looking','请正对摄像头');}
      else {
        frame.dataset.show='true';set('live','正在追踪');
        const ms=performance.now()-begin;
        if(!s.fpsStart)s.fpsStart=now;
        s.count++;s.cost.push(ms);
        if(now-s.fpsStart>=1100){
          const hz=Math.round((s.count-1)*1000/(now-s.fpsStart));
          const data=[...s.cost].sort((a,b)=>a-b);
          const median=Math.round(data[Math.floor(data.length/2)]);
          fps.textContent=hz+' fps · '+median+' ms';
          s.fpsStart=now;s.count=1;s.cost=[];
        }
        // A private in-page event contains timings only; no media or faces are persisted.
        frame.dispatchEvent(new CustomEvent('neo-render-frame',{detail:{cpuMs:ms}}));
      }
    }
    next(s);
  }catch{
    halt('error','追踪中断，请重新开启');
  }
}
async function request(){
  if(live)return;
  if(!isSecureContext||!navigator.mediaDevices?.getUserMedia||!ctx){set('error','请用支持摄像头的浏览器打开');return;}
  const id=++epoch;
  const s={stream:null,engine:null,avatar:null,handle:null,lastVideo:-1,stamp:-1,count:0,cost:[],
    rvfc:typeof video.requestVideoFrameCallback==='function'};
  live=s;set('loading','等待摄像头权限');
  let failure='摄像头未打开，请检查浏览器权限';
  try{
    const local=await navigator.mediaDevices.getUserMedia({audio:false,
      video:{facingMode:{ideal:'user'},width:{ideal:640,max:1280},height:{ideal:480,max:960},frameRate:{ideal:30,max:30}}});
    if(epoch!==id){release(local);return;}
    s.stream=local;
    const track=local.getVideoTracks()[0];
    if(!track)throw Error('Missing video');
    track.addEventListener('ended',()=>{if(live===s)halt('error','摄像头已断开');},{once:true});
    failure='追踪模型无法加载，请重试';
    set('loading','正在启动追踪');
    const engine=await createTracker();
    if(epoch!==id){engine.close();return;}
    s.engine=engine;
    failure='浏览器无法渲染 3D，请尝试最新版 Chrome 或 Safari';
    s.avatar=faceRenderer(overlay);
    video.srcObject=local;
    await video.play();
    if(epoch!==id)return;
    set('looking','请正对摄像头');
    next(s);
  }catch(error){
    if(epoch===id)halt('error',error?.name==='NotAllowedError'?'摄像头权限未开启':failure);
  }
}
start.addEventListener('click',request);
stop.addEventListener('click',()=>halt());
window.addEventListener('pagehide',()=>halt());
document.addEventListener('visibilitychange',()=>{if(document.hidden&&live)halt();});
overlay.addEventListener('webglcontextlost',event=>{event.preventDefault();if(live)halt('error','3D 渲染已暂停，请重试');});
