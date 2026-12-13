/**
 * Neo Personal OTA. Shared by any registered Expo-compatible app, not Qili.
 * Public GET manifests/assets are read-only. Publisher tokens and signing
 * certificates are per-app private state on the user's Neo Master.
 * Only the personal cloudflared tunnel exposes /ota/* via localhost.
 */
import {createServer} from 'node:http';
import {createHash,createVerify,timingSafeEqual,X509Certificate,randomUUID} from 'node:crypto';
import {readFile,writeFile,mkdir,rename,link,unlink} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {join} from 'node:path';
import {homedir} from 'node:os';

const APP_RE=/^[a-z][a-z0-9-]{1,62}$/;
const RUNTIME_RE=/^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$/;
const CHANNELS=new Set(['staging','preview','production']);
const ID_RE=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const ASSET_RE=/^[A-Za-z0-9_-]{43}$/;
const MAX_BODY=12*1024*1024;
const MAX_ASSETS=256;
const MAX_ASSET=6*1024*1024;
const MAX_MANIFEST=256*1024;
const rootPrefix='/ota/v1/apps/';
const json=value=>Buffer.from(JSON.stringify(value));
const sha=bytes=>createHash('sha256').update(bytes).digest();
function eq(a,b){
  const aa=Buffer.from(a??''),bb=Buffer.from(b??'');
  return aa.length===bb.length&&timingSafeEqual(aa,bb);
}
function response(res,status,bytes,ctype='application/json',extra={}){
  res.writeHead(status,{'content-type':ctype,'x-content-type-options':'nosniff',
    'cache-control':'no-store',...extra});
  res.end(bytes);
}
const fail=(res,status,code)=>response(res,status,json({error:code}));
function pathFor(path) {
  const match=/^\/ota\/v1\/apps\/([a-z0-9-]{2,63})\/(manifest|admin\/publish|admin\/rollback|assets\/[a-zA-Z0-9_-]+)$/.exec(path);
  if(!match||!APP_RE.test(match[1]))return null;
  return {app:match[1],resource:match[2]};
}
function requireExpoHeaders(req,channel,runtime){
  return req.headers['expo-protocol-version']==='1' &&
    req.headers['expo-platform']==='ios' &&
    req.headers['expo-channel-name']===channel &&
    req.headers['expo-runtime-version']===runtime;
}
function assetPath(app,hash){return rootPrefix+app+'/assets/'+hash;}
function validateManifest(manifest,app,runtime,origin,assets) {
  if(!manifest||typeof manifest!=='object'||Array.isArray(manifest)||
     manifest.runtimeVersion!==runtime||
     typeof manifest.id!=='string'||!ID_RE.test(manifest.id)||!Array.isArray(manifest.assets)||
     !Number.isFinite(Date.parse(manifest.createdAt)))throw Error('invalid_manifest');
  const created=Date.parse(manifest.createdAt),now=Date.now();
  if(assets&&(created>now+300_000||created<now-86400*1000*14))throw Error('release_timestamp_outside_window');
  const targets=[manifest.launchAsset,...manifest.assets];
  if((assets&&targets.length!==assets.length)||targets.length<1||targets.length>MAX_ASSETS)throw Error('asset_count_mismatch');
  for(const entry of targets){
    if(!entry||typeof entry.url!=='string'||typeof entry.hash!=='string'||
       typeof entry.contentType!=='string'||entry.contentType.length>120)throw Error('invalid_manifest_asset');
    if(!ASSET_RE.test(entry.hash))throw Error('invalid_asset_hash');
    const hash=Buffer.from(entry.hash,'base64url');
    if(hash.length!==32||hash.toString('base64url')!==entry.hash)throw Error('invalid_asset_hash');
    const short=entry.hash;
    if(entry.url!==origin+assetPath(app,short)||!ASSET_RE.test(short))throw Error('invalid_asset_url');
  }
  return created;
}
async function atomic(path,bytes,exclusive=false){
  const tmp=path+'.tmp-'+randomUUID();
  await writeFile(tmp,bytes,{mode:0o600,flag:'wx'});
  try{
    if(exclusive)await link(tmp,path);
    else await rename(tmp,path);
  }finally{if(exclusive)await unlink(tmp);}
}
async function readActive(base){
  const active=JSON.parse(await readFile(join(base,'active.json'),'utf8'));
  const created=Date.parse(active?.createdAt),latest=Date.parse(active?.latestPublishedAt??active?.createdAt);
  if(typeof active?.releaseId!=='string'||!ID_RE.test(active.releaseId)||
     !Number.isFinite(created)||!Number.isFinite(latest)||latest<created)throw Error('invalid_pointer');
  return active;
}
async function readBody(req) {
  const chunks=[];let size=0;
  for await(const chunk of req){
    size+=chunk.length;
    if(size>MAX_BODY)throw Error('oversized_body');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}
async function verifyAccess(req,app,secretsRoot){
  const value=String(req.headers.authorization??'');
  const match=/^Bearer ([A-Za-z0-9._~-]{32,512})$/.exec(value);
  if(!match)return false;
  try {return eq(sha(match[1]),sha((await readFile(join(secretsRoot,'apps',app,'publisher-token'),'utf8')).trim()));}
  catch{return false;}
}
async function verifySignature(data,sig,app,secretsRoot,retired) {
  if(typeof sig!=='string'||!/^[-A-Za-z0-9+/=]{128,8192}$/.test(sig)||
     Buffer.from(sig,'base64').toString('base64')!==sig)return false;
  try {
    const cert=await readFile(retired?join(secretsRoot,'retired',retired,'cert.pem'):join(secretsRoot,'apps',app,'cert.pem'));
    const key=new X509Certificate(cert).publicKey;
    return createVerify('RSA-SHA256').update(data).end().verify(key,Buffer.from(sig,'base64'));
  }catch{return false;}
}
// Only the operator may mark a *specific* retired release as no-update. Never
// translate a general validation, storage, or certificate failure into a 204.
async function checkedSnapshot({app,runtime,channel,storage,secretsRoot,origin},id,release,retired){
  const {payload,signature}=release;
  if(release.platform!=='ios'||release.runtimeVersion!==runtime||release.channel!==channel||
     typeof payload!=='string'||Buffer.byteLength(payload)>MAX_MANIFEST||
     !(await verifySignature(payload,signature,app,secretsRoot,retired)))throw Error('invalid_signature');
  const manifest=JSON.parse(payload);
  validateManifest(manifest,app,runtime,origin);
  if(manifest.id!==id)throw Error('invalid_release_id');
  for(const {hash} of [manifest.launchAsset,...manifest.assets]){
    const bytes=await readFile(join(storage,'assets',hash));
    if(!bytes.length||bytes.length>MAX_ASSET||sha(bytes).toString('base64url')!==hash)throw Error('invalid_asset');
  }
  return manifest;
}

async function retirementProof(scope,active,release,retired){
  if(typeof retired!=='string'||!RUNTIME_RE.test(retired))throw Error('invalid_retired_signer');
  const {secretsRoot,app,runtime,channel}=scope;
  const current=new X509Certificate(await readFile(join(secretsRoot,'apps',app,'cert.pem')));
  const old=new X509Certificate(await readFile(join(secretsRoot,'retired',retired,'cert.pem')));
  if(current.publicKey.equals(old.publicKey))throw Error('signer_still_active');
  const manifest=await checkedSnapshot(scope,active.releaseId,release,retired);
  if(manifest.createdAt!==active.createdAt)throw Error('pointer_mismatch');
  return {retired,digest:sha(json([app,runtime,channel,active,release,old.fingerprint256])).toString('hex')};
}
export async function retireRelease({app,runtime,channel,id,retired,dataRoot,secretsRoot,origin,apply}){
  if(!APP_RE.test(app)||!RUNTIME_RE.test(runtime)||!CHANNELS.has(channel)||!ID_RE.test(id))throw Error('invalid_scope');
  const storage=join(dataRoot,'apps',app),base=join(storage,'channels',runtime,channel);
  const active=await readActive(base);
  if(active.releaseId!==id)throw Error('not_active_release');
  const release=JSON.parse(await readFile(join(base,'releases',id+'.json'),'utf8'));
  const proof=await retirementProof({storage,app,runtime,channel,secretsRoot,origin},active,release,retired);
  if(apply)await atomic(join(base,'releases',id+'.retired.json'),json(proof),true);
}
export function createOTAHandler({dataRoot=join(homedir(),'.neo/data/personal-ota'),
 secretsRoot=join(homedir(),'.neo/secrets/personal-ota'),
 origin='https://my.neo.qili2.com'}={}) {
  if(new URL(origin).protocol!=='https:'||new URL(origin).pathname!=='/')throw Error('HTTPS origin required');
  // One launchd listener; publish and rollback take the same app lock before
  // consuming the body. A contending writer gets 409 and must retry explicitly.
  const perAppLocks=new Set();
  return async(req,res)=>{
    try{
      const url=new URL(req.url,'http://127.0.0.1');
      if(url.search||url.hash)return fail(res,400,'query_not_allowed');
      if(url.pathname==='/ota/v1/health'&&req.method==='GET')return response(res,200,json({status:'ok',owner:'neo-personal'}));
      const route=pathFor(url.pathname);
      if(!route)return fail(res,404,'not_found');
      const {app,resource}=route;
      const storage=join(dataRoot,'apps',app);
      if(resource.startsWith('assets/')){
        if(!['GET','HEAD'].includes(req.method))return fail(res,405,'method_not_allowed');
        const hash=resource.slice('assets/'.length);
        if(!ASSET_RE.test(hash))return fail(res,404,'asset_not_found');
        let bytes;
        try{bytes=await readFile(join(storage,'assets',hash));}catch{return fail(res,404,'asset_not_found');}
        if(bytes.length>MAX_ASSET||sha(bytes).toString('base64url')!==hash)return fail(res,503,'asset_integrity_failure');
        let type='application/octet-stream';
        try {
          const metadata=JSON.parse(await readFile(join(storage,'assets',hash+'.metadata.json'),'utf8'));
          if(typeof metadata.contentType==='string' && /^[a-z0-9.+-]+\/[a-z0-9.+-]+$/i.test(metadata.contentType))
            type=metadata.contentType;
        }catch{}
        return response(res,200,req.method==='HEAD'?null:bytes,type,{
          'cache-control':'public, max-age=31536000, immutable',
          'content-length':String(bytes.length),'etag':'"'+hash+'"'
        });
      }
      if(resource==='manifest'){
        if(req.method!=='GET')return fail(res,405,'method_not_allowed');
        const runtime=String(req.headers['expo-runtime-version']??''),channel=String(req.headers['expo-channel-name']??'');
        if(!RUNTIME_RE.test(runtime)||!CHANNELS.has(channel)||!requireExpoHeaders(req,channel,runtime))return fail(res,400,'invalid_expo_headers');
        const base=join(storage,'channels',runtime,channel);
        let active,release;
        try{
          active=await readActive(base);
          release=JSON.parse(await readFile(join(base,'releases',active.releaseId+'.json'),'utf8'));
        }catch(e){
          if(active===undefined&&e.code==='ENOENT')return fail(res,404,'update_unavailable');
          return fail(res,503,'invalid_release');
        }
        if(!release)return fail(res,503,'invalid_release');
        const payload=release.payload;
        if(release.platform!=='ios'||release.runtimeVersion!==runtime||release.channel!==channel||
           typeof payload!=='string'||Buffer.byteLength(payload)>MAX_MANIFEST)return fail(res,503,'invalid_release');
        if(!(await verifySignature(payload,release.signature,app,secretsRoot))){
          try{
            const marker=JSON.parse(await readFile(join(base,'releases',active.releaseId+'.retired.json'),'utf8'));
            const proof=await retirementProof({app,runtime,channel,storage,secretsRoot,origin},active,release,marker.retired);
            if(eq(proof.digest,marker.digest))return response(res,204,null,'application/expo+json',{
              'expo-protocol-version':'1','expo-sfv-version':'0'
            });
          }catch{}
          return fail(res,503,'invalid_release');
        }
        try{
          const signed=JSON.parse(payload);
          validateManifest(signed,app,runtime,origin);
          if(signed.id!==active.releaseId||signed.createdAt!==active.createdAt)return fail(res,503,'invalid_release');
        }catch{return fail(res,503,'invalid_release');}
        return response(res,200,Buffer.from(payload),'application/expo+json; charset=utf-8',{
          'expo-protocol-version':'1','expo-sfv-version':'0',
          'expo-manifest-filters':'','expo-server-defined-headers':'',
          'expo-signature':'sig="'+release.signature+'", keyid="main", alg="rsa-v1_5-sha256"'
        });
      }
      if(resource.startsWith('admin/')){
        if(req.method!=='POST')return fail(res,405,'method_not_allowed');
        if(!(await verifyAccess(req,app,secretsRoot)))return fail(res,401,'unauthorized');
        if(!String(req.headers['content-type']??'').startsWith('application/json'))return fail(res,415,'json_required');
        if(perAppLocks.has(app))return fail(res,409,'publisher_busy');
        perAppLocks.add(app);
        try{
          let envelope;
          try{envelope=JSON.parse(await readBody(req));}catch{return fail(res,400,'invalid_json');}
          const runtime=envelope.runtimeVersion,channel=envelope.channel;
          if(typeof runtime!=='string'||!RUNTIME_RE.test(runtime)||!CHANNELS.has(channel)||envelope.platform!=='ios')return fail(res,400,'invalid_scope');
          const base=join(storage,'channels',runtime,channel);
          let previous;
          try{previous=await readActive(base);}
          catch(e){if(e.code!=='ENOENT')return fail(res,503,'release_state_error');}
          const latest=previous?.latestPublishedAt??previous?.createdAt;
          if(resource==='admin/publish'){
            const payload=envelope.payload,sig=envelope.signature,assets=envelope.assets;
            if(typeof payload!=='string'||Buffer.byteLength(payload)>MAX_MANIFEST||
               !Array.isArray(assets)||assets.length<1||assets.length>MAX_ASSETS||
               !(await verifySignature(payload,sig,app,secretsRoot)))return fail(res,400,'invalid_signature');
            let manifest,created;
            try{
              manifest=JSON.parse(payload);
              created=validateManifest(manifest,app,runtime,origin,assets);
            }catch{return fail(res,400,'invalid_manifest');}
            const releaseFile=join(base,'releases',manifest.id+'.json');
            if(existsSync(releaseFile))return fail(res,409,'release_id_exists');
            const buffers=[];
            for(let i=0;i<assets.length;i++){
              const a=assets[i],declared=[manifest.launchAsset,...manifest.assets][i];
              if(typeof a?.data!=='string'||typeof a.hash!=='string'||a.hash!==declared.hash)return fail(res,400,'invalid_asset_declaration');
              const bytes=Buffer.from(a.data,'base64');
              if(!bytes.length||bytes.length>MAX_ASSET||bytes.toString('base64')!==a.data||
                 sha(bytes).toString('base64url')!==a.hash)return fail(res,400,'asset_hash_mismatch');
              buffers.push({hash:sha(bytes).toString('base64url'),bytes,contentType:declared.contentType});
            }
            // Protect the release pointer against accidental downgrades.
            if(latest&&created<=Date.parse(latest))return fail(res,409,'release_not_newer');
            await mkdir(join(storage,'assets'),{recursive:true,mode:0o700});
            await mkdir(join(base,'releases'),{recursive:true,mode:0o700});
            for(const item of buffers){
              const file=join(storage,'assets',item.hash);
              if(!existsSync(file))await atomic(file,item.bytes);
              else if(!(await readFile(file)).equals(item.bytes))return fail(res,503,'asset_integrity_failure');
              const typeFile=join(storage,'assets',item.hash+'.metadata.json');
              if(!existsSync(typeFile))await atomic(typeFile,json({contentType:item.contentType}));
            }
            try{
              await atomic(releaseFile,json({
                platform:'ios',channel,runtimeVersion:runtime,payload,signature:sig
              }),true);
            }catch(e){
              if(e.code==='EEXIST')return fail(res,409,'release_id_exists');
              throw e;
            }
            await atomic(join(base,'active.json'),json({releaseId:manifest.id,createdAt:manifest.createdAt}));
            return response(res,201,json({releaseId:manifest.id,channel,runtimeVersion:runtime,app}));
          }
          if(resource==='admin/rollback'){
            const id=envelope.releaseId;
            if(typeof id!=='string'||!ID_RE.test(id))return fail(res,400,'invalid_release_id');
            let release;
            try{release=JSON.parse(await readFile(join(base,'releases',id+'.json'),'utf8'));}
            catch(e){return e.code==='ENOENT'?fail(res,404,'release_not_found'):fail(res,503,'invalid_rollback_target');}
            let manifest;
            try{manifest=await checkedSnapshot({app,runtime,channel,storage,secretsRoot,origin},id,release);}
            catch{return fail(res,503,'invalid_rollback_target');}
            const latestPublishedAt=latest&&Date.parse(latest)>Date.parse(manifest.createdAt)?latest:manifest.createdAt;
            await atomic(join(base,'active.json'),json({releaseId:id,createdAt:manifest.createdAt,latestPublishedAt}));
            return response(res,200,json({releaseId:id,channel,runtimeVersion:runtime,app}));
          }
          return fail(res,404,'not_found');
        }finally{perAppLocks.delete(app);}
      }
      return fail(res,404,'not_found');
    }catch(e){
      if(e?.message==='oversized_body')return fail(res,413,'oversized_body');
      // No internal filenames, tokens or manifest data are returned to clients.
      return fail(res,503,'service_unavailable');
    }
  };
}
export function startPersonalOTA(options={}){
 const handler=createOTAHandler(options);
 const server=createServer((req,res)=>void handler(req,res));
 return server;
}
if(import.meta.url===new URL('file://'+process.argv[1]).href){
 const port=Number(process.env.NEO_PERSONAL_OTA_PORT??8778);
 const server=startPersonalOTA({
   dataRoot:process.env.NEO_PERSONAL_OTA_DATA_DIR,
   secretsRoot:process.env.NEO_PERSONAL_OTA_SECRETS_DIR,
   origin:process.env.NEO_PERSONAL_OTA_ORIGIN??'https://my.neo.qili2.com'
 });
 server.listen(port,'127.0.0.1',()=>console.log('Neo Personal OTA localhost listener ready on',port));
}
