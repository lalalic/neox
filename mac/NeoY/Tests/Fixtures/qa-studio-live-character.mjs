// Signed WebHelm using one disposable tab and a fictional camera. Never requests a
// physical camera. Compare the previous and current release with the same frame.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const run=promisify(execFile);
const [target,clip,output,tag='candidate']=process.argv.slice(2);
const live=target==='live',host='my.neo.qili2.com',entry='/sprite-studio/live/';
assert.match(tag,/^(before|candidate|after)$/);
assert.ok(path.isAbsolute(output)&&fs.lstatSync(output).isDirectory()&&clip?.endsWith('.webm'));
const media=fs.readFileSync(clip);assert.ok(media.length>10000&&media.length<1000000);
const cliPath=path.join(output,'webhelm-local-runner');
const temp=path.join(output,'studio-character-action-'+tag+'.mjs');
const seen=[];
let proxy,id,origin='https://'+host;
if(!live){
  const port=Number(target);assert.ok(port>0&&port<65536);
  proxy=http.createServer((req,res)=>{
    const headers={...req.headers,host,'cf-ray':'isolated-neoy-character-fixture'};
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
const cli=async(...args)=>JSON.parse((await run(cliPath,args,{timeout:60000,maxBuffer:950000})).stdout);
async function ev(code){
  fs.writeFileSync(temp,code,{mode:0o600});
  try{
    const out=await cli('session','exec',id,'--code-file',temp);
    if(!out.ok)throw Error(JSON.stringify(out).slice(0,1700));
    return out.value;
  }catch(e){throw Error(String(e.stderr||e.message).slice(0,2400));}
}
const evaluateBoard=String.raw`(async()=>{
  const {faceRenderer,builtins}=await import('/sprite-studio/live/avatar.mjs');
  const w=272,h=270,id=(y=0)=>[Math.cos(y),0,-Math.sin(y),0,0,1,0,0,Math.sin(y),0,Math.cos(y),0,0,0,0,1];
  const base={x:.5,y:.583,width:.57,height:.65,matrix:id(),blinkL:0,blinkR:0,smile:0,jaw:0};
  const mk=(name,css,owner)=>{const e=document.createElement(name);e.style.cssText=css;owner.append(e);return e;};
  const board=mk('section','position:fixed;inset:0;background:#161827;color:#f3eee8;padding:24px;z-index:9999;font:16px system-ui;overflow:auto',document.body);
  board.id='neo-character-board';
  const title=mk('h2','margin:0 0 15px;font-size:28px',board);title.textContent='Sprite Live · expression study';
  const cards=mk('div','display:grid;grid-template-columns:repeat(3,minmax(180px,274px));gap:12px',board);
  function draw(change, model=builtins.pip){
    const canvas=document.createElement('canvas'),r=faceRenderer(canvas,model,{preview:true});
    const image=document.createElement('canvas');image.width=w;image.height=h;
    const ctx=image.getContext('2d');
    try{
      const pose=r.draw({...base,...change},w,h,1);
      if(!pose)throw Error('No geometry rendered');
      ctx.drawImage(canvas,0,0);
      return {image,pose,pixel:ctx.getImageData(0,0,w,h).data};
    }finally{r.dispose();}
  }
  const controls=[['Neutral',{}],['Smile + jaw',{jaw:.38,smile:.84,smileL:.89,smileR:.78}],
    ['Three-quarter / raised brow',{matrix:id(.53),smile:.52,smileL:.67,smileR:.37,browInner:.33,browOuterL:.70}]];
  const shots=[];
  for(const [name,change] of controls){
    const item=mk('div','overflow:hidden;background:radial-gradient(ellipse at 45% 38%,#404154,#242635);border-radius:15px;padding-bottom:11px',cards);
    const frame=draw(change);frame.image.style.cssText='display:block;width:100%;height:auto';item.append(frame.image);shots.push(frame);
    const label=mk('div','margin-inline:13px;color:#e8e1d8',item);label.textContent=name;
  }
  const wink=draw({blinkL:.99}),open=draw({jaw:.75}),asym=draw({smileL:.87,smileR:.24,browOuterL:.80,cheekL:.70});
  const delta=(x,y)=>{let n=0;for(let i=0;i<x.length;i+=4)if(Math.abs(x[i]-y[i])+Math.abs(x[i+1]-y[i+1])+Math.abs(x[i+2]-y[i+2])+Math.abs(x[i+3]-y[i+3])>42)n++;return n;};
  const known=shots[0].pixel;
  const alpha=shots.map(shot=>{let n=0;for(let i=3;i<shot.pixel.length;i+=4)if(shot.pixel[i]>226)n++;return n/(w*h);});
  const exportCanvas=document.createElement('canvas');exportCanvas.width=880;exportCanvas.height=348;
  const out=exportCanvas.getContext('2d');
  out.fillStyle='#161827';out.fillRect(0,0,880,348);
  out.fillStyle='#f3eee8';out.font='bold 21px system-ui';out.fillText('Sprite Live · expression study',17,31);
  for(let i=0;i<shots.length;i++){
    const x=17+i*286,y=47;
    const bg=out.createLinearGradient(x,y,x+w,y+h);
    bg.addColorStop(0,'#404154');bg.addColorStop(1,'#242635');
    out.fillStyle=bg;out.fillRect(x,y,w,h);
    out.drawImage(shots[i].image,x,y);
    out.fillStyle='#f3eee8';out.font='14px system-ui';out.fillText(controls[i][0],x+5,333);
  }
  return {png:exportCanvas.toDataURL(),alpha,wink:wink.pose,asym:asym.pose,delta:{smile:delta(known,shots[1].pixel),wink:delta(known,wink.pixel),jaw:delta(known,open.pixel),asym:delta(known,asym.pixel)}};
})()`;
try{
  id=(await cli('session','start','--url',origin+entry)).session_id;assert.match(id,/^[0-9a-f]+$/);
  if(!live)await ev(`await set_focus_emulation(true);if(!await wait_for_element('input[name=code]'))throw Error('Fixture sign-in missing');
     return await js("document.querySelector('input[name=code]').value='012345';document.querySelector('form').requestSubmit();true");`);
  const board=await ev(`
    await set_focus_emulation(true);
    if(!await wait_for_element('#start:not([disabled])'))throw Error('Signed Studio controls unavailable');
    if(!await js("isSecureContext && document.querySelector('#input').srcObject===null"))throw Error('Expected secure idle camera');
    const data=await js(${JSON.stringify(evaluateBoard)});
    await capture_screenshot(${JSON.stringify(path.join(output,'studio-character-'+tag+'.png'))});
    await js("document.querySelector('#neo-character-board').remove()");
    return data;
  `);
  const compact=Buffer.from(board.png.replace(/^data:image\/png;base64,/,''),'base64');
  assert.equal(compact.subarray(0,8).toString('hex'),'89504e470d0a1a0a');
  fs.writeFileSync(path.join(output,'studio-character-compact-'+tag+'.png'),compact,{mode:0o600});
  assert.ok(Object.entries(board.delta).every(([k,n])=>(tag==='before'&&k==='asym')||n>80),JSON.stringify(board.delta));
  assert.ok(board.alpha.every(n=>n>.34&&n<.96),JSON.stringify(board.alpha));
  if(tag!=='before'){
    assert.ok(board.wink.apertures[1]<.045&&board.wink.apertures[0]>.16);
    assert.ok(board.asym.browLift[1]>board.asym.browLift[0]+.025&&board.asym.cheeks[1]>board.asym.cheeks[0]+.4);
    assert.ok(board.asym.smileSides[1]>board.asym.smileSides[0]+.5);
  }
  const install=String.raw`(()=>{
    const state=window.neoCharacterFixture={calls:0,frames:[],tracks:[],video:null,posts:[],foreign:[],found:false,lost:false};
    const originalFetch=window.fetch.bind(window);
    window.fetch=(request,options)=>{
      const dest=new URL(request?.url??request,location.href);
      const method=(options?.method??request?.method??'GET').toUpperCase();
      if(!['GET','HEAD'].includes(method))state.posts.push(method);
      if(dest.origin!==location.origin)state.foreign.push(dest.hostname);
      return originalFetch(request,options);
    };
    const bytes=Uint8Array.from(atob('${media.toString('base64')}'),c=>c.charCodeAt(0));
    navigator.mediaDevices.getUserMedia=async options=>{
      if(options.audio!==false)throw Error('Unexpected audio');
      const v=document.createElement('video');v.muted=true;v.playsInline=true;v.loop=true;
      v.src=URL.createObjectURL(new Blob([bytes],{type:'video/webm'}));await v.play();
      const stream=v.captureStream(30);state.calls++;state.video=v;state.tracks=stream.getTracks();return stream;
    };
    const stage=document.querySelector('#frame');
    stage.addEventListener('neo-render-frame',e=>{state.found=true;state.frames.push([performance.now(),e.detail.cpuMs]);});
    new MutationObserver(()=>{if(state.found&&stage.dataset.show==='false')state.lost=true;})
      .observe(stage,{attributes:true,attributeFilter:['data-show']});
    return true;
  })()`;
  const result=await ev(`
    await js(${JSON.stringify(install)});
    await click('#start');
    const state="(()=>{const s=window.neoCharacterFixture;return {frames:s.frames,shown:document.querySelector('#frame').dataset.show,lost:s.lost};})()";
    let a;for(let i=0;i<150;i++){a=await js(state);if(a.frames.length>=45&&a.shown==='true')break;await wait(.12);}
    if(a.frames.length<45||a.shown!=='true')throw Error("Real Face Landmarker did not sustain tracking "+JSON.stringify({frames:a.frames.length,shown:a.shown,indicator:await js("document.querySelector('#indicator').dataset.state"),hidden:await js("document.hidden")}));
    let b;for(let i=0;i<100;i++){b=await js(state);if(b.lost)break;await wait(.12);}
    if(!b.lost)throw Error('Lost-tracking shutter not observed');
    await click('#stop');
    const done=await js("(()=>{const s=window.neoCharacterFixture,v=document.querySelector('#input');s.video.pause();URL.revokeObjectURL(s.video.src);return {ended:s.tracks.every(t=>t.readyState==='ended')&&v.srcObject===null,calls:s.calls,posts:s.posts,foreign:s.foreign}})()");
    return {...done,frames:a.frames,lossHidden:b.lost};
  `);
  assert.ok(result.ended&&result.calls===1&&result.lossHidden);
  assert.deepEqual(result.posts,[]);assert.deepEqual(result.foreign,[]);
  if(!live){
    assert.ok(seen.some(([,p,s])=>p===entry&&s===303));
    assert.equal(seen.filter(([m,p])=>m==='POST'&&p!=='/personal/login').length,0);
  }
  const sample=result.frames.slice(5),rate=(sample.length-1)*1000/(sample.at(-1)[0]-sample[0][0]);
  const t=sample.map(([,ms])=>ms).sort((a,b)=>a-b),ms=i=>Number(t[Math.floor((t.length-1)*i)].toFixed(1));
  console.log('PASS: signed live camera head character '+JSON.stringify({tag,live,delta:board.delta,opaqueCoverage:board.alpha,
     rate:Number(rate.toFixed(1)),medianMs:ms(.5),p95Ms:ms(.95),lossHidden:result.lossHidden,ended:result.ended,uploads:0}));
}finally{
  if(id)try{await ev("if(await js(\"Boolean(document.querySelector('#stop') && !document.querySelector('#stop').disabled)\"))await click('#stop');await set_focus_emulation(false);return true;");}catch{}
  if(id)try{await cli('session','stop',id);}catch{}
  if(fs.existsSync(temp))fs.unlinkSync(temp);
  if(proxy){proxy.closeAllConnections();await new Promise(resolve=>proxy.close(resolve));}
}
