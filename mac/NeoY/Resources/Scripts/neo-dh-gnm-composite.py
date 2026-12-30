"""Private CPU prototype: GNM driven mouth geometry, source-video texture transfer."""
import argparse, json, os, math, subprocess, time, wave
from pathlib import Path
import numpy as np, cv2
from scipy.spatial import Delaunay
from gnm.shape import gnm_numpy, gnm_landmarks
from gnm.prediction.predictors import landmarks, gmr
from gnm.prediction.predictors.detectors import iterative_detector
from gnm.prediction.predictors.core import camera
from callable_lipsync import animate, Gnm

FPS=25
def cmd(*a): subprocess.run([str(x) for x in a],check=True)
def log(*a): print(*a,flush=True)

def affine_fit(v,xy):
    # Weak-perspective 3D-to-image regression on non-expressive landmarks.
    X=np.column_stack((v,np.ones(len(v))))
    valid=np.ones(len(v),bool)
    for _ in range(4):
        p=np.linalg.lstsq(X[valid],xy[valid],rcond=None)[0]
        errors=np.linalg.norm(X@p-xy,axis=1)
        threshold=max(2.0,float(np.percentile(errors,75))*1.5)
        m=errors<threshold
        if m.sum()<12:break
        valid=m
    return p,float(np.median(errors))

def project(v,p):
    return v@p[:3]+p[3]

def width(p): return max(1.,float(np.linalg.norm(p[6]-p[0])))
def openness(p):
    return float(np.mean(np.linalg.norm(p[[13,14,15]]-p[[19,18,17]],axis=1)))/width(p)
def normform(p):
    x=(p[6]-p[0])/width(p);y=np.array([-x[1],x[0]])
    center=(p[0]+p[6])/2
    return (p-center)@np.stack([x,y],axis=1)/width(p)

def patch(frame, donor, source_lip, donor_lip, target):
    # Map donor photo texture onto GNM-derived target mouth landmarks with a
    # fixed boundary ring and feathered ROI, leaving every other pixel intact.
    center=(target[0]+target[6])/2
    old_center=(source_lip[0]+source_lip[6])/2
    donor_center=(donor_lip[0]+donor_lip[6])/2
    W=max(width(target),width(source_lip)); DW=width(donor_lip)
    if W<12 or W>frame.shape[1]*.8:return frame.copy(),False,None
    u=(target[6]-target[0])/width(target);v=np.array([-u[1],u[0]])
    du=(donor_lip[6]-donor_lip[0])/DW;dv=np.array([-du[1],du[0]])
    # Protect chin/nose and cover original and target lips.
    rx=max(.8*W,float(np.max(np.abs((source_lip-center)@u)))+.16*W)
    ry=max(.40*W,float(np.max(np.abs((source_lip-center)@v)))+.16*W,float(np.max(np.abs((target-center)@v)))+.16*W)
    theta=np.arange(20)*2*np.pi/20
    ring=np.array([center+rx*np.cos(t)*u+ry*np.sin(t)*v for t in theta])
    source_ring=np.array([donor_center+rx/W*DW*np.cos(t)*du+ry/W*DW*np.sin(t)*dv for t in theta])
    dst=np.vstack([target,ring]);src=np.vstack([donor_lip,source_ring])
    l=max(0,int(np.floor(ring[:,0].min()))-2);r=min(frame.shape[1],int(np.ceil(ring[:,0].max()))+3)
    t=max(0,int(np.floor(ring[:,1].min()))-2);b=min(frame.shape[0],int(np.ceil(ring[:,1].max()))+3)
    if r-l<4 or b-t<4:return frame.copy(),False,None
    # Build inverse mapping across the mouth patch, initially similarity map.
    yy,xx=np.mgrid[t:b,l:r].astype(np.float32);q=np.stack((xx,yy),axis=-1)-center
    mx=(donor_center[0]+(q@u)*DW/W*du[0]+(q@v)*DW/W*dv[0]).astype(np.float32)
    my=(donor_center[1]+(q@u)*DW/W*du[1]+(q@v)*DW/W*dv[1]).astype(np.float32)
    # Merge near-duplicate target vertices instead of creating zero-area cells.
    keep=[]
    for i,pt in enumerate(dst):
        if not keep or np.min(np.linalg.norm(dst[keep]-pt,axis=1))>.15:keep.append(i)
    dst=dst[keep];src=src[keep]
    try:tri=Delaunay(dst).simplices
    except Exception:return frame.copy(),False,None
    for ids in tri:
        a=dst[ids].astype(np.float32);s=src[ids].astype(np.float32)
        if abs(cv2.contourArea(a))<.08:continue
        x0=max(l,int(np.floor(a[:,0].min())));x1=min(r,int(np.ceil(a[:,0].max()))+1)
        y0=max(t,int(np.floor(a[:,1].min())));y1=min(b,int(np.ceil(a[:,1].max()))+1)
        if x1<=x0 or y1<=y0:continue
        mat=cv2.getAffineTransform(a,s)
        ix=xx[y0-t:y1-t,x0-l:x1-l];iy=yy[y0-t:y1-t,x0-l:x1-l]
        mask=np.zeros(ix.shape,np.uint8);cv2.fillConvexPoly(mask,np.rint(a-[x0,y0]).astype(np.int32),1)
        ax=mx[y0-t:y1-t,x0-l:x1-l];ay=my[y0-t:y1-t,x0-l:x1-l]
        ax[mask>0]=(mat[0,0]*ix+mat[0,1]*iy+mat[0,2])[mask>0]
        ay[mask>0]=(mat[1,0]*ix+mat[1,1]*iy+mat[1,2])[mask>0]
    warped=cv2.remap(donor,mx,my,cv2.INTER_LINEAR,borderMode=cv2.BORDER_REFLECT_101)
    radial=np.sqrt((q@u/rx)**2+(q@v/ry)**2)
    a=np.clip((1-radial)/.34,0,1).astype(np.float32);a=a*a*(3-2*a)
    result=frame.copy();region=frame[t:b,l:r]
    result[t:b,l:r]=np.round(warped*a[...,None]+region*(1-a[...,None])).astype(np.uint8)
    return result,True,(l,t,r,b)

def maya_lips(head, identity, neutral, lip_ids, num, cues_path, core_path, output):
    """Use the actual GNM-Maya headless rig baker and Rhubarb viseme timing.
    Maya's UI is not required; its linear keyframe semantics and target meshes
    are evaluated in the same GNM coordinates, then composited on source video.
    """
    import sys
    sys.path.insert(0, str(core_path))
    import _gnm_core as maya_core
    import _semantic as maya_semantic
    # Upstream GNM-Maya MIT, b9b143f76f697c1a1c18d234303c86dbd869d5d0.
    rig = output.parent / "maya-rig"
    rig.mkdir(exist_ok=False)
    sampler = maya_semantic.Sampler(str(core_path / "gnm_repo"))
    maya_core.export_rig_data(head, str(rig), identity, sampler=sampler,
                              shapes=None, visemes=True, seed=0)
    rest = np.fromfile(rig / "rig_neutral.bin", dtype="<f4").reshape(-1,3)[lip_ids]
    targets = {"A":rest, "X":rest}
    for name in maya_core.VISEMES:
        targets[name[-1]] = np.fromfile(rig / ("target_"+name+".bin"),dtype="<f4").reshape(-1,3)[lip_ids]
    payload=json.loads(cues_path.read_text())
    cues=payload["mouthCues"]
    if not cues or any(c["value"] not in targets for c in cues):
        raise ValueError("Invalid Rhubarb cues")
    times=np.array([float(c["start"]) for c in cues]+[float(cues[-1]["end"])+1/FPS])
    if np.any(np.diff(times)<=0) or abs(float(payload["metadata"]["duration"])-num/FPS)>.09:
        raise ValueError("Rhubarb cue timeline mismatch")
    shapes=np.array([targets[c["value"]] for c in cues]+[rest])
    result=np.empty((num,len(lip_ids),3),np.float32)
    # GNM-Maya scene/animate.py keys all viseme weights at the cue start;
    # the linear tangent interpolates to the next cue start.
    for i in range(len(lip_ids)):
        for a in range(3):
            result[:,i,a]=np.interp(np.arange(num)/FPS,times,shapes[:,i,a])
    if not np.isfinite(result).all() or np.max(np.abs(result-rest))<1e-5:
        raise ValueError("Empty GNM-Maya motion")
    log("MAYA_RIG_READY",len(cues),len(targets),"frames",num)
    return result

def generate(video,voice,output,weights,report,maya_cues=None,maya_core=None,neutral_head=None,normalized=False):
    output.parent.mkdir(parents=True,exist_ok=True)
    begin=time.monotonic()
    # Decode source at 25fps with frame geometry preserved.
    tmp=output.parent/'source-25.mp4';wav=output.parent/'speech-16k.wav'
    if normalized:
        # Master already checked the whole timeline and both artifacts' hashes.
        # This assertion guards callers misusing the explicit normalized flag.
        meta=json.loads(subprocess.check_output(['ffprobe','-v','error','-protocol_whitelist','file,pipe',
                            '-show_streams','-of','json',str(video)],timeout=45))
        v=next((x for x in meta['streams'] if x.get('codec_type')=='video'),{})
        w,h=v.get('width',0),v.get('height',0)
        if (v.get('codec_name')!='h264' or v.get('pix_fmt')!='yuv420p' or v.get('avg_frame_rate')!='25/1'
                or not (0 < min(w,h) <= 720 and max(w,h) <= 1280) or w%2 or h%2
                or any(x.get('codec_type')=='audio' for x in meta['streams'])):
            raise ValueError('Invalid normalized video; will not silently re-encode')
        tmp=video
        log('NORMALIZED_VIDEO_REUSED',w,h)
    else:
        # Standalone legacy engine path accepts raw user media.
        cmd('ffmpeg','-nostdin','-loglevel','error','-y','-i',video,'-vf',"fps=25,scale='if(gt(iw,ih),min(iw,1280),min(iw,720))':'if(gt(iw,ih),min(ih,720),min(ih,1280))':force_original_aspect_ratio=decrease:force_divisible_by=2",'-an','-c:v','libx264','-preset','fast','-crf','16',tmp)
    cmd('ffmpeg','-nostdin','-loglevel','error','-y','-i',voice,'-vn','-ar','16000','-ac','1','-c:a','pcm_s16le',wav)
    with wave.open(str(wav),'rb') as f:
        signal=np.frombuffer(f.readframes(f.getnframes()),np.int16).astype(np.float32)/32768.
    dur=len(signal)/16000;num=math.ceil(dur*FPS)
    if not 0<dur<=120:raise ValueError('Voice duration outside 0-120s')
    if maya_cues is None:
        audio=Gnm()(animate(signal,model='tiny'))
        expr=np.asarray(audio.expression,dtype=np.float32)
        if expr.ndim!=2 or expr.shape[1]!=383 or not np.isfinite(expr).all() or len(expr)==0:raise ValueError('Invalid audio model output')
        # Keep source pose, gaze, eyes, upper face. Drive only GNM lower face.
        ctrl=np.zeros((num,383),np.float32)
        sel=np.minimum(np.arange(num),len(expr)-1)
        ctrl[:,200:350]=np.clip(expr[sel,200:350],-3,3)
        if np.max(np.abs(ctrl))<1e-5:raise ValueError('Empty speech motion')
        log('AUDIO_READY',dur,num,'max coeff',float(np.max(np.abs(ctrl))))
    cap=cv2.VideoCapture(str(tmp));frames=[]
    while True:
        ok,f=cap.read()
        if not ok:break
        frames.append(f)
        if len(frames)>1500:raise ValueError('Reference longer than 60 seconds; use a shorter clip')
    cap.release()
    if not frames:raise ValueError('No decoded reference frames')
    H,W=frames[0].shape[:2]
    if W%2 or H%2:raise ValueError('Odd resolution unsupported')
    model=landmarks.LandmarkModel.from_custom_dir(weights/'glr',accelerator='cpu')
    detector=iterative_detector.IterativeDetector(model=model)
    reg=gmr.GMRModel.from_custom_dir(weights/'gmr',signature='inference_with_camera_to_image',accelerator='cpu')
    rgb=cv2.cvtColor(frames[0],cv2.COLOR_BGR2RGB)
    boxes=detector.predict_from_image(rgb)
    if len(boxes)!=1:raise ValueError(f'Expected one face, got {len(boxes)}')
    roi=reg.roi_from_box(boxes[0])
    intr=camera.PinholeIntrinsics.from_image_sizes([(W,H)])
    p=reg.predict_from_rois([rgb],[roi],camera_to_image=intr.crop([roi]))
    identity=np.asarray(p.identity[0],np.float32)
    if identity.shape!=(253,) or not np.isfinite(identity).all():raise ValueError('Bad GNM identity')
    head=gnm_numpy.GNM.from_custom_file(weights/'shape'/'gnm_head.npz');base_neutral=np.asarray(head(identity=identity))
    neutral=base_neutral
    if neutral_head is not None:
        neutral=np.load(neutral_head,allow_pickle=False).astype(np.float32)
        if neutral.shape!=base_neutral.shape or not np.isfinite(neutral).all():
            raise ValueError("External head does not match GNM topology")
        if np.sqrt(np.mean((neutral-base_neutral)**2))>.045:
            raise ValueError("External neutral head not in compatible model coordinates")
        log("EXTERNAL_NEUTRAL_READY",neutral.shape,float(np.sqrt(np.mean((neutral-base_neutral)**2))))
    glrids=np.asarray(json.load(open(weights/'glr'/'metadata.json'))['signatures'][0]['tasks'][0]['landmarks']['landmark_indices'])
    conf=gnm_landmarks.load_landmarks(gnm_landmarks.GNMLandmarksType.HEAD_SPARSE_68)
    sparse=(neutral[conf.indices]*conf.weights[...,None]).sum(1)
    lipidx=np.argmin(np.linalg.norm(sparse[48:68,None,:]-neutral[glrids][None,:,:],axis=-1),axis=1)
    if len(set(map(int,lipidx)))!=20:raise ValueError('Degenerate landmark configuration')
    stablegroups=['nose_region','forehead_region','left_zygomatic_region','right_zygomatic_region','left_brow_region','right_brow_region','left_temple_region','right_temple_region','left_infraorbital_region','right_infraorbital_region']
    stable=np.isin(glrids,np.unique(np.concatenate([head.vertex_group_indices(k) for k in stablegroups])))
    if stable.sum()<50:raise ValueError('Insufficient independent landmarks')
    log('MODEL_READY',identity.shape,'faces',len(frames),'stable',int(stable.sum()))
    coords=[];errors=[];matrices=[];valid=[];roi=None
    for i,frame in enumerate(frames):
        rgb=cv2.cvtColor(frame,cv2.COLOR_BGR2RGB)
        try:
            if roi is None or i%50==0:
                b=detector.predict_from_image(rgb)
                if len(b)!=1:raise ValueError('face not unique')
                roi=model.roi_from_box(b[0])
            pred=model.predict_from_image(rgb,roi=roi,refinement_steps=0)
            points=np.asarray(pred.image_coordinates[0])
            if points.shape!=(729,2) or not np.isfinite(points).all():raise ValueError('Bad GLR landmarks')
            roi=model.roi_from_points(points,image_size=(W,H),clip_to_image=model.crop_to_image)
            lip=points[lipidx]
            mat,err=affine_fit(neutral[glrids[stable]],points[stable])
            if width(lip)<15 or err>max(8,width(lip)*.17):raise ValueError('Uncertain head projection')
            coords.append(lip);matrices.append(mat);errors.append(err);valid.append(True)
        except Exception as e:
            log('TRACK_LOST',i,type(e).__name__,str(e)[:100]);roi=None
            coords.append(np.zeros((20,2)));matrices.append(np.zeros((4,2)));errors.append(float('inf'));valid.append(False)
        if (i+1)%50==0:log('TRACK',i+1,'/',len(frames))
    inds=np.flatnonzero(valid);coverage=len(inds)/len(frames)
    if coverage<.90:raise ValueError(f'Tracking coverage too low: {coverage}')
    coords=np.asarray(coords,np.float32);matrices=np.asarray(matrices,np.float32)
    # For small gaps, interpolate track parameters; don't invent unseen face.
    source_open=np.asarray([openness(coords[i]) for i in inds])
    source_norm=np.asarray([normform(coords[i]) for i in inds])
    source_width=np.asarray([width(coords[i]) for i in inds])
    scale=[]
    for i in inds:
        n=project(neutral[glrids[lipidx]],matrices[i]);scale.append(width(coords[i])/width(n))
    fit_scale=float(np.clip(np.median(scale),.65,1.45))
    log('TRACK_READY',len(inds),coverage,'proj error',float(np.median(np.asarray(errors)[inds])),'width scale',fit_scale)
    # Batch evaluate real personalized geometry on GNM for the requested audio.
    if maya_cues is not None:
        if maya_core is None:raise ValueError("GNM-Maya core required")
        lips3=maya_lips(head,identity,neutral,glrids[lipidx],num,maya_cues,maya_core,output)
    else:
        lips3=[]
        for row in ctrl:
            g=head(identity=identity,expression=row)
            if neutral_head is not None:g=neutral+(g-base_neutral)
            lips3.append(g[glrids[lipidx]])
        lips3=np.asarray(lips3)
    temp=output.with_suffix('.partial.mp4')
    proc=subprocess.Popen(['ffmpeg','-nostdin','-loglevel','error','-y','-f','rawvideo','-pix_fmt','bgr24','-s',f'{W}x{H}','-r','25','-i','-','-i',str(wav),'-map','0:v:0','-map','1:a:0','-c:v','libx264','-preset','fast','-crf','18','-pix_fmt','yuv420p','-c:a','aac','-b:a','128k','-movflags','+faststart',str(temp)],stdin=subprocess.PIPE)
    changed=0;untracked=0;op=[];prev_donor=None
    try:
        for k in range(num):
            fi=k%len(frames);frame=frames[fi]
            if not valid[fi]:
                untracked+=1;rendered=frame
            else:
                source=coords[fi];P=matrices[fi];target=project(lips3[k],P)
                n=project(neutral[glrids[lipidx]],P)
                target=(target-(n[0]+n[6])/2)*fit_scale+(source[0]+source[6])/2
                # Preserve the local geometry and prefer natural source mouth textures.
                to=openness(target);op.append(to)
                target_norm=normform(target)
                normdist=np.mean(np.linalg.norm(source_norm-target_norm[None,:,:],axis=-1),axis=1)
                # Penalize large differences in scale / head pose and avoid random donor flicker.
                temporal=np.minimum(np.abs(inds-fi)/max(1,len(frames)),1)
                scores=2.3*np.abs(source_open-to)+normdist+.12*temporal+.18*np.abs(np.log(source_width/width(source)))
                if prev_donor is not None:scores+=.025*np.minimum(np.abs(inds-prev_donor)/12,1)
                di=int(inds[np.argmin(scores)]);prev_donor=di
                rendered,ok,rect=patch(frame,frames[di],source,coords[di],target)
                if ok:
                    l,t,r,b=rect
                    assert np.array_equal(rendered[:t],frame[:t]) and np.array_equal(rendered[b:],frame[b:])
                    assert np.array_equal(rendered[t:b,:l],frame[t:b,:l]) and np.array_equal(rendered[t:b,r:],frame[t:b,r:])
                    if np.any(rendered[t:b,l:r]!=frame[t:b,l:r]):changed+=1
            proc.stdin.write(rendered.tobytes())
            if (k+1)%100==0:log('RENDER',k+1,'/',num)
        proc.stdin.close()
        if proc.wait()!=0:raise RuntimeError('ffmpeg failed')
    finally:
        if proc.poll() is None:proc.kill();proc.wait()
    if changed<num*.85:raise ValueError('Too few changed frames')
    os.replace(temp,output)
    result=dict(source_frames=len(frames),output_frames=num,tracked_reference_frames=len(inds),tracking_coverage=coverage,untracked_output_frames=untracked,modified_output_frames=changed,outside_patch_exact_before_encode=True,median_stable_projection_error_px=float(np.median(np.asarray(errors)[inds])),mouth_open_range=[float(min(op)),float(max(op))],duration_s=dur,width=W,height=H,elapsed_s=time.monotonic()-begin,audio_model='callable-lipsync tiny 0.9.0 (trained English; other languages unvalidated)',method='GNM v4 lower face parameter driven, source-video mouth texture retarget')
    if maya_cues is not None:
        result.update(audio_model="Rhubarb 1.14 phonetic + GNM-Maya seven baked visemes",
                      method="GNM-Maya headless rig visemes, source-video mouth texture retarget",
                      cue_count=len(json.loads(maya_cues.read_text())["mouthCues"]))
    if neutral_head is not None:result["method"]="Owner-local fitted neutral head + GNM expression deltas, source-video texture retarget"
    report.write_text(json.dumps(result,indent=2));log('PASS',json.dumps(result))

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--video',type=Path,required=True);p.add_argument('--voice',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True);p.add_argument('--weights',type=Path,required=True);p.add_argument('--report',type=Path,required=True)
    p.add_argument("--maya-cues",type=Path);p.add_argument("--maya-core",type=Path);p.add_argument("--neutral-head",type=Path)
    p.add_argument("--normalized",action="store_true")
    a=p.parse_args();generate(a.video,a.voice,a.output,a.weights,a.report,a.maya_cues,a.maya_core,a.neutral_head,a.normalized)
