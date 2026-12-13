/**
 * Neo Personal OTA. Shared by any registered Expo-compatible app, not Qili.
 * Public GET manifests/assets are read-only. Publisher tokens and signing
 * certificates are per-app private state on the user's Neo Master.
 * Only the personal cloudflared tunnel exposes /ota/* via localhost.
 */
import {createServer} from 'node:http';
import {createHash,createVerify,timingSafeEqual,X509Certificate,randomUUID} from 'node:crypto';
import {readFile,writeFile,mkdir,rename,stat} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {join} from 'node:path';
import {homedir} from 'node:os';

const APP_RE=/^[a-z][a-z0-9-]{1,62}$/;
const RUNTIME_RE=/^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$/;
const CHANNELS=new Set(['staging','preview','production']);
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
function manifestPath(app){return rootPrefix+app+'/manifest';}
function validateManifest(manifest,app,runtime,origin,assets) {
  if(!manifest||typeof manifest!=='object'||Array.isArray(manifest)||
     manifest.runtimeVersion!==runtime||
     typeof manifest.id!=='string'||!/^[0-9a-f-]{36}$/i.test(manifest.id)||
     !Number.isFinite(Date.parse(manifest.createdAt)))throw Error('invalid_manifest');
  const created=Date.parse(manifest.createdAt),now=Date.now();
  if(created>now+300_000||created<now-86400*1000*14)throw Error('release_timestamp_outside_window');
  const targets=[manifest.launchAsset,...(Array.isArray(manifest.assets)?manifest.assets:[])];
  if(targets.length!==assets.length||targets.length<1||targets.length>MAX_ASSETS)throw Error('asset_count_mismatch');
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
async function atomic(path,bytes){
  const tmp=path+'.tmp-'+randomUUID();
  await writeFile(tmp,bytes,{mode:0o600,flag:'wx'});
  await rename(tmp,path);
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
async function verifySignature(data,sig,app,secretsRoot) {
  if(typeof sig!=='string'||!/^[-A-Za-z0-9+/=]{128,8192}$/.test(sig))return false;
  try {
    const cert=await readFile(join(secretsRoot,'apps',app,'cert.pem'));
    const key=new X509Certificate(cert).publicKey;
    return createVerify('RSA-SHA256').update(data).end().verify(key,Buffer.from(sig,'base64'));
  }catch{return false;}
}
export function createOTAHandler({dataRoot=join(homedir(),'.neo/data/personal-ota'),
 secretsRoot=join(homedir(),'.neo/secrets/personal-ota'),
 origin='https://my.neo.qili2.com'}={}) {
  if(new URL(origin).protocol!=='https:'||new URL(origin).pathname!=='/')throw Error('HTTPS origin required');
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
        let active,release;
        try{
          const base=join(storage,'channels',runtime,channel);
          active=JSON.parse(await readFile(join(base,'active.json'),'utf8'));
          release=JSON.parse(await readFile(join(base,'releases',active.releaseId+'.json'),'utf8'));
        }catch{return fail(res,404,'update_unavailable');}
        const payload=release.payload;
        if(release.platform!=='ios'||release.runtimeVersion!==runtime||release.channel!==channel||
           typeof payload!=='string'||Buffer.byteLength(payload)>MAX_MANIFEST||
           !(await verifySignature(payload,release.signature,app,secretsRoot)))return fail(res,503,'invalid_release');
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
          if(!RUNTIME_RE.test(runtime)||!CHANNELS.has(channel)||envelope.platform!=='ios')return fail(res,400,'invalid_scope');
          const base=join(storage,'channels',runtime,channel);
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
            let previous=null;
            try{
              previous=JSON.parse(await readFile(join(base,'active.json'),'utf8'));
              if(created<=Date.parse(previous.createdAt))return fail(res,409,'release_not_newer');
            }catch(e){if(e?.code!=='ENOENT'&&previous===null)return fail(res,503,'release_state_error');}
            await mkdir(join(storage,'assets'),{recursive:true,mode:0o700});
            await mkdir(join(base,'releases'),{recursive:true,mode:0o700});
            for(const item of buffers){
              const file=join(storage,'assets',item.hash);
              if(!existsSync(file))await atomic(file,item.bytes);
              const typeFile=join(storage,'assets',item.hash+'.metadata.json');
              if(!existsSync(typeFile))await atomic(typeFile,json({contentType:item.contentType}));
            }
            await atomic(join(base,'releases',manifest.id+'.json'),json({
              platform:'ios',channel,runtimeVersion:runtime,payload,signature:sig
            }));
            await atomic(join(base,'active.json'),json({releaseId:manifest.id,createdAt:manifest.createdAt}));
            return response(res,201,json({releaseId:manifest.id,channel,runtimeVersion:runtime,app}));
          }
          if(resource==='admin/rollback'){
            const id=envelope.releaseId;
            if(typeof id!=='string'||!/^[0-9a-f-]{36}$/i.test(id))return fail(res,400,'invalid_release_id');
            let release;
            try{release=JSON.parse(await readFile(join(base,'releases',id+'.json'),'utf8'));}catch{return fail(res,404,'release_not_found');}
            if(release.runtimeVersion!==runtime||release.channel!==channel||!(await verifySignature(release.payload,release.signature,app,secretsRoot)))return fail(res,503,'invalid_rollback_target');
            const manifest=JSON.parse(release.payload);
            await atomic(join(base,'active.json'),json({releaseId:id,createdAt:manifest.createdAt}));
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
