import * as T from './three.mjs';

const palette={skin:0xeeb184,ear:0xce806d,hair:0x392440,quiff:0x593554,
  black:0x291c38,white:0xfff2e7,iris:0x946158,glasses:0x322440,blush:0xf07773,
  lips:0x532942,tongue:0xe26882};
const clamp=(x,a,b)=>Math.min(b,Math.max(a,x));
const lerp=(a,b,t)=>a+(b-a)*t;

export function faceRenderer(canvas){
  const render=new T.WebGLRenderer({canvas,alpha:true,antialias:true});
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
  const rig=new T.Group(), head=new T.Group();
  rig.add(head); scene.add(rig);
  const mats=new Map(), geometries=new Set();
  const material=(key)=> {
    if(!mats.has(key)) mats.set(key,new T.MeshStandardMaterial({color:palette[key],roughness:.79}));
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
  ball(head,'hair',0,.59,-.10,1.035,.72,.72);
  ball(head,'hair',-.33,.91,.21,.71,.46,.59).rotation.z=.19;
  ball(head,'hair',.25,.97,.13,.75,.41,.65).rotation.z=-.18;
  ball(head,'quiff',-.22,1.04,.36,.62,.20,.39).rotation.z=.20;
  ball(head,'hair',.54,.75,.41,.52,.31,.39).rotation.z=-.39;
  ball(head,'quiff',.37,1.04,.39,.42,.15,.31).rotation.z=-.25;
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
    head.quaternion.copy(qSmooth);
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
    render.render(scene,cam);
    return {yaw:Euler.y,pitch:Euler.x,roll:Euler.z,x:state.x,y:state.y,
      jaw:state.jaw,smile:state.smile,blinkL:state.blinkL,blinkR:state.blinkR,
      eyeShapesClosed:eyes.map(eye=>eye.closed.visible),mouthShapeOpen:lips.visible};
  }
  return {draw,clear(){state=null;render.clear();},dispose(){for(const x of geometries)x.dispose();for(const x of mats.values())x.dispose();render.dispose(); }};
}
