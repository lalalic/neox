import {mountGNM} from "./gnm.mjs";
const id=name=>document.getElementById(name);
const gnm=mountGNM();
const video=id('video'),reference=id('reference'),ctx=reference.getContext('2d'),concept=id('concept');
const mime=/^image\/(jpeg|png|webp|avif|heic|heif)$/i;
const responsePattern=/^resp_dots_[0-9a-f]{48}$/, artifactPattern=/^spv_[0-9a-f]{48}$/, digestPattern=/^[0-9a-f]{64}$/;
const maxPNGBase64=6990508,deadlineMs=10*60*1000+12000;
let stream=null,photo=false,revision=0,cameraRevision=0,job=null,result=null,previewURL=null,approved=false,approving=false,retryKey=null;
const styleNotes={
 comic:'清晰描边、明快色块和两段阴影。',
 animation3d:'圆润立体、柔和电影光，只生成一张设定图。',
 storybook:'柔和淡彩、彩铅线条和纸张纹理。',
 pixel:'像素网格、有限色板和清楚的阶梯轮廓。',
 custom:'只写画风、线条和配色，最多 400 个字符。'
};
function pickedStyle(){
 const style=id('style').value;
 return {style,customStyle:style==='custom'?id('custom-style').value.trim():''};
}
async function pngBase64(blob){
 const bytes=new Uint8Array(await blob.arrayBuffer());let binary='';
 for(let i=0;i<bytes.length;i+=0x4000)binary+=String.fromCharCode(...bytes.subarray(i,i+0x4000));
 return btoa(binary);
}
const status=message=>{id('status').textContent=message;};
const pause=ms=>new Promise(resolve=>setTimeout(resolve,ms));
function controls(){
 const on=Boolean(stream);
 id('camera').hidden=on;id('shoot').hidden=!on;id('stop').hidden=!on;
 id('capture').classList.toggle('has-photo',photo&&!on);
 video.hidden=!on;reference.hidden=!photo||on;
 id('clear').disabled=!photo&&!job&&!result;
 const {style,customStyle}=pickedStyle(),custom=style==='custom';
 id('custom-style-field').hidden=!custom;
 id('style-note').textContent=styleNotes[style];
 id('style').disabled=Boolean(job)||approving;
 id('custom-style').disabled=Boolean(job)||approving;
 id('generate').disabled=!photo||on||Boolean(job)||approving||(custom&&!customStyle);
 id('generate').textContent=job?'生成中…':result?'再生成一版':'生成 Q 版';
 id('approve').disabled=!result||Boolean(job)||approved||approving;
 id('approve').textContent=approved?'已选定':'用这版';
}
function stopCamera(){
 cameraRevision++;
 stream?.getTracks().forEach(track=>track.stop());stream=null;video.srcObject=null;controls();
}
function drawSquare(source,w,h){
 const side=Math.min(w,h);ctx.clearRect(0,0,480,480);
 ctx.drawImage(source,(w-side)/2,(h-side)/2,side,side,0,0,480,480);
}
function clearResult(){
 gnm.setConcept(null);
 if(previewURL)URL.revokeObjectURL(previewURL);
 previewURL=null;result=null;approved=false;concept.removeAttribute('src');concept.hidden=true;
 id('preview-empty').hidden=false;id('preview-kind').textContent='2D 设定图';
}
function args(action,data,signal,keepalive=false,requestKey=null){
 return {method:'POST',mode:'same-origin',credentials:'same-origin',redirect:'error',cache:'no-store',keepalive,signal,
  body:JSON.stringify(data),
  headers:{'Content-Type':'application/json','X-Neo-Sprite-Processing':'openai-concept-'+action+'-v1',
   ...(requestKey?{'X-Neo-Studio-Request':requestKey}:{})}};
}
const apiPath=action=>'./api/concepts'+(action==='generate'?'':'/'+action);
async function call(action,data,signal,requestKey=null){
 const r=await fetch(apiPath(action),args(action,data,signal,false,requestKey));
 if(!r.ok)throw Object.assign(Error('Studio request failed'),{status:r.status});
 return r.json();
}
function cancelJob(leave=false){
 const prior=job;job=null;
 if(prior?.id)prior.ctrl.abort();
 if(prior?.id)
  void fetch(apiPath('cancel'),args('cancel',{responseId:prior.id},undefined,leave)).catch(()=>{});
}
function clearPhoto(leave=false){
 revision++;photo=false;retryKey=null;cancelJob(leave);stopCamera();ctx.clearRect(0,0,480,480);clearResult();controls();
}
function finish(message){
 photo=true;retryKey=null;cancelJob();stopCamera();clearResult();controls();status(message);
}
async function startCamera(){
 if(!window.isSecureContext||!navigator.mediaDevices?.getUserMedia){status('这里无法打开摄像头，请选择一张照片。');return;}
 const self=++cameraRevision;id('camera').disabled=true;
 try{
  const camera=await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:'user'},width:{ideal:960},height:{ideal:960}},audio:false});
  if(self!==cameraRevision||document.hidden){camera.getTracks().forEach(track=>track.stop());return;}
  stream=camera;video.srcObject=camera;controls();
  camera.getVideoTracks().forEach(track=>track.addEventListener('ended',()=>{
   if(stream===camera){stopCamera();status('摄像头断开了，可以重试或选图。');}
  }));
  await video.play();
  if(stream===camera)status('对准镜头。拍照后，摄像头会关闭。');
 }catch(error){
  if(self!==cameraRevision)return;
  stopCamera();
  status(error.name==='NotAllowedError'?'摄像头没打开，可以在浏览器里允许，或直接选图。':'没能打开摄像头，请重试或选图。');
 }finally{id('camera').disabled=false;}
}
async function render(candidate,state){
 const {id:responseId,artifactId,sha256,previewPNG}=candidate;
 if(responseId!==state.id||!artifactPattern.test(artifactId)||!digestPattern.test(sha256)||
    typeof previewPNG!=='string'||previewPNG.length>maxPNGBase64||!previewPNG.startsWith('iVBORw0KGgo'))
  throw Error('Invalid concept preview');
 const bytes=Uint8Array.from(atob(previewPNG),char=>char.charCodeAt(0));
 const computed=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),byte=>byte.toString(16).padStart(2,'0')).join('');
 if(computed!==sha256)throw Error('Concept preview integrity changed');
 if(job!==state)return;
 const url=URL.createObjectURL(new Blob([bytes],{type:'image/png'}));
 try{
  const check=new Image();check.src=url;await check.decode();
  if(job!==state)return;
  if(previewURL)URL.revokeObjectURL(previewURL);
  previewURL=url;concept.src=url;concept.hidden=false;id('preview-empty').hidden=true;
  result={responseId,artifactId,sha256};approved=Boolean(candidate.approved);if(approved)gnm.setConcept(result);
  id('preview-kind').textContent=approved?'已选定 · 2D':'待确认 · 2D';
  status('生成好了。看看像不像你，再决定要不要用这版。');
 }finally{if(previewURL!==url)URL.revokeObjectURL(url);}
}
function problem(e){
 return e.status===401||e.status===403?'请先重新登录 Neo Personal。':
  e.status===503?'目前没有可用的 neo/dots 图像席位。照片还在这里，可以稍后重试。':
  '这次没能生成。照片还在这里，可以重试。';
}
async function generate(){
 if(!photo||stream||job||approving||id('generate').disabled)return;
 approved=false;clearResult();
 const state={ctrl:new AbortController(),revision,id:null,key:retryKey??crypto.randomUUID(),style:pickedStyle()};
 retryKey=state.key;job=state;controls();
 status('正在提交照片…');
 try{
  const still=await new Promise(resolve=>reference.toBlob(resolve,'image/png'));
  if(!still||job!==state)return;
  const encoded=await pngBase64(still);
  if(job!==state)return;
  const receipt=await call('generate',{pngBase64:encoded,...state.style},state.ctrl.signal,state.key);
  if(!responsePattern.test(receipt.id))throw Error('Invalid response receipt');
  // If the user cleared during submission, use the receipt only to cancel.
  if(job!==state){void fetch(apiPath('cancel'),args('cancel',{responseId:receipt.id})).catch(()=>{});return;}
  state.id=receipt.id;const start=Date.now();status('等 neo/dots 领取任务…');
  while(job===state&&Date.now()-start<deadlineMs){
   await pause(1500);if(job!==state)return;
   const data=await call('status',{responseId:state.id},state.ctrl.signal);
   if(job!==state)return;
   if(data.status==='completed'){await render(data,state);if(job===state)retryKey=null;return;}
   if(['failed','cancelled','requires_action','incomplete'].includes(data.status)){
    retryKey=null;status('这次没能完成出图。照片还在这里，可以重试。');return;
   }
   if(data.status==='in_progress')status('neo/dots 正在处理 Q 版任务…');
  }
  if(job===state){retryKey=null;cancelJob();status('出图超时。照片还在这里，可以重试。');}
 }catch(e){if(job===state&&!state.ctrl.signal.aborted)status(problem(e));}
 finally{if(job===state){job=null;controls();}else if(!job)controls();}
}
async function approve(){
 if(!result||job||approved||approving)return;
 const key=result;approving=true;controls();
 try{
  const r=await call('approve',key);
  if(result!==key)return;
  if(r.status!=='owner-approved-2d'||r.artifactId!==key.artifactId||r.sha256!==key.sha256)throw Error('Invalid approval receipt');
  approved=true;id('preview-kind').textContent='已选定 · 2D';
  gnm.setConcept(key);status('已选定这一张。可以在第 3 步手动生成 3D 预览。');
 }catch(e){if(result===key)status(problem(e));}
 finally{approving=false;controls();}
}
id('camera').addEventListener('click',startCamera);
id('stop').addEventListener('click',()=>{stopCamera();status('摄像头已关闭。');});
id('shoot').addEventListener('click',()=>{
 if(!stream||!video.videoWidth||!video.videoHeight){status('摄像头还没准备好。');return;}
 revision++;drawSquare(video,video.videoWidth,video.videoHeight);finish('已拍照。点「生成 Q 版」继续。');
});
id('upload').addEventListener('change',async(event)=>{
 const file=event.currentTarget.files?.[0];event.currentTarget.value='';
 if(!file)return;
 if(!mime.test(file.type)||file.size>20*1024*1024){status('请选择 20 MB 以内的常见格式照片。');return;}
 const self=++revision;cancelJob();stopCamera();const url=URL.createObjectURL(file);
 try{
  const source=new Image();source.src=url;await source.decode();
  if(self!==revision)return;
  drawSquare(source,source.naturalWidth,source.naturalHeight);finish('已选图。点「生成 Q 版」继续。');
 }catch{if(self===revision)status('浏览器开不了这张照片，可以转成 JPG 或 PNG 再试。');}
 finally{URL.revokeObjectURL(url);}
});
id('style').addEventListener('change',()=>{retryKey=null;controls();});
id('custom-style').addEventListener('input',()=>{retryKey=null;controls();});
id('generate').addEventListener('click',generate);
id('approve').addEventListener('click',approve);
id('clear').addEventListener('click',()=>{clearPhoto();status('已清除本页的照片和预览。');});
document.addEventListener('visibilitychange',()=>{
 if(document.hidden&&(stream||id('camera').disabled)){stopCamera();status('摄像头已关闭。');}
});
window.addEventListener('pagehide',()=>clearPhoto(true));
controls();
