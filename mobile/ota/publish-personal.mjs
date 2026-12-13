import {createHash,createSign,createVerify,randomUUID,X509Certificate} from 'node:crypto';
import {readFileSync,writeFileSync,mkdirSync,realpathSync,statSync} from 'node:fs';
import {dirname,resolve,relative,extname,join,isAbsolute,sep} from 'node:path';

const appPath=app=>'/ota/v1/apps/'+app;
const manifestPath=app=>appPath(app)+'/manifest';
const assetPath=app=>appPath(app)+'/assets/';
const validApp=app=>/^[a-z][a-z0-9-]{1,62}$/.test(app);
const channels=new Set(['staging','production','preview']);
const runtimes=/^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$/;
const b64url=bytes=>bytes.toString('base64url');
const digest=bytes=>createHash('sha256').update(bytes).digest();
const json=(value)=>JSON.stringify(value);
function argErr(){throw Error('Usage: prepare DIST RELEASE_JSON HTTPS_ORIGIN KEY_PEM RUNTIME CHANNEL APP | publish RELEASE_JSON HTTPS_ORIGIN TOKEN_FILE APP | verify RELEASE_JSON HTTPS_ORIGIN X509_CERT APP | rollback HTTPS_ORIGIN RUNTIME CHANNEL RELEASE_ID TOKEN_FILE APP [X509_CERT]');}
function originFrom(raw){const u=new URL(raw);if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.pathname!=='/')throw Error('Expected root HTTPS origin, with no path, query or userinfo');return u.origin;}
function safeFile(root,file){
 if(typeof file!=='string'||!file.trim()||isAbsolute(file)||/[\\:\x00-\x1f]/.test(file)||
    file.split('/').some(part=>!part||part==='.'||part==='..'))throw Error('Invalid asset file name');
 const full=realpathSync(join(root,file)),rel=relative(root,full);
 if(!rel||rel==='..'||rel.startsWith('..'+sep)||isAbsolute(rel))throw Error('Asset path escapes export directory');
 const info=statSync(full);
 if(!info.isFile()||!info.size||info.size>6*1024*1024)throw Error('Invalid or oversized asset');
 return readFileSync(full);
}
function assetInfo(raw){
 // Expo SDK 58 exports extensionless Metro filenames and a separate ext.
 // Keep the legacy string form for earlier export tooling.
 const file=typeof raw==='string'?raw:raw?.path;
 if(typeof file!=='string')throw Error('Unsupported Expo metadata asset format');
 const suffix=extname(file).toLowerCase();
 if(suffix&&!/^\.[a-z0-9]{1,16}$/.test(suffix))throw Error('Invalid asset suffix');
 if(typeof raw==='string')return {file,ext:suffix};
 if(typeof raw.ext!=='string'||!/^\.?[a-zA-Z0-9]{1,16}$/.test(raw.ext))throw Error('Invalid asset extension');
 const ext='.'+raw.ext.replace(/^\./,'').toLowerCase();
 if(suffix&&suffix!==ext)throw Error('Conflicting asset extension');
 return {file,ext};
}
function fileType(ext){
 return {'.png':'image/png','.jpg':'image/jpeg','.jpeg':'image/jpeg','.webp':'image/webp',
  '.gif':'image/gif','.avif':'image/avif','.svg':'image/svg+xml','.ttf':'font/ttf','.otf':'font/otf',
  '.woff':'font/woff','.woff2':'font/woff2','.mp3':'audio/mpeg','.m4a':'audio/mp4','.wav':'audio/wav',
  '.mp4':'video/mp4','.mov':'video/quicktime','.webm':'video/webm','.hbc':'application/javascript',
  '.js':'application/javascript','.json':'application/json'}[ext]??'application/octet-stream';
}
function signedCheck(payload,sig,cert){
 const publicKey=new X509Certificate(readFileSync(cert)).publicKey;
 if(!createVerify('RSA-SHA256').update(payload).end().verify(publicKey,Buffer.from(sig,'base64')))throw Error('Release signature fails pinned X509 certificate');
}
async function fetchJson(url,opts){
 const resp=await fetch(url,{...opts,signal:AbortSignal.timeout(20000)});
 const text=await resp.text();
 let body;try{body=JSON.parse(text)}catch{body={raw:text.slice(0,300)}}
 return {status:resp.status,body,headers:resp.headers,raw:text};
}
async function verify(release,origin,cert,app){
 const hdr={'expo-platform':'ios','expo-protocol-version':'1','expo-runtime-version':release.runtimeVersion,
  'expo-channel-name':release.channel,'expo-expect-signature':'sig, keyid="main", alg="rsa-v1_5-sha256"'};
 const manifestURL=origin+manifestPath(app);
 const resp=await fetch(manifestURL,{headers:hdr,signal:AbortSignal.timeout(20000)});
 if(resp.status!==200)throw Error('Manifest readback HTTP '+resp.status);
 const payload=await resp.text();
 const signed=resp.headers.get('expo-signature')??'';
 const match=/^sig="([A-Za-z0-9+/=]+)", keyid="main", alg="rsa-v1_5-sha256"$/.exec(signed);
 if(!match)throw Error('Missing or invalid Expo signature header');
 signedCheck(payload,match[1],cert);
 if(payload!==release.payload)throw Error('Published manifest differs from locally signed payload');
 const manifest=JSON.parse(payload);
 if(manifest.id!==release.releaseId)throw Error('Release ID mismatch');
 for(const asset of [manifest.launchAsset,...manifest.assets]){
  const u=new URL(asset.url);
  if(u.origin!==origin||!u.pathname.startsWith(assetPath(app))||u.search)throw Error('Wrong HTTPS asset origin');
  const assetResp=await fetch(u,{signal:AbortSignal.timeout(20000)});
  if(assetResp.status!==200)throw Error('Asset readback HTTP '+assetResp.status);
  const bytes=Buffer.from(await assetResp.arrayBuffer());
  if(digest(bytes).toString('base64url')!==asset.hash)throw Error('Asset integrity check failed');
 }
 console.log('SIGNED_HTTPS_OTA_READBACK_OK',manifest.id,release.channel,release.runtimeVersion);
}
const args=process.argv.slice(2),task=args.shift();
if(task==='prepare'){
 if(args.length!==7)argErr();
 const [dist,out,url,keyPath,runtime,channel,app]=args;
 if(!validApp(app))throw Error('Invalid app ID');
 const origin=originFrom(url);
 if(!validApp(app)||!runtimes.test(runtime)||!channels.has(channel))throw Error('Invalid runtime/channel');
 const root=realpathSync(dist);
 const metadata=JSON.parse(safeFile(root,'metadata.json').toString('utf8')).fileMetadata?.ios;
 if(typeof metadata?.bundle!=='string'||!Array.isArray(metadata.assets))throw Error('Expo iOS metadata missing');
 const all=[metadata.bundle,...metadata.assets];
 if(all.length>512)throw Error('Too many assets');
 const assets=[],declared=[],seen=new Set();
 let dataSize=0;
 for(const [index,raw] of all.entries()){
  const {file,ext}=assetInfo(raw),bytes=safeFile(root,file),hash=b64url(digest(bytes));
  if(seen.has(hash))continue;
  seen.add(hash);
  if(seen.size>256)throw Error('Too many unique assets for Neo Personal');
  // iOS resolves Metro's asset key separately from the signed SHA-256 digest.
  const key=index===0?hash:createHash('md5').update(bytes).digest('hex');
  const entry={hash,key,contentType:index===0?'application/javascript':fileType(ext),url:origin+assetPath(app)+hash};
  if(index!==0)entry.fileExtension=ext;
  declared.push(entry);
  const data=bytes.toString('base64');
  dataSize+=data.length;
  if(dataSize>12*1024*1024)throw Error('OTA body exceeds Neo Personal limit');
  assets.push({hash,data});
 }
 if(!declared.length)throw Error('No launch asset');
 const manifest={id:randomUUID(),createdAt:new Date().toISOString(),runtimeVersion:runtime,launchAsset:declared[0],assets:declared.slice(1),metadata:{},extra:{}};
 const payload=json(manifest);
 const signature=createSign('RSA-SHA256').update(payload).end().sign(readFileSync(keyPath),'base64');
 const publish={platform:'ios',runtimeVersion:runtime,channel,payload,signature,assets};
 const output={...publish,releaseId:manifest.id};
 if(Buffer.byteLength(json(publish))>12*1024*1024)throw Error('OTA body exceeds Neo Personal limit');
 mkdirSync(dirname(resolve(out)),{recursive:true,mode:0o700});
 writeFileSync(out,json(output),{mode:0o600});
 console.log('SIGNED_RELEASE_PREPARED',manifest.id,'assets',assets.length,'bytes',Buffer.byteLength(json(publish)));
}else if(task==='publish'){
 if(args.length!==4)argErr();
 const [path,url,tokenPath,app]=args,origin=originFrom(url),release=JSON.parse(readFileSync(path,'utf8'));
 if(!validApp(app)||!runtimes.test(release.runtimeVersion)||!channels.has(release.channel))throw Error('Invalid release envelope');
 const token=readFileSync(tokenPath,'utf8').trim();
 if(!/^[A-Za-z0-9._~-]{32,512}$/.test(token))throw Error('Invalid publisher token');
 const body={platform:release.platform,runtimeVersion:release.runtimeVersion,channel:release.channel,payload:release.payload,signature:release.signature,assets:release.assets};
 const res=await fetchJson(origin+appPath(app)+'/admin/publish',{method:'POST',headers:{authorization:'Bearer '+token,'content-type':'application/json'},body:json(body)});
 if(res.status!==201||res.body.releaseId!==release.releaseId)throw Error('Publish rejected HTTP '+res.status+': '+json(res.body));
 console.log('SIGNED_RELEASE_PUBLISHED',res.body.releaseId,res.body.channel);
}else if(task==='verify'){
 if(args.length!==4)argErr();
 const [path,url,cert,app]=args;
 if(!validApp(app))throw Error('Invalid app ID');
 const release=JSON.parse(readFileSync(path,'utf8')),origin=originFrom(url);
 signedCheck(release.payload,release.signature,cert);
 await verify(release,origin,cert,app);
}else if(task==='rollback'){
 if(args.length<6||args.length>7)argErr();
 const [url,runtime,channel,id,tokenPath,app,cert]=args,origin=originFrom(url);
 if(!validApp(app)||!runtimes.test(runtime)||!channels.has(channel)||!/^[0-9a-f-]{36}$/i.test(id))throw Error('Invalid rollback target');
 const token=readFileSync(tokenPath,'utf8').trim();
 if(!/^[A-Za-z0-9._~-]{32,512}$/.test(token))throw Error('Invalid publisher token');
 const res=await fetchJson(origin+appPath(app)+'/admin/rollback',{method:'POST',headers:{authorization:'Bearer '+token,'content-type':'application/json'},body:json({platform:'ios',runtimeVersion:runtime,channel,releaseId:id})});
 if(res.status!==200||res.body.releaseId!==id)throw Error('Rollback rejected HTTP '+res.status+': '+json(res.body));
 if(cert){
  const resp=await fetch(origin+manifestPath(app),{headers:{'expo-platform':'ios','expo-protocol-version':'1','expo-runtime-version':runtime,'expo-channel-name':channel,'expo-expect-signature':'sig, keyid="main", alg="rsa-v1_5-sha256"'},signal:AbortSignal.timeout(20000)});
  const signed=resp.headers.get('expo-signature')??'',m=/^sig="([A-Za-z0-9+/=]+)", keyid="main", alg="rsa-v1_5-sha256"$/.exec(signed);
  if(resp.status!==200||!m)throw Error('No signed rollback manifest');
  const payload=await resp.text();signedCheck(payload,m[1],cert);
  if(JSON.parse(payload).id!==id)throw Error('Wrong rollback manifest');
 }
 console.log('ROLLBACK_SIGNED_READBACK_OK',id);
}else{argErr();}
