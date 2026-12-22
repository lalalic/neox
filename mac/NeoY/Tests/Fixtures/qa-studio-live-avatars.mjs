// WebHelm uses a locally generated GLB and the previous official synthetic
// motion clip. This never starts a physical camera or sends browser media.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
const run=promisify(execFile);
const [target,clip,output]=process.argv.slice(2);
const live=target==='live',host='my.neo.qili2.com',entry='/sprite-studio/live/';
assert.ok(path.isAbsolute(output)&&fs.lstatSync(output).isDirectory());
assert.ok(clip?.endsWith('.webm'));
const fixture=folder=>path.join(output,'fixture-glbs',folder+'-fixture.glb');
for(const f of ['Amber','Remote','No-rig','Truncated'])assert.ok(fs.statSync(fixture(f)).isFile());
const media=fs.readFileSync(clip);
assert.ok(media.length>10000&&media.length<1000000);
const tool=path.join(output,'webhelm-local-runner');
const temp=path.join(output,'avatar-action-'+(live?'live':'qa')+'.mjs');
const seen=[];
let proxy,s;
let origin='https://'+host;
if(!live){
  const port=Number(target);assert.ok(port>0&&port<65536);
  proxy=http.createServer((req,res)=>{
    const headers={...req.headers,host,'cf-ray':'isolated-neoy-glb-fixture'};
    if(headers.origin===origin)headers.origin='https://'+host;
    const q=http.request({host:'127.0.0.1',port,path:req.url,method:req.method,headers},r=>{
      seen.push([req.method,req.url,r.statusCode]);
      const out={...r.headers};
      if(out['content-security-policy'])out['content-security-policy']=out['content-security-policy']
        .replaceAll('https://'+host+entry,origin+entry);
      res.writeHead(r.statusCode,out);r.pipe(res);
    });
    q.on('error',()=>res.writeHead(502).end());req.pipe(q);
  });
  proxy.listen(0,'127.0.0.1');await once(proxy,'listening');origin='http://127.0.0.1:'+proxy.address().port;
}
const cli=async(...args)=>JSON.parse((await run(tool,args,{timeout:55000,maxBuffer:900000})).stdout);
async function evaluate(code){
  fs.writeFileSync(temp,code,{mode:0o600});
  try{
    const out=await cli('session','exec',s,'--code-file',temp);
    if(!out.ok)throw Error(JSON.stringify(out).slice(0,1800));
    return out.value;
  }catch(e){throw Error(String(e.stderr||e.message).slice(0,2300));}
}
const now=`(()=>{const t=window.avatarStudy,v=document.querySelector('#input'),c=document.querySelector('#avatar-preview');
  return JSON.stringify({active:document.querySelector('#frame').dataset.avatar,current:document.querySelector('#avatar-select').value,
    showing:document.querySelector('#frame').dataset.show,traces:t.events.length,same:v.srcObject?.getVideoTracks()[0]===t.track,
    calls:t.calls,message:document.querySelector('#avatar-message').textContent, error:document.querySelector('#avatar-message').dataset.error,
    preview:Array.from(c.getContext('2d').getImageData(49,49,10,10).data).reduce((v,p,i)=>i%4===3?v:v+p,0)})})()`;
const next=`async function after(expected,min){let p;for(let i=0;i<110;i++){
 p=JSON.parse(await js(${JSON.stringify(now)}));
 if(p.active===expected&&p.current===expected&&p.showing==='true'&&p.traces>min&&p.same)return p;
 await wait(.12);
 } throw Error(JSON.stringify(p));}`;
try{
  s=(await cli('session','start','--url',origin+entry)).session_id;assert.ok(/^[0-9a-f]+$/.test(s));
  if(!live){
    await evaluate(`await set_focus_emulation(true);await wait_for_element('input[name=code]');
      return await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit();true");`);
  }
  const instrument=`(()=>{
    const t=window.avatarStudy={calls:0,track:null,events:[],posts:[],files:[],video:null,foreign:[]};
    const resource=window.fetch.bind(window);
    window.fetch=(input,params)=>{
      const method=(params?.method??input?.method??'GET').toUpperCase(), url=new URL(input?.url??input,location.href);
      if(!['GET','HEAD'].includes(method))t.posts.push(method);
      if(url.origin!==location.origin)t.foreign.push(url.hostname);
      return resource(input,params);
    };
    const bytes=Uint8Array.from(atob('${media.toString('base64')}'),c=>c.charCodeAt(0));
    if(document.querySelector('#input').srcObject!==null)throw Error('Camera not idle');
    navigator.mediaDevices.getUserMedia=async options=>{
      if(options.audio!==false)throw Error('Microphone not in test');
      const source=document.createElement('video');source.muted=true;source.playsInline=true;source.loop=true;
      source.src=URL.createObjectURL(new Blob([bytes],{type:'video/webm'}));await source.play();
      const stream=source.captureStream(30);
      t.calls++;t.track=stream.getVideoTracks()[0];t.video=source;return stream;
    };
    const frame=document.querySelector('#frame'),canvas=document.querySelector('#head');
    frame.addEventListener('neo-render-frame',()=>{
      t.events.push(frame.dataset.avatar);
      if(!t.hist)t.hist={};
      if(t.hist[frame.dataset.avatar]||t.events.length%7)return;
      const gl=canvas.getContext('webgl2')??canvas.getContext('webgl');
      if(!gl)return;
      const p=new Uint8Array(canvas.width*canvas.height*4);
      gl.readPixels(0,0,canvas.width,canvas.height,gl.RGBA,gl.UNSIGNED_BYTE,p);
      let n=0;const rgb=[0,0,0];
      for(let i=0;i<p.length;i+=108)if(p[i+3]>190){n++;for(let j=0;j<3;j++)rgb[j]+=p[i+j];}
      if(n>100)t.hist[frame.dataset.avatar]=rgb.map(v=>v/n);
    });
    document.addEventListener('change',e=>{
      if(e.target.id==='avatar-file'&&e.target.files[0])t.files.push(e.target.files[0]);
    },true);
    return isSecureContext;
  })()`;
  assert.equal(await evaluate(`
    await set_focus_emulation(true);await wait_for_element('#avatar-select:not([disabled])');
    await wait_for_element('#start:not([disabled])');
    return await js(${JSON.stringify(instrument)});
  `),true);
  const initial=await evaluate(`await click('#start');${next};return await after('pip',18);`);
  assert.equal(initial.calls,1);
  const orbit=await evaluate(`
    await js("(()=>{const s=document.querySelector('#avatar-select');s.value='orbit';s.dispatchEvent(new Event('change'));return true})()");
    ${next};return await after('orbit',${initial.traces+14});`);
  assert.equal(orbit.calls,1);assert.notEqual(orbit.preview,initial.preview);
  const custom=await evaluate(`
    await upload_file('#avatar-file',[${JSON.stringify(fixture('Amber'))}]);
    ${next};return await after('local',${orbit.traces+14});`);
  assert.equal(custom.calls,1);assert.match(custom.message,/Amber/);assert.notEqual(custom.preview,orbit.preview);
  for(const [name,reason] of [['Truncated','GLB'],['No-rig','形变'],['Remote','外部']]){
    const result=await evaluate(`
      await upload_file('#avatar-file',[${JSON.stringify(fixture(name))}]);
      let x;for(let i=0;i<70;i++){x=JSON.parse(await js(${JSON.stringify(now)}));if(x.error==='true'&&x.same&&x.traces>${custom.traces}&&x.message.includes(${JSON.stringify(reason)}))break;await wait(.12);}
      return x;
    `);
    assert.ok(result.same&&result.calls===1&&result.preview===custom.preview&&result.active==='local'&&result.error==='true');
    assert.ok(result.message.includes(reason),JSON.stringify(result));
  }
  const final=await evaluate(`
    await capture_screenshot(${JSON.stringify(path.join(output,'avatar-'+(live?'live':'qa')+'.png'))});
    await click('#stop');
    return JSON.parse(await js("(()=>{const t=window.avatarStudy,video=document.querySelector('#input');t.video.pause();URL.revokeObjectURL(t.video.src);return JSON.stringify({ended:t.track.readyState==='ended',detached:video.srcObject===null,methods:t.posts,foreign:t.foreign,colors:t.hist,calls:t.calls,frames:t.events.length})})()"));
  `);
  assert.ok(final.ended&&final.detached&&final.calls===1&&final.frames>48);
  assert.deepEqual(final.methods,[]);assert.deepEqual(final.foreign,[]);
  assert.deepEqual(Object.keys(final.colors).sort(),['local','orbit','pip']);
  const delta=(a,b)=>a.reduce((v,x,i)=>v+Math.abs(x-b[i]),0);
  for(const pair of [['local','orbit'],['orbit','pip'],['pip','local']])assert.ok(delta(...pair.map(v=>final.colors[v]))>22);
  const check=await evaluate(`return JSON.parse(await js(${JSON.stringify(`(async()=>{
    const mod=await import('/sprite-studio/live/avatar.mjs'), f=window.avatarStudy.files[0];
    const glb=await mod.loadLocalAvatar(f);
    const canvas=document.createElement('canvas'),g=mod.faceRenderer(canvas,glb,{preview:true});
    const bits=document.createElement('canvas');bits.width=bits.height=160;
    const c=bits.getContext('2d'),matrix=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1];
    const base={x:.5,y:.56,width:.47,height:.62,matrix,blinkL:0,blinkR:0,smile:0,jaw:0};
    function make(change,time){
      const p=g.draw({...base,...change},160,160,time);
      c.clearRect(0,0,160,160); c.drawImage(canvas,0,0);
      return {p,bytes:c.getImageData(0,0,160,160).data};
    }
    function difference(a,b){
      let n=0;for(let i=0;i<a.length;i+=4)if(Math.abs(a[i]-b[i])+Math.abs(a[i+1]-b[i+1])+Math.abs(a[i+2]-b[i+2])>35)n++;
      return n;
    }
    try{
      const a=make({},1), blink=make({blinkL:1,blinkR:1},250), mouth=make({jaw:1},520), smile=make({smile:1},850);
      return JSON.stringify({weights:{blink:blink.p.morphWeights,jaw:mouth.p.morphWeights,smile:smile.p.morphWeights},
         delta:{blink:difference(a.bytes,blink.bytes),jaw:difference(a.bytes,mouth.bytes),smile:difference(a.bytes,smile.bytes)}});
    }finally{g.dispose();glb.dispose();}
  })()`)}));`);
  assert.ok(check.weights.blink.blinkL>.85&&check.weights.blink.blinkR>.85&&check.weights.jaw.jaw>.85&&check.weights.smile.smileL>.85&&check.weights.smile.smileR>.85);
  assert.ok(Object.values(check.delta).every(x=>x>8),JSON.stringify(check));
  if(!live){
    assert.ok(seen.some(([,p,c])=>p===entry&&c===303));assert.equal(seen.filter(([m,p])=>m==='POST'&&p!=='/personal/login').length,0);
  }
  console.log('PASS: signed live camera head avatar swap '+JSON.stringify({live,final,rig:check}));
}finally{
  if(s)try{await evaluate("if(await js(\"Boolean(document.querySelector('#stop') && !document.querySelector('#stop').disabled)\"))await click('#stop');await set_focus_emulation(false);return true;");}catch{}
  if(s)try{await cli('session','stop',s);}catch{}
  if(fs.existsSync(temp))fs.unlinkSync(temp);
  if(proxy){proxy.closeAllConnections();await new Promise(resolve=>proxy.close(resolve));}
}
