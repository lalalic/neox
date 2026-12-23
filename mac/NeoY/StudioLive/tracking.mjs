import {FaceLandmarker, FilesetResolver} from './vision.mjs';

const OVAL = [10,338,297,332,284,251,389,356,454,323,361,288,397,365,379,378,400,377,152,148,176,149,150,136,172,58,132,93,234,127,162,21,54,103,67,109];
const limit=(x,a,b)=>Math.max(a,Math.min(b,x));
export const createTracker=async()=>FaceLandmarker.createFromOptions(
  await FilesetResolver.forVisionTasks(new URL('.',import.meta.url).href.replace(/\/$/,'')),
  {baseOptions:{modelAssetPath:new URL('face.task',import.meta.url).href,delegate:'CPU'},
    runningMode:'VIDEO',numFaces:1,outputFaceBlendshapes:true,
    outputFacialTransformationMatrixes:true,minFaceDetectionConfidence:.52,
    minFacePresenceConfidence:.52,minTrackingConfidence:.52});

export function measurements(result){
  const lm=result.faceLandmarks?.[0];
  const m=result.facialTransformationMatrixes?.[0];
  if(!lm||!m||m.rows!==4||m.columns!==4||!m.data?.every(Number.isFinite))return null;
  const points=OVAL.map(i=>lm[i]);
  if(points.some(p=>!p||!Number.isFinite(p.x)||!Number.isFinite(p.y)))return null;
  const [xmin,xmax,ymin,ymax]=[
    Math.min(...points.map(p=>p.x)),Math.max(...points.map(p=>p.x)),
    Math.min(...points.map(p=>p.y)),Math.max(...points.map(p=>p.y))
  ];
  const width=xmax-xmin,height=ymax-ymin;
  if(width<.035||height<.06||width>.9||height>.95)return null;
  const scores=Object.fromEntries((result.faceBlendshapes?.[0]?.categories??[]).map(c=>[c.categoryName,c.score]));
  const score=k=>limit(Number(scores[k])||0,0,1);
  const smileL=score('mouthSmileLeft'),smileR=score('mouthSmileRight');
  return {x:(xmin+xmax)/2,y:(ymin+ymax)/2-height*.025,width,height,matrix:m.data,
    blinkL:score('eyeBlinkLeft'),blinkR:score('eyeBlinkRight'),jaw:score('jawOpen'),
    smile:(smileL+smileR)/2,smileL,smileR,
    browInner:score('browInnerUp'),browOuterL:score('browOuterUpLeft'),browOuterR:score('browOuterUpRight'),
    browDownL:score('browDownLeft'),browDownR:score('browDownRight'),
    squintL:score('eyeSquintLeft'),squintR:score('eyeSquintRight'),
    wideL:score('eyeWideLeft'),wideR:score('eyeWideRight'),
    cheekL:Math.max(score('cheekSquintLeft'),.54*score('cheekPuff')),
    cheekR:Math.max(score('cheekSquintRight'),.54*score('cheekPuff')),
    gazeXL:score('eyeLookOutLeft')-score('eyeLookInLeft'),
    gazeXR:score('eyeLookInRight')-score('eyeLookOutRight'),
    gazeYL:score('eyeLookUpLeft')-score('eyeLookDownLeft'),
    gazeYR:score('eyeLookUpRight')-score('eyeLookDownRight'),
    pucker:score('mouthPucker'),funnel:score('mouthFunnel'),
    frownL:score('mouthFrownLeft'),frownR:score('mouthFrownRight'),puff:score('cheekPuff')};
}
