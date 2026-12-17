// Real Chrome against fixture-only NeoY gateway; all content below is synthetic.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFileSync,spawn} from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import {createHash,createPublicKey} from 'node:crypto';
import {pathToFileURL} from 'node:url';

const [native,pub,demo,markcut,player,renderer,backend]=process.argv.slice(2);
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'neo-existing-files-chrome-'));
const host='my.neo.qili2.com';
let front,browser,ws;
const delay=ms=>new Promise(r=>setTimeout(r,ms));
async function until(fn){for(let i=0;i<140;i++){try{const value=await fn();if(value)return value;}catch{}await delay(50);}throw Error('Fixture timed out');}
const sha=(value)=>createHash('sha256').update(value).digest('hex');
try{
 const media=path.join(demo,'synthetic.mp4'),source=path.join(demo,'synthetic.md');
 const ffmpeg=fs.existsSync('/opt/homebrew/bin/ffmpeg')?'/opt/homebrew/bin/ffmpeg':'ffmpeg';
 execFileSync(ffmpeg,['-y','-f','lavfi','-i','testsrc2=size=480x270:rate=24','-t','12',
 '-c:v','libx264','-g','24','-movflags','+faststart',media],{stdio:'ignore'});
 fs.writeFileSync(source,'# Synthetic Markcut Markdown\n');
 fs.writeFileSync(path.join(pub,'neo-mcp.py'),'# public bootstrap fixture');
 fs.writeFileSync(path.join(pub,'worker.js'),'self.onfetch=()=>{};');
 fs.writeFileSync(path.join(pub,'fixture.svg'),'<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><rect width="1" height="1"/></svg>');
 fs.writeFileSync(path.join(pub,'sibling.html'),`<!doctype html><script>
 (async()=>{window.results={origin:window.origin};const out=window.results;
 for(const [k,u,opts] of [
  ['csrf','/dashboard/csrf',{}],['write','/relay/api/execution-report',{method:'POST',headers:{'Content-Type':'text/plain'},body:'negative fixture'}],
  ['dots','/dots',{}],['state','/dots/api/state',{}]]) {
   try {const r=await fetch(u,{...opts,credentials:'include'});out[k]=r.ok?'READABLE':r.status;}
   catch {out[k]='blocked';}
 }
 try{out.cookie=document.cookie?'READABLE':'empty'}catch{out.cookie='blocked'}
 try{await navigator.serviceWorker.register('/files/worker.js',{scope:'/'});out.worker='REGISTERED'}catch{out.worker='blocked'}
 out.done=true;})();</script>`);
 for(const sub of ['player','revisions'])fs.mkdirSync(path.join(markcut,sub),{recursive:true});
 const pName=sha(fs.readFileSync(player)).slice(0,20)+'.js',rev='5'.repeat(64);
 const key=sha(fs.realpathSync(source)), alternate=sha(source);
 fs.copyFileSync(player,path.join(markcut,'player',pName));
 const certKey=path.join(temp,'k.pem'),certFile=path.join(temp,'c.pem');
 execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-keyout',certKey,'-out',certFile,'-days','1','-subj','/CN='+host],{stdio:'ignore'});
 const cert=fs.readFileSync(certFile),seen=[];
 front=https.createServer({key:fs.readFileSync(certKey),cert},(req,res)=>{
  if(req.url==='/trusted-fixture'){
   res.writeHead(200,{'Content-Type':'text/html'});
   return res.end('<title>Fixture trusted first-party origin</title><script>fetch("/dashboard/csrf").then(r=>{window.hasDashboardProof=r.ok;})</script>');
  }
  if(req.url==='/embed-fixture'){
   res.writeHead(200,{'Content-Type':'text/html'});
   return res.end('<title>Embedded preview</title><iframe src="/files/demo/synthetic.md"></iframe>');
  }
  const h=req.headers;
  const upstream=http.request({host:'127.0.0.1',port:Number(native),path:req.url,method:req.method,headers:{
   ...h,...(h.origin?.startsWith('https://'+host+':')?{origin:'https://'+host}:{}),host,'cf-ray':'existing-public-files-fixture'
  }},r=>{
   seen.push({path:req.url,status:r.statusCode,range:h.range,mode:h['sec-fetch-dest']});res.writeHead(r.statusCode,r.headers);r.pipe(res);
  });upstream.on('error',()=>res.writeHead(502).end());req.pipe(upstream);
 });
 front.listen(0,'127.0.0.1');await once(front,'listening');
 const base='https://'+host+':'+front.address().port;
 const {buildFileServerPlayerHtml}=await import(pathToFileURL(renderer).href);
 const revPath='/files/markcut/revisions/'+key+'.browser.json';
 const html=buildFileServerPlayerHtml({playerScriptUrl:base+'/files/markcut/player/'+pName,
  revisionDataUrl:base+'/files/markcut/revisions/'+'f'.repeat(64)+'.browser.json'});
 fs.writeFileSync(path.join(markcut,'player','browser.html'),html);
 const compiled={root:{type:'root',width:640,height:360,fps:24,durationInSeconds:12,children:[{
  type:'scene',durationInSeconds:12,children:[{type:'video',src:base+'/files/demo/synthetic.mp4',durationInSeconds:12}]}]}};
 for(const name of new Set([key,alternate]))fs.writeFileSync(path.join(markcut,'revisions',name+'.browser.json'),JSON.stringify({revisionId:rev,contentHash:rev,compiled,review:{readonly:true,delivery:'text'}}));
 function raw(url,init={}){
  return new Promise((resolve,reject)=>{
   const req=http.request({host:'127.0.0.1',port:Number(native),path:url,method:init.method??'GET',
    headers:{Host:host,'CF-Ray':'existing-public-fixture',...(init.headers??{})}},r=>{
    const chunks=[];r.on('data',b=>chunks.push(b));r.on('end',()=>resolve({status:r.statusCode,headers:r.headers,text:Buffer.concat(chunks).toString('utf8'),size:Buffer.concat(chunks).length}));
   });req.on('error',reject);req.end();
  });
 }
 const shared=await raw('/files/neo-mcp.py');assert.equal(shared.status,200);assert.ok(shared.text.startsWith('# public'));
 assert.equal((await raw('/public/neo-mcp.py')).status,200);
 const sibling=await raw('/files/sibling.html');assert.equal(sibling.status,200);
 assert.match(sibling.headers['content-security-policy'],/sandbox allow-scripts/);
 assert.ok(!sibling.headers['content-security-policy'].includes('allow-same-origin'));assert.equal(sibling.headers['set-cookie'],undefined);
 assert.match((await raw('/files/fixture.svg')).headers['content-security-policy'],/worker-src 'none'/);
 assert.match((await raw('/files/absent.html')).headers['content-security-policy'],/sandbox/);
 assert.equal((await raw('/files/worker.js',{headers:{'Service-Worker':'script','Sec-Fetch-Dest':'serviceworker'}})).status,403);
 const part=await raw('/files/demo/synthetic.mp4',{headers:{Range:'bytes=0-3'}});
 assert.equal(part.status,206);assert.equal(part.size,4);assert.equal(part.headers['access-control-allow-origin'],'*');
 assert.equal((await raw('/files/demo/synthetic.mp4',{method:'HEAD'})).status,200);
 if(backend==='rust'){
  const listing=await raw('/files/demo/');assert.equal(listing.status,200);assert.match(listing.text,/synthetic\.md/);
  assert.match(listing.headers['content-security-policy'],/sandbox/);
 }
 const spki=createHash('sha256').update(createPublicKey(cert).export({type:'spki',format:'der'})).digest('base64');
 const profile=path.join(temp,'chrome');
 browser=spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',['--headless=new','--disable-background-networking','--no-proxy-server','--no-first-run','--autoplay-policy=no-user-gesture-required','--host-resolver-rules=MAP '+host+' 127.0.0.1','--ignore-certificate-errors-spki-list='+spki,'--remote-debugging-port=0','--user-data-dir='+profile,base+'/files/demo/synthetic.md'],{detached:true,stdio:'ignore'});
 const dbg=(await until(()=>fs.readFileSync(path.join(profile,'DevToolsActivePort'),'utf8'))).split('\n')[0];
 const tab=await until(async()=> (await (await fetch('http://127.0.0.1:'+dbg+'/json/list')).json()).find(t=>t.url.startsWith(base)));
 ws=new WebSocket(tab.webSocketDebuggerUrl);await once(ws,'open');
 let id=0;const callbacks=new Map();
 ws.onmessage=e=>{const x=JSON.parse(e.data);callbacks.get(x.id)?.(x.result);callbacks.delete(x.id);};
 const cdp=(method,params={})=>new Promise(r=>{const i=++id;callbacks.set(i,r);ws.send(JSON.stringify({id:i,method,params}));});
 const js=async expression=>(await cdp('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true})).result?.value;
 const navigate=async p=>{await cdp('Page.navigate',{url:base+p});};
 try{await until(()=>js("document.querySelector('#remotion-root video')?.readyState>=2"));}
 catch{throw Error(JSON.stringify({backend,seen,screen:await js("document.body.innerText.slice(0,160)")}));}
 assert.equal(await js('window.origin'),'null');
 await js("(()=>{document.querySelector('video').currentTime=8;return true;})()");
 await until(()=>js("(()=>{const v=document.querySelector('video');return !v.seeking&&v.currentTime>=7.5&&v.currentTime<=8.5;})()"));
 assert.ok(seen.some(x=>x.path==='/files/demo/synthetic.mp4'&&[200,206].includes(x.status)));
 const embedAt=seen.length;
 await navigate('/embed-fixture');
 await until(()=>seen.slice(embedAt).some(x=>[revPath,'/files/markcut/revisions/'+alternate+'.browser.json'].includes(x.path)&&x.status===200));
 await navigate('/personal/login?return=/dashboard/');
 await until(()=>js("!!document.querySelector('input[name=code]')"));
 await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit()");
 await until(()=>seen.some(x=>x.path==='/dashboard/'&&x.status===418));
 await navigate('/trusted-fixture');
 await until(()=>js('window.hasDashboardProof'));
 const maliciousAt=seen.length;
 await navigate('/files/sibling.html');
 const findings=await until(()=>js('window.results?.done?window.results:null'));
 assert.deepEqual(findings,{origin:'null',csrf:'blocked',write:'blocked',dots:'blocked',state:'blocked',cookie:'blocked',worker:'blocked',done:true});
 assert.ok(seen.slice(maliciousAt).every(x=>x.path==='/files/sibling.html'||[401,403,404].includes(x.status)));
 console.log('PASS: '+backend+' preserves public URLs and anonymous Markcut seek/iframe/Range, authenticated opaque sibling has no Dashboard or Dots authority');
}finally{
 ws?.close();if(browser)try{process.kill(-browser.pid,'SIGTERM');}catch{}
 front?.closeAllConnections();front?.close();await delay(300);fs.rmSync(temp,{recursive:true,force:true});
}
