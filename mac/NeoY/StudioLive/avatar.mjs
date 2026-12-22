import * as T from './three.mjs';

const palette={skin:0xeeb184,ear:0xce806d,hair:0x392440,quiff:0x593554,
  black:0x291c38,white:0xfff2e7,iris:0x946158,glasses:0x322440,blush:0xf07773,
  lips:0x532942,tongue:0xe26882};
const clamp=(x,a,b)=>Math.min(b,Math.max(a,x));
const lerp=(a,b,t)=>a+(b-a)*t;

function builtin(kind){
  const robot=kind==='orbit',head=new T.Group();
  const theme=robot?{...palette,skin:0x83d9bb,ear:0x529e9d,hair:0x464079,quiff:0x97bffa,
      black:0x192640,glasses:0x372b69,iris:0x275b80,blush:0x4e90bd,lips:0x2f3559,tongue:0xe6a984}:palette;
  const mats=new Map(), geometries=new Set();
  const material=(key)=> {
    if(!mats.has(key)) mats.set(key,new T.MeshStandardMaterial({color:theme[key],roughness:.79}));
    return mats.get(key);
  };
  const sphere=new T.SphereGeometry(1,32,22);
  geometries.add(sphere);
  function mesh(parent,geom,key,x,y,z,sx=1,sy=1,sz=1){
    geometries.add(geom);
    const v=new T.Mesh(geom,material(key));
    v.position.set(x,y,z);v.scale.set(sx,sy,sz);
    parent.add(v);return v;
  }
  const ball=(g,key,x,y,z,sx,sy,sz)=>mesh(g,sphere,key,x,y,z,sx,sy,sz);
  const curve=(g,key,xyz,width)=>{
    const c=new T.CatmullRomCurve3(xyz.map(([x,y,z])=>new T.Vector3(x,y,z)));
    return mesh(g,new T.TubeGeometry(c,20,width,8,false),key,0,0,0);
  };
  ball(head,'skin',0,-.015,0,1,1.12,.72);
  ball(head,'skin',0,-.57,.025,.75,.49,.62);
  for(const s of [-1,1]){
    ball(head,'skin',s*.94,-.09,.015,.242,.325,.195);
    ball(head,'ear',s*1.032,-.09,.143,.103,.182,.086);
    ball(head,'hair',s*.87,.41,0,.24,.5,.52);
  }
  if(robot){
    ball(head,'hair',0,.36,-.24,1.04,.86,.68);
    for(const sign of [-1,1]){
      const fin=mesh(head,new T.ConeGeometry(.29,.73,4),'quiff',sign*.81,.83,.06,1,1,.72);
      fin.rotation.z=-sign*.42;
      ball(head,'hair',sign*.96,.01,.24,.23,.26,.18);
      ball(head,'quiff',sign*1.02,.06,.37,.12,.12,.065);
    }
    curve(head,'glasses',[[0,.95,-.04],[.09,1.25,-.06],[.27,1.43,-.04]],.045);
    ball(head,'quiff',.27,1.43,-.04,.11,.11,.11);
  }else{
  ball(head,'hair',0,.59,-.10,1.035,.72,.72);
  ball(head,'hair',-.33,.91,.21,.71,.46,.59).rotation.z=.19;
  ball(head,'hair',.25,.97,.13,.75,.41,.65).rotation.z=-.18;
  ball(head,'quiff',-.22,1.04,.36,.62,.20,.39).rotation.z=.20;
  ball(head,'hair',.54,.75,.41,.52,.31,.39).rotation.z=-.39;
  ball(head,'quiff',.37,1.04,.39,.42,.15,.31).rotation.z=-.25;
  }
  ball(head,'skin',0,-.083,.714,.16,.148,.21);
  for(const s of [-1,1]) ball(head,'blush',s*.57,-.29,.516,.13,.061,.038);
  const eyes=[];
  for(const s of [-1,1]){
    const g=new T.Group();
    g.position.set(s*.41,.146,.64);head.add(g);
    const eyelid=new T.Group();g.add(eyelid);
    ball(eyelid,'white',0,0,.004,.212,.17,.057);
    ball(eyelid,'iris',0,-.006,.061,.101,.117,.024);
    ball(eyelid,'black',0,-.006,.082,.050,.065,.016);
    ball(eyelid,'white',-.031,.039,.096,.022,.022,.008);
    const closed=curve(g,'black',[[-.17,.004,.063],[-.06,-.022,.082],[.061,-.022,.082],[.17,.004,.063]],.024);
    const brow=curve(head,'hair',[[s*.20,.355,.677],[s*.34,.408,.683],[s*.50,.402,.621],[s*.61,.365,.565]],.043);
    mesh(g,new T.TorusGeometry(.251,.03,12,48),'glasses',0,0,.095,1.055,.905,1);
    eyes.push({eyelid,closed,brow});
  }
  curve(head,'glasses',[[-.147,.192,.735],[0,.226,.767],[.147,.192,.735]],.028);
  const lips=ball(head,'lips',0,-.456,.657,.22,.075,.046);
  const tongue=ball(head,'tongue',0,-.482,.70,.12,.034,.024);
  const smile=curve(head,'lips',[[-.23,-.393,.667],[-.12,-.466,.701],[0,-.488,.723],[.12,-.466,.701],[.23,-.393,.667]],.028);
  function apply(state){
    for(let i=0;i<2;i++){
      // In the image coordinates subject-left appears at the right of an unmirrored feed.
      const blink=clamp((i===0?state.blinkR:state.blinkL)*1.3,0,1);
      eyes[i].eyelid.scale.y=clamp(1-blink*1.16,.07,1);
      eyes[i].eyelid.visible=blink<.79;
      eyes[i].closed.visible=blink>=.79;
      eyes[i].brow.position.y=state.smile*.036;
    }
    lips.scale.set(.15+state.smile*.12,.047+state.jaw*.31,.056);
    lips.position.y=-.448-state.jaw*.095;
    const open=state.jaw>.12;
    lips.visible=open;tongue.visible=state.jaw>.25;
    tongue.scale.set(.11+state.smile*.045,.027+state.jaw*.034,.025);
    tongue.position.y=lips.position.y-.025-state.jaw*.078;
    smile.visible=!open;smile.scale.x=.72+state.smile*.35;smile.scale.y=.93+state.smile*.18;
    return {eyeShapesClosed:eyes.map(eye=>eye.closed.visible),mouthShapeOpen:lips.visible};
  }
  return {head,apply,dispose(){for(const x of geometries)x.dispose();for(const x of mats.values())x.dispose();}};
}

export const builtins={
  pip:{key:'pip',name:'眼镜小子',create:()=>builtin('pip')},
  orbit:{key:'orbit',name:'薄荷宇航员',create:()=>builtin('orbit')}
};

export function faceRenderer(canvas,selected=builtins.pip,{preview=false}={}){
  const render=new T.WebGLRenderer({canvas,alpha:true,antialias:true,preserveDrawingBuffer:preview});
  render.setClearColor(0x000000,0);
  render.outputColorSpace=T.SRGBColorSpace;
  const scene=new T.Scene();
  const cam=new T.OrthographicCamera(0,1,0,-1,.1,3000);
  cam.position.z=1200;
  scene.add(new T.HemisphereLight(0xffecd9,0x9a71aa,2.55));
  const key=new T.DirectionalLight(0xffefd3,2.35);
  key.position.set(-450,780,1100); scene.add(key);
  const rim=new T.DirectionalLight(0xc7a3ff,1.45);
  rim.position.set(350,-500,-200);scene.add(rim);
  const rig=new T.Group();scene.add(rig);
  let active=null,label=null;
  function setModel(descriptor){
    const next=descriptor.create();
    rig.add(next.head);
    const last=active;
    active=next;label=descriptor.key;
    if(last){rig.remove(last.head);last.dispose();}
  }
  try{setModel(selected);}catch(error){render.dispose();if(preview)render.forceContextLoss();throw error;}

  const turn=new T.Matrix4(), pose=new T.Quaternion(), a=new T.Vector3(), b=new T.Vector3();
  const qSmooth=new T.Quaternion();
  const Euler=new T.Euler(0,0,0,'YXZ');
  const neutral={x:0,y:0,szX:1,szY:1,blinkL:0,blinkR:0,smile:0,jaw:0};
  let state=null, w=0,h=0, last=0;
  function draw(f,W,H,now){
    if(w!==W||h!==H){w=W;h=H;cam.right=W;cam.bottom=-H;cam.updateProjectionMatrix();render.setSize(w,h,false);state=null;}
    const m=f.matrix;
    // MediaPipe publishes a column-major metric head transform. Normalise the
    // rotation separately from its translation and constrain extreme profiles.
    if(m.length!==16)return null;
    turn.fromArray(m);
    a.setFromMatrixColumn(turn,0);b.setFromMatrixColumn(turn,1);
    if(a.lengthSq()<.01||b.lengthSq()<.01)return null;
    turn.extractRotation(turn);pose.setFromRotationMatrix(turn);
    Euler.setFromQuaternion(pose,'YXZ');
    Euler.x=clamp(Euler.x,-.64,.64);
    Euler.y=clamp(Euler.y,-.90,.90);
    Euler.z=clamp(Euler.z,-.82,.82);
    pose.setFromEuler(Euler);
    const y=f.y*H-f.height*H*.03;
    // An opaque, slightly oversized head covers the full central face.
    // A broader oval at yaw preserves coverage without recolouring the body.
    const szY=f.height*H*.58;
    const szX=Math.max(f.width*W*.62,szY*.72)*(1+Math.abs(Euler.y)*.10);
    const goal={...neutral,x:f.x*W,y,szX,szY,blinkL:f.blinkL,blinkR:f.blinkR,smile:f.smile,jaw:f.jaw};
    const blend=state?1-Math.exp(-Math.min(125,now-last)/48):1;
    last=now;
    if(!state){state={...goal};qSmooth.copy(pose);}
    else {for(const k of Object.keys(state))state[k]=lerp(state[k],goal[k],blend);qSmooth.slerp(pose,blend);}
    rig.position.set(state.x,-state.y,0);
    rig.scale.set(state.szX,state.szY,Math.min(state.szX,state.szY));
    active.head.quaternion.copy(qSmooth);
    const rigState=active.apply(state);
    render.render(scene,cam);
    return {yaw:Euler.y,pitch:Euler.x,roll:Euler.z,x:state.x,y:state.y,
      jaw:state.jaw,smile:state.smile,blinkL:state.blinkL,blinkR:state.blinkR,
      model:label,...rigState};
  }
  return {draw,setModel,clear(){state=null;render.clear();},dispose(){
    active?.dispose();render.dispose();if(preview)render.forceContextLoss();
  }};
}


// Local GLB subset. We never hand the file to a URL-capable loader. Every
// resource came from the same bounded BIN chunk, including optional textures.
const GLB_LIMIT=12*1024*1024, MAX_VERTICES=120000;
const GLB_CHANNELS={
  blinkL:['eyeblinkleft','blinkleft','blinkl','eyeblinkl','winkleft','winkl','eyecloseleft'],
  blinkR:['eyeblinkright','blinkright','blinkr','eyeblinkr','winkright','winkr','eyecloseright'],
  blink:['eyeblink','blink','eyesclosed'],
  jaw:['jawopen','mouthopen','moutha','visemeaa','vrcva','vrcvaa','aa','a'],
  smileL:['mouthsmileleft','mouthsmilel','smileleft','smilel'],
  smileR:['mouthsmileright','mouthsmiler','smileright','smiler'],
  smile:['smile','mouthsmile','joy','happy']
};
const alias=new Map(Object.entries(GLB_CHANNELS).flatMap(([k,words])=>words.map(w=>[w,k])));
export class AvatarImportError extends Error {}
const rigError=message=>new AvatarImportError(message);
const check=(ok,message='GLB 结构无效')=>{if(!ok)throw rigError(message);};
const integer=(n,max,min=0)=>Number.isSafeInteger(n)&&n>=min&&n<=max;
const bounded=(v,n,max=1e6)=>Array.isArray(v)&&v.length===n&&v.every(x=>Number.isFinite(x)&&Math.abs(x)<=max);
const own=(o,k)=>Object.hasOwn(o,k);
const channel=name=>typeof name==='string'?alias.get(name.toLowerCase().replace(/[^a-z0-9]/g,'')):undefined;
const channelWeight=(key,v)=>key==='blink'?Math.max(v.blinkL,v.blinkR):key.startsWith('smile')?v.smile:(v[key]??0);
const strength=(key,value)=>clamp(value*(key.startsWith('blink')?1.3:1),0,1);
function sourceShape(root){
  check(root&&typeof root==='object'&&!Array.isArray(root));
  const walk=(item,depth=0)=>{
    check(depth<26);
    if(item===null||typeof item!=='object')return;
    for(const [k,v] of Object.entries(item)){
      check(k!=='uri','只支持自包含 GLB，不允许外部文件或 URL');
      if(k==='extensionsRequired'||k==='extensionsUsed')check(Array.isArray(v)&&!v.length,'不支持要求扩展或压缩的 GLB');
      if(k==='extensions')check(v&&typeof v==='object'&&!Object.keys(v).length,'不支持要求扩展或压缩的 GLB');
      walk(v,depth+1);
    }
  };
  walk(root);return root;
}
function unpackGLB(buffer){
  check(buffer instanceof ArrayBuffer&&buffer.byteLength>=28&&buffer.byteLength<=GLB_LIMIT,'请选择 12 MiB 以内的 .glb 文件');
  const d=new DataView(buffer), bytes=new Uint8Array(buffer);
  check(d.getUint32(0,true)===0x46546c67&&d.getUint32(4,true)===2&&d.getUint32(8,true)===bytes.length,'不是有效的 GLB 2.0');
  const j=d.getUint32(12,true),binAt=20+j;
  check(j>0&&j<=768000&&j%4===0&&binAt+8<=bytes.length&&d.getUint32(16,true)===0x4e4f534a);
  const n=d.getUint32(binAt,true);
  check(n>0&&n%4===0&&binAt+n+8===bytes.length&&d.getUint32(binAt+4,true)===0x004e4942);
  let root;
  try{root=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes.subarray(20,binAt)));}
  catch{throw rigError('GLB 的 JSON 无效');}
  sourceShape(root);
  check(root.asset?.version==='2.0'&&(!root.asset.minVersion||root.asset.minVersion==='2.0'));
  check(Array.isArray(root.buffers)&&root.buffers.length===1&&integer(root.buffers[0].byteLength,n,n-3));
  return {root,bin:new DataView(buffer,binAt+8,root.buffers[0].byteLength)};
}
function imageDimensions(bin,mime){
  const b=new DataView(bin.buffer,bin.byteOffset,bin.byteLength), n=b.byteLength;
  if(mime==='image/png'){
    check(n>=33&&b.getUint32(0)===0x89504e47&&b.getUint32(4)===0x0d0a1a0a&&b.getUint32(12)===0x49484452,'内嵌 PNG 无效');
    return [b.getUint32(16),b.getUint32(20)];
  }
  check(mime==='image/jpeg'&&n>=12&&b.getUint16(0)===0xffd8,'只支持内嵌 PNG/JPEG');
  for(let at=2;at+4<n;){
    check(b.getUint8(at++)===255,'内嵌 JPEG 无效');
    while(at<n&&b.getUint8(at)===255)at++;
    if(at+2>=n)break;
    const mark=b.getUint8(at++);
    if(mark===0xda||mark===0xd9)break;
    if(mark===0x01||mark>=0xd0&&mark<=0xd7)continue;
    const size=b.getUint16(at);
    check(size>=2&&at+size<=n,'内嵌 JPEG 无效');
    if([0xc0,0xc1,0xc2].includes(mark)){check(size>=7);return [b.getUint16(at+5),b.getUint16(at+3)];}
    at+=size;
  }
  throw rigError('内嵌 JPEG 无法读取尺寸');
}
function schema(root,bin){
  const array=(name,max)=>{
    const x=root[name]??[];check(Array.isArray(x)&&x.length<=max);return x;
  };
  const list={views:array('bufferViews',384),access:array('accessors',384),meshes:array('meshes',32),nodes:array('nodes',64),
    scenes:array('scenes',8),materials:array('materials',32),textures:array('textures',8),images:array('images',8)};
  check((root.skins===undefined||Array.isArray(root.skins)&&!root.skins.length)&&
    (root.animations===undefined||Array.isArray(root.animations)&&!root.animations.length),'仅支持表情形变，不支持骨骼或动画');
  check(list.meshes.length&&list.nodes.length&&list.scenes.length,'GLB 必须包含一个头部场景');
  const cached=new Map();let scalars=0;
  const ref=(a,i)=>{check(integer(i,a.length-1));return a[i];};
  const view=(i)=>{
    const v=ref(list.views,i), start=v.byteOffset??0;
    check(v.buffer===0&&integer(start,bin.byteLength)&&integer(v.byteLength,bin.byteLength-start,1));
    return {v,start,end:start+v.byteLength};
  };
  function read(i,types,kind){
    const a=ref(list.access,i), key=i+':'+kind;
    check(!a.sparse&&types.includes(a.type)&&integer(a.count,kind==='index'?MAX_VERTICES*3:MAX_VERTICES,1),'不支持稀疏或超大的模型数据');
    const len={SCALAR:1,VEC2:2,VEC3:3,VEC4:4}[a.type], t=a.componentType;
    const width={5121:1,5123:2,5125:4,5126:4}[t];
    check(width&&(kind==='index'?t!==5126&&!a.normalized:kind==='texture'||kind==='color'?t===5126&&!a.normalized||a.normalized&&(t===5121||t===5123):t===5126&&!a.normalized),'GLB 顶点格式不支持');
    if(cached.has(key))return cached.get(key);
    const {v,start,end}=view(a.bufferView), stride=v.byteStride??len*width, off=a.byteOffset??0;
    check(integer(stride,252,len*width)&&stride%width===0&&integer(off,end-start)&&
      (start+off)%width===0&&start+off+(a.count-1)*stride+len*width<=end);
    scalars+=len*a.count;check(scalars<=3000000,'GLB 几何太复杂');
    const result=kind==='index'?new Uint32Array(a.count):new Float32Array(len*a.count);
    const fn={5121:'getUint8',5123:'getUint16',5125:'getUint32',5126:'getFloat32'}[t];
    const normalize=a.normalized?(width===1?255:65535):1;
    for(let j=0;j<a.count;j++)for(let k=0;k<len;k++){
      const n=bin[fn](start+off+j*stride+k*width,true)/normalize;
      check(Number.isFinite(n)&&(kind==='index'||Math.abs(n)<=1e6));
      result[j*len+k]=n;
    }
    const item={result,len,count:a.count};cached.set(key,item);return item;
  }
  let vertices=0,prims=0,morphScalars=0;
  const mapped=new Set();
  function geometry(p,names){
    check(p&&(p.mode??4)===4&&p.attributes&&own(p.attributes,'POSITION'),'只支持三角形网格');
    const position=read(p.attributes.POSITION,['VEC3'],'position');
    vertices+=position.count;check(vertices<=MAX_VERTICES&&++prims<=32,'GLB 网格太复杂');
    check(p.indices!==undefined||position.count%3===0);
    const index=p.indices===undefined?null:read(p.indices,['SCALAR'],'index');
    if(index)check(index.count%3===0&&index.result.every(x=>x<position.count));
    const attr={position};
    for(const [g,tag,types] of [['normal','NORMAL',['VEC3']],['uv','TEXCOORD_0',['VEC2']],['color','COLOR_0',['VEC3','VEC4']]]){
      if(own(p.attributes,tag)){
        attr[g]=read(p.attributes[tag],types,g==='uv'?'texture':g);
        check(attr[g].count===position.count);
      }
    }
    const targets=p.targets??[];
    check(Array.isArray(targets)&&targets.length<=64&&(targets.length===0||targets.length===names.length),'表情目标需与 targetNames 对应');
    morphScalars+=targets.length*position.count*3;check(morphScalars<=3000000,'表情网格太复杂');
    const morph=targets.map((target,i)=>{
      const c=channel(names[i]);const data=read(target?.POSITION,['VEC3'],'position');check(data.count===position.count);
      if(c&&data.result.some(n=>Math.abs(n)>1e-7))mapped.add(c);
      return {...data,key:c,name:names[i]};
    });
    return {attr,index,morph,mat:p.material};
  }
  const treeSeen=new Set();
  function tree(i,depth=0){
    check(depth<=16&&!treeSeen.has(i),'GLB 场景层级无效');treeSeen.add(i);
    const n=ref(list.nodes,i);check(n&&typeof n==='object'&&n.camera===undefined&&n.skin===undefined);
    const children=n.children??[];check(Array.isArray(children)&&children.length<=64);
    const tr={};
    if(n.matrix!==undefined){
      check(bounded(n.matrix,16)&&!own(n,'translation')&&!own(n,'rotation')&&!own(n,'scale'));
      check(n.matrix[3]===0&&n.matrix[7]===0&&n.matrix[11]===0&&n.matrix[15]===1);
      tr.matrix=n.matrix;
    }else{
      for(const [key,num] of [['translation',3],['rotation',4],['scale',3]])if(own(n,key)){
        check(bounded(n[key],num,key==='rotation'?1.1:10000));
        if(key==='rotation')check(Math.abs(Math.hypot(...n[key])-1)<.01);
        if(key==='scale')check(n[key].every(v=>Math.abs(v)>.000001));
        tr[key]=n[key];
      }
    }
    const m=n.mesh===undefined?null:ref(list.meshes,n.mesh), components=m?.primitives??[];
    const names=m?.extras?.targetNames??[];
    check(Array.isArray(components)&&components.length<=32&&Array.isArray(names)&&names.length<=64);
    check(names.every(x=>typeof x==='string'&&x.length<=128)&&new Set(names).size===names.length);
    return {tr,primitives:components.map(p=>geometry(p,names)),children:children.map(x=>tree(x,depth+1))};
  }
  const scene=ref(list.scenes,root.scene??0);
  check(Array.isArray(scene.nodes)&&scene.nodes.length>0&&scene.nodes.length<=64);
  const trees=scene.nodes.map(x=>tree(x));
  check(prims&&mapped.has('jaw')&&(mapped.has('blink')||mapped.has('blinkL')&&mapped.has('blinkR'))&&
     (mapped.has('smile')||mapped.has('smileL')&&mapped.has('smileR')),'GLB 缺少可用的眨眼、张嘴或微笑形变');
  const image=(index)=>{
    const x=ref(list.images,index),v=view(x.bufferView);
    check(v.v.byteStride===undefined&&v.v.byteLength<=4000000);
    return {bytes:new Uint8Array(bin.buffer,bin.byteOffset+v.start,v.end-v.start),mime:x.mimeType};
  };
  return {trees,list,ref,image,mapped};
}
async function importImages(source){
  const out=[], decoded=[];let totalPixels=0;
  try{
    for(const m of source.list.materials){
      check(m&&typeof m==='object'&&(m.alphaMode??'OPAQUE')==='OPAQUE','只支持不透明头部材质');
      const p=m.pbrMetallicRoughness??{},c=p.baseColorFactor??[1,1,1,1];
      check(bounded(c,4,1)&&c.every(x=>x>=0));
      const mix=p.metallicFactor??0,rough=p.roughnessFactor??.79;
      check(Number.isFinite(mix)&&mix>=0&&mix<=1&&Number.isFinite(rough)&&rough>=0&&rough<=1);
      const texture=p.baseColorTexture;
      let map=null;
      if(texture!==undefined){
        check((texture?.texCoord??0)===0,'贴图需使用 UV0');
        const i=source.ref(source.list.textures,texture.index).source;
        if(!decoded[i]){
          const {bytes,mime}=source.image(i),[w,h]=imageDimensions(bytes,mime);
          check(integer(w,2048,1)&&integer(h,2048,1),'内嵌贴图最大 2048 px');
          totalPixels+=w*h;check(totalPixels<=8000000,'内嵌贴图总尺寸太大');
          const img=await createImageBitmap(new Blob([bytes],{type:mime}),{premultiplyAlpha:'none',colorSpaceConversion:'none'});
          decoded[i]=img;check(img.width===w&&img.height===h,'贴图尺寸不匹配');
        }
        map=decoded[i];
      }
      out.push({c,mix,rough,map,double:m.doubleSided===true});
    }
    return {out,decoded};
  }catch(error){for(const image of decoded)image?.close();throw error;}
}
function localModel(source,materials){
  const head=new T.Group(), group=new T.Group();head.add(group);
  const meshes=[],geometries=new Set(),mats=new Map(),maps=new Set();
  function mat(index,colors,uv){
    const key=(index??-1)+':'+colors;
    if(mats.has(key))return mats.get(key);
    const m=index===undefined?{c:[1,.8,.56,1],mix:0,rough:.79}:source.ref(materials,index);
    check(!m.map||uv,'带贴图的网格缺少 UV0');
    let map=null;
    if(m.map){
      map=new T.Texture(m.map);maps.add(map);map.colorSpace=T.SRGBColorSpace;map.flipY=false;map.needsUpdate=true;
    }
    const x=new T.MeshStandardMaterial({color:new T.Color().setRGB(...m.c.slice(0,3)),map,metalness:m.mix,roughness:m.rough,
      vertexColors:colors,side:m.double?T.DoubleSide:T.FrontSide});
    mats.set(key,x);return x;
  }
  const drop=()=>{for(const g of geometries)g.dispose();for(const m of mats.values())m.dispose();for(const t of maps)t.dispose();};
  function build(n){
    const g=new T.Group(), tr=n.tr;
    if(tr.matrix){g.matrix.fromArray(tr.matrix);g.matrixAutoUpdate=false;}
    else{
      if(tr.translation)g.position.fromArray(tr.translation);
      if(tr.rotation)g.quaternion.fromArray(tr.rotation);
      if(tr.scale)g.scale.fromArray(tr.scale);
    }
    for(const p of n.primitives){
      const q=new T.BufferGeometry();geometries.add(q);
      for(const [k,a] of Object.entries(p.attr))q.setAttribute(k,new T.BufferAttribute(a.result,a.len));
      if(p.index)q.setIndex(new T.BufferAttribute(p.index.result,1));
      if(!p.attr.normal)q.computeVertexNormals();
      if(p.morph.length){
        q.morphAttributes.position=p.morph.map(t=>new T.BufferAttribute(t.result,3));q.morphTargetsRelative=true;
      }
      const mesh=new T.Mesh(q,mat(p.mat,Boolean(p.attr.color),Boolean(p.attr.uv)));
      mesh.frustumCulled=false;g.add(mesh);meshes.push({mesh,morph:p.morph});
    }
    for(const child of n.children)g.add(build(child));
    return g;
  }
  try{
    source.trees.forEach(x=>group.add(build(x)));
    const box=new T.Box3().setFromObject(group),size=box.getSize(new T.Vector3()),mid=box.getCenter(new T.Vector3());
    check(size.toArray().every(v=>Number.isFinite(v)&&v>1e-6&&v<=1e8)&&size.x/size.y>.36&&size.x/size.y<2.35,'模型尺寸不像独立头部');
    group.scale.set(2.16/size.x,2.33/size.y,Math.min(2.16/size.x,2.33/size.y));
    group.position.copy(mid.multiply(group.scale).multiplyScalar(-1));
    return {head,apply(v){
      const applied={};
      for(const {mesh,morph} of meshes)for(let i=0;i<morph.length;i++){
        const k=morph[i].key,w=k?strength(k,channelWeight(k,v)):0;
        mesh.morphTargetInfluences[i]=w;
        if(k)applied[k]=w;
      }
      return {morphWeights:applied};
    },dispose:drop};
  }catch(error){drop();throw error;}
}

export async function loadLocalAvatar(file){
  check(file&&typeof file.arrayBuffer==='function'&&/\.glb$/i.test(file.name)&&integer(file.size,GLB_LIMIT,28),'请选择 12 MiB 以内的 .glb 文件');
  const {root,bin}=unpackGLB(await file.arrayBuffer());
  const source=schema(root,bin),{out,decoded}=await importImages(source);
  const name=Array.from(file.name.replace(/\.glb$/i,'').replace(/[\p{Cc}\p{Cf}]/gu,'')).slice(0,52).join('').trim()||'本地 GLB';
  let closed=false;
  const descriptor={key:'local',name,create(){check(!closed,'模型不可用');return localModel(source,out);},
    dispose(){if(closed)return;closed=true;for(const image of decoded)image?.close();}};
  try{
    const model=descriptor.create();model.dispose();
    return descriptor;
  }catch(error){descriptor.dispose();throw error;}
}
