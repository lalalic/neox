import math, json, struct, zlib, subprocess
from pathlib import Path
import sys

out=Path(sys.argv[1])
out.mkdir(exist_ok=True,mode=0o700)
B=bytearray(); V=[]; A=[]
names=['eyeBlinkLeft','eyeBlinkRight','jawOpen','mouthSmileLeft','mouthSmileRight']
prims=[]; materials=[]
def accessor(vals,t,k):
    a=struct.pack('<'+str(len(vals))+k,*vals)
    at=len(B); B.extend(a); V.append({'buffer':0,'byteOffset':at,'byteLength':len(a)})
    while len(B)%4: B.append(0)
    A.append({'bufferView':len(V)-1,'componentType':5126 if k=='f' else 5123,
              'count':len(vals)//{'SCALAR':1,'VEC2':2,'VEC3':3}[t],'type':t})
    return len(A)-1

def oval(center, scales, color, morphs=()):
    nx,ny=32,16
    pts=[]; normals=[]; ids=[]
    x0,y0,z0=center;sx,sy,sz=scales
    for y in range(ny+1):
        b=math.pi*y/ny
        for x in range(nx+1):
            a=2*math.pi*x/nx
            s=[math.sin(b)*math.cos(a),math.cos(b),math.sin(b)*math.sin(a)]
            pts.append((x0+s[0]*sx,y0+s[1]*sy,z0+s[2]*sz))
            ns=[s[0]/sx,s[1]/sy,s[2]/sz]; norm=math.sqrt(sum(z*z for z in ns))
            normals.extend(v/norm for v in ns)
    for y in range(ny):
        for x in range(nx):
            k=y*(nx+1)+x;n=k+nx+1
            ids.extend([k,k+1,n,n,k+1,n+1])
    material=len(materials)
    materials.append({'pbrMetallicRoughness':{'baseColorFactor':color+[1],
                       'roughnessFactor':.8},'doubleSided':True})
    pos=accessor([v for p in pts for v in p],'VEC3','f')
    normals=accessor(normals,'VEC3','f')
    targets=[]
    for name in names:
        offsets=[]
        for x,y,z in pts:
            if name in morphs:
                if name.startswith('eye'): d=(0,(y-y0)*-.95,0)
                elif name=='jawOpen': d=(0,(y-y0)*1.45-.06,.015)
                else: d=((x-x0)*.38,abs(x-x0)*.28,0)
            else:d=(0,0,0)
            offsets+=d
        targets.append({'POSITION':accessor(offsets,'VEC3','f')})
    attrs={'POSITION':pos,'NORMAL':normals}
    if material in (0,1):
        uv=[v for yy in range(ny+1) for xx in range(nx+1) for v in (xx/nx,yy/ny)]
        attrs['TEXCOORD_0']=accessor(uv,'VEC2','f')
    prims.append({'attributes':attrs,'indices':accessor(ids,'SCALAR','H'),'targets':targets,'material':material})

oval((0,0,0),(1,1.07,.72),[.88,.36,.11])
oval((0,.62,-.24),(.93,.54,.66),[.34,.10,.04])
for s in (-1,1):
    n=names[1] if s<0 else names[0]
    oval((s*.4,.19,.615),(.225,.19,.13),[.98,.93,.72],[n])
    oval((s*.4,.19,.715),(.103,.13,.075),[.06,.21,.13],[n])
    oval((s*.96,-.05,.03),(.21,.23,.15),[.91,.48,.08])
oval((0,-.27,.666),(.29,.07,.08),[.32,.06,.035],names[2:])
oval((0,1.13,-.04),(.18,.26,.13),[.18,.63,.28])
def png_chunk(name,data):return struct.pack('>I',len(data))+name+data+struct.pack('>I',zlib.crc32(name+data))
rgb=bytes([0,245,236,214,239,224,195,0,232,213,169,248,240,220])
png=b'\x89PNG\r\n\x1a\n'+png_chunk(b'IHDR',struct.pack('>IIBBBBB',2,2,8,2,0,0,0))+png_chunk(b'IDAT',zlib.compress(rgb))+png_chunk(b'IEND',b'')
scratch_png=out/'fixture-checker.png';scratch_jpg=out/'fixture-checker.jpg'
scratch_png.write_bytes(png)
subprocess.run(['/usr/bin/sips','-s','format','jpeg',str(scratch_png),'--out',str(scratch_jpg)],
               stdout=subprocess.DEVNULL,check=True)
pictures=[]
for (raw,mime) in [(png,'image/png'),(scratch_jpg.read_bytes(),'image/jpeg')]:
    index=len(pictures)
    V.append({'buffer':0,'byteOffset':len(B),'byteLength':len(raw)});B.extend(raw)
    while len(B)%4:B.append(0)
    pictures.append({'bufferView':len(V)-1,'mimeType':mime})
    materials[index]['pbrMetallicRoughness']['baseColorTexture']={'index':index}
scratch_jpg.unlink();scratch_png.unlink()
J={'asset':{'version':'2.0'},'scene':0,'scenes':[{'nodes':[0]}],'nodes':[{'mesh':0}],
   'meshes':[{'primitives':prims,'extras':{'targetNames':names}}],
   'materials':materials,'images':pictures,'textures':[{'source':0},{'source':1}],'buffers':[{'byteLength':len(B)}],'bufferViews':V,'accessors':A}
def glb(root):
    j=json.dumps(root,separators=(',',':')).encode()
    j+=b' '*(-len(j)%4)
    return (struct.pack('<III',0x46546c67,2,28+len(j)+len(B))+
            struct.pack('<II',len(j),0x4e4f534a)+j+struct.pack('<II',len(B),0x004e4942)+B)
valid=glb(J);(out/'Amber-fixture.glb').write_bytes(valid)
(out/'Truncated-fixture.glb').write_bytes(valid[:-9])
(out/'No-rig-fixture.glb').write_bytes(glb({**J,'meshes':[{'primitives':[{k:v for k,v in p.items() if k!='targets'} for p in prims]}]}))
(out/'Remote-fixture.glb').write_bytes(glb({**J,'buffers':[{'byteLength':len(B),'uri':'https://invalid.test/never-loaded.bin'}]}))
