// Actual Chromium with a synthetic camera against the isolated signed-in NeoY route.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFileSync,spawn} from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import {createHash,createPublicKey} from 'node:crypto';

const nativePort=Number(process.argv[2]), camera=process.argv[3], host='my.neo.qili2.com';
assert.ok(nativePort>0 && nativePort<65536);
assert.ok(camera?.endsWith('.y4m')&&fs.statSync(camera).isFile(),'synthetic Y4M input required');
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'neo-sprite-camera-fixture-'));
const certPath=path.join(temp,'cert.pem'), keyPath=path.join(temp,'key.pem');
const profile=path.join(temp,'chrome');
const chrome='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
let proxy,browser,ws;
const delay=ms=>new Promise(r=>setTimeout(r,ms));
async function until(fn,label) {
 for(let i=0;i<150;i++){try{const value=await fn();if(value)return value;}catch{}await delay(70);}
 throw new Error('Timed out waiting for '+label);
}
try{
 execFileSync('/usr/bin/openssl',['req','-new','-newkey','rsa:2048','-nodes','-x509','-keyout',keyPath,
 '-out',certPath,'-days','1','-subj','/CN='+host],{stdio:'ignore'});
 const cert=fs.readFileSync(certPath), seen=[];
 proxy=https.createServer({cert,key:fs.readFileSync(keyPath)},(req,res)=>{
  const headers={...req.headers,host,'cf-ray':'fixture-sprite-camera-only'};
  if(headers.origin?.startsWith('https://'+host+':'))headers.origin='https://'+host;
  const upstream=http.request({host:'127.0.0.1',port:nativePort,path:req.url,method:req.method,headers},r=>{
   seen.push([req.method,req.url,r.statusCode]);
   const headers={...r.headers};
   if(headers['content-security-policy'])for(const endpoint of ['cutout','face-fit']){
    headers['content-security-policy']=headers['content-security-policy'].replace(
     'https://'+host+'/sprite-studio/api/'+endpoint,
     'https://'+host+':'+proxy.address().port+'/sprite-studio/api/'+endpoint);
   }
   res.writeHead(r.statusCode,headers);r.pipe(res);
  });
  upstream.on('error',()=>res.writeHead(502).end());req.pipe(upstream);
 });
 proxy.listen(0,'127.0.0.1');await once(proxy,'listening');
 const base='https://'+host+':'+proxy.address().port;
 const spki=createHash('sha256').update(createPublicKey(cert).export({type:'spki',format:'der'})).digest('base64');
 browser=spawn(chrome,['--headless=new','--disable-background-networking','--no-proxy-server','--no-first-run',
  '--no-default-browser-check','--host-resolver-rules=MAP '+host+' 127.0.0.1','--ignore-certificate-errors-spki-list='+spki,
  '--use-fake-device-for-media-stream','--use-fake-ui-for-media-stream','--remote-debugging-port=0',
  '--use-file-for-fake-video-capture='+camera,'--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader',
  '--user-data-dir='+profile,base+'/sprite-studio/'],{detached:true,stdio:'ignore'});
 const port=(await until(()=>fs.readFileSync(path.join(profile,'DevToolsActivePort'),'utf8'),'isolated Chrome')).split('\n')[0];
 const tab=await until(async()=> (await (await fetch('http://127.0.0.1:'+port+'/json/list')).json()).find(t=>t.url.startsWith(base)),'fixture tab');
 ws=new WebSocket(tab.webSocketDebuggerUrl);await once(ws,'open');
 let id=0;const callbacks=new Map();
 ws.onmessage=e=>{const x=JSON.parse(e.data);callbacks.get(x.id)?.(x);callbacks.delete(x.id);};
 const cdp=(method,params={})=>new Promise((resolve,reject)=>{
  const next=++id,timer=setTimeout(()=>{callbacks.delete(next);reject(new Error('CDP deadline: '+method));},4000);
  callbacks.set(next,value=>{clearTimeout(timer);if(value.error)reject(new Error(value.error.message));else resolve(value.result);});
  ws.send(JSON.stringify({id:next,method,params}));
 });
 const js=async expression=>{
  const r=await cdp('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true,userGesture:true});
  if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description??r.exceptionDetails.text);
  return r.result?.value;
 };
 await until(()=>js("!!document.querySelector('input[name=code]')"),'Neo Personal sign-in');
 assert.ok(seen.some(([,url,status])=>url==='/sprite-studio/'&&status===303));
 await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit()");
 await until(()=>js("!!document.querySelector('#camera')&&window.isSecureContext"),'authenticated secure studio');
 await cdp('Emulation.setDeviceMetricsOverride',{width:1240,height:920,deviceScaleFactor:1,mobile:false});
 assert.equal(await js("!navigator.mediaDevices?.getUserMedia"),false);
 await until(()=>js("document.readyState==='complete' && !document.querySelector('#rotate')?.disabled && !document.querySelector('#avatar')?.hidden"),'3D preview');
 assert.equal(await js("(async()=>{try{const m=await navigator.mediaDevices.getUserMedia({audio:true});m.getTracks().forEach(t=>t.stop());return 'opened';}catch(e){return e.name;}})()"),'NotAllowedError');
 const snapshot=async()=>{
  const clip=await js("(()=>{const r=document.querySelector('#avatar').getBoundingClientRect();return {x:r.x+scrollX,y:r.y+scrollY,width:r.width,height:r.height,scale:1};})()");
  const result=await cdp('Page.captureScreenshot',{format:'png',captureBeyondViewport:true,clip});
  return createHash('sha256').update(result.data,'base64').digest('hex');
 };
 const sample=await snapshot();
 await js("document.querySelector('#camera').click()");
 const evidence=await until(()=>js("(()=>{const v=document.querySelector('#video');return v.videoWidth?{w:v.videoWidth,h:v.videoHeight,tracks:v.srcObject.getTracks().map(t=>t.kind)}:null})()"),'synthetic camera frames');
 assert.equal(evidence.w,480);assert.equal(evidence.h,480);assert.deepEqual(evidence.tracks,['video']);
 await js("window.fixtureTracks=document.querySelector('#video').srcObject.getTracks();document.querySelector('#shoot').click()");
 await until(()=>js("!document.querySelector('#fit').disabled"),'captured photo enables fit');
 const capture=await js("(()=>{const v=document.querySelector('#video'),r=document.querySelector('#reference'),pix=r.getContext('2d').getImageData(0,0,480,480).data;let varied=false;for(let i=4;i<pix.length;i+=4)if(pix[i]!==pix[0]||pix[i+1]!==pix[1]||pix[i+2]!==pix[2]){varied=true;break;}return {varied,released:v.srcObject===null&&window.fixtureTracks.every(t=>t.readyState==='ended')};})()");
 assert.deepEqual(capture,{varied:true,released:true});
 const mediaPosts=()=>seen.filter(([method,path])=>method==='POST'&&path!=='/personal/login');
 assert.deepEqual(mediaPosts(),[],'capturing a frame must not send it');
 await js("document.querySelector('#fit').click()");
 try {
  await until(()=>js("document.querySelector('#preview-kind').textContent.includes('照片拟合')"),'native fitted 3D avatar');
 } catch(err) {throw Error(JSON.stringify({error:err.message,seen,status:await js("document.querySelector('#status').textContent")}));}
 assert.deepEqual(mediaPosts(),[['POST','/sprite-studio/api/face-fit',200]]);
 const fitted=await snapshot();
 assert.notEqual(fitted,sample,'the fitted geometry changes the rendered model');
 await js("document.querySelector('#rotate').value=90;document.querySelector('#rotate').dispatchEvent(new Event('input'))");
 assert.notEqual(await snapshot(),fitted,'a profile view must differ from front');
 await js("document.querySelector('#rotate').value=0;document.querySelector('#rotate').dispatchEvent(new Event('input'));document.querySelector('#motion').click()");
 await delay(370);
 assert.notEqual(await snapshot(),fitted,'the motion demo must move the character');
 for(const asset of ['style.css','studio.mjs','chibi.mjs','chibi-sample.mjs'])
  assert.ok(seen.some(([m,url,s])=>m==='GET'&&url==='/sprite-studio/'+asset&&s===200),asset);
 await js("document.querySelector('#clear').click()");
 assert.equal(await js("document.querySelector('#fit').disabled"),true);
 assert.equal(await snapshot(),sample,'clear restores the unchanged sample');
 await cdp('Emulation.setDeviceMetricsOverride',{width:375,height:800,deviceScaleFactor:1,mobile:true});
 assert.equal(await js("document.documentElement.scrollWidth<=innerWidth"),true);
 console.log('PASS: authenticated Chromium, synthetic camera, native Vision, and rotating 3D. Microphone denied, camera released, exactly one explicit photo POST, independent motion, clear restored sample, mobile layout fit.');
}finally{
 ws?.close();if(browser)try{process.kill(-browser.pid,'SIGTERM');}catch{}
 proxy?.closeAllConnections();proxy?.close();await delay(220);fs.rmSync(temp,{recursive:true,force:true});
}
