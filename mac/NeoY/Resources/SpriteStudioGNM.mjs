const el=name=>document.getElementById(name);
function mesh(b){
const canvas=el('gnm-mesh'),gl=canvas.getContext('webgl2',{preserveDrawingBuffer:true,antialias:true});
if(!gl)throw Error('WebGL2 unavailable');
const h=new DataView(b),n=h.getUint32(4,true),t=h.getUint32(8,true);
if(h.getUint32(0,true)!==0x314d4e47||!n||n>60000||!t||t>120000||b.byteLength!==12+48*n+12*t)throw Error('Bad GNM wire asset');
let offset=12;
const array=()=>{const a=new Float32Array(b,offset,n*3);offset+=n*12;if(a.some(x=>!Number.isFinite(x)))throw Error('invalid mesh coordinate');return a};
const inputs=[array(),array(),array(),array()],tri=new Uint32Array(b,offset,t*3);
if(tri.some(i=>i>=n))throw Error('invalid GNM triangle');
function shader(type,src){const x=gl.createShader(type);gl.shaderSource(x,src);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(x));return x}
const pg=gl.createProgram(),buffers=[];
const vertex=shader(gl.VERTEX_SHADER,`#version 300 es
layout(location=0) in vec3 neutral;
layout(location=1) in vec3 fitted;
layout(location=2) in vec3 normalA;
layout(location=3) in vec3 normalB;
uniform float yaw;uniform float expression;
out vec3 nrm;out float span;
void main(){
  vec3 p=mix(neutral,fitted,expression),nv=mix(normalA,normalB,expression);
  float c=cos(yaw),s=sin(yaw);
  mat3 rotate=mat3(c,0.,-s,0.,1.,0.,s,0.,c);
  p=rotate*p;nrm=normalize(rotate*nv);span=p.y;
  gl_Position=vec4(p.x*.88,p.y*.88,-p.z*.45,1.);
}`);
const fragment=shader(gl.FRAGMENT_SHADER,`#version 300 es
precision highp float;
in vec3 nrm;in float span;out vec4 outColor;
void main(){
  vec3 n=gl_FrontFacing?normalize(nrm):-normalize(nrm);
  float illumination=.36+.64*max(0.,dot(n,normalize(vec3(-.5,.62,.82))));
  vec3 clay=mix(vec3(.48,.65,.67),vec3(.81,.88,.80),clamp(span*.28+.48,0.,1.));
  outColor=vec4(clay*illumination,1.);
}`);
gl.attachShader(pg,vertex); gl.attachShader(pg,fragment);gl.linkProgram(pg);gl.deleteShader(vertex);gl.deleteShader(fragment);if(!gl.getProgramParameter(pg,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(pg));gl.useProgram(pg);
for(const [i,a] of inputs.entries()){
 const p=gl.createBuffer();buffers.push(p);gl.bindBuffer(gl.ARRAY_BUFFER,p);gl.bufferData(gl.ARRAY_BUFFER,a,gl.STATIC_DRAW);
 gl.enableVertexAttribArray(i);gl.vertexAttribPointer(i,3,gl.FLOAT,false,0,0);
}
const faces=gl.createBuffer();buffers.push(faces);gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,faces);gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,tri,gl.STATIC_DRAW);
const u=gl.getUniformLocation(pg,'yaw'), v=gl.getUniformLocation(pg,'expression');
function draw(){
 gl.viewport(0,0,canvas.width,canvas.height);gl.enable(gl.DEPTH_TEST);
 gl.clearColor(.061,.111,.133,1);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
 gl.uniform1f(u,Number(el('gnm-yaw').value)*Math.PI/180);gl.uniform1f(v,Number(el('gnm-morph').value)/100);
 gl.drawElements(gl.TRIANGLES,t*3,gl.UNSIGNED_INT,0);
 if(gl.getError()!==gl.NO_ERROR)throw Error('GNM mesh rasterization error');
}
el('gnm-yaw').addEventListener('input',draw);el('gnm-morph').addEventListener('input',draw);
draw();
return {count:n,faces:t,dispose(){
 el('gnm-yaw').removeEventListener('input',draw);el('gnm-morph').removeEventListener('input',draw);
 gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);for(const buffer of buffers)gl.deleteBuffer(buffer);gl.deleteProgram(pg);
}};
}
const hex=/^[0-9a-f]{64}$/,jobPattern=/^[0-9a-f]{48}$/;
const spin=ms=>new Promise(resolve=>setTimeout(resolve,ms));
export function mountGNM(){
 const appearance=mountAppearance();
 const btn=el('gnm-start'),out=el('gnm-status'),pane=el('gnm-result');
 let selection=null,pending=null,renderer=null,active=null;
 function setConcept(key){
  if(key===selection)return;
  pending?.abort();pending=null;
  if(active)void api('cancel',active).catch(()=>{});
  active=null;selection=key;renderer?.dispose();renderer=null;appearance.candidate(null);
  pane.hidden=true;btn.disabled=!key;btn.textContent='生成 3D 预览';
  out.textContent=key?'':'先点「用这版」。';
 }
 async function api(name,data,signal){
  const response=await fetch('./api/gnm/'+name,{method:'POST',mode:'same-origin',credentials:'same-origin',
   cache:'no-store',redirect:'error',signal,headers:{'Content-Type':'application/json','X-Neo-Sprite-Processing':'local-gnm-'+name+'-v1'},
   body:JSON.stringify(data)});
  if(!response.ok)throw Object.assign(Error('Preview unavailable'),{status:response.status});
  return response;
 }
 btn.addEventListener('click',async()=>{
  if(!selection||pending)return;
  const key=selection, ctrl=new AbortController();
  pending=ctrl;renderer?.dispose();renderer=null;pane.hidden=true;appearance.candidate(null);
  btn.disabled=true;btn.textContent='拟合中…';out.textContent='正在本机拟合…';
  const live=()=>selection===key&&pending===ctrl&&!ctrl.signal.aborted;
  try{
   const ack=await (await api('start',key)).json();
   if(!jobPattern.test(ack.id)||ack.sha256!==key.sha256)throw Error('Invalid fit receipt');
   const args={jobId:ack.id,sha256:ack.sha256},deadline=Date.now()+95000;
   if(!live()){void api('cancel',args).catch(()=>{});return;}
   active=args;
   while(live()&&Date.now()<deadline){
    await spin(720);if(!live())return;
    const state=await (await api('status',args,ctrl.signal)).json();
    if(!live())return;
    if(state.status==='expired'||state.status==='cancelled'){out.textContent='预览已结束，可以重新生成。';return;}
    if(state.status==='no_face'){out.textContent='没能检测到一个可拟合的脸。请换一张正脸设定图再试。';return;}
    if(state.status!=='running'&&state.status!=='ready')throw Error('Fit did not complete');
    if(state.status!=='ready')continue;
    if(state.sha256!==key.sha256||!hex.test(state.meshSHA256)||state.model!=='Google GNM v4')
      throw Error('Preview belongs to another concept');
    const response=await api('mesh',args,ctrl.signal);
    const length=Number(response.headers.get('Content-Length')),type=response.headers.get('Content-Type');
    if(!Number.isSafeInteger(length)||length<12||length>2*1024*1024||type!=='application/octet-stream')
      throw Error('Invalid mesh payload');
    const data=await response.arrayBuffer();
    const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',data)),
      byte=>byte.toString(16).padStart(2,'0')).join('');
    if(!live())return;
    if(digest!==state.meshSHA256)throw Error('Mesh integrity changed');
    el('gnm-yaw').value='0';el('gnm-morph').value='0';
    renderer=mesh(data);
    if(renderer.count!==state.vertices||renderer.faces!==state.triangles)throw Error('Topology differs from manifest');
    appearance.candidate({...key,jobId:args.jobId,meshSHA256:state.meshSHA256});
    pane.hidden=false;out.textContent='已生成 · 无贴图';
    return;
   }
   if(live()){
    void api('cancel',args).catch(()=>{});active=null;
    out.textContent='本机拟合超时。第 2 步的图还在，可以重试预览。';
   }
  }catch(e){
   if(live()){
    renderer?.dispose();renderer=null;pane.hidden=true;
    out.textContent=e.status===401?'请先重新登录 Neo Personal。':
        e.status===409?'这张设定图没有选定或已过期，请重新选定。':
        e.status===429?'本机正在拟合另一张图，稍后再试。':
        e.status===503?'本机 3D 拟合服务暂不可用，第 2 步的图没有改动。':
        '3D 预览没能完成，第 2 步的图没有改动。';
   }
  }finally{
   if(pending===ctrl){
    pending=null;btn.disabled=!selection;btn.textContent=renderer?'再生成预览':'生成 3D 预览';
   }
  }
 });
 return {setConcept};
}


function mountAppearance(){
 const apply=el('gnm-apply'),revert=el('gnm-revert'),label=el('appearance-status');
 let selected=null, state=null, operation=0, busy=false, ticket=null;
 const sync=()=>{
  apply.hidden=!selected;revert.hidden=!state?.canRevert;
  apply.disabled=busy||!selected||!state?.storageAvailable;
  revert.disabled=busy||!state?.canRevert||!state?.storageAvailable;
 };
 function notes(prefix=''){
  if(!prefix&&!state?.activeSHA256&&!state?.canRevert&&!state?.recovered&&state?.storageAvailable){
   label.textContent='';return;
  }
  if(!state?.storageAvailable){label.textContent='桌面外观暂时无法读取。你的预览不受影响。';return;}
  const fallback=state.recovered?'恢复到最后可用的外观。':'';
  const name=state.activeSHA256?'自定义头部':'默认头部';
  const visibility=state.visible?'':'桌面 Sprite 当前未显示。';
  label.textContent=[prefix,fallback,'当前：'+name+'。',visibility].filter(Boolean).join(' ');
 }
 async function call(action,data){
  const res=await fetch('./api/appearance/'+action,{method:'POST',mode:'same-origin',credentials:'same-origin',
    cache:'no-store',redirect:'error',headers:{'Content-Type':'application/json',
    'X-Neo-Sprite-Processing':'sprite-appearance-'+action+'-v1'},body:JSON.stringify(data)});
  if(!res.ok)throw Object.assign(Error('Appearance operation failed'),{status:res.status});
  const value=await res.json();
  if(!Number.isSafeInteger(value.revision)||value.revision<0||
     typeof value.visible!=='boolean'||typeof value.canRevert!=='boolean'||typeof value.storageAvailable!=='boolean'||
     typeof value.recovered!=='boolean'||(value.activeSHA256!==undefined&&!hex.test(value.activeSHA256)))
   throw Error('Invalid appearance receipt');
  return value;
 }
 async function refresh(showState=true){
  const serial=operation;
  try{
   const value=await call('status',{});
   if(serial!==operation||busy||value.revision<(state?.revision??0))return;
   state=value;
   if(showState)notes();
  }catch{
   if(serial===operation&&!busy&&showState&&selected)label.textContent='暂时无法检查桌面外观。你的预览不受影响。';
  }finally{sync();}
 }
 async function change(action){
  if(busy||!state?.storageAvailable)return;
  if(action==='apply'&&!selected||action==='revert'&&!state.canRevert)return;
  const serial=++operation;
  const data=action==='apply'?{...selected,expression:Number(el('gnm-morph').value),expectedRevision:state.revision}:
     {expectedRevision:state.revision};
  const fixed=JSON.stringify([action,data]);
  if(!ticket||ticket.fixed!==fixed)ticket={fixed,id:crypto.randomUUID()};
  const before=state.revision;
  busy=true;sync();
  label.textContent=action==='apply'?'正在应用到桌面…':'正在撤回上一版…';
  let refreshAfter=false;
  try{
   const next=await call(action,{...data,requestId:ticket.id});
   if(serial!==operation||next.revision<before||action==='apply'&&(
     next.activeSHA256!==data.meshSHA256||next.expression!==data.expression))throw Error('Unverified appearance receipt');
   state=next;ticket=null;
   notes(action==='apply'?'已应用。':'已撤回。');
  }catch(e){
   if(e.status===409){ticket=null;refreshAfter=true;label.textContent='桌面外观或这版预览已更新。确认当前预览后再试。';}
   else if(e.status===401)label.textContent='请重新登录 Neo Personal。';
   else if(e.status===422)label.textContent='这版头部不兼容。已保留原来的外观。';
   else label.textContent='没收到桌面确认。可以重试，重试不会重复替换。';
  }finally{busy=false;sync();if(refreshAfter)void refresh(false);}
 }
 apply.addEventListener('click',()=>void change('apply'));
 revert.addEventListener('click',()=>void change('revert'));
 void refresh();
 return {candidate(value){selected=value;sync();if(value&&!state)void refresh();}};
}
