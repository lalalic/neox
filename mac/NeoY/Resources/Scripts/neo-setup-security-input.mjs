// Native Neo.app setup coordinator: short-lived local input creation.
// The operator secret stays in this trusted process and the loopback POST.
// It is never serialized into Action configuration, logs or model messages.
import fs from 'node:fs/promises';
import fsSync from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {randomBytes} from 'node:crypto';

export const CALLBACKS=Object.freeze({
  chatgpt:'https://chatgpt.com/connector_platform_oauth_redirect',
  claude:'https://claude.ai/api/mcp/auth_callback',
  grok:'https://grok.com/connectors-oauth-exchange-code/'
});
// Keep the dynamic Gemini family in sync with NeoYOAuth.isGeminiRelay and
// WebHelm secure-fill. Never accept arbitrary Google redirect URLs.
export const isGeminiCallback=value=>typeof value==='string'&&
  /^https:\/\/oauth-redirect(?:-sandbox|-test)?\.googleusercontent\.com\/[ra]\/user_bound_custom-mcp-(?:[0-9a-f]{24}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/.test(value);
const fail=()=>Error('Neo setup security input unavailable or invalid');
const privateStat=st=>st.isFile()&&!st.isSymbolicLink()&&(st.mode&0o077)===0
  &&(typeof process.getuid!=='function'||st.uid===process.getuid());

export async function prepareSetupSecurityInput({
  provider,endpoint,sessionId,
  home=os.homedir(),http=fetch,now=Date.now(),destination=null,supportDirectory=null,
  redirectURI=null
}){
  if(!(Object.hasOwn(CALLBACKS,provider)||provider==='gemini'&&isGeminiCallback(redirectURI))
     ||(provider!=='gemini'&&redirectURI!==null)||!/^https:\/\/[a-z0-9.-]+\/mcp$/.test(endpoint)
     ||typeof sessionId!=='string'||!/^[-a-f0-9]{8,64}$/.test(sessionId))throw fail();
  const app=supportDirectory??path.join(home,'.neo','data','app');
  if(!path.isAbsolute(app))throw fail();
  const coreFile=path.join(app,'core-token');
  const s=await fs.lstat(coreFile);
  if(!privateStat(s)||s.size<16||s.size>8192)throw fail();
  const fd=await fs.open(coreFile,fsSync.constants.O_RDONLY|fsSync.constants.O_NOFOLLOW);
  let core;
  try{
    const real=await fd.stat();
    if(!privateStat(real)||real.ino!==s.ino||real.dev!==s.dev)throw fail();
    core=(await fd.readFile('utf8')).trim();
  }finally{await fd.close()}
  if(core.length<16)throw fail();
  const deployment=JSON.parse(await fs.readFile(path.join(app,'deployment.json'),'utf8'));
  let expected;
  if(deployment.tunnelMode==='named'){
    expected='https://'+deployment.publicHostname+'/mcp';
  }else if(deployment.tunnelMode==='quick'){
    const publicFile=path.join(app,'public-url'),st=await fs.lstat(publicFile);
    if(!st.isFile()||st.isSymbolicLink()||st.size>512
      ||(typeof process.getuid==='function'&&st.uid!==process.getuid()))throw fail();
    const publicOrigin=(await fs.readFile(publicFile,'utf8')).trim();
    if(!/^https:\/\/[a-z0-9-]+\.trycloudflare\.com$/.test(publicOrigin))throw fail();
    expected=publicOrigin+'/mcp';
  }
  if(!Number.isInteger(deployment.mcpPort)||deployment.mcpPort<1||deployment.mcpPort>65535
     ||expected!==endpoint)throw fail();
  const uri='http://127.0.0.1:'+deployment.mcpPort+'/setup/security-input/v1/issue';
  const response=await http(uri,{
    method:'POST',
    headers:{authorization:'Bearer '+core,'content-type':'application/json'},
    body:JSON.stringify({provider,...(provider==='gemini'?{redirect_uri:redirectURI}:{})}),
    signal:AbortSignal.timeout(5000)
  });
  core=null;
  if(response.status!==200)throw fail();
  const data=await response.json();
  if(!data||data.provider!==provider||typeof data.secret!=='string'
     ||data.secret.length<16||data.secret.length>4096
     ||typeof data.expires_at!=='string')throw fail();
  const expires=Date.parse(data.expires_at);
  if(!Number.isFinite(expires)||expires<=now||expires>now+5*60_000)throw fail();
  const dir=path.join(home,'.local','webhelm','security-inputs');
  await fs.mkdir(dir,{recursive:true,mode:0o700});
  const ds=await fs.lstat(dir);
  if(!ds.isDirectory()||ds.isSymbolicLink()||(ds.mode&0o077)!==0
    ||(typeof process.getuid==='function'&&ds.uid!==process.getuid()))throw fail();
  const dest=destination??path.join(dir,'neo-'+randomBytes(16).toString('hex')+'.json');
  if(path.dirname(dest)!==dir||!/^neo-(?:deferred-)?[a-f0-9]{32}\.json$/.test(path.basename(dest)))throw fail();
  const temp=dest+'.tmp-'+randomBytes(8).toString('hex');
  const document={
    version:1,purpose:'oauth_authorization',origin:new URL(endpoint).origin,
    path:'/authorize',redirect_uri:provider==='gemini'?redirectURI:CALLBACKS[provider],
    fields:{token:data.secret},expires_at:data.expires_at,
    session_id:sessionId,delete_after_use:true
  };
  const f=await fs.open(temp,'wx',0o600);
  try{
    await f.writeFile(JSON.stringify(document));await f.sync();
    await f.close();
    // Atomic publication without replacing any existing file.
    await fs.link(temp,dest);
  }finally{
    await f.close().catch(()=>{});
    await fs.unlink(temp).catch(()=>{});
  }
  return dest;
}

// Coordinator owns secret issuance. The Action can request a voucher only
// through this unpredictable, per-run path, after inspecting the exact OAuth
// origin/callback. No voucher exists during the interactive login wait.
export async function deferredSetupSecurityInput(options){
  const home=options.home??os.homedir(),dir=path.join(home,'.local','webhelm','security-inputs');
  await fs.mkdir(dir,{recursive:true,mode:0o700});
  const ds=await fs.lstat(dir);
  if(!ds.isDirectory()||ds.isSymbolicLink()||(ds.mode&0o077)!==0
     ||(typeof process.getuid==='function'&&ds.uid!==process.getuid()))throw fail();
  const dest=path.join(dir,'neo-deferred-'+randomBytes(16).toString('hex')+'.json');
  const request=dest+'.request',failed=dest+'.failed';
  let issued=false,busy=null,closed=false;
  const timer=setInterval(()=>{
    if(closed||issued||busy)return;
    busy=(async()=>{
      let marker;
      try{marker=await fs.lstat(request)}catch(error){if(error.code==='ENOENT')return;throw error}
      issued=true;
      if(!privateStat(marker)||marker.size>512)throw fail();
      let redirectURI=null;
      if(options.provider==='gemini'){
        if(marker.size===0)throw fail();
        const input=JSON.parse(await fs.readFile(request,'utf8'));
        redirectURI=input?.redirect_uri;
        if(Object.keys(input||{}).length!==1||!isGeminiCallback(redirectURI))throw fail();
      }else if(marker.size!==0)throw fail();
      await prepareSetupSecurityInput({...options,redirectURI,now:Date.now(),destination:dest});
    })().catch(async()=>{
      issued=true;
      await fs.writeFile(failed,'',{flag:'wx',mode:0o600}).catch(()=>{});
    }).finally(()=>{busy=null});
  },250);
  return {path:dest,async close(){
    closed=true;clearInterval(timer);await busy;
    for(const p of [dest,request,failed])await fs.rm(p,{force:true});
  }};
}
