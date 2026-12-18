import {cartoonize} from './cartoon.mjs';
const byId=id=>document.getElementById(id);
const video=byId('video'), reference=byId('reference'),result=byId('result'),thumb=byId('thumb');
const canvasCtx=reference.getContext('2d',{willReadFrequently:true}),optIn=byId('cutout-opt-in');
optIn.checked=false;
const mime=/^image\/(jpeg|png|webp|avif|heic|heif)$/i;
let stream=null, revision=0, cameraRevision=0, photo=null, backgroundRequest=null, transparent=false;
const status=(message)=>{byId('status').textContent=message;};
const controls=()=>{
 const cameraOn=Boolean(stream),has=Boolean(photo);
 byId('camera').hidden=cameraOn;byId('shoot').hidden=!cameraOn;byId('stop').hidden=!cameraOn;
 byId('capture').classList.toggle('has-photo',has&&!cameraOn);
 video.hidden=!cameraOn;reference.hidden=!has||cameraOn;result.hidden=!has;thumb.hidden=!has;byId('empty').hidden=has;
 ['clear','download'].forEach(id=>{byId(id).disabled=!has;});
};
function stopCamera(){
 cameraRevision++;
 stream?.getTracks().forEach(t=>t.stop());stream=null;video.srcObject=null;controls();
}
function drawSquare(source,w,h){
 const side=Math.min(w,h);canvasCtx.clearRect(0,0,480,480);
 canvasCtx.drawImage(source,(w-side)/2,(h-side)/2,side,side,0,0,480,480);
}
function render(){
 if(!photo)return;
 const style=document.querySelector('input[name=style]:checked').value;
 const pixels=cartoonize(photo.data,480,480,style);
 result.getContext('2d').putImageData(new ImageData(pixels,480,480),0,0);
 const thumbCtx=thumb.getContext('2d');thumbCtx.clearRect(0,0,72,72);thumbCtx.drawImage(result,0,0,72,72);
 result.parentElement.classList.toggle('has-transparency',transparent);
}
function stopBackground(){
 backgroundRequest?.abort();backgroundRequest=null;
}
function finish(message){
 stopBackground();
 photo=canvasCtx.getImageData(0,0,480,480);transparent=false;
 stopCamera();render();status(message);
 if(optIn.checked)void removeBackground(revision);
}
async function removeBackground(self){
 const controller=new AbortController();backgroundRequest=controller;
 status('正在通过你的 Neo Master 去背景…');
 let url;
 try{
  const still=await new Promise(resolve=>reference.toBlob(resolve,'image/png'));
  if(!still||self!==revision||controller.signal.aborted)return;
  const response=await fetch('./api/cutout',{method:'POST',body:still,mode:'same-origin',credentials:'same-origin',
   cache:'no-store',redirect:'error',headers:{'Content-Type':'image/png','X-Neo-Sprite-Processing':'cutout-v1'},signal:controller.signal});
  if(self!==revision||controller.signal.aborted)return;
  if(response.status===401||response.status===403){status('登录已失效，保留了本机预览。重新登录后可以再试。');return;}
  if(response.status===422){status('没能识别出一个清楚的主体，保留了原图。可以换个背景再拍一次。');return;}
  if(!response.ok||response.headers.get('content-type')!=='image/png')throw new Error('Cutout unavailable');
  url=URL.createObjectURL(await response.blob());
  const image=new Image();image.src=url;await image.decode();
  if(self!==revision||controller.signal.aborted)return;
  if(image.naturalWidth!==480||image.naturalHeight!==480)throw new Error('Unexpected size');
  const output=document.createElement('canvas');output.width=480;output.height=480;
  const ctx=output.getContext('2d');ctx.drawImage(image,0,0);
  const next=ctx.getImageData(0,0,480,480);
  let clear=false,solid=false;
  for(let i=3;i<next.data.length&&!(clear&&solid);i+=4){clear ||= next.data[i]<16;solid ||= next.data[i]>239;}
  if(!clear||!solid)throw new Error('No validated transparency');
  photo=next;transparent=true;render();
  status('背景已去除。可切换画风或下载透明 PNG。');
 }catch{
  if(self===revision&&!controller.signal.aborted)status('去背景暂时不可用，已保留本机预览。');
 }finally{
  if(url)URL.revokeObjectURL(url);
  if(backgroundRequest===controller)backgroundRequest=null;
 }
}
async function startCamera(){
 if(!window.isSecureContext||!navigator.mediaDevices?.getUserMedia){
  status('这个浏览器环境无法打开摄像头。请用 HTTPS 打开页面，或上传照片。');return;
 }
 stopBackground();
 const self=++cameraRevision;byId('camera').disabled=true;status('等待浏览器授权…');
 try{
  const camera=await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:'user'},width:{ideal:960},height:{ideal:960}},audio:false});
  if(self!==cameraRevision||document.hidden){camera.getTracks().forEach(t=>t.stop());return;}
  stream=camera;video.srcObject=camera;controls();
  camera.getVideoTracks().forEach(t=>t.addEventListener('ended',()=>{if(stream===camera){stopCamera();status('摄像头已断开。可以重试或上传照片。');}}));
  await video.play();
  if(stream===camera)status('拍照后摄像头会自动关闭。');
 }catch(error){
  if(self!==cameraRevision)return;
  stopCamera();status(error.name==='NotAllowedError'?'摄像头未获授权。可在浏览器设置允许，或上传照片。':error.name==='NotFoundError'?'没有检测到摄像头。请上传照片。':'摄像头打不开，可能正在使用。请重试或上传照片。');
 }finally{byId('camera').disabled=false;}
}
byId('camera').addEventListener('click',startCamera);
byId('stop').addEventListener('click',()=>{stopCamera();status('摄像头已关闭。');});
byId('shoot').addEventListener('click',()=>{
 if(!stream||!video.videoWidth||!video.videoHeight){status('摄像头还未准备好。');return;}
 revision++;drawSquare(video,video.videoWidth,video.videoHeight);finish('已拍照，摄像头已关闭。');
});
byId('upload').addEventListener('change',async(event)=>{
 const input=event.currentTarget,file=input.files?.[0];input.value='';
 if(!file)return;
 if(!mime.test(file.type)||file.size>20*1024*1024){status('请选择 20 MB 以内的 JPG、PNG、WebP、AVIF 或系统可解码的 HEIC 照片。');return;}
 const self=++revision;stopBackground();stopCamera();const url=URL.createObjectURL(file);
 try{
  const source=new Image();source.src=url;await source.decode();
  if(self!==revision)return;drawSquare(source,source.naturalWidth,source.naturalHeight);finish('照片已导入。');
 }catch{if(self===revision)status('浏览器无法打开这张照片。请转成 JPG 或 PNG 再试。');}
 finally{URL.revokeObjectURL(url);}
});
function demo(){
 revision++;
 const c=canvasCtx;
 c.fillStyle='#395e53';c.fillRect(0,0,480,480);
 const ellipse=(fill,x,y,a,b)=>{c.beginPath();c.ellipse(x,y,a,b,0,0,Math.PI*2);c.fillStyle=fill;c.fill();};
 ellipse('#88a48b',350,95,130,130);ellipse('#2c3448',240,485,187,115);
 ellipse('#db9268',243,342,53,85);ellipse('#3b2924',240,218,122,146);
 ellipse('#e6aa80',129,254,27,36);ellipse('#e6aa80',352,254,26,37);
 ellipse('#efba93',240,248,107,127);
 c.beginPath();c.moveTo(132,217);c.bezierCurveTo(119,128,170,84,232,83);c.bezierCurveTo(309,81,360,118,358,212);c.bezierCurveTo(295,186,272,152,256,136);c.bezierCurveTo(224,198,164,180,132,217);c.fillStyle='#453026';c.fill();
 ellipse('#513328',199,237,10,13);ellipse('#513328',287,237,10,13);
 c.strokeStyle='#422d26';c.lineWidth=6;c.lineCap='round';c.beginPath();c.moveTo(178,213);c.quadraticCurveTo(198,202,216,208);c.moveTo(269,209);c.quadraticCurveTo(287,201,305,211);c.stroke();
 c.strokeStyle='#985947';c.lineWidth=6;c.beginPath();c.moveTo(211,300);c.quadraticCurveTo(243,322,274,300);c.stroke();
 finish('这是绘制的示例，不是你的照片。');
}
byId('demo').addEventListener('click',demo);
byId('presets').addEventListener('change',render);
byId('download').addEventListener('click',()=>{
 if(!photo)return;const self=revision;
 result.toBlob(blob=>{if(!blob||self!==revision)return;
 const url=URL.createObjectURL(blob),link=document.createElement('a');
 link.href=url;link.download='neo-sprite-cartoon.png';link.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
 },'image/png');
});
function clearPhoto(){
 revision++;photo=null;transparent=false;stopBackground();stopCamera();
 for(const canvas of [reference,result,thumb])canvas.getContext('2d').clearRect(0,0,canvas.width,canvas.height);
 result.parentElement.classList.remove('has-transparency');
 controls();
}
byId('clear').addEventListener('click',()=>{clearPhoto();status('已清除照片和预览。');});
optIn.addEventListener('change',()=>{
 if(optIn.checked)status('已启用。本页之后每次拍摄或选图时，只发送当次选中的一帧。');
 else{stopBackground();status('之后的照片只在此浏览器处理。');}
});
document.addEventListener('visibilitychange',()=>{if(document.hidden&&(stream||byId('camera').disabled)){stopCamera();status('页面不在前台，摄像头已关闭。');}});
window.addEventListener('pagehide',()=>{optIn.checked=false;clearPhoto();});
controls();
