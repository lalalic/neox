import {createTracker,measurements} from './tracking.mjs';
import {faceRenderer,builtins,loadLocalAvatar,AvatarImportError} from './avatar.mjs';

const $=id=>document.getElementById(id);
const video=$('input'), frame=$('frame'), picture=$('picture'), backdrop=$('backdrop'), overlay=$('head');
const status=$('status'), indicator=$('indicator'), fps=$('fps'), start=$('start'), stop=$('stop');
const ctx=backdrop.getContext('2d',{alpha:false});
let epoch=0,live=null,mode='idle';
const chooser=$('avatar-select'),fileInput=$('avatar-file'),importBtn=$('import-avatar'),avatarMsg=$('avatar-message');
const preview=$('avatar-preview'),pc=preview.getContext('2d');
let chosen=builtins.pip,localModel=null,selectionEpoch=0;
function explain(text,error=false){
  avatarMsg.textContent=text;avatarMsg.hidden=!text;avatarMsg.dataset.error=String(error);
}
function renderThumbnail(model){
  const scratch=document.createElement('canvas'),w=preview.width,h=preview.height;
  const renderer=faceRenderer(scratch,model,{preview:true});
  try{
    const shape={x:.5,y:.55,height:.63,width:.57,blinkL:0,blinkR:0,smile:.2,jaw:0,
      matrix:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]};
    if(!renderer.draw(shape,w,h,1))throw Error('模型无法预览');
    const out=document.createElement('canvas');out.width=w;out.height=h;
    out.getContext('2d').drawImage(scratch,0,0);return out;
  }finally{renderer.dispose();}
}
function swap(model){
  if(!pc)throw Error('无法预览 3D 模型');
  const thumb=renderThumbnail(model);
  live?.avatar?.setModel(model);
  pc.clearRect(0,0,preview.width,preview.height);pc.drawImage(thumb,0,0);
  chosen=model;chooser.value=chosen.key;
  preview.setAttribute('aria-label',chosen.name+' · 3D 预览');
}
chooser.addEventListener('change',()=>{
  ++selectionEpoch;
  try{swap(chooser.value==='local'?localModel:builtins[chooser.value]);explain('');}
  catch{chooser.value=chosen.key;explain('无法切换，已保留当前卡通头。',true);}
});
importBtn.addEventListener('click',()=>fileInput.click());
async function adopt(file,success){
  const id=++selectionEpoch;
  explain('正在检查本地模型…');let next=null;
  try{
    next=await loadLocalAvatar(file);
    if(selectionEpoch!==id){next.dispose();return;}
    swap(next);
    localModel?.dispose();
    localModel=next;
    const option=$('local-avatar');
    option.textContent=next.name;option.hidden=false;option.disabled=false;chooser.value=next.key;
    explain(success(next.name));return true;
  }catch(error){
    next?.dispose();
    if(selectionEpoch===id){
      chooser.value=chosen.key;
      explain('没有替换当前卡通头。'+(error instanceof AvatarImportError?error.message:'模型无效或不受支持。'),true);
    }
    return false;
  }
}
fileInput.addEventListener('change',()=>{
  const file=fileInput.files?.[0];fileInput.value='';
  if(file)void adopt(file,name=>'已导入 '+name+'。文件仅在此页面使用。');
});
try{swap(chosen);}catch{explain('这个浏览器暂时无法预览 3D 模型。',true);}
// The character sent from Sprite Studio stays in this browser until it is
// replaced there or forgotten here.
function handoff(mode,work){
  return new Promise((resolve,reject)=>{
    const open=indexedDB.open('neo-sprite',1);
    open.onupgradeneeded=()=>open.result.createObjectStore('handoff');
    open.onerror=()=>reject(open.error);
    open.onsuccess=()=>{
      const db=open.result,t=db.transaction('handoff',mode),r=work(t.objectStore('handoff'));
      t.oncomplete=()=>{db.close();resolve(r.result);};t.onerror=t.onabort=()=>{db.close();reject(t.error);};
    };
  });
}
const forget=$('forget-avatar');
forget.addEventListener('click',async()=>{
  try{await handoff('readwrite',s=>s.delete('character'));forget.hidden=true;explain('已从这个浏览器移除。刷新后不再出现。');}
  catch{explain('暂时无法移除，请重试。',true);}
});
void (async()=>{
  const before=selectionEpoch;let kept;
  try{kept=await handoff('readonly',s=>s.get('character'));}catch{return;}
  if(!(kept?.blob instanceof Blob)||selectionEpoch!==before)return;
  forget.hidden=false;
  await adopt(new File([kept.blob],String(kept.name||'我的角色').slice(0,52)+'.glb'),name=>name+'已就位，来自 Sprite Studio。只存在这个浏览器里。');
})();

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
        frame.dataset.show='true';frame.dataset.avatar=pose.model;set('live','正在追踪');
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
    s.avatar=faceRenderer(overlay,chosen);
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
chooser.disabled=false;
importBtn.disabled=false;
set('idle','摄像头已关闭');
