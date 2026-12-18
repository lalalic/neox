const presets = Object.freeze({
 soft: {levels:12, color:1.2, ink:0.36, threshold:24, smooth:0.54},
 ink: {levels:16, color:0.65, ink:0.84, threshold:18, smooth:0.50},
 pop: {levels:8, color:1.55, ink:0.56, threshold:24, smooth:0.48},
});
const clip = x => Math.max(0,Math.min(255,x));
export function cartoonize(bytes,width,height,style='soft'){
 const p=presets[style];
 if(!p || !Number.isInteger(width)||!Number.isInteger(height)||width<1||height<1||bytes.length!==width*height*4)throw new TypeError('Invalid image or style');
 const output=new Uint8ClampedArray(bytes.length), grey=new Float32Array(width*height);
 for(let i=0;i<grey.length;i++)grey[i]=bytes[i*4]*.299+bytes[i*4+1]*.587+bytes[i*4+2]*.114;
 const step=255/(p.levels-1);
 for(let y=0;y<height;y++)for(let x=0;x<width;x++){
  const i=y*width+x,k=4*i,left=x?i-1:i,right=x<width-1?i+1:i,top=y?i-width:i,bottom=y<height-1?i+width:i;
  const contour=Math.min(1,Math.max(0,(Math.hypot(grey[right]-grey[left],grey[bottom]-grey[top])-p.threshold)/86))*p.ink;
  for(let channel=0;channel<3;channel++){
   const original=bytes[k+channel];
   const mean=(bytes[4*left+channel]+bytes[4*right+channel]+bytes[4*top+channel]+bytes[4*bottom+channel])/4;
   const smooth=original*(1-p.smooth)+mean*p.smooth;
   const color=clip(grey[i]+p.color*(smooth-grey[i]));
   const band=Math.round(color/step)*step;
   output[k+channel]=(band*.58+color*.42)*(1-contour)+contour*22;
  }
  output[k+3]=bytes[k+3];
 }
 return output;
}
