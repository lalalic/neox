import * as T from './three.mjs';

// Original "soft vinyl" sculpt. This is a closed, profiled head surface,
// not a pile of spheres, a screen sticker or a copy of anyone's face.
const palette={skin:0xeab18e,shadow:0xb9726b,blush:0xd47878,hair:0x393145,
  hairHigh:0x695158,lip:0xb66562,cavity:0x351a2a,iris:0x90604b,lash:0x47313d,
  trim:0xb58665};
const clamp=(x,a,b)=>Math.min(b,Math.max(a,x));
const lerp=(a,b,t)=>a+(b-a)*t;
const norm=(x=0)=>clamp(x,0,1);
const g=(x,w)=>Math.exp(-((x/w)**2));
const smooth=(a,b,x)=>{const t=norm((x-a)/(b-a));return t*t*(3-2*t);};
const profile=[
  [-1.05,.001,.001,.25],[-1.005,.26,.19,.255],[-.91,.49,.32,.217],[-.75,.67,.44,.135],
  [-.55,.79,.54,.085],[-.32,.879,.603,.052],[-.09,.923,.643,.011],[.14,.922,.666,-.010],
  [.37,.931,.679,-.022],[.57,.917,.686,-.031],[.79,.838,.664,-.040],
  [.99,.656,.531,-.062],[1.145,.435,.327,-.074],[1.224,.001,.001,-.08]
];
function at(y){
  let i=0;
  while(i<profile.length-2&&y>profile[i+1][0])i++;
  const a=profile[i],b=profile[i+1],lo=profile[Math.max(0,i-1)],hi=profile[Math.min(profile.length-1,i+2)];
  const dt=b[0]-a[0],t=norm((y-a[0])/dt),r=t*t,s=r*t;
  const mix=j=>(2*s-3*r+1)*a[j]+(s-2*r+t)*dt*(b[j]-lo[j])/(b[0]-lo[0])+
    (-2*s+3*r)*b[j]+(s-r)*dt*(hi[j]-a[j])/(hi[0]-a[0]);
  return [Math.max(.001,mix(1)),Math.max(.001,mix(2)),mix(3)];
}
function faceRelief(x,y){
  const a=Math.abs(x);
  return .051*g(a-.55,.25)*g(y+.27,.27)-.048*g(a-.385,.25)*g(y-.123,.17)
    +.106*g(x,.135)*g(y+.002,.30)+.144*g(x,.147)*g(y+.15,.118)
    +.038*g(a-.125,.075)*g(y+.21,.074)+.044*g(x,.32)*g(y+.45,.22)
    -.015*g(x,.30)*g(y+.54,.057);
}
function faceZ(x,y){
  const [w,d,c]=at(y),front=Math.sqrt(Math.max(0,1-(x/w)**2));
  return c+d*front+faceRelief(x,y)*smooth(.06,.88,front);
}
function skinShade(c,x,y,front,skin,warm){
  return c.copy(skin).lerp(warm,(.46*g(Math.abs(x)-.59,.24)*g(y+.245,.172)
    +.14*g(x,.17)*g(y+.19,.13)+.06*g(x,.43)*g(y+.83,.22))*norm(front));
}
function closedGrid(rows,columns,vertex,reverse=false){
  const p=[],colors=[],index=[];
  for(let i=0;i<=rows;i++)for(let j=0;j<columns;j++){
    const v=vertex(i/rows,j/columns*2*Math.PI);p.push(...v.slice(0,3));if(v[3])colors.push(...v[3]);
  }
  for(let i=0;i<rows;i++)for(let j=0;j<columns;j++){
    const a=i*columns+j,b=i*columns+(j+1)%columns,c=a+columns,d=b+columns;
    index.push(...(reverse?[a,c,b,b,c,d]:[a,b,c,b,d,c]));
  }
  const geo=new T.BufferGeometry();geo.setIndex(index);
  geo.setAttribute('position',new T.Float32BufferAttribute(p,3));
  if(colors.length)geo.setAttribute('color',new T.Float32BufferAttribute(colors,3));
  geo.computeVertexNormals();
  return geo;
}
function softHead(skin,warm){
  const tint=new T.Color();
  const geo=closedGrid(58,72,(v,a)=>{
    const y=lerp(-1.05,1.224,v),[w,d,c]=at(y),front=Math.cos(a),x=w*Math.sin(a);
    return [x,y,c+d*front+faceRelief(x,y)*smooth(.06,.88,front),skinShade(tint,x,y,front,skin,warm).toArray()];
  });
  const p=geo.attributes.position.array;
  const shapes=[new Float32Array(p.length),new Float32Array(p.length),new Float32Array(p.length)];
  for(let i=0;i<p.length;i+=3){
    const [x,y,z]=[p[i],p[i+1],p[i+2]],front=smooth(.13,.76,z);
    const jaw=smooth(-.36,-.93,y)*smooth(-.36,.30,z);
    shapes[0][i]=-x*.016*jaw;shapes[0][i+1]=-.105*jaw;shapes[0][i+2]=-.033*jaw;
    for(let j=1;j<=2;j++){
      const near=g(x-(j===1?-.54:.54),.23)*g(y+.29,.29)*front;
      shapes[j][i+1]=.041*near;shapes[j][i+2]=.028*near;
    }
  }
  geo.morphTargetsRelative=true;
  geo.morphAttributes.position=shapes.map((a,i)=>{const attr=new T.BufferAttribute(a,3);attr.name=['jaw','cheekR','cheekL'][i];return attr;});
  return geo;
}
function hairCap(skinWidth,base,high,mint){
  const color=new T.Color();
  return closedGrid(37,72,(v,a)=>{
    const f=Math.cos(a),s=Math.sin(a),edge=.075+.69*Math.max(0,f)**.67-.52*Math.max(0,-f)**.58
      +.12*s*Math.max(0,f)+.035*Math.sin(a*5+.45);
    const y=lerp(1.224,edge,v**.81),[w,d,c]=at(y);
    const strands=(.5+.5*Math.sin(a*21+v*6.6+(mint?1.4:0)))*smooth(.08,.8,v);
    const pad=lerp(.030,.083,Math.sin(v*Math.PI*.94))+.020*strands;
    color.copy(base).lerp(high,clamp(.17+.09*strands+.18*Math.max(0,f)*g(v-.31,.34),0,1));
    return [(w*skinWidth+pad)*s,y+.038*(1-v),(d+pad)*f+c,color.toArray()];
  },true);
}
function sweptStrand(points,width,depth){
  const curve=new T.CatmullRomCurve3(points.map(v=>new T.Vector3(...v)));
  const p=new T.Vector3(),axis=new T.Vector3(),radial=new T.Vector3(),side=new T.Vector3();
  return closedGrid(23,15,(t,a)=>{
    curve.getPoint(t,p);curve.getTangent(t,axis);
    radial.set(p.x,p.y-.18,Math.max(.10,p.z)).normalize();
    side.crossVectors(radial,axis).normalize();radial.crossVectors(axis,side).normalize();
    const taper=Math.max(.013,Math.sin(t*Math.PI)**.70)*(1.12-.24*t);
    const position=p.clone().addScaledVector(side,Math.sin(a)*width*taper)
      .addScaledVector(radial,Math.cos(a)*depth*taper);
    return position.toArray();
  },true);
}
// Small geometry strips follow the face surface every frame. Sampling an iris
// in face space, rather than scaling the eye, naturally hides it under lids.
function patch(parent,mat,cols=26,rows=2,mapped=false){
  const n=(cols+1)*(rows+1),pos=new Float32Array(n*3),normal=new Float32Array(n*3),uv=mapped?new Float32Array(n*2):null;
  const ids=[];
  for(let j=0;j<=rows;j++)for(let i=0;i<=cols;i++){
    const a=j*(cols+1)+i;normal[a*3+2]=1;
    if(j<rows&&i<cols){const c=a+cols+1;ids.push(a,a+1,c,a+1,c+1,c);}
  }
  const geo=new T.BufferGeometry(),attr=new T.BufferAttribute(pos,3).setUsage(T.DynamicDrawUsage);
  geo.setIndex(ids);geo.setAttribute('position',attr);geo.setAttribute('normal',new T.BufferAttribute(normal,3));
  if(uv)geo.setAttribute('uv',new T.BufferAttribute(uv,2).setUsage(T.DynamicDrawUsage));
  const mesh=new T.Mesh(geo,mat);mesh.frustumCulled=false;parent.add(mesh);
  return {mesh,geo,write(fn){
    for(let j=0;j<=rows;j++)for(let i=0;i<=cols;i++){
      const a=j*(cols+1)+i,u=i/cols*2-1,v=j/rows;
      fn(u,v,pos,a*3,uv,a*2);
    }
    attr.needsUpdate=true;if(uv)geo.attributes.uv.needsUpdate=true;
  }};
}
function irisPaint(iris){
  const side=160,data=new Uint8Array(side*side*4),base=iris.clone().convertLinearToSRGB();
  for(let j=0;j<side;j++)for(let i=0;i<side;i++){
    const x=i/(side-1)-.5,y=j/(side-1)-.5,r=Math.hypot(x,y-.018)*.84,a=Math.atan2(y,x);
    const edge=smooth(.27,.66,Math.hypot(x,y)),f=.90+.25*Math.sin(a*26+.2*Math.sin(a*9))+.14*Math.sin(a*43+105*r);
    const sclera=[1-edge*.018,.974-edge*.095,.942-edge*.126];
    const rim=1-.55*smooth(.159,.189,r);
    const tone=[base.r*f*rim,base.g*f*rim,base.b*f*rim];
    const pupil=(1-smooth(.076,.085,r)),inside=1-smooth(.18,.195,r);
    let shine=.95*(1-smooth(.019,.038,Math.hypot(x+.068,y-.092)))+
       .68*(1-smooth(.009,.018,Math.hypot(x-.072,y+.058)));
    shine=norm(shine);
    for(let k=0;k<3;k++){
      const v=lerp(sclera[k],lerp(tone[k],.060+(k===2?.018:0),pupil),inside),j0=(j*side+i)*4;
      data[j0+k]=Math.round(255*norm(lerp(v,1,shine)));data[j0+3]=255;
    }
  }
  const tex=new T.DataTexture(data,side,side);tex.colorSpace=T.SRGBColorSpace;
  tex.minFilter=T.LinearFilter;tex.magFilter=T.LinearFilter;tex.needsUpdate=true;
  return tex;
}

function builtin(kind){
  const mint=kind==='orbit',head=new T.Group(),resources=new Set();
  const theme=mint?{...palette,skin:0x8cd0b7,shadow:0x4b7d83,blush:0x579097,
    hair:0x293d52,hairHigh:0x4a7a88,lip:0x507476,iris:0x357d82,lash:0x283d54,trim:0xd9b563}:palette;
  const color=k=>new T.Color(theme[k]);
  const skin=color('skin'),warm=color('blush'),hair=color('hair'),glint=color('hairHigh');
  const makeMat=opts=>{const m=new T.MeshStandardMaterial(opts);resources.add(m);return m;};
  const surface=makeMat({vertexColors:true,roughness:.66});
  const skinTrim=makeMat({color:theme.skin,roughness:.71});
  const earShade=makeMat({color:theme.shadow,roughness:.82});
  const capMat=makeMat({vertexColors:true,roughness:.45});
  const hairMat=makeMat({color:theme.hair,roughness:.49});
  const tuftMat=makeMat({color:hair.clone().lerp(glint,.19),roughness:.46});
  const lashMat=makeMat({color:theme.lash,roughness:.78});
  const warmLid=makeMat({color:skin.clone().lerp(warm,.21),roughness:.73});
  const mouthMat=makeMat({color:theme.cavity,roughness:.88});
  const upperMat=makeMat({color:skin.clone().lerp(color('lip'),.74),roughness:.68});
  const lowerMat=makeMat({color:skin.clone().lerp(color('lip'),.53),roughness:.60});
  const teethMat=makeMat({color:0xf9ede0,roughness:.44});
  const tongueMat=makeMat({color:0xba647c,roughness:.64});
  const texture=irisPaint(color('iris'));resources.add(texture);
  const eyeMat=makeMat({map:texture,roughness:.33,emissive:0x201119,emissiveIntensity:.12});
  function add(geom,mat,x=0,y=0,z=0){
    resources.add(geom);const o=new T.Mesh(geom,mat);o.position.set(x,y,z);head.add(o);return o;
  }
  const sculpt=add(softHead(skin,warm),surface);
  add(hairCap(1,hair,glint,mint),capMat);
  // Tapering swept volumes form a continuous crown and a distinct silhouette.
  let curls=mint?[
    [[-.87,.62,-.05],[-.59,1.00,.32],[-.12,1.10,.54],[.47,.88,.62],[.66,.67,.51],.19,.09],
    [[-.75,.70,-.20],[-.50,1.13,.17],[.0,1.232,.32],[.53,1.03,.38],[.85,.66,.18],.165,.09],
    [[-.45,1.11,-.23],[.0,1.255,.06],[.50,1.15,.21],[.77,.91,.32],.121,.073],
  ]:[
    [[-.89,.58,.05],[-.75,.77,.42],[-.43,1.15,.58],[.12,1.23,.54],[.78,.85,.49],[.81,.64,.41],.205,.143],
    [[-.80,.63,-.11],[-.50,1.20,.32],[-.04,1.305,.34],[.49,1.16,.30],[.87,.79,.17],.145,.104],
    [[-.63,.89,-.25],[-.46,1.22,.04],[-.13,1.28,.18],[.44,1.18,.11],.16,.09],
    [[-.74,.62,.32],[-.53,.90,.65],[-.21,1.02,.68],[.28,.91,.65],[.49,.75,.57],.103,.060],
  ];
  for(let i=0;i<curls.length;i++){
    const p=curls[i],d=p.slice(-2);
    add(sweptStrand(p.slice(0,-2),...d),i===0||i===3?tuftMat:hairMat);
  }
  const detailGeo=new T.SphereGeometry(1,24,16);
  function bead(mat,x,y,z,sx,sy,sz){
    const a=add(detailGeo,mat,x,y,z);a.scale.set(sx,sy,sz);return a;
  }
  const studMat=mint?makeMat({color:theme.trim,roughness:.30,metalness:.22}):null;
  for(const sign of [-1,1]){
    const ear=bead(skinTrim,sign*.908,-.157,.125,.181,.255,.123);ear.rotation.z=-sign*.23;
    const hollow=bead(earShade,sign*.993,-.164,.216,.052,.109,.018);hollow.rotation.z=-sign*.30;
    bead(skinTrim,sign*.968,-.223,.230,.039,.057,.021);
    if(studMat)bead(studMat,sign*.997,-.315,.218,.038,.037,.018);
  }
  const make=(mat,c,r,mapped)=>{const part=patch(head,mat,c,r,mapped);resources.add(part.geo);return part;};
  const eyes=[-1,1].map(sign=>({sign,apple:make(eyeMat,31,11,true),rim:make(lashMat,25,3),
    lower:make(warmLid,25,3),brow:make(hairMat,23,6)}));
  const opening=make(mouthMat,31,7),topLip=make(upperMat,31,4),bottomLip=make(lowerMat,31,4);
  const teeth=make(teethMat,25,3),tongue=make(tongueMat,21,4);
  const put=(p,k,x,y,z)=>{p[k]=x;p[k+1]=y;p[k+2]=z;};
  const front=(point,k,x,y,lift)=>put(point,k,x,y,faceZ(x,y)+lift);
  function apply(st){
    const jaw=norm(st.jaw),smileR=norm(st.smileR??st.smile),smileL=norm(st.smileL??st.smile);
    const cheer=(smileR+smileL)/2;
    const cheeks=[Math.max(smileR*.72,norm(st.cheekR)),Math.max(smileL*.72,norm(st.cheekL))];
    const shapeWeights=sculpt.morphTargetInfluences;
    shapeWeights[0]=jaw;shapeWeights[1]=cheeks[0];shapeWeights[2]=cheeks[1];
    const aperture=[],lifts=[];
    for(let i=0;i<2;i++){
      const e=eyes[i],s=e.sign,z=i===0?'R':'L',x0=s*.390,y0=.136,span=.216;
      const blink=norm((st['blink'+z]??0)*1.20),squint=norm(st['squint'+z]),wide=norm(st['wide'+z]);
      const inner=norm(st.browInner),outer=norm(st['browOuter'+z]),browDown=norm(st['browDown'+z]);
      const yGaze=clamp(st['gazeY'+z]??0,-1,1),xGaze=clamp(st['gazeX'+z]??0,-1,1);
      function edges(u){
        const ball=Math.max(0,1-u*u)**.68,tilt=.028*u*s;
        const top=y0+tilt+(.124+.041*wide-.019*squint)*ball;
        const bottom=y0+tilt-(.100-.035*cheeks[i]-.021*squint)*ball;
        const meeting=lerp(bottom,top,.27);
        return [lerp(bottom,meeting,blink*.85),lerp(top,meeting,blink)];
      }
      e.apple.mesh.visible=blink<.975;
      e.apple.write((u,v,p,k,uv,t)=>{
        const [low,hi]=edges(u),x=x0+span*u,y=lerp(low,hi,v);
        const bulge=Math.sqrt(Math.max(0,1-u*u-((y-y0)/.17)**2));
        front(p,k,x,y,.023+.073*bulge);
        uv[t]=.5+u*.46-xGaze*.082;uv[t+1]=.5+(y-y0)*2.74-yGaze*.076;
      });
      const lip=(top,u,v,p,k)=>{
        const edgesAt=edges(u),spanEdge=Math.max(0,1-u*u)**.5;
        const y=edgesAt[top?1:0]+(top?(v-.52)*(.029+.009*blink):(v-.5)*.021)*spanEdge;
        const bulge=Math.sqrt(Math.max(0,1-u*u-((y-y0)/.17)**2));
        front(p,k,x0+span*u,y,.027+.077*bulge);
      };
      e.rim.write((u,v,p,k)=>lip(true,u,v,p,k));
      e.lower.mesh.visible=blink<.975;
      e.lower.write((u,v,p,k)=>lip(false,u,v,p,k));
      e.brow.write((u,v,p,k)=>{
        const arc=1-u*u,inside=norm((1-s*u)*.5),x=x0+u*.225;
        const move=.161*inner*inside+.124*outer*(1-inside)-.110*browDown+.015*cheer;
        const y=.316+.064*arc+.043*s*u+move+(v-.5)*.050*Math.max(.04,arc)**.57;
        front(p,k,x,y,.013+.019*Math.sin(v*Math.PI)*arc);
      });
      aperture.push(edges(0)[1]-edges(0)[0]);
      lifts.push(.080*inner+.062*outer-.110*browDown+.015*cheer);
    }
    const funnel=norm(st.funnel),pucker=norm(st.pucker);
    const narrowing=(1-.31*pucker+.055*funnel);
    const mouthWidth=(.218+.102*cheer)*narrowing;
    function oral(u){
      const edge=Math.max(0,1-u*u)**.65,corners=Math.abs(u)**1.38;
      const side=u<0?smileR:smileL,center=-.452-.038*jaw+.016*pucker+corners*(.113*side+.011);
      const bow=.008*g(Math.abs(u)-.24,.14)-.004*g(u,.14);
      const upper=center+(.008+.035*jaw+.019*cheer+.036*funnel)*edge+bow*edge;
      const lower=center-(.006+.242*jaw+.028*cheer+.038*funnel)*edge;
      return {x:u*mouthWidth,upper,lower,edge};
    }
    opening.write((u,v,p,k)=>{
      const a=oral(u),y=lerp(a.lower,a.upper,v);
      front(p,k,a.x,y,.009+.023*a.edge);
    });
    topLip.write((u,v,p,k)=>{
      const a=oral(u),y=a.upper+(-.003+v*(.025+.018*pucker))*a.edge;
      front(p,k,a.x,y,.012+(.020+.013*pucker)*Math.sin(v*Math.PI)*a.edge+.014*(1-v)*a.edge);
    });
    bottomLip.write((u,v,p,k)=>{
      const a=oral(u),y=a.lower+(.004-(1-v)*(.038+.011*pucker))*a.edge;
      front(p,k,a.x,y,.012+.025*Math.sin(v*Math.PI)*a.edge+.014*v*a.edge);
    });
    const teethAmount=smooth(.025,.15,jaw+.17*cheer)*(1-.70*pucker);
    teeth.mesh.visible=teethAmount>.06;
    teeth.write((u,v,p,k)=>{
      const a=oral(u*.78),band=(.022+.022*cheer)*teethAmount*Math.max(0,1-u*u)**.38;
      const top=a.upper-.008*a.edge,y=lerp(Math.max(a.lower+.005,top-band),top,v);
      front(p,k,a.x,y,.043+.006*a.edge);
    });
    tongue.mesh.visible=jaw>.47;
    tongue.write((u,v,p,k)=>{
      const a=oral(u*.57),y=a.lower+.008+v*.035*Math.max(0,1-u*u)**.6;
      front(p,k,a.x,y,.040+.004*a.edge);
    });
    return {eyeShapesClosed:aperture.map(x=>x<.035),mouthShapeOpen:jaw>.12,
      apertures:aperture,browLift:lifts,cheeks,smileSides:[smileR,smileL]};
  }
  apply({});
  return {head,apply,dispose(){for(const x of resources)x.dispose();}};
}

export const builtins={
  pip:{key:'pip',name:'栗子少年',create:()=>builtin('pip')},
  orbit:{key:'orbit',name:'薄荷旅人',create:()=>builtin('orbit')}
};

export function faceRenderer(canvas,selected=builtins.pip,{preview=false}={}){
  const render=new T.WebGLRenderer({canvas,alpha:true,antialias:true,preserveDrawingBuffer:preview});
  render.setClearColor(0x000000,0);
  render.outputColorSpace=T.SRGBColorSpace;
  render.toneMapping=T.ACESFilmicToneMapping;
  render.toneMappingExposure=1.05;
  const scene=new T.Scene();
  const cam=new T.OrthographicCamera(0,1,0,-1,.1,3000);
  cam.position.z=1200;
  scene.add(new T.HemisphereLight(0xfff1ec,0x83708e,1.57));
  const key=new T.DirectionalLight(0xffead1,2.05);
  key.position.set(-450,665,1050);scene.add(key);
  const fill=new T.DirectionalLight(0xe3edff,.56);
  fill.position.set(690,120,980);scene.add(fill);
  const rim=new T.DirectionalLight(0xbbccff,.92);
  rim.position.set(390,560,-470);scene.add(rim);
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
  const expressionKeys=['blinkL','blinkR','smile','smileL','smileR','jaw','browInner',
    'browOuterL','browOuterR','browDownL','browDownR','cheekL','cheekR','squintL','squintR',
    'wideL','wideR','gazeXL','gazeXR','gazeYL','gazeYR','pucker','funnel','frownL','frownR','puff'];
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
    const goal={x:f.x*W,y,szX,szY};
    for(const k of expressionKeys)goal[k]=Number.isFinite(f[k])?f[k]:
      /^smile[LR]$/.test(k)&&Number.isFinite(f.smile)?f.smile:0;
    const dt=clamp(now-last,0,125),blend=state?1-Math.exp(-dt/54):1;
    const blinkBlend=1-Math.exp(-dt/20),expressionBlend=1-Math.exp(-dt/36);
    last=now;
    if(!state){state={...goal};qSmooth.copy(pose);}
    else {
      for(const k of Object.keys(state))state[k]=lerp(state[k],goal[k],
        k.startsWith('blink')?blinkBlend:['x','y','szX','szY'].includes(k)?blend:expressionBlend);
      qSmooth.slerp(pose,blend);
    }
    rig.position.set(state.x,-state.y,0);
    if(active.halfWidth&&!preview){
      // An imported character keeps its own proportions and must hide the whole
      // real head: hair above the tracked face and both ears. Its chin sits just
      // below the real chin, following the neck when the head tilts.
      const tall=state.szY/.58,even=Math.max(tall*1.5/(active.crown-active.chin),state.szX*1.12/active.halfWidth);
      const lift=-active.chin*even-tall*.58;
      rig.scale.setScalar(even);
      rig.position.x-=Math.sin(Euler.z)*lift;
      rig.position.y+=Math.cos(Euler.z)*lift;
    }else if(active.halfWidth){
      rig.scale.setScalar(Math.max(state.szY,state.szX*.93/active.halfWidth));
    }else rig.scale.set(state.szX,state.szY,Math.min(state.szX,state.szY));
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
  smile:['smile','mouthsmile','joy','happy'],
  browInner:['browinnerup'],browOuterL:['browouterupleft'],browOuterR:['browouterupright'],
  browDownL:['browdownleft'],browDownR:['browdownright'],
  cheekL:['cheeksquintleft'],cheekR:['cheeksquintright'],
  pucker:['mouthpucker'],funnel:['mouthfunnel'],
  lookOutL:['eyelookoutleft'],lookInL:['eyelookinleft'],lookOutR:['eyelookoutright'],lookInR:['eyelookinright'],
  lookUpL:['eyelookupleft'],lookDownL:['eyelookdownleft'],lookUpR:['eyelookupright'],lookDownR:['eyelookdownright'],
  squintL:['eyesquintleft'],squintR:['eyesquintright'],wideL:['eyewideleft'],wideR:['eyewideright'],
  frownL:['mouthfrownleft'],frownR:['mouthfrownright'],puff:['cheekpuff']
};
// Signed gaze from the tracker drives a pair of one-way shapes.
const GAZE={lookOutL:v=>v.gazeXL,lookInL:v=>-v.gazeXL,lookInR:v=>v.gazeXR,lookOutR:v=>-v.gazeXR,
  lookUpL:v=>v.gazeYL,lookDownL:v=>-v.gazeYL,lookUpR:v=>v.gazeYR,lookDownR:v=>-v.gazeYR};
const alias=new Map(Object.entries(GLB_CHANNELS).flatMap(([k,words])=>words.map(w=>[w,k])));
export class AvatarImportError extends Error {}
const rigError=message=>new AvatarImportError(message);
const check=(ok,message='GLB 结构无效')=>{if(!ok)throw rigError(message);};
const integer=(n,max,min=0)=>Number.isSafeInteger(n)&&n>=min&&n<=max;
const bounded=(v,n,max=1e6)=>Array.isArray(v)&&v.length===n&&v.every(x=>Number.isFinite(x)&&Math.abs(x)<=max);
const own=(o,k)=>Object.hasOwn(o,k);
const channel=name=>typeof name==='string'?alias.get(name.toLowerCase().replace(/[^a-z0-9]/g,'')):undefined;
const channelWeight=(key,v)=>GAZE[key]?GAZE[key](v)||0:key==='squintL'||key==='squintR'?
  // A closed eye must not be squeezed twice.
  (v[key]??0)*(1-norm(v[key==='squintL'?'blinkL':'blinkR'])):key==='blink'?Math.max(v.blinkL,v.blinkR):v[key]??(key.startsWith('smile')?v.smile:0);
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
    const box=new T.Box3().setFromObject(group,true),size=box.getSize(new T.Vector3()),mid=box.getCenter(new T.Vector3());
    check(size.toArray().every(v=>Number.isFinite(v)&&v>1e-6&&v<=1e8)&&size.x/size.y>.36&&size.x/size.y<2.35,'模型尺寸不像独立头部');
    group.scale.setScalar(2.33/size.y);
    group.position.copy(mid.multiply(group.scale).multiplyScalar(-1));
    // Chin and crown on the centre line; ears and fur may reach further.
    group.updateMatrixWorld(true);head.updateMatrixWorld(true);
    const toHead=head.matrixWorld.clone().invert(),point=new T.Vector3(),half=size.x/size.y*2.33/2;
    let chin=1.165,crown=-1.165;
    for(const {mesh} of meshes){
      const at=mesh.geometry.attributes.position;
      for(let i=0;i<at.count;i++){
        point.fromBufferAttribute(at,i).applyMatrix4(mesh.matrixWorld).applyMatrix4(toHead);
        if(Math.abs(point.x)<half*.16){chin=Math.min(chin,point.y);crown=Math.max(crown,point.y);}
      }
    }
    if(crown-chin<1){chin=-1.165;crown=1.165;}
    return {head,chin,crown,halfWidth:clamp(size.x/size.y*2.33/2,.7,2.2),apply(v){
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

// A whole Neo character (skeleton, clips, sparse expressions) carries its head
// inside. Cut that head out into the plain form above; the strict reader then
// checks the result like any other import.
const CHARACTER_LIMIT=24*1024*1024;
function isCharacter(buffer){
  if(buffer.byteLength<28)return null;
  const d=new DataView(buffer),n=d.getUint32(12,true);
  if(d.getUint32(0,true)!==0x46546c67||d.getUint32(8,true)!==buffer.byteLength||20+n+8>buffer.byteLength||n>4000000)return null;
  let doc;try{doc=JSON.parse(new TextDecoder().decode(new Uint8Array(buffer,20,n)));}catch{return null;}
  return doc?.skins?.length===1&&Array.isArray(doc.nodes)?{doc,at:28+n,size:d.getUint32(20+n,true)}:null;
}
function headOf(buffer,{doc,at,size}){
  check(at+size<=buffer.byteLength,'角色文件不完整');
  const kinds={SCALAR:1,VEC2:2,VEC3:3,VEC4:4},types={5121:Uint8Array,5123:Uint16Array,5125:Uint32Array,5126:Float32Array};
  const bytes=(index)=>{
    const v=doc.bufferViews?.[index];
    check(v&&(v.buffer??0)===0&&!v.byteStride&&integer(v.byteOffset??0,size)&&integer(v.byteLength,size-(v.byteOffset??0),1),'角色文件损坏');
    return [at+(v.byteOffset??0),v.byteLength];
  };
  const values=(view,offset,componentType,count)=>{
    const T=types[componentType],[start,length]=bytes(view);
    check(T&&integer(count,1000000,1)&&(start+offset)%T.BYTES_PER_ELEMENT===0&&offset+count*T.BYTES_PER_ELEMENT<=length,'角色文件损坏');
    return new T(buffer,start+offset,count);
  };
  const read=(i,type)=>{
    const a=doc.accessors?.[i];
    check(a&&a.type===type&&integer(a.count,200000,1),'角色文件损坏');
    const n=a.count*kinds[type];
    const base=a.bufferView===undefined?new types[a.componentType](n):values(a.bufferView,a.byteOffset??0,a.componentType,n);
    if(!a.sparse)return base;
    const s=a.sparse,out=base.slice(),where=values(s.indices.bufferView,s.indices.byteOffset??0,s.indices.componentType,s.count);
    const what=values(s.values.bufferView,s.values.byteOffset??0,a.componentType,s.count*kinds[type]);
    where.forEach((q,k)=>{check(q<a.count,'角色文件损坏');for(let j=0;j<kinds[type];j++)out[q*kinds[type]+j]=what[k*kinds[type]+j];});
    return out;
  };
  const head=doc.skins[0].joints.findIndex(j=>doc.nodes[j]?.name==='head');
  check(head>=0&&doc.meshes?.length===1,'这个角色没有可用的头部');
  const chunks=[];let total=0;
  const out={asset:{version:'2.0'},scene:0,scenes:[{nodes:[0]}],nodes:[{mesh:0}],meshes:[{primitives:[],extras:doc.meshes[0].extras}],
    accessors:[],bufferViews:[],buffers:[],materials:doc.materials,textures:doc.textures,samplers:doc.samplers,images:[]};
  const store=data=>{
    const pad=(-total)&3;if(pad){chunks.push(new Uint8Array(pad));total+=pad;}
    out.bufferViews.push({buffer:0,byteOffset:total,byteLength:data.byteLength});
    chunks.push(new Uint8Array(data.buffer,data.byteOffset,data.byteLength));total+=data.byteLength;
    return out.bufferViews.length-1;
  };
  const accessor=(data,type)=>{
    const a={bufferView:store(data),componentType:data instanceof Uint32Array?5125:5126,type,count:data.length/kinds[type]};
    out.accessors.push(a);return out.accessors.length-1;
  };
  for(const p of doc.meshes[0].primitives){
    const joints=read(p.attributes.JOINTS_0,'VEC4'),weights=read(p.attributes.WEIGHTS_0,'VEC4'),index=read(p.indices,'SCALAR');
    const count=joints.length/4,mine=new Uint8Array(count);
    for(let i=0;i<count;i++){let w=0;for(let k=0;k<4;k++)if(joints[i*4+k]===head)w+=weights[i*4+k];mine[i]=w>.5?1:0;}
    const to=new Int32Array(count).fill(-1),keep=[],tri=[];
    for(let i=0;i<index.length;i+=3){
      const f=[index[i],index[i+1],index[i+2]];
      if(!f.every(v=>v<count&&mine[v]))continue;
      for(const v of f){if(to[v]<0){to[v]=keep.length;keep.push(v);}tri.push(to[v]);}
    }
    if(!tri.length)continue;
    const pick=(i,type)=>{
      const s=read(i,type),k=kinds[type],r=new Float32Array(keep.length*k);
      check(s instanceof Float32Array&&s.length===count*k,'角色文件损坏');
      keep.forEach((v,j)=>{for(let q=0;q<k;q++)r[j*k+q]=s[v*k+q];});return accessor(r,type);
    };
    const attributes={};
    for(const [name,type] of [['POSITION','VEC3'],['NORMAL','VEC3'],['TEXCOORD_0','VEC2']])
      if(own(p.attributes,name))attributes[name]=pick(p.attributes[name],type);
    out.meshes[0].primitives.push({attributes,indices:accessor(Uint32Array.from(tri),'SCALAR'),material:p.material,
      targets:(p.targets??[]).map(t=>({POSITION:pick(t.POSITION,'VEC3')}))});
  }
  check(out.meshes[0].primitives.length,'这个角色没有可用的头部');
  for(const image of doc.images??[]){
    const [start,length]=bytes(image.bufferView);
    out.images.push({mimeType:image.mimeType,bufferView:store(new Uint8Array(buffer,start,length))});
  }
  const end=(-total)&3;if(end){chunks.push(new Uint8Array(end));total+=end;}
  out.buffers=[{byteLength:total}];
  let json=new TextEncoder().encode(JSON.stringify(out));
  const padded=new Uint8Array(json.length+((-json.length)&3)).fill(32);padded.set(json);json=padded;
  const file=new Uint8Array(28+json.length+total),d=new DataView(file.buffer);
  [[0,0x46546c67],[4,2],[8,file.length],[12,json.length],[16,0x4e4f534a],[20+json.length,total],[24+json.length,0x004e4942]]
    .forEach(([o,v])=>d.setUint32(o,v,true));
  file.set(json,20);let cursor=28+json.length;
  for(const c of chunks){file.set(c,cursor);cursor+=c.length;}
  return file.buffer;
}

export async function loadLocalAvatar(file){
  check(file&&typeof file.arrayBuffer==='function'&&/\.glb$/i.test(file.name)&&integer(file.size,CHARACTER_LIMIT,28),'请选择 12 MiB 以内的 .glb 文件');
  let buffer=await file.arrayBuffer();
  const character=isCharacter(buffer);
  if(character)buffer=headOf(buffer,character);
  const {root,bin}=unpackGLB(buffer);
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
