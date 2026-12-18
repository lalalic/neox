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

const nativePort=Number(process.argv[2]), host='my.neo.qili2.com';
assert.ok(nativePort>0 && nativePort<65536);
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
   if(headers['content-security-policy'])headers['content-security-policy']=headers['content-security-policy'].replace(
    'connect-src https://'+host+'/sprite-studio/api/cutout',
    'connect-src https://'+host+':'+proxy.address().port+'/sprite-studio/api/cutout');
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
 const unsupported=await js("!navigator.mediaDevices?.getUserMedia");
 assert.equal(unsupported,false);
 const samples=await js("Array.from(document.querySelectorAll('.style-card')).map(e=>({title:e.querySelector('strong').textContent.trim(),sprite:e.querySelector('use').getAttribute('href')}))");
 assert.deepEqual(samples,['Neo 原版','黏土','漫画'].map(title=>({title,sprite:'#style-sprite-shape'})));
 assert.equal(await js("document.querySelector('#result').hidden"),true);
 await js("document.querySelector('input[value=ink]').click()");
 assert.equal(await js("document.querySelector('input[value=ink]').checked"),true);
 assert.equal(await js("(async()=>{try{const m=await navigator.mediaDevices.getUserMedia({audio:true});m.getTracks().forEach(t=>t.stop());return 'opened';}catch(e){return e.name;}})()"),'NotAllowedError');
 await js("document.querySelector('#camera').click()");
 const evidence=await until(()=>js("(()=>{const video=document.querySelector('#video');return video.videoWidth?{w:video.videoWidth,h:video.videoHeight,tracks:video.srcObject.getTracks().map(t=>t.kind)}:null})()"),'actual fake-camera video frames');
 assert.ok(evidence.w>100&&evidence.h>100);assert.deepEqual(evidence.tracks,['video']);
 await js("window.fixtureTracks=document.querySelector('#video').srcObject.getTracks();document.querySelector('#shoot').click()");
 await until(()=>js("!document.querySelector('#result').hidden"),'rendered Canvas');
 const capture=await js("(()=>{const v=document.querySelector('#video'),r=document.querySelector('#result'),pix=r.getContext('2d').getImageData(0,0,480,480).data;let varied=false;for(let i=4;i<pix.length;i+=4)if(pix[i]!==pix[0]||pix[i+1]!==pix[1]||pix[i+2]!==pix[2]){varied=true;break;}return {varied,released:v.srcObject===null&&window.fixtureTracks.every(t=>t.readyState==='ended')};})()");
 assert.deepEqual(capture,{varied:true,released:true});
 const beforeStyle=await js("document.querySelector('#result').toDataURL()");
 await js("document.querySelector('input[value=soft]').click()");
 assert.notEqual(await js("document.querySelector('#result').toDataURL()"),beforeStyle,'style changes the processed pixels');
 for(const asset of ['style.css','studio.mjs','cartoon.mjs'])assert.ok(seen.some(([m,url,s])=>m==='GET'&&url==='/sprite-studio/'+asset&&s===200),asset);
 assert.equal(seen.filter(([m])=>m==='POST').length,1,'only fixture login may POST before opt-in; no photo/media sent');
 await js("document.querySelector('#cutout-opt-in').click()");
 await js("document.querySelector('#demo').click()");
 try {
  await until(()=>js("document.querySelector('#result').parentElement.classList.contains('has-transparency')"),'automatic synthetic cutout after opt-in');
 } catch(err) {throw Error(JSON.stringify({error:err.message,seen,status:await js("document.querySelector('#status').textContent")}));}
 const alpha=await js("(()=>{const x=document.querySelector('#result').getContext('2d').getImageData(0,0,480,480).data;let clear=0,solid=0;for(let i=3;i<x.length;i+=4){if(x[i]<16)clear++;else if(x[i]>239)solid++;}return {clear,solid};})()");
 assert.ok(alpha.clear>10000&&alpha.solid>10000,'transparent background and opaque subject');
 assert.deepEqual(seen.filter(([m,path])=>m==='POST'&&path!=='/personal/login'),[
  ['POST','/sprite-studio/api/cutout',200]
 ]);
 await js("document.querySelector('#clear').click()");
 assert.equal(await js("document.querySelector('#result').hidden"),true);
 console.log('PASS: Chromium signed in, refused mic, captured fake video frames, rendered Canvas and released the track, then removed the synthetic background only after opt-in.');
}finally{
 ws?.close();if(browser)try{process.kill(-browser.pid,'SIGTERM');}catch{}
 proxy?.closeAllConnections();proxy?.close();await delay(220);fs.rmSync(temp,{recursive:true,force:true});
}
