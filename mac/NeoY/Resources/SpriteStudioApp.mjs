import sample from './chibi-sample.mjs';
import {createChibiViewer} from './chibi.mjs';

const id=name=>document.getElementById(name);
const video=id('video'),reference=id('reference'),ctx=reference.getContext('2d');
const mime=/^image\/(jpeg|png|webp|avif|heic|heif)$/i;
let viewer=null,stream=null,photo=false,revision=0,cameraRevision=0,pending=null;
const status=message=>{id('status').textContent=message;};
try { viewer=createChibiViewer(id('avatar'));viewer.display(sample); }
catch { viewer=null;id('avatar').hidden=true;id('viewer-unavailable').hidden=false; }
function controls(){
 const on=Boolean(stream);
 id('camera').hidden=on;id('shoot').hidden=!on;id('stop').hidden=!on;
 id('capture').classList.toggle('has-photo',photo&&!on);
 video.hidden=!on;reference.hidden=!photo||on;
 id('clear').disabled=!photo;id('fit').disabled=!viewer||!photo||on||Boolean(pending);
 id('fit').textContent=pending?'生成中…':'生成 3D';
 for(const key of ['rotate','motion','demo'])id(key).disabled=!viewer;
}
function stopCamera(){
 cameraRevision++;
 stream?.getTracks().forEach(track=>track.stop());stream=null;video.srcObject=null;controls();
}
function stopFit(){pending?.abort();pending=null;}
function drawSquare(source,w,h){
 const side=Math.min(w,h);ctx.clearRect(0,0,480,480);
 ctx.drawImage(source,(w-side)/2,(h-side)/2,side,side,0,0,480,480);
}
function setModel(model,label){
 viewer?.display(model);
 id('rotate').value='0';id('angle').textContent='0°';id('preview-kind').textContent=label;
}
function hidePhoto(){
 revision++;photo=false;stopFit();stopCamera();ctx.clearRect(0,0,480,480);
 if(viewer)setModel(sample,'示例 · 3D');
}
function finish(message){
 photo=true;stopFit();stopCamera();
 if(viewer)setModel(sample,'示例 · 3D');
 status(message);
}
async function startCamera(){
 if(!window.isSecureContext||!navigator.mediaDevices?.getUserMedia){status('这里无法打开摄像头，请选择一张照片。');return;}
 stopFit();controls();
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
async function fit(){
 if(!viewer||!photo||stream||pending)return;
 const ctrl=new AbortController(),self=revision;pending=ctrl;controls();status('正在拟合 3D 脸部…');
 const timeout=setTimeout(()=>ctrl.abort('timeout'),24000);
 try{
  const still=await new Promise(resolve=>reference.toBlob(resolve,'image/png'));
  if(self!==revision||ctrl.signal.aborted||!still)return;
  const response=await fetch('./api/face-fit',{method:'POST',body:still,
    mode:'same-origin',credentials:'same-origin',redirect:'error',cache:'no-store',signal:ctrl.signal,
    headers:{'Content-Type':'image/png','X-Neo-Sprite-Processing':'face-fit-v1'}});
  if(self!==revision||ctrl.signal.aborted)return;
  if(response.status===401||response.status===403){status('请重新登录 Neo Personal 后再试。');return;}
  if(response.status===422){status('没找到一张清楚的正脸。请靠近一点、正视镜头，画面里只留一个人。');return;}
  if(!response.ok||response.headers.get('content-type')?.split(';')[0]!=='application/json')throw Error('Face fitting unavailable');
  const model=await response.json();
  if(self!==revision||ctrl.signal.aborted)return;
  setModel(model,'照片拟合 · 3D');
  status('拟合好了。把模型转到侧面看看，或者试试动作。');
 }catch{
  if(self===revision&&(!ctrl.signal.aborted||ctrl.signal.reason==='timeout'))status('这次没能生成。照片仍在本页，可以重试。');
 }finally{
  clearTimeout(timeout);
  if(pending===ctrl){pending=null;controls();}
 }
}
id('camera').addEventListener('click',startCamera);
id('stop').addEventListener('click',()=>{stopCamera();status('摄像头已关闭。');});
id('shoot').addEventListener('click',()=>{
 if(!stream||!video.videoWidth||!video.videoHeight){status('摄像头还没准备好。');return;}
 revision++;drawSquare(video,video.videoWidth,video.videoHeight);finish('已拍照。点「生成 3D」继续。');
});
id('upload').addEventListener('change',async(event)=>{
 const file=event.currentTarget.files?.[0];event.currentTarget.value='';
 if(!file)return;
 if(!mime.test(file.type)||file.size>20*1024*1024){status('请选择 20 MB 以内的 JPG、PNG、WebP、AVIF 或 HEIC 照片。');return;}
 const self=++revision;stopFit();stopCamera();const url=URL.createObjectURL(file);
 try {
  const image=new Image();image.src=url;await image.decode();
  if(self!==revision)return;
  drawSquare(image,image.naturalWidth,image.naturalHeight);finish('已选图。点「生成 3D」继续。');
 } catch{if(self===revision)status('浏览器开不了这张照片。可以转成 JPG 或 PNG 再试。');}
 finally{URL.revokeObjectURL(url);}
});
id('fit').addEventListener('click',fit);
id('clear').addEventListener('click',()=>{hidePhoto();status('照片和拟合结果都已清除。');});
id('demo').addEventListener('click',()=>{stopFit();setModel(sample,'示例 · 3D');controls();status('正在看虚构人物的示例。');});
id('rotate').addEventListener('input',event=>{const angle=event.target.value;viewer?.rotate(angle);id('angle').textContent=angle+'°';});
id('motion').addEventListener('click',()=>{if(!viewer?.animate())status('当前开启了减少动态效果，仍然可以手动旋转。');});
document.addEventListener('visibilitychange',()=>{
 if(!document.hidden)return;
 viewer?.stop();
 if(stream||id('camera').disabled){stopCamera();status('摄像头已关闭。');}
});
window.addEventListener('pagehide',hidePhoto);
controls();
