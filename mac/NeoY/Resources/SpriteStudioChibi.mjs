// Browser viewer for the native Sprite Chibi sphere rig.
// No textures, remote models, or inline code. Only finite bounded 3D parts.
const mat=(a,b)=>{
 const m=new Float32Array(16);
 for(let col=0;col<4;col++)for(let row=0;row<4;row++)
  for(let k=0;k<4;k++)m[col*4+row]+=a[k*4+row]*b[col*4+k];
 return m;
};
const transform=([x,y,z],[rx,ry,rz],[sx,sy,sz])=>{
 const a=Math.cos(rx),b=Math.sin(rx),c=Math.cos(ry),d=Math.sin(ry),e=Math.cos(rz),f=Math.sin(rz);
 return new Float32Array([
  e*c*sx,f*c*sx,-d*sx,0,(e*d*b-f*a)*sy,(f*d*b+e*a)*sy,c*b*sy,0,
  (e*d*a+f*b)*sz,(f*d*a-e*b)*sz,c*a*sz,0,x,y,z,1
 ]);
};
const normal=m=>{
 const a=m[0],b=m[1],c=m[2],d=m[4],e=m[5],f=m[6],g=m[8],h=m[9],i=m[10];
 const k=e*i-f*h,l=f*g-d*i,n=d*h-e*g;
 const det=a*k+b*l+c*n;
 if(Math.abs(det)<.0000001)return new Float32Array([1,0,0,0,1,0,0,0,1]);
 return new Float32Array([k,l,n,c*h-b*i,a*i-c*g,b*g-a*h,b*f-c*e,c*d-a*f,a*e-b*d].map(x=>x/det));
};
function validate(m){
 if(m?.version!==1)throw Error('Unsupported avatar model');
 let size=0,parts=0;
 const vector=(v,min,max)=>Array.isArray(v)&&v.length===3&&v.every(n=>Number.isFinite(n)&&n>=min&&n<=max);
 const visit=(n,depth)=>{
  if(!n||depth>6||++size>100||typeof n.name!=='string'||n.name.length>40||
     !vector(n.position,-4,4)||!vector(n.rotation,-7,7)||!vector(n.scale,.003,4)||
     (n.color!==undefined&&!vector(n.color,0,1))||!Array.isArray(n.children))throw Error('Invalid 3D part');
  if(n.color)parts++;
  n.children.forEach(child=>visit(child,depth+1));
 };
 visit(m.root,0);
 if(parts<20)throw Error('Incomplete 3D model');
 return m.root;
}
function sphere(){
 const p=[],i=[],detail=20;
 for(let j=0;j<=detail;j++){
  const t=Math.PI*j/detail;
  for(let k=0;k<=detail;k++){
   const f=2*Math.PI*k/detail;p.push(Math.sin(t)*Math.cos(f),Math.cos(t),Math.sin(t)*Math.sin(f));
   if(j<detail&&k<detail){const n=j*(detail+1)+k;i.push(n,n+detail+1,n+1,n+1,n+detail+1,n+detail+2);}
  }
 }
 return [new Float32Array(p),new Uint16Array(i)];
}
function shader(gl,type,source){
 const s=gl.createShader(type);gl.shaderSource(s,source);gl.compileShader(s);
 if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))throw Error('3D viewer shader unavailable');
 return s;
}
const vertex=`attribute vec3 p;
uniform mat4 model;
uniform mat3 normalMatrix;
varying mediump vec3 n;
void main() {
 vec4 q=model*vec4(p,1.);
 n=normalMatrix*p;
 gl_Position=vec4(q.x/1.52,q.y/1.52,-q.z/4.,1.);
}`;
const fragment=`precision mediump float;
uniform vec3 color;
varying vec3 n;
void main() {
 vec3 normal=normalize(n);
 float key=max(0.,dot(normal,normalize(vec3(-.55,.8,.95))));
 float rim=max(0.,dot(normal,normalize(vec3(.8,.35,-.8))));
 gl_FragColor=vec4(color*(.57+.40*key)+.10*rim*vec3(.65,.78,.95),1.);
}`;

export function createChibiViewer(canvas){
 const gl=canvas.getContext('webgl',{alpha:true,antialias:true,depth:true});
 if(!gl)throw Error('WebGL unavailable');
 const program=gl.createProgram();
 gl.attachShader(program,shader(gl,gl.VERTEX_SHADER,vertex));
 gl.attachShader(program,shader(gl,gl.FRAGMENT_SHADER,fragment));
 gl.linkProgram(program);if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error('3D preview unavailable');
 const [v,ix]=sphere();
 const attr=gl.getAttribLocation(program,'p'),M=gl.getUniformLocation(program,'model');
 const N=gl.getUniformLocation(program,'normalMatrix'),C=gl.getUniformLocation(program,'color');
 gl.bindBuffer(gl.ARRAY_BUFFER,gl.createBuffer());gl.bufferData(gl.ARRAY_BUFFER,v,gl.STATIC_DRAW);
 gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,gl.createBuffer());gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,ix,gl.STATIC_DRAW);
 gl.useProgram(program);gl.enableVertexAttribArray(attr);gl.vertexAttribPointer(attr,3,gl.FLOAT,false,0,0);
 gl.enable(gl.DEPTH_TEST);gl.clearColor(0,0,0,0);
 let root=null,yaw=0,gesture=null,ticket=0;
 function draw(){
  gl.viewport(0,0,canvas.width,canvas.height);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
  if(!root)return;
  const walk=gesture?.walk??0,jump=gesture?.jump??0,sit=gesture?.sit??0;
  const go=(n,parent)=>{
   const pos=[...n.position],rot=[...n.rotation],size=[...n.scale];
   if(n===root){rot[1]+=yaw;pos[1]+=jump-sit*.14;size[0]*=1-sit*.15;size[1]*=1-sit*.15;size[2]*=1-sit*.15;}
   if(/^ChibiShoulder[LR]$/.test(n.name))rot[2]+=(n.name.endsWith('L')?1:-1)*(walk*.4+jump*1.5);
   if(/^ChibiHip[LR]$/.test(n.name)){rot[0]+=sit*-.4;rot[2]+=(n.name.endsWith('L')?-1:1)*(walk*.42+sit*.62);}
   if(/^ChibiEye[LR]$/.test(n.name)&&gesture?.blink)size[1]*=.08;
   if(n.name==='ChibiMouth'&&gesture?.mouth)size[1]=.52+gesture.mouth*.37;
   const local=transform(pos,rot,size),world=parent?mat(parent,local):local;
   if(n.color){gl.uniformMatrix4fv(M,false,world);gl.uniformMatrix3fv(N,false,normal(world));gl.uniform3fv(C,n.color);
    gl.drawElements(gl.TRIANGLES,ix.length,gl.UNSIGNED_SHORT,0);}
   n.children.forEach(child=>go(child,world));
  };
  go(root,null);
 }
 const cancel=()=>{if(ticket)cancelAnimationFrame(ticket);ticket=0;gesture=null;};
 return {
  display(model){cancel();root=validate(model);yaw=0;draw();},
  rotate(degrees){yaw=Number(degrees)*Math.PI/180;draw();},
  stop(){cancel();draw();},
  clear(){cancel();root=null;yaw=0;draw();},
  animate(){
   cancel();
   if(!root||matchMedia('(prefers-reduced-motion: reduce)').matches)return false;
   const start=performance.now();
   function frame(now){
    const t=(now-start)/1000;
    if(t>4.7){ticket=0;gesture=null;draw();return;}
    gesture={walk:t<1.6?Math.sin(t*10):0,
     jump:t>=1.6&&t<2.28?Math.max(0,Math.sin((t-1.6)*Math.PI/.68))*.42:0,
     sit:t>=2.28&&t<3.35?Math.min(1,(t-2.28)*4):0,blink:t>3.45&&t<3.56,
     mouth:t>=3.6?Math.max(0,Math.sin((t-3.6)*16)):0};
    draw();ticket=requestAnimationFrame(frame);
   }
   ticket=requestAnimationFrame(frame);return true;
  }
 };
}
