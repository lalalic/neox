// Step 3: approved Q-style concept -> textured 3D sprite (Hyper3D Rodin GLB).
// The local worker returns a compact GLB (one mesh, one JPEG base-colour texture);
// this module verifies it and renders it with plain WebGL2.
const el=name=>document.getElementById(name);
const MODEL='Hyper3D Rodin Gen-2.5',MAX_GLB=24*1024*1024;

export function parseGLB(buffer){
 const view=new DataView(buffer);
 if(buffer.byteLength<28||view.getUint32(0,true)!==0x46546c67||view.getUint32(4,true)!==2||view.getUint32(8,true)!==buffer.byteLength)
  throw Error('Not a GLB 2.0 asset');
 const jsonLength=view.getUint32(12,true);
 if(view.getUint32(16,true)!==0x4e4f534a||20+jsonLength+8>buffer.byteLength)throw Error('Bad GLB JSON chunk');
 const doc=JSON.parse(new TextDecoder().decode(new Uint8Array(buffer,20,jsonLength)));
 const binStart=20+jsonLength,binLength=view.getUint32(binStart,true);
 if(view.getUint32(binStart+4,true)!==0x004e4942||binStart+8+binLength>buffer.byteLength)throw Error('Bad GLB BIN chunk');
 const bin=binStart+8;
 const slice=index=>{
  const v=doc.bufferViews?.[index];
  if(!v||(v.buffer??0)!==0||v.byteStride||(v.byteOffset??0)+v.byteLength>binLength)throw Error('Bad buffer view');
  return {offset:bin+(v.byteOffset??0),length:v.byteLength};
 };
 const kinds={SCALAR:1,VEC2:2,VEC3:3},types={5126:Float32Array,5125:Uint32Array,5123:Uint16Array};
 const read=(index,type,component)=>{
  const a=doc.accessors?.[index];
  if(!a||a.type!==type||!component.includes(a.componentType)||a.sparse)throw Error('Unsupported accessor');
  const s=slice(a.bufferView),T=types[a.componentType],n=a.count*kinds[type],start=s.offset+(a.byteOffset??0);
  if(start%T.BYTES_PER_ELEMENT||(a.byteOffset??0)+n*T.BYTES_PER_ELEMENT>s.length)throw Error('Accessor out of range');
  return new T(buffer,start,n);
 };
 const prims=(doc.meshes?.[0]?.primitives)||[];
 if(!prims.length||prims.length>8)throw Error('Unexpected mesh layout');
 const parts=[];let vertices=0,triangles=0;const min=[Infinity,Infinity,Infinity],max=[-Infinity,-Infinity,-Infinity];
 for(const p of prims){
  if((p.mode??4)!==4)throw Error('Only triangles are supported');
  const position=read(p.attributes.POSITION,'VEC3',[5126]),count=position.length/3;
  const normal=p.attributes.NORMAL!==undefined?read(p.attributes.NORMAL,'VEC3',[5126]):null;
  const uv=p.attributes.TEXCOORD_0!==undefined?read(p.attributes.TEXCOORD_0,'VEC2',[5126]):null;
  const index=read(p.indices,'SCALAR',[5125,5123]);
  if((normal&&normal.length!==count*3)||(uv&&uv.length!==count*2)||index.length%3)throw Error('Inconsistent attributes');
  for(let i=0;i<position.length;i++){const x=position[i];if(!Number.isFinite(x)||Math.abs(x)>1e4)throw Error('Invalid coordinate');const k=i%3;if(x<min[k])min[k]=x;if(x>max[k])max[k]=x;}
  for(const i of index)if(i>=count)throw Error('Index out of range');
  parts.push({position,normal,uv,index});vertices+=count;triangles+=index.length/3;
 }
 let texture=null;
 const tex=doc.materials?.[0]?.pbrMetallicRoughness?.baseColorTexture?.index;
 if(tex!==undefined){
  const image=doc.images?.[doc.textures?.[tex]?.source];
  if(!image||!/^image\/(jpeg|png)$/.test(image.mimeType))throw Error('Unsupported texture');
  const s=slice(image.bufferView);texture=new Blob([new Uint8Array(buffer,s.offset,s.length)],{type:image.mimeType});
 }
 return {parts,texture,vertices,triangles,min,max};
}

export async function viewer(asset){
 const canvas=el('gnm-mesh'),gl=canvas.getContext('webgl2',{preserveDrawingBuffer:true,antialias:true});
 if(!gl)throw Error('WebGL2 unavailable');
 const ratio=Math.min(2,window.devicePixelRatio||1);canvas.width=canvas.height=Math.round(512*ratio);
 function shader(type,src){const x=gl.createShader(type);gl.shaderSource(x,src);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(x));return x}
 const pg=gl.createProgram();
 const vs=shader(gl.VERTEX_SHADER,`#version 300 es
layout(location=0) in vec3 position;layout(location=1) in vec3 normal;layout(location=2) in vec2 uv;
uniform mat3 turn;uniform vec3 center;uniform float scale;
out vec3 nrm;out vec2 st;
void main(){vec3 p=turn*((position-center)*scale);nrm=turn*normal;st=uv;gl_Position=vec4(p.x,p.y,-p.z*.5,1.);}`);
 const fs=shader(gl.FRAGMENT_SHADER,`#version 300 es
precision highp float;in vec3 nrm;in vec2 st;uniform sampler2D map;uniform bool textured;out vec4 outColor;
void main(){vec3 n=normalize(gl_FrontFacing?nrm:-nrm);
 vec3 base=textured?texture(map,st).rgb:vec3(.78,.82,.86);
 float key=max(0.,dot(n,normalize(vec3(-.45,.55,.75)))),fill=max(0.,dot(n,normalize(vec3(.6,.1,.5))));
 float rim=pow(1.-max(0.,n.z),3.);
 outColor=vec4(base*(.46+.58*key+.18*fill)+vec3(.10)*rim,1.);}`);
 gl.attachShader(pg,vs);gl.attachShader(pg,fs);gl.linkProgram(pg);gl.deleteShader(vs);gl.deleteShader(fs);
 if(!gl.getProgramParameter(pg,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(pg));
 gl.useProgram(pg);
 const buffers=[],arrays=[];
 const upload=(data,target=gl.ARRAY_BUFFER)=>{const b=gl.createBuffer();buffers.push(b);gl.bindBuffer(target,b);gl.bufferData(target,data,gl.STATIC_DRAW);return b};
 for(const part of asset.parts){
  const vao=gl.createVertexArray();arrays.push(vao);gl.bindVertexArray(vao);
  upload(part.position);gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,0,0);
  if(part.normal){upload(part.normal);gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,3,gl.FLOAT,false,0,0);}else gl.vertexAttrib3f(1,0,0,1);
  if(part.uv){upload(part.uv);gl.enableVertexAttribArray(2);gl.vertexAttribPointer(2,2,gl.FLOAT,false,0,0);}
  upload(part.index,gl.ELEMENT_ARRAY_BUFFER);
  part.vao=vao;part.type=part.index instanceof Uint32Array?gl.UNSIGNED_INT:gl.UNSIGNED_SHORT;
 }
 gl.bindVertexArray(null);
 let texture=null;
 if(asset.texture){
  const bitmap=await createImageBitmap(asset.texture);
  texture=gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,texture);
  gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,bitmap);bitmap.close();
  gl.generateMipmap(gl.TEXTURE_2D);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR_MIPMAP_LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
 }
 const center=asset.min.map((v,i)=>(v+asset.max[i])/2);
 const extent=Math.max(...asset.max.map((v,i)=>v-asset.min[i]));
 gl.uniform3fv(gl.getUniformLocation(pg,'center'),center);
 gl.uniform1f(gl.getUniformLocation(pg,'scale'),1.7/extent);
 gl.uniform1i(gl.getUniformLocation(pg,'textured'),texture?1:0);
 gl.uniform1i(gl.getUniformLocation(pg,'map'),0);
 const turn=gl.getUniformLocation(pg,'turn'),yaw=el('gnm-yaw');
 let pitch=0;
 function draw(){
  const a=Number(yaw.value)*Math.PI/180,c=Math.cos(a),s=Math.sin(a),cp=Math.cos(pitch),sp=Math.sin(pitch);
  // column-major: R = pitch(X) * yaw(Y)
  gl.uniformMatrix3fv(turn,false,[c,sp*s,-cp*s, 0,cp,sp, s,-sp*c,cp*c]);
  gl.viewport(0,0,canvas.width,canvas.height);gl.enable(gl.DEPTH_TEST);
  gl.clearColor(.061,.111,.133,1);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
  if(texture){gl.activeTexture(gl.TEXTURE0);gl.bindTexture(gl.TEXTURE_2D,texture);}
  for(const part of asset.parts){gl.bindVertexArray(part.vao);gl.drawElements(gl.TRIANGLES,part.index.length,part.type,0);}
  gl.bindVertexArray(null);
  if(gl.getError()!==gl.NO_ERROR)throw Error('3D sprite rasterization error');
 }
 let drag=null;
 const down=e=>{drag={x:e.clientX,y:e.clientY,yaw:Number(yaw.value),pitch};canvas.setPointerCapture(e.pointerId);};
 const move=e=>{
  if(!drag)return;
  const next=((drag.yaw+(e.clientX-drag.x)*.6+540)%360)-180;yaw.value=String(Math.round(next));
  pitch=Math.max(-.6,Math.min(.6,drag.pitch+(e.clientY-drag.y)*.006));draw();
 };
 const up=()=>{drag=null;};
 yaw.addEventListener('input',draw);canvas.addEventListener('pointerdown',down);
 canvas.addEventListener('pointermove',move);canvas.addEventListener('pointerup',up);canvas.addEventListener('pointercancel',up);
 draw();
 return {vertices:asset.vertices,triangles:asset.triangles,dispose(){
  yaw.removeEventListener('input',draw);canvas.removeEventListener('pointerdown',down);
  canvas.removeEventListener('pointermove',move);canvas.removeEventListener('pointerup',up);canvas.removeEventListener('pointercancel',up);
  gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
  for(const b of buffers)gl.deleteBuffer(b);for(const v of arrays)gl.deleteVertexArray(v);
  if(texture)gl.deleteTexture(texture);gl.deleteProgram(pg);
 }};
}

const hex=/^[0-9a-f]{64}$/,jobPattern=/^[0-9a-f]{48}$/;
const spin=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const stages={queued:'已提交给 Rodin，排队中…',generating:'Rodin 正在建模（约 1 分钟）…',downloading:'正在下载模型…',packing:'正在整理贴图…'};
export function mountGNM(){
 const appearance=mountAppearance();
 const btn=el('gnm-start'),out=el('gnm-status'),pane=el('gnm-result');
 let selection=null,pending=null,renderer=null,active=null;
 function setConcept(key){
  if(key===selection)return;
  pending?.abort();pending=null;
  if(active)void api('cancel',active).catch(()=>{});
  active=null;selection=key;renderer?.dispose();renderer=null;appearance.candidate(null);
  pane.hidden=true;btn.disabled=!key;btn.textContent='生成 3D 形象';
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
  btn.disabled=true;btn.textContent='生成中…';out.textContent='正在提交设定图…';
  const live=()=>selection===key&&pending===ctrl&&!ctrl.signal.aborted;
  try{
   const ack=await (await api('start',key)).json();
   if(!jobPattern.test(ack.id)||ack.sha256!==key.sha256)throw Error('Invalid job receipt');
   const args={jobId:ack.id,sha256:ack.sha256},deadline=Date.now()+9*60*1000;
   if(!live()){void api('cancel',args).catch(()=>{});return;}
   active=args;
   while(live()&&Date.now()<deadline){
    await spin(2500);if(!live())return;
    const state=await (await api('status',args,ctrl.signal)).json();
    if(!live())return;
    if(state.status==='expired'||state.status==='cancelled'){out.textContent='这次生成已结束，可以重新生成。';return;}
    if(state.status==='timeout'){out.textContent='Rodin 建模超时。第 2 步的图还在，可以重试。';return;}
    if(state.status==='failed'){out.textContent='Rodin 没能生成模型。第 2 步的图还在，可以重试。';return;}
    if(state.status==='running'){out.textContent=stages[state.stage]||'生成中…';continue;}
    if(state.status!=='ready')throw Error('Unexpected job state');
    if(state.sha256!==key.sha256||!hex.test(state.meshSHA256)||state.model!==MODEL||state.format!=='glb')
      throw Error('Model belongs to another concept');
    out.textContent='正在载入模型…';
    const response=await api('mesh',args,ctrl.signal);
    const length=Number(response.headers.get('Content-Length')),type=response.headers.get('Content-Type');
    if(!Number.isSafeInteger(length)||length<28||length>MAX_GLB||type!=='model/gltf-binary')
      throw Error('Invalid model payload');
    const data=await response.arrayBuffer();
    const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',data)),
      byte=>byte.toString(16).padStart(2,'0')).join('');
    if(!live())return;
    if(digest!==state.meshSHA256)throw Error('Model integrity changed');
    const asset=parseGLB(data);
    if(asset.vertices!==state.vertices||asset.triangles!==state.triangles)throw Error('Topology differs from manifest');
    el('gnm-yaw').value='0';
    renderer=await viewer(asset);
    if(!live()){renderer.dispose();renderer=null;return;}
    appearance.candidate({...key,jobId:args.jobId,meshSHA256:state.meshSHA256});
    pane.hidden=false;
    out.textContent=`已生成 · ${Math.round(state.triangles/1000)}k 面 · ${asset.texture?'带贴图':'无贴图'}。拖动可旋转。`;
    return;
   }
   if(live()){
    void api('cancel',args).catch(()=>{});active=null;
    out.textContent='生成超时。第 2 步的图还在，可以重试。';
   }
  }catch(e){
   if(live()){
    renderer?.dispose();renderer=null;pane.hidden=true;
    out.textContent=e.status===401?'请先重新登录 Neo Personal。':
        e.status===409?'这张设定图没有选定或已过期，请重新选定。':
        e.status===429?'正在生成另一个 3D 形象，稍后再试。':
        e.status===503?'本机 3D 生成服务暂不可用，第 2 步的图没有改动。':
        '3D 形象没能完成，第 2 步的图没有改动。';
   }
  }finally{
   if(pending===ctrl){
    pending=null;btn.disabled=!selection;btn.textContent=renderer?'重新生成':'生成 3D 形象';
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
  apply.disabled=busy||!selected||!state?.storageAvailable||state?.activeSHA256===selected?.meshSHA256;
  revert.disabled=busy||!state?.canRevert||!state?.storageAvailable;
 };
 function notes(prefix=''){
  if(!prefix&&!state?.activeSHA256&&!state?.canRevert&&!state?.recovered&&state?.storageAvailable){
   label.textContent='';return;
  }
  if(!state?.storageAvailable){label.textContent='桌面外观暂时无法读取。你的预览不受影响。';return;}
  const fallback=state.recovered?'恢复到最后可用的外观。':'';
  const name=state.activeSHA256?'自定义 3D 形象':'默认形象';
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
  const data=action==='apply'?{...selected,expectedRevision:state.revision}:{expectedRevision:state.revision};
  const fixed=JSON.stringify([action,data]);
  if(!ticket||ticket.fixed!==fixed)ticket={fixed,id:crypto.randomUUID()};
  const before=state.revision;
  busy=true;sync();
  label.textContent=action==='apply'?'正在应用到桌面…':'正在撤回上一版…';
  let refreshAfter=false;
  try{
   const next=await call(action,{...data,requestId:ticket.id});
   if(serial!==operation||next.revision<before||action==='apply'&&next.activeSHA256!==data.meshSHA256)
    throw Error('Unverified appearance receipt');
   state=next;ticket=null;
   notes(action==='apply'?'已应用。':'已撤回。');
  }catch(e){
   if(e.status===409){ticket=null;refreshAfter=true;label.textContent='桌面外观或这版模型已更新。确认当前预览后再试。';}
   else if(e.status===401)label.textContent='请重新登录 Neo Personal。';
   else if(e.status===422)label.textContent='这版模型不兼容桌面 Sprite。已保留原来的外观。';
   else label.textContent='没收到桌面确认。可以重试，重试不会重复替换。';
  }finally{busy=false;sync();if(refreshAfter)void refresh(false);}
 }
 apply.addEventListener('click',()=>void change('apply'));
 revert.addEventListener('click',()=>void change('revert'));
 void refresh();
 return {candidate(value){selected=value;sync();if(value&&!state)void refresh();}};
}
