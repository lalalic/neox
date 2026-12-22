// WebHelm check in one owned leased tab. Test fixture only: the browser's real
// getUserMedia is deliberately replaced in this page before clicking Start.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const [nativeArg,clip,output]=process.argv.slice(2);
const native=Number(nativeArg), host='my.neo.qili2.com', entry='/sprite-studio/live/';
assert.ok(native>0&&native<65536);
assert.ok(clip?.endsWith('.webm')&&fs.statSync(clip).isFile());
assert.ok(path.isAbsolute(output)&&fs.lstatSync(output).isDirectory());
const media=fs.readFileSync(clip);
assert.ok(media.length>10000&&media.length<1000000);
const run=promisify(execFile);
const tool=path.join(fs.realpathSync(output),'webhelm-local-runner');
const workPath=path.join(output,'webhelm-test-code.mjs');
const seen=[];
const server=http.createServer((req,res)=>{
 const headers={...req.headers,host,'cf-ray':'isolated-neoy-webhelm-fixture'};
 if(headers.origin===origin)headers.origin='https://'+host;
 const pass=http.request({host:'127.0.0.1',port:native,path:req.url,method:req.method,headers},r=>{
  seen.push([req.method,req.url,r.statusCode]);
  const out={...r.headers};
  if(out['content-security-policy'])out['content-security-policy']=out['content-security-policy'].replaceAll('https://'+host+entry,origin+entry);
  res.writeHead(r.statusCode,out);r.pipe(res);
 });
 pass.on('error',()=>res.writeHead(502).end());req.pipe(pass);
});
server.listen(0,'127.0.0.1');await once(server,'listening');
const origin='http://127.0.0.1:'+server.address().port;
let session;
try{
 // This shim is staged locally by the operator to select the already-running
 // authorised test browser, not any user tab or a new unmanaged profile.
 assert.ok(fs.statSync(tool).isFile());
 const cli=async (...args)=>JSON.parse((await run(tool,args,{timeout:50000,maxBuffer:800000})).stdout);
 session=(await cli('session','start','--url',origin+entry)).session_id;
 assert.ok(/^[a-f0-9]+$/.test(session));
 const evaluate=async code=>{
  fs.writeFileSync(workPath,code,{mode:0o600});
  const out=await cli('session','exec',session,'--code-file',workPath);
  if(!out.ok)throw Error(JSON.stringify(out).slice(0,1600));
  return out.value;
 };
 assert.equal(await evaluate(`
    await set_focus_emulation(true);
    await wait_for_element('input[name=code]');
    const before=(await page_info());
    return await js("Boolean(document.querySelector('input[name=code]'))");
 `),true);
 const inner=`(()=>{
    const state=window.neoStudioFixture={calls:0,frames:[],tracks:[],video:null};
    const bytes=Uint8Array.from(atob('${media.toString('base64')}'),c=>c.charCodeAt(0));
    navigator.mediaDevices.getUserMedia=async options=>{
      if(options.audio!==false)throw Error('Audio is not in the fixture');
      const s=document.createElement('video');s.muted=true;s.playsInline=true;s.loop=true;
      s.src=URL.createObjectURL(new Blob([bytes],{type:'video/webm'}));
      await s.play();const m=s.captureStream(30);
      state.video=s; state.calls++;state.tracks=m.getTracks();return m;
    };
    document.querySelector('#frame').addEventListener('neo-render-frame',e=>state.frames.push([performance.now(),e.detail.cpuMs]));
    return true;
 })()`;
 await evaluate(`
    await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit()");
    await wait_for_element('#start');
    const p=await js("Boolean(window.isSecureContext && document.querySelector('#input').srcObject===null && document.querySelector('#stop').disabled)");
    if(!p)throw Error('Signed secure idle page not verified');
    return await js(${JSON.stringify(inner)});
 `);
 const read=`(()=>{const s=window.neoStudioFixture;return JSON.stringify({n:s.frames.length,calls:s.calls,show:document.querySelector('#frame').dataset.show,txt:document.querySelector('#status').textContent})})()`;
 const checkpoint=await evaluate(`
   await click('#start');
   let status;
   for(let i=0;i<100;i++){status=JSON.parse(await js(${JSON.stringify(read)}));if(status.n>=50&&status.show==='true')break;await wait(.12);}
   if(!status||status.n<50||status.calls!==1||status.show!=='true')throw Error(JSON.stringify(status));
   const geometry=JSON.parse(await js("(()=>{const f=document.querySelector('#frame').getBoundingClientRect(),p=document.querySelector('#picture').getBoundingClientRect();return JSON.stringify({offset:Math.abs((f.left+f.right-p.left-p.right)/2),w:f.width})})()"));
   if(geometry.offset>2)throw Error('Camera is not centered');
   await capture_screenshot(${JSON.stringify(path.join(output,'studio-live-webhelm.png'))});
   await click('#stop');
   const result=JSON.parse(await js("(()=>{const s=window.neoStudioFixture;const e=s.tracks.every(t=>t.readyState==='ended')&&document.querySelector('#input').srcObject===null;s.video.pause();URL.revokeObjectURL(s.video.src);return JSON.stringify({ended:e,n:s.frames.length,hidden:document.querySelector('#frame').dataset.show==='false',screen:innerWidth})})()"));
   return {...result,centered:geometry.offset<=2,frames:status.n};
 `);
 assert.ok(checkpoint.ended&&checkpoint.hidden&&checkpoint.centered&&checkpoint.frames>=50);
 assert.ok(seen.some(([,p,s])=>p===entry&&s===303));
 assert.ok(seen.some(([m,p,s])=>m==='GET'&&p===entry+'face.task'&&s===200));
 assert.ok(seen.some(([m,p,s])=>m==='GET'&&p.endsWith('.wasm')&&s===200));
 assert.equal(seen.filter(([m,p])=>m==='POST'&&p!=='/personal/login').length,0);
 console.log('PASS: signed live camera head WebHelm '+JSON.stringify({...checkpoint,mediaUploads:0}));
}finally{
 if(session)try{
   await run(tool,['session','stop',session],{timeout:18000,maxBuffer:800000});
 }catch{}
 if(fs.existsSync(workPath))fs.unlinkSync(workPath);
 server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
}
