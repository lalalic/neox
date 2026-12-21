// Actual Chromium, NeoY, and Neos loopback processes. The fake worker stages a
// previously generated OpenAI image of the fictional reference; no live seat or provider call.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFileSync,spawn} from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import net from 'node:net';
import {createHash,createPublicKey,randomBytes} from 'node:crypto';

const nativePort=Number(process.argv[2]), camera=process.argv[3], adapterPort=Number(process.argv[4]);
const dots=process.argv[5], centralKeyFile=process.argv[6], syntheticConcept=process.argv[7],host='my.neo.qili2.com';
const handoff=process.argv[8]||null, fixtureUpload=process.argv[9]||null;
const importer=process.env.NEO_DOTS_RUST_STORE;
assert.ok(nativePort>0 && nativePort<65536 && adapterPort>0 && adapterPort<65536);
assert.ok(camera?.endsWith('.y4m')&&fs.statSync(camera).isFile(),'synthetic Y4M input required');
assert.ok(path.isAbsolute(dots)&&fs.statSync(dots).isFile(),'isolated Neos service required');
assert.ok(path.isAbsolute(importer??'')&&fs.statSync(importer).isFile(),'isolated Neos importer required');
assert.ok(path.isAbsolute(centralKeyFile)&&fs.statSync(centralKeyFile).isFile(),'isolated gateway key required');
assert.ok(path.isAbsolute(syntheticConcept)&&fs.statSync(syntheticConcept).isFile(),'fictional hosted PNG required');
if(handoff){
 const st=fs.lstatSync(handoff);
 assert.ok(path.isAbsolute(handoff)&&st.isDirectory()&&st.uid===process.getuid()&&(st.mode&0o077)===0);
}
let expectedConcept=fs.readFileSync(syntheticConcept);
let expectedDigest=createHash('sha256').update(expectedConcept).digest('hex');
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'neo-sprite-camera-fixture-'));
const certPath=path.join(temp,'cert.pem'), keyPath=path.join(temp,'key.pem');
const profile=path.join(temp,'chrome');
const chrome='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
let proxy,browser,ws;
const childProcesses=[];
const delay=ms=>new Promise(r=>setTimeout(r,ms));
async function until(fn,label,attempts=150) {
 for(let i=0;i<attempts;i++){try{const value=await fn();if(value)return value;}catch{}await delay(70);}
 throw new Error('Timed out waiting for '+label);
}
async function freePort(){
 const probe=net.createServer().listen(0,'127.0.0.1');await once(probe,'listening');
 const port=probe.address().port;await new Promise(resolve=>probe.close(resolve));return port;
}
async function prepareDots(){
 const state=path.join(temp,'neos-state');
 fs.mkdirSync(state,{mode:0o700});
 fs.mkdirSync(path.join(state,'uploads'),{mode:0o700});
 const ledger=path.join(state,'fictional-ledger.json'), db=path.join(state,'neos.db');
 fs.writeFileSync(ledger,JSON.stringify({version:2,seats:[]}),{mode:0o600});
 const bridge=randomBytes(24).toString('hex');
 fs.writeFileSync(path.join(state,'bridge.key'),bridge,{mode:0o600});
 fs.writeFileSync(path.join(state,'owner.key'),randomBytes(24).toString('hex'),{mode:0o600});
 execFileSync(importer,['import',ledger,db],{stdio:'ignore'});
 const backend=await freePort(),origin='http://127.0.0.1:'+backend;
 const native=spawn(dots,[state,String(backend),String(adapterPort),centralKeyFile],{
  detached:true,stdio:['ignore','ignore','pipe'],env:{...process.env,NEOS_ENABLE_LOCAL_STUDIO:'1'}
 });
 let nativeErrors='';
 native.stderr.on('data',chunk=>{nativeErrors=(nativeErrors+chunk).slice(-1500)});
 childProcesses.push(native);
 await until(async()=> (await fetch(origin+'/health')).ok,'Neos fixture server');
 const privateCall=(route,body)=>fetch(origin+'/private/'+route,{method:'POST',
  headers:{Authorization:'Dot '+bridge,'Content-Type':'application/json'},body:JSON.stringify(body)});
 const seeded=await privateCall('register',{requestId:'sprite-seed',workers:Array.from({length:5},(_,i)=>
  ({label:'Synthetic '+(i+1),worker:'/root/studio_synthetic_'+i}))});
 assert.equal(seeded.status,200);
 const [worker]= (await seeded.json()).workers;
 const login=await (await fetch(origin+'/owner/login',{method:'POST',
  headers:{Origin:origin,'Content-Type':'application/json'},
  body:JSON.stringify({key:fs.readFileSync(path.join(state,'owner.key'),'utf8')})})).json();
 const owner=(route,body)=>fetch(origin+'/owner/'+route,{method:body?'POST':'GET',
  headers:{Authorization:'Seat '+login.session,...(body?{Origin:origin,'Content-Type':'application/json'}:{})},
  body:body?JSON.stringify(body):undefined});
 const {id:seatId,slot,generation}=(await (await owner('state')).json()).seats[0];
 assert.equal((await owner('mode',{seatId,slot,generation,mode:'api'})).status,200);
 let sequence=0;
 const call=(name,args)=>privateCall('tool',{name,arguments:{
  seatId:worker.seatId,runId:worker.runId,requestId:'studio-worker-'+(++sequence),...args}});
 const idle=await call('dot.ask-questions',{action:'api-poll'});
 assert.equal((await idle.json()).status,'api-idle');

 const route='http://127.0.0.1:'+adapterPort+'/dots/_machine/sprite-concepts';
 await until(async()=> (await fetch(route,{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'})).status===401,'private Studio bridge auth');
 return {call,state,owner,nativeErrors:()=>nativeErrors};
}
try{
 const fixture=await prepareDots();
 execFileSync('/usr/bin/openssl',['req','-new','-newkey','rsa:2048','-nodes','-x509','-keyout',keyPath,
 '-out',certPath,'-days','1','-subj','/CN='+host],{stdio:'ignore'});
 const cert=fs.readFileSync(certPath), seen=[];
 proxy=https.createServer({cert,key:fs.readFileSync(keyPath)},(req,res)=>{
  const headers={...req.headers,host,'cf-ray':'fixture-sprite-camera-only'};
  if(headers.origin?.startsWith('https://'+host+':'))headers.origin='https://'+host;
  const upstream=http.request({host:'127.0.0.1',port:nativePort,path:req.url,method:req.method,headers},r=>{
   seen.push([req.method,req.url,r.statusCode]);
   const headers={...r.headers};
   if(headers['content-security-policy'])headers['content-security-policy']=headers['content-security-policy'].replaceAll(
    'https://'+host+'/sprite-studio/api/','https://'+host+':'+proxy.address().port+'/sprite-studio/api/');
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
 await until(()=>js("document.readyState==='complete' && !!document.querySelector('#generate')"),'Studio concept page');
 assert.equal(await js("(async()=>{try{const m=await navigator.mediaDevices.getUserMedia({audio:true});m.getTracks().forEach(t=>t.stop());return 'opened';}catch(e){return e.name;}})()"),'NotAllowedError');
 assert.equal(await js("document.querySelector('#approve').disabled"),true);
 await js("document.querySelector('#camera').click()");
 const evidence=await until(()=>js("(()=>{const v=document.querySelector('#video');return v.videoWidth?{w:v.videoWidth,h:v.videoHeight,tracks:v.srcObject.getTracks().map(t=>t.kind)}:null})()"),'synthetic camera frames');
 assert.equal(evidence.w,480);assert.equal(evidence.h,480);assert.deepEqual(evidence.tracks,['video']);
 await js("window.fixtureTracks=document.querySelector('#video').srcObject.getTracks();document.querySelector('#shoot').click()");
 await until(()=>js("!document.querySelector('#generate').disabled"),'capturing enables generation');
 const capture=await js("(()=>{const v=document.querySelector('#video'),r=document.querySelector('#reference'),pix=r.getContext('2d').getImageData(0,0,480,480).data;let varied=false;for(let i=4;i<pix.length;i+=4)if(pix[i]!==pix[0]||pix[i+1]!==pix[1]||pix[i+2]!==pix[2]){varied=true;break;}return {varied,released:v.srcObject===null&&window.fixtureTracks.every(t=>t.readyState==='ended')};})()");
 assert.deepEqual(capture,{varied:true,released:true});
 const photoPosts=()=>seen.filter(([m,url])=>m==='POST'&&url==='/sprite-studio/api/concepts');
 assert.deepEqual(photoPosts(),[],'capture alone must not send media');
 if(fixtureUpload){
  const {root}=await cdp('DOM.getDocument',{depth:0});
  const {nodeId}=await cdp('DOM.querySelector',{nodeId:root.nodeId,selector:'#upload'});
  assert.ok(nodeId);
  await cdp('DOM.setFileInputFiles',{nodeId,files:[fixtureUpload]});
  await until(()=>js("document.querySelector('#status').textContent.includes('已选图')"),'browser file selection');
  assert.deepEqual(photoPosts(),[],'file selection alone must not send media');
 }
 assert.deepEqual(await js("Array.from(document.querySelector('#style').options,o=>o.value)"),
  ['comic','animation3d','storybook','pixel','custom']);
 const selectStyle=style=>js("(()=>{const s=document.querySelector('#style');s.value="+
  JSON.stringify(style)+";s.dispatchEvent(new Event('change'));return document.querySelector('#style-note').textContent})()");
 assert.match(await selectStyle('comic'),/描边/);
 assert.match(await selectStyle('animation3d'),/立体/);
 assert.equal(await js("document.querySelector('#custom-style-field').hidden"),true);
 assert.match(await selectStyle('storybook'),/彩铅/);
 assert.match(await selectStyle('pixel'),/网格/);
 assert.match(await selectStyle('custom'),/400/);
 assert.equal(await js("document.querySelector('#custom-style-field').hidden"),false);
 assert.equal(await js("document.querySelector('#generate').disabled"),true,'blank custom style must not generate');
 await js("(()=>{const e=document.querySelector('#custom-style');e.value='Violet risograph, coral accents and warm paper.';e.dispatchEvent(new Event('input'));return true})()");
 assert.equal(await js("document.querySelector('#generate').disabled"),false);
 assert.deepEqual(photoPosts(),[],'style selection alone must not send media');
 // Capture the actual authenticated JSON before the page transforms it into
 // a blob URL. Fetching that blob later is deliberately disallowed by CSP.
 await js("window.fixtureConcept=null; const nativeFetch=window.fetch.bind(window); window.fetch=async (...args)=>{const res=await nativeFetch(...args); if(String(args[0]).endsWith('/concepts/status')&&res.ok){const data=await res.clone().json();if(data.status==='completed')window.fixtureConcept=data;}return res;}; true");
 await js("document.querySelector('#generate').click()");
 let queued;
 try{queued=await until(()=>photoPosts().find(([,p,n])=>n===202),'owner-only concept receipt')}
 catch(e){throw Error(e.message+' '+JSON.stringify({photo:photoPosts(),native:fixture.nativeErrors(),
  browser:await js("document.querySelector('#status').textContent")}));}
 assert.deepEqual(queued,['POST','/sprite-studio/api/concepts',202]);
 assert.equal(await js("document.querySelector('#approve').disabled"),true,'receipt is not a concept');
 const {job}=await (await fixture.call('dot.ask-questions',{action:'api-poll'})).json();
 assert.match(job.responseId,/^resp_dots_[0-9a-f]{48}$/);
 assert.ok(!Object.hasOwn(job,'photo')&&!Object.hasOwn(job,'concept'),'standard job, not legacy Studio envelope');
 const state=fs.realpathSync(fixture.state), scope=job.referenceAuthorization;
 const source=scope.sourcePath, output=scope.outputPath;
 assert.equal(scope.responseId,job.responseId);
 assert.equal(scope.action,'openai-concept-generate-v1');
 assert.equal(scope.provider,'openai-imagegen');
 assert.equal(path.dirname(source),path.join(state,'sprite-photo-jobs'));
 assert.equal(path.dirname(output),path.join(state,'sprite-concept-work'));
 assert.equal(fs.statSync(source).mode&0o777,0o600);
 assert.equal(createHash('sha256').update(fs.readFileSync(source)).digest('hex'),scope.sha256);
 assert.ok(job.input.includes(source)&&job.input.includes(output),'one ordinary absolute-path prompt');
 assert.match(job.input,/roughly three heads tall/);
 assert.match(job.input,/Keep the person recognizable/);
 assert.match(job.input,/Violet risograph, coral accents and warm paper/);
 assert.match(scope.styleFingerprint,/^[a-f0-9]{64}$/);
 // This is the previously observed real hosted output, injected here in place
 // of a live native worker/image-tool call. No actual account seat is used.
 if(handoff){
  // Test-only handoff from this disposable Dots lease to a native Dot with an
  // actual OpenAI image tool. Never enabled in a production service.
  fs.writeFileSync(path.join(handoff,'fixture-request.json'),
   JSON.stringify({source,output,sourceSHA256:scope.sha256,responseId:job.responseId}),{flag:'wx',mode:0o600});
  await until(()=>fs.existsSync(path.join(handoff,'fixture-ready')), 'native Dot hosted synthetic output',3600);
  expectedConcept=fs.readFileSync(output);
  expectedDigest=createHash('sha256').update(expectedConcept).digest('hex');
 }else{
  fs.copyFileSync(syntheticConcept,output,fs.constants.COPYFILE_EXCL);
  fs.chmodSync(output,0o600);
 }
 const finish=await fixture.call('dot.report',{api:{responseId:job.responseId,leaseId:job.leaseId,
  kind:'completed',text:JSON.stringify({output_path:output,mime_type:'image/png',
   width:expectedConcept.readUInt32BE(16),height:expectedConcept.readUInt32BE(20),sha256:expectedDigest})}});
 assert.equal(finish.status,200,await finish.text().catch(()=>''));
 await until(()=>js("!document.querySelector('#approve').disabled && !document.querySelector('#concept').hidden"),'approved-source candidate display');
 assert.equal(fs.existsSync(source),false);
 assert.equal(fs.existsSync(output),false);
 assert.equal(await js("document.querySelector('#concept').naturalWidth"),expectedConcept.readUInt32BE(16));
 assert.equal(await js("document.querySelector('#concept').naturalHeight"),expectedConcept.readUInt32BE(20));
 const got=await js("(async()=>Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',Uint8Array.from(atob(window.fixtureConcept.previewPNG),c=>c.charCodeAt(0)))),b=>b.toString(16).padStart(2,'0')).join(''))()");
 assert.equal(got,expectedDigest);
 assert.equal(seen.some(([m,p])=>m==='POST'&&p==='/sprite-studio/api/concepts/approve'),false);
 const gnmQA=process.env.NEO_SPRITE_STUDIO_QA_GNM==='1';
 const appearanceQA=gnmQA&&process.env.NEO_SPRITE_STUDIO_QA_APPEARANCE==='1';
 const getAppearance=async (credentials='same-origin')=>js("(async()=>{const r=await fetch('./api/appearance/status',{method:'POST',credentials:"+JSON.stringify(credentials)+",headers:{'Content-Type':'application/json','X-Neo-Sprite-Processing':'sprite-appearance-status-v1'},body:'{}'});return {http:r.status,state:r.ok?await r.json():null}})()");
 if(appearanceQA){
  assert.equal((await getAppearance('omit')).http,401);
  assert.equal((await getAppearance()).state.revision,0);
  assert.equal(await js("document.querySelector('#gnm-apply').disabled"),true);
 }
 const probeGNM=async (digest,credentials='same-origin')=>js("(async()=>{const v=window.fixtureConcept;const r=await fetch('./api/gnm/start',{method:'POST',credentials:"+JSON.stringify(credentials)+",headers:{'Content-Type':'application/json','X-Neo-Sprite-Processing':'local-gnm-start-v1'},body:JSON.stringify({responseId:v.id,artifactId:v.artifactId,sha256:"+digest+"})});await r.text();return r.status})()");
 if(gnmQA){
  assert.equal(await js("document.querySelector('#gnm-start').disabled"),true);
  assert.equal(await probeGNM('v.sha256','omit'),401,'preview requires Personal credentials');
  assert.equal(await probeGNM('v.sha256'),409,'a completed but unapproved 2D concept cannot be fitted');
 }

 await js("document.querySelector('#approve').click()");
 await until(()=>js("document.querySelector('#approve').textContent==='已选定'"),'owner approval of exactly this image');
 assert.ok(seen.some(([m,p,n])=>m==='POST'&&p==='/sprite-studio/api/concepts/approve'&&n===200));
 assert.equal(photoPosts().length,1);
 if(gnmQA){
  assert.equal(await js("document.querySelector('#gnm-start').disabled"),false);
  assert.equal(await probeGNM("'f'.repeat(64)"),409,'approved digest must match separately supplied fields');
  assert.ok(!seen.some(([,p,n])=>p==='/sprite-studio/api/gnm/start'&&n===202),'approval alone cannot trigger fitting');
  await js("document.querySelector('#gnm-start').click()");
  await until(()=>seen.some(([,p,n])=>p==='/sprite-studio/api/gnm/start'&&n===202),'GNM fit admission');
  assert.equal(await js("document.querySelector('#gnm-start').disabled && document.querySelector('#gnm-result').hidden"),true);
  await until(()=>js("!document.querySelector('#gnm-result').hidden"),'actual local GNM mesh',1200);
  const pixels=()=>js("(()=>{const c=document.querySelector('#gnm-mesh'),g=c.getContext('webgl2'),p=new Uint8Array(c.width*c.height*4);g.readPixels(0,0,c.width,c.height,g.RGBA,g.UNSIGNED_BYTE,p);let hash=2166136261,count=0;for(let i=0;i<p.length;i+=4){if(p[i]!==p[0]||p[i+1]!==p[1]||p[i+2]!==p[2])count++;for(let k=0;k<3;k++)hash=Math.imul(hash^p[i+k],16777619)>>>0;}return {hash,count};})()");
  const turn=(id,value)=>js("(()=>{const range=document.getElementById("+JSON.stringify(id)+");range.value="+value+";range.dispatchEvent(new Event('input'));return +range.value;})()");
  const initial=await pixels();
  assert.equal(await turn('gnm-yaw',37),37);
  const rotated=await pixels();
  assert.equal(await turn('gnm-morph',65),65);
  const expressive=await pixels();
  assert.ok([initial,rotated,expressive].every(r=>r.count>30000),'non-background mesh');
  assert.notEqual(initial.hash,rotated.hash,'real raster rotation');
  assert.notEqual(rotated.hash,expressive.hash,'real fitted expression at fixed angle');
  assert.equal(seen.filter(([,p,n])=>p==='/sprite-studio/api/gnm/mesh'&&n===200).length,1);
  console.log('PASS: signed GNM, rejected unauthenticated/unapproved/mismatched, genuine source-bound head mesh, rotation and expression');
  if(appearanceQA){
   assert.equal((await getAppearance()).state.revision,0,'ready preview must not apply implicitly');
   await until(()=>js("!document.querySelector('#gnm-apply').disabled"),'owner Apply enabled');
   await js("document.querySelector('#gnm-apply').click()");
   await until(()=>js("document.querySelector('#appearance-status').textContent.includes('已应用')"),'native appearance receipt');
   const applied=(await getAppearance()).state;
   assert.equal(applied.revision,1);
   assert.match(applied.activeSHA256,/^[0-9a-f]{64}$/);
   assert.equal(applied.expression,65);
   assert.equal(applied.canRevert,true);
   assert.equal(seen.filter(([m,p,n])=>m==='POST'&&p==='/sprite-studio/api/appearance/apply'&&n===200).length,1);
  }
 }

 assert.equal(seen.some(([m,p])=>m==='POST'&&p==='/sprite-studio/api/face-fit'),false);
 const fixtureHistory=(await (await fixture.owner('state')).json()).seats[0].apiHistory??[];
 assert.ok(fixtureHistory.some(row=>JSON.stringify(row).includes(source)),'owner-only API history records the ordinary prompt');
 await cdp('Emulation.setDeviceMetricsOverride',{width:375,height:800,deviceScaleFactor:1,mobile:true});
 assert.equal(await js("document.documentElement.scrollWidth<=innerWidth"),true);
 await js("document.querySelector('#clear').click()");
 assert.equal(await js("document.querySelector('#generate').disabled && document.querySelector('#concept').hidden"),true);
 if(gnmQA){
  assert.equal(await js("document.querySelector('#gnm-start').disabled && document.querySelector('#gnm-result').hidden"),true);
  await until(()=>seen.some(([,p,n])=>p==='/sprite-studio/api/gnm/cancel'&&n===200),'private preview release after Clear');
  if(appearanceQA){
   assert.equal((await getAppearance()).state.revision,1,'clearing preview must leave native selection');
   assert.equal(await js("document.querySelector('#gnm-revert').disabled"),false,'Revert needs no current photo');
   await js("document.querySelector('#gnm-revert').click()");
   await until(()=>js("document.querySelector('#appearance-status').textContent.includes('已撤回')"),'native prior appearance receipt');
   const restored=(await getAppearance()).state;
   assert.equal(restored.revision,2);
   assert.equal(restored.activeSHA256,undefined,'restored original built-in head');
   assert.equal(restored.canRevert,false);
   console.log('PASS: owner Apply/Revert through signed Studio, exact visible expression, no implicit apply, preview Clear preserves the native selection');
  }
 }

 console.log('PASS: authenticated Studio, synthetic camera, scoped Dots path, and approved 2D concept. '+(handoff?
  'The exact isolated lease was bridged to a native Dot image tool. Hosted synthetic PNG SHA-256 '+expectedDigest+'. No live seat was used.':
  'Existing hosted synthetic PNG injected by a disposable fixture worker; no live seat or provider call.'));
}finally{
 ws?.close();if(browser)try{process.kill(-browser.pid,'SIGTERM');}catch{}
 for(const proc of childProcesses)try{process.kill(-proc.pid,'SIGTERM');}catch{}
 proxy?.closeAllConnections();proxy?.close();await delay(220);fs.rmSync(temp,{recursive:true,force:true});
}
