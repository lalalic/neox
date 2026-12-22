// Browser integration of the real owner sign-in and exact private Swift route.
// Only a generated moving Y4M is used. Chrome's physical devices are disabled.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFileSync,spawn} from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import {createHash,createPublicKey} from 'node:crypto';

const nativePort=Number(process.argv[2]), camera=process.argv[3], output=process.argv[4];
const host='my.neo.qili2.com', entry='/sprite-studio/live/';
assert.ok(nativePort>0&&nativePort<65536);
assert.ok(camera?.endsWith('.y4m')&&fs.statSync(camera).isFile(),'synthetic Y4M required');
assert.ok(path.isAbsolute(output)&&fs.lstatSync(output).isDirectory());
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'neo-studio-live-fixture-'));
const cert=path.join(temp,'cert.pem'), key=path.join(temp,'key.pem'), profile=path.join(temp,'chrome');
const chrome='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
let proxy,browser,ws;
const pause=ms=>new Promise(r=>setTimeout(r,ms));
async function until(p,how,limit=100){
 for(let i=0;i<limit;i++){const v=await p();if(v)return v;await pause(110);}
 throw Error('Timed out: '+how);
}
const seen=[],network=[],errors=[],violations=[];
try{
 execFileSync('/usr/bin/openssl',['req','-new','-newkey','rsa:2048','-nodes','-x509','-keyout',key,
 '-out',cert,'-days','1','-subj','/CN='+host],{stdio:'ignore'});
 proxy=https.createServer({cert:fs.readFileSync(cert),key:fs.readFileSync(key)},(req,res)=>{
  const headers={...req.headers,host,'cf-ray':'fixture-studio-live-only'};
  if(headers.origin?.startsWith('https://'+host+':'))headers.origin='https://'+host;
  const target=http.request({host:'127.0.0.1',port:nativePort,path:req.url,method:req.method,headers},r=>{
   seen.push([req.method,req.url,r.statusCode]);
   const out={...r.headers};
   if(out['content-security-policy'])out['content-security-policy']=out['content-security-policy']
    .replaceAll('https://'+host+entry,'https://'+host+':'+proxy.address().port+entry);
   res.writeHead(r.statusCode,out);r.pipe(res);
  });
  target.on('error',()=>res.writeHead(502).end());req.pipe(target);
 });
 proxy.listen(0,'127.0.0.1');await once(proxy,'listening');
 const base='https://'+host+':'+proxy.address().port;
 const spki=createHash('sha256').update(createPublicKey(fs.readFileSync(cert)).export({type:'spki',format:'der'})).digest('base64');
 browser=spawn(chrome,['--headless=new','--disable-background-networking',
  '--disable-sync','--no-proxy-server','--no-first-run','--no-default-browser-check',
  '--host-resolver-rules=MAP '+host+' 127.0.0.1, MAP * ~NOTFOUND','--ignore-certificate-errors-spki-list='+spki,
  '--use-fake-device-for-media-stream','--use-fake-ui-for-media-stream','--remote-debugging-port=0',
  '--use-file-for-fake-video-capture='+camera,'--user-data-dir='+profile,base+entry],{detached:true,stdio:'ignore'});
 const port=(await until(()=>{try{return fs.readFileSync(path.join(profile,'DevToolsActivePort'),'utf8')}catch{}},'isolated Chrome')).split('\n')[0];
 const tab=await until(async()=> (await (await fetch('http://127.0.0.1:'+port+'/json/list')).json()).find(x=>x.url.startsWith(base)),'isolated tab');
 ws=new WebSocket(tab.webSocketDebuggerUrl);await once(ws,'open');
 let keyId=0;const callbacks=new Map();
 ws.onmessage=ev=>{
  const x=JSON.parse(ev.data);callbacks.get(x.id)?.(x);callbacks.delete(x.id);
  if(x.method==='Network.requestWillBeSent')network.push([x.params.request.method,x.params.request.url]);
  if(x.method==='Runtime.exceptionThrown')errors.push(x.params.exceptionDetails.exception?.description??x.params.exceptionDetails.text);
  if(x.method==='Log.entryAdded'&&x.params.entry.source==='security')violations.push(x.params.entry.text);
 };
 const cdp=(method,params={})=>new Promise((resolve,reject)=>{
  const id=++keyId,timer=setTimeout(()=>{callbacks.delete(id);reject(Error('CDP timeout '+method));},6000);
  callbacks.set(id,x=>{clearTimeout(timer);if(x.error)reject(Error(x.error.message));else resolve(x.result);});
  ws.send(JSON.stringify({id,method,params}));
 });
 const js=async expression=>{
  const r=await cdp('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true,userGesture:true});
  if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description??r.exceptionDetails.text);
  return r.result?.value;
 };
 await cdp('Runtime.enable');await cdp('Network.enable');await cdp('Log.enable');
 await until(()=>js("!!document.querySelector('input[name=code]')"),'Neo sign-in');
 assert.ok(seen.some(([,p,status])=>p===entry&&status===303),'anonymous camera page must redirect');
 await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit()");
 await until(()=>js("!!document.querySelector('#start')&&window.isSecureContext"),'signed secure camera page');
 await cdp('Emulation.setDeviceMetricsOverride',{width:1240,height:900,deviceScaleFactor:1,mobile:false});
 assert.equal(await js("document.querySelector('#input').srcObject"),null);
 assert.equal(await js("document.querySelector('#stop').disabled"),true);
 assert.equal(await js("document.permissionsPolicy?.allowsFeature('microphone') ?? document.featurePolicy.allowsFeature('microphone')"),false);
 await js(`(()=>{
   const camera=document.getElementById('input'), frame=document.getElementById('frame'), canvas=document.getElementById('head');
   const times=[.75,1.4,1.85,2.45,3.2,3.8,4.2,4.66,4.84,5.26,5.72,6.12];
   const state=window.qa={frames:[],shapes:[],tracks:[],expressions:[],initial:performance.now(),errors:[]};
   window.addEventListener('securitypolicyviolation',e=>state.errors.push(e.effectiveDirective+' '+e.blockedURI));
   const get=navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
   navigator.mediaDevices.getUserMedia=async opts=>{state.constraint=opts;const m=await get(opts);state.tracks=m.getTracks();return m;};
   frame.addEventListener('neo-render-frame',event=>{
    state.frames.push([performance.now(),event.detail.cpuMs,camera.currentTime]);
    if(times.length && camera.currentTime>=times[0]){
      times.shift();
      const capture=document.createElement('canvas');capture.width=camera.videoWidth;capture.height=camera.videoHeight;
      const cx=capture.getContext('2d');cx.drawImage(camera,0,0);
      state.expressions.push({at:camera.currentTime,pixels:cx.getImageData(0,0,capture.width,capture.height)});
    }
    if(state.frames.length%8||!canvas.width||!canvas.height)return;
    const gl=canvas.getContext('webgl2')??canvas.getContext('webgl');
    if(!gl)return;
    const p=new Uint8Array(canvas.width*canvas.height*4);
    gl.readPixels(0,0,canvas.width,canvas.height,gl.RGBA,gl.UNSIGNED_BYTE,p);
    let min=canvas.width,max=0,bottom=canvas.height,top=0,count=0;
    for(let y=0;y<canvas.height;y+=3)for(let x=0;x<canvas.width;x+=3)if(p[(y*canvas.width+x)*4+3]>225){
      min=Math.min(min,x);max=Math.max(max,x);bottom=Math.min(bottom,y);top=Math.max(top,y);count++;
    }
    if(count>0)state.shapes.push({x:(min+max)/2,w:max-min,h:top-bottom,count,videoT:camera.currentTime});
   });return true;
 })()`);
 assert.equal(await js("window.qa.tracks.length"),0);
 await js("document.querySelector('#start').click()");
 try{
  await until(()=>js("window.qa.frames.length>60 && window.qa.shapes.length>7"),'genuinely tracked moving frames',180);
 }catch(e){
  throw Error(e.message+' '+JSON.stringify({seen,security:violations,runtime:errors,page:await js(`({status:document.querySelector('#status').textContent,msg:window.qa.errors,frames:window.qa.frames.length,shapes:window.qa.shapes.length,camera:document.querySelector('#input').videoWidth})`)}));
 }
 await until(()=>js("document.querySelector('#frame').dataset.show==='true' && window.qa.shapes.length>12"),'drawable overlay');
 const centered=await js(`(()=>{const f=document.querySelector('#frame').getBoundingClientRect();
 const p=document.querySelector('#picture').getBoundingClientRect(),b=document.querySelector('#backdrop').getBoundingClientRect();
 return {f:[f.left,f.right],p:[p.left,p.right],b:[b.left,b.right]};})()`);
 assert.ok(Math.abs((centered.f[0]+centered.f[1]-centered.b[0]-centered.b[1])/2)<2,'canvas display centered '+JSON.stringify(centered));
 const capture=await cdp('Page.captureScreenshot',{format:'png',fromSurface:true});
 fs.writeFileSync(path.join(output,'studio-live-desktop.png'),Buffer.from(capture.data,'base64'),{mode:0o600});
 const proof=await js(`(()=>{
   const q=window.qa; const end=q.frames.at(-1)[0], begin=q.frames.findIndex(v=>v[0]>=end-2200);
   const sample=q.frames.slice(Math.max(0,begin));
   const timings=sample.map(x=>x[1]).sort((a,b)=>a-b);
   return {n:q.frames.length, trackedFPS:(sample.length-1)*1000/(sample.at(-1)[0]-sample[0][0]),
    medianMs:timings[Math.floor(timings.length/2)],p95Ms:timings[Math.floor(timings.length*.95)],
    shapes:q.shapes, errors:q.errors, audio:q.constraint.audio, tracks:q.tracks.map(t=>t.kind),
    gpu:(()=>{const gl=document.querySelector('#head').getContext('webgl2');const p=gl?.getExtension('WEBGL_debug_renderer_info');
    return p?gl.getParameter(p.UNMASKED_RENDERER_WEBGL):null;})()};
 })()`);
 assert.equal(proof.audio,false);assert.deepEqual(proof.tracks,['video']);assert.deepEqual(proof.errors,[]);
 assert.ok(proof.shapes.every(x=>x.w>55&&x.h>65&&x.count>400),'large opaque 3D replacement visible');
 assert.ok(Math.max(...proof.shapes.map(x=>x.x))-Math.min(...proof.shapes.map(x=>x.x))>40,'rendered head follows lateral movement');
 await until(()=>js("window.qa.expressions.length>=11"),'captured synthetic pose/expression variety',100);
 await until(()=>js("document.querySelector('#frame').dataset.show==='false' && document.querySelector('#status').textContent.includes('正对')"),'tracked face loss blanks preview',100);
 await cdp('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
 await until(()=>js("document.querySelector('#frame').dataset.show==='true'"),'face reacquired on phone layout',120);
 const narrow=await js(`(()=>{const {width}=document.querySelector('#frame').getBoundingClientRect();
 const canvas=document.querySelector('#head').getBoundingClientRect();
 return {width,widthFits:document.documentElement.scrollWidth<=innerWidth,overlayFits:Math.abs(canvas.width-width)<2};})()`);
 assert.ok(narrow.width>275&&narrow.widthFits&&narrow.overlayFits,'mobile layout fits viewport');
 fs.writeFileSync(path.join(output,'studio-live-mobile.png'),
  Buffer.from((await cdp('Page.captureScreenshot',{format:'png',fromSurface:true})).data,'base64'),{mode:0o600});
 await js("document.querySelector('#stop').click()");
 assert.deepEqual(await js("({ended:window.qa.tracks.every(t=>t.readyState==='ended'),detached:document.querySelector('#input').srcObject===null,visible:document.querySelector('#frame').dataset.show})"),{ended:true,detached:true,visible:'false'});
 const n=await js('window.qa.frames.length');await pause(230);assert.equal(await js('window.qa.frames.length'),n);
 const expressions=await js(`(async()=>{
   const {createTracker,measurements}=await import('/sprite-studio/live/tracking.mjs');
   const {faceRenderer}=await import('/sprite-studio/live/avatar.mjs');
   const engine=await createTracker(), work=document.createElement('canvas'), rig=faceRenderer(work);
   try {
     await engine.setOptions({runningMode:'IMAGE'});
     const cv=document.createElement('canvas');
     return window.qa.expressions.map(({at,pixels},i)=>{
       cv.width=pixels.width;cv.height=pixels.height;cv.getContext('2d').putImageData(pixels,0,0);
       const f=measurements(engine.detect(cv));
       if(!f)return null;
       const x=rig.draw(f,pixels.width,pixels.height,i*400+1);
       return x?{...x,at,input:f}:null;
     }).filter(Boolean).map((value,i,all)=>{
       const {input,...stats}=value;
       if(i!==all.length-1)return stats;
       // Renderer endpoint check with a known control vector. Actual fixture
       // tracking ranges are checked independently below.
       const open=rig.draw({...input,jaw:1,blinkL:1,blinkR:1},480,360,100000);
       const closed=rig.draw({...input,jaw:0,blinkL:0,blinkR:0},480,360,100400);
       return {...stats,rigExtremes:{
         eyesClose:open.eyeShapesClosed.every(Boolean),eyesOpen:closed.eyeShapesClosed.every(v=>!v),
         mouthOpens:open.mouthShapeOpen,mouthCloses:!closed.mouthShapeOpen}};
     });
   } finally {engine.close();rig.dispose();}
 })()`);
 assert.ok(expressions.length>=7,'independent model and cartoon validated '+JSON.stringify(expressions));
 const span=key=>Math.max(...expressions.map(r=>r[key]))-Math.min(...expressions.map(r=>r[key]));
 const response={roll:span('roll'),yaw:span('yaw'),jaw:span('jaw'),smile:span('smile'),blinkL:span('blinkL'),blinkR:span('blinkR')};
 assert.ok(response.roll>.20&&response.yaw>.08&&response.jaw>.055,'actual fixture drives head roll and mouth motion: '+JSON.stringify(response));
 // This clip morphs a still: its mild smile/eyelid signals are real but
 // should not be presented as a benchmark of natural human expressions.
 assert.ok(response.smile>.03&&(response.blinkL>.035||response.blinkR>.035),'actual fixture changes smile and eyelid signals: '+JSON.stringify(response));
 assert.deepEqual(expressions.at(-1).rigExtremes,{eyesClose:true,eyesOpen:true,mouthOpens:true,mouthCloses:true});
 assert.equal(seen.filter(([m,p])=>m==='POST'&&p!=='/personal/login').length,0);
 assert.deepEqual(network.filter(([,url])=>!url.startsWith(base)&&!url.startsWith('data:')),[]);
 assert.ok(seen.some(([m,p,s])=>m==='GET'&&p===entry+'face.task'&&s===200));
 assert.ok(seen.some(([m,p,s])=>m==='GET'&&p.endsWith('.wasm')&&s===200));
 assert.deepEqual(errors,[]);
 const result={...proof,narrow,centered,expressions:response,networkRequests:network.length,mediaUploads:0};
 fs.writeFileSync(path.join(output,'studio-live-e2e.json'),JSON.stringify(result,null,2),{mode:0o600});
 console.log('PASS: signed live camera head '+JSON.stringify({...result,shapes:result.shapes.length}));
}finally{
 try{ws?.close()}catch{}
 if(proxy)await new Promise(r=>proxy.close(r));
 if(browser?.pid)try{process.kill(-browser.pid,'SIGTERM')}catch{}
 if(browser?.pid && browser.exitCode===null)await Promise.race([once(browser,'exit'),pause(3000)]);
 fs.rmSync(temp,{recursive:true,force:true,maxRetries:3});
}
