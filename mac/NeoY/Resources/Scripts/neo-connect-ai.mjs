// Local-only setup coordinator. WebHelm owns all browser state.
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {deferredSetupSecurityInput} from './neo-setup-security-input.mjs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {randomBytes,createHash} from 'node:crypto';
const exec=promisify(execFile);
const here=path.dirname(fileURLToPath(import.meta.url));
const homes={
  chatgpt:'https://chatgpt.com/',grok:'https://grok.com/',
  claude:'https://claude.ai/new',gemini:'https://gemini.google.com/app'
};
const setupURL='https://neo.qili2.com/setup/';
export function requestedPlatform(raw){
  if(raw===undefined||raw===null||raw==='')return null;
  if(typeof raw!=='string'||!(/^[a-z][a-z0-9_-]{0,62}$/).test(raw))
    throw Error('Unsupported Connect Neo platform identifier.');
  return raw;
}
export function setupStartURL(platform){
  const id=requestedPlatform(platform);
  return setupURL+(id?'?platform='+encodeURIComponent(id):'');
}
export function providerStartURL(platform){
  const id=requestedPlatform(platform);
  return id&&Object.hasOwn(homes,id)?homes[id]:null;
}
export function validateSetupCatalog(value){
  if(!value||value.version!==1||!Array.isArray(value.platforms)||
    value.platforms.length>30)throw Error('Invalid Neo.app Official Action catalog.');
  const ids=new Set();
  return value.platforms.map(item=>{
    if(!item||typeof item.id!=='string'||requestedPlatform(item.id)!==item.id||
       typeof item.title!=='string'||!item.title.trim()||item.title.length>64||
       typeof item.connected!=='boolean'||ids.has(item.id))
      throw Error('Invalid or duplicate Neo.app platform status.');
    ids.add(item.id);
    const stages=['not_verified','authorization_required','permissions_required',
      'verification_required','connected'];
    const state=item.state??(item.connected?'connected':'not_verified');
    if(!stages.includes(state)||item.connected!== (state==='connected'))
      throw Error('Inconsistent Neo.app platform connection status.');
    return {id:item.id,title:item.title.trim(),connected:item.connected,state};
  });
}
export function setupCatalogPayload(platforms,{selected=null,phase='select',message=''}={}){
  if(!['select','connecting','ready','attention'].includes(phase))
    throw Error('Invalid setup display phase.');
  if(selected!==null&&(!requestedPlatform(selected)||
    !platforms.some(item=>item.id===selected)))
    throw Error('Requested platform is not in the installed Neo.app catalog.');
  return {protocol:'neo.setup.catalog.v1',platforms,
    ...(selected?{selected}:{}),phase,
    ...(phase==='attention'&&typeof message==='string'
      ?{message:message.slice(0,350)}:{})};
}
export function catalogAfterSetup(platforms,platform,result){
  return platforms.map(item=>{
    if(item.id!==platform)return item;
    const revoked=['authorization_required','permissions_required'].includes(result.setup_stage);
    const connected=!revoked&&(item.connected||result.mcp_ready===true);
    const proposed=connected?"connected":result.setup_stage??item.state;
    const stages=['not_verified','authorization_required','permissions_required',
      'verification_required','connected'];
    if(!stages.includes(proposed)||connected!==(proposed==='connected'))
      throw Error('Official setup result cannot be displayed as a verified connector.');
    return {...item,connected,state:proposed};
  });
}

export function setupCatalogBridgeCode(payload){
  // Only display data flows to the website: never endpoint, OAuth or token.
  const expression='(()=>{'+
    'if(location.origin!=="https://neo.qili2.com"||'+
    '!["/setup","/setup/"].includes(location.pathname)||'+
    'document.documentElement.dataset.neoSetupReady!=="1")'+
    'return {ok:false,reason:"setup-page-not-ready"};'+
    'const payload='+JSON.stringify(payload)+';'+
    'window.dispatchEvent(new CustomEvent("neo:setup-catalog",{detail:payload}));'+
    'return {ok:true,count:payload.platforms.length};'+
    '})()';
  return 'console.log(await js('+JSON.stringify(expression)+'));';
}
export function selectedPlatform(url){
 const u=new URL(url);
 if(u.origin!=='https://neo.qili2.com'||!['/setup','/setup/'].includes(u.pathname))return null;
 const selected=u.searchParams.getAll('platform');
 return selected.length===1 && /^[a-z][a-z0-9_-]{0,62}$/.test(selected[0]) ? selected[0] : null;
}
export function autoRebindMode(argumentsList){
  const automatic=argumentsList[7]==='--auto-rebind';
  if(automatic&&!requestedPlatform(argumentsList[4]))
    throw Error('Automatic recovery requires a selected Official provider.');
  return automatic;
}
export function setupHealagentTemplate(executable,adapter){
 const quote=value=>'"'+value.replace(/["\\]/g,'\\$&')+'"';
 return {
  template:quote(executable)+' '+quote(adapter)+' --system-prompt "{system_prompt}" --user-prompt "{user_prompt}"',
  instructions:'Recover only the private Neo connector setup. Use its configured name, endpoint, OAuth and All tools contract. The trusted Runtime secure_fill may consume the one-time security_input_file; do not read, copy or invent secret values. Preserve unrelated connectors and user custom instructions. Continue actual setup and let the Official Action verify MCP and bootstrap readiness.'
 };
}

function endpoint(raw){
 const u=new URL(raw);
 if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.pathname!=='/mcp'||u.port)throw Error('Expected public HTTPS Neo MCP URL.');
 return u.href;
}
// A provider Action is the sole authority for connection verification.
export function validateSetupReceipt(value,connectorName){
 const states=['ready','waiting_user','probe_required','failed','unsupported'];
 const bootstrap=['configured','preserved','unsupported','waiting_user','failed','pending'];
 const stages=['not_verified','authorization_required','permissions_required','verification_required','connected'];
 if(!value||!states.includes(value.status)||value.connector_name!==connectorName||
    ![true,false,null].includes(value.mcp_ready)||!bootstrap.includes(value.bootstrap)||
    (value.setup_stage!==undefined&&!stages.includes(value.setup_stage))||
    (value.setup_stage==='connected'&&value.mcp_ready!==true)||
    (value.setup_stage!==undefined&&value.setup_stage!=='connected'&&value.mcp_ready===true))
  throw Error('Official setup-neo returned an incompatible receipt. Update the WebHelm Action pack.');
 if(value.status==='ready'&&(value.mcp_ready!==true||!['configured','preserved','unsupported'].includes(value.bootstrap)))
  throw Error('Official setup-neo returned an inconsistent readiness receipt.');
 if(value.status!=='ready'&&(typeof value.message!=='string'||!value.message.trim()))
  throw Error('Official setup-neo returned no actionable result.');
 return value;
}
export function supportsPilot(setup,status,platform){
 const official=(action,name)=>action?.platform===platform&&action?.name===name&&action?.source==='Official';
 const required=setup?.output?.required;
 const setupFields=setup?.fields??{};
 const statusFields=status?.fields??{};
 return official(setup,'setup-neo')&&official(status,'status-neo')&&
  ['endpoint','connector_name'].every(k=>Object.hasOwn(setupFields,k))&&
  Array.isArray(required)&&['status','connector_name','mcp_ready','bootstrap'].every(k=>required.includes(k))&&
  Object.keys(statusFields).length===1&&Object.hasOwn(statusFields,'connector_name');
}
export function connectorNameFromConfig(raw){
 if(typeof raw!=='string'||!(/^[a-z][a-z0-9_-]{0,62}$/).test(raw))throw Error('Expected an AI connector name from deployment.json.');
 return raw;
}
const pause=ms=>new Promise(r=>setTimeout(r,ms));
const webhelm=process.env.NEO_SETUP_WEBHELM_BIN||path.join(os.homedir(),'.local/bin/webhelm');
let setupSignal;
async function cli(args,timeout=45000,{cleanup=false}={}){
 const {stdout}=await exec(webhelm,args,{timeout,maxBuffer:1024*1024,...(!cleanup&&setupSignal?{signal:setupSignal}:{})});
 const result=JSON.parse(stdout);
 if(result.ok===false||result.result?.ok===false)throw Error('WebHelm command failed: '+args.slice(0,2).join(' '));
 return result;
}
async function browser(sid,code){
 const result=await cli(['session','exec',sid,'--code-file',await scriptFile(code)]);
 return JSON.parse(result.stdout.trim().split('\n').at(-1));
}
let dir;
async function scriptFile(code){const p=path.join(dir,'browser.mjs');await fs.writeFile(p,code,{mode:0o600});return p}
async function showSetupCatalog(sid,platforms,options={}){
  const payload=setupCatalogPayload(platforms,options);
  const probe='document.documentElement.dataset.neoSetupReady === "1"';
  for(let i=0;i<15;i++){
    const ready=await browser(sid,'console.log(await js('+JSON.stringify(probe)+'));');
    if(ready===true){
      const result=await browser(sid,setupCatalogBridgeCode(payload));
      if(result?.ok===true&&result.count===platforms.length)return;
    }
    await browser(sid,'await wait(0.3); console.log(true);');
  }
  throw Error('Neo Setup page did not become ready for local catalog handoff.');
}
// The native menu is dynamically populated from WebHelm. Recheck the exact
// installed Official action before touching an AI account, even when the
// caller supplied the platform through the menu or the website selector.
async function requireOfficialSetupAction(platform){
 const setup=await cli(['platform','profile',platform,'setup-neo']);
 const status=await cli(['platform','profile',platform,'status-neo']);
 if(!supportsPilot(setup,status,platform))
  throw Error('The installed Official Actions do not yet support the Neo Pilot contract. Update the WebHelm Action pack.');
 return setup;
}
async function main(){
 setupSignal?.throwIfAborted();
 const publicEndpoint=endpoint(process.argv[2]);
 dir=await fs.mkdtemp(path.join(os.tmpdir(),'neo-connect-ai-'));await fs.chmod(dir,0o700);
 let sid;
 try{
  const requested=requestedPlatform(process.argv[4]);
  const automatic=autoRebindMode(process.argv);
  const catalogPath=process.argv[5];
  if(typeof catalogPath!=='string'||!path.isAbsolute(catalogPath))
    throw Error('Missing Neo.app-owned local platform catalog.');
  const platforms=validateSetupCatalog(JSON.parse(await fs.readFile(catalogPath,'utf8')));
  if(requested&&!platforms.some(item=>item.id===requested))
    throw Error('This platform has no installed Official Neo setup Action.');
  let setup=requested?await requireOfficialSetupAction(requested):null;
  const initial=process.argv[6];
  if(automatic&&initial)throw Error('Automatic recovery cannot reuse a visible setup preview.');
  if(initial){
    if(!/^[a-f0-9]{16}$/.test(initial))throw Error('Invalid native setup preview session.');
    sid=initial;
    const info=await browser(sid,'console.log(await page_info());');
    if(info.url!==setupStartURL(requested))throw Error('Setup preview navigated away; no provider changes made.');
  }else{
    const initialURL=automatic?providerStartURL(requested):setupStartURL(requested);
    if(!initialURL)throw Error('Automatic recovery requires an installed supported provider.');
    const started=await cli(['session','start','--url',initialURL],90000,{cleanup:true});
    sid=started.session_id;if(!sid)throw Error('No WebHelm session.');
    setupSignal?.throwIfAborted();
    if(!automatic)await browser(sid,'await activate_tab(); console.log(await page_info());');
  }
  setupSignal?.throwIfAborted();
  if(!automatic)await showSetupCatalog(sid,platforms,{selected:requested,
    phase:requested?'connecting':'select'});
  let platform=requested;
  if(!platform){
    const until=Date.now()+5*60_000;
    while(Date.now()<until&&!platform){
      const info=await browser(sid,'console.log(await page_info());');
      const candidate=selectedPlatform(info.url);
      if(candidate){
        if(!platforms.some(item=>item.id===candidate))
          throw Error('Selected AI is not in installed Official Actions.');
        platform=candidate;
      }
      if(!platform){await cli(['session','heartbeat',sid]);await pause(1000);}
    }
    if(!platform)throw Error('No AI platform selected. Open Neo.app Setup to try again.');
    setup=await requireOfficialSetupAction(platform);
    await showSetupCatalog(sid,platforms,{selected:platform,phase:'connecting'});
  }
  const providerURL=providerStartURL(platform);
  if(providerURL&&!automatic){
    await browser(sid,'await goto_url('+JSON.stringify(providerURL)+'); console.log(await page_info());');
  }
  const connectorName=connectorNameFromConfig(process.argv[3]);
  const config=path.join(dir,'config.json');
  let result;
  // Only mint a provider-bound voucher when the installed Action declares
  // this input. The Action receives a pathname, never credential contents.
  let inputFile=null,securityInput=null;
  if(Object.hasOwn(setup.fields,'security_input_file')){
   securityInput=await deferredSetupSecurityInput({provider:platform,endpoint:publicEndpoint,sessionId:sid,
     supportDirectory:process.env.NEO_SETUP_SUPPORT_DIRECTORY||null});
   inputFile=securityInput.path;
  }
  try {
   await fs.writeFile(config,JSON.stringify({endpoint:publicEndpoint,connector_name:connectorName,
     ...(inputFile?{security_input_file:inputFile}:{})}),{mode:0o600});
   const response=await cli(['platform','run',platform,'setup-neo','--session-id',sid,'--config',config,'--timeout-ms','900000','--healagent',JSON.stringify(setupHealagentTemplate(process.execPath,path.join(here,'neo-setup-heal.mjs')))],1050000);
   result=response.result?.value??response.value;
   if(!result&&response.result?.stdout)result=JSON.parse(response.result.stdout.trim().split('\n').at(-1));
   result=validateSetupReceipt(result,connectorName);
  } finally {
   if(securityInput)await securityInput.close();
  }
  // Legacy receipts are actionable terminal results, never a session handoff.
  if(result.status==='waiting_user')result={...result,status:'probe_required'};
  // Never synthesize success, run a second verification conversation or
  // retry an ambiguous write. The Action owns status-neo and bootstrap.
  // Return to the website that Neo.app opened, without writing any local
  // verification record. Only the native receiver can persist MCP proof.
  if(!automatic){
    const finished=catalogAfterSetup(platforms,platform,result);
    try{
      await browser(sid,'await goto_url('+JSON.stringify(setupURL)+'); console.log(await page_info());');
      await showSetupCatalog(sid,finished,{selected:platform,
        phase:result.status==='ready'?'ready':'attention',
        message:result.mcp_ready===true
          ?'MCP is connected. '+(result.message||'Review the remaining setup steps.')
          :result.message});
    }catch(error){
      // Never turn a real successful Action into failure over optional UI.
      console.error('Neo Setup status page unavailable: '+String(error?.message||error));
    }
  }
  return {status:result.status,platform,connector_name:connectorName,
    mcp_ready:result.mcp_ready,bootstrap:result.bootstrap,
    ...(result.setup_stage?{setup_stage:result.setup_stage}:{}),
    message:result.message};
 }finally{
  if(sid)try{await cli(['session','stop',sid],65000,{cleanup:true})}catch{}
  await fs.rm(dir,{recursive:true,force:true});
 }
}


// An independent coordinator owns one local run at a time. The record contains
// only identity hashes, process identity and a terminal typed receipt, never
// operator secrets, OAuth files or provider account information.
const stateRoot=()=>process.env.NEO_SETUP_STATE_DIR||
  path.join(os.homedir(),'.neo','data','app','ai-setup-coordinator');
const token=()=>randomBytes(16).toString('hex');
const validRun=id=>typeof id==='string'&&/^[a-f0-9]{32}$/.test(id);
const identity=(endpoint,name)=>createHash('sha256').update(endpoint+'\n'+name).digest('hex');
async function privateRoot(root){
  await fs.mkdir(root,{recursive:true,mode:0o700});
  const st=await fs.lstat(root);
  if(!st.isDirectory()||st.isSymbolicLink()||(st.mode&0o077)!==0||
    (typeof process.getuid==='function'&&st.uid!==process.getuid()))throw Error('Unsafe Neo setup state directory.');
}
async function readRecord(file){
  try{
    const st=await fs.lstat(file);
    if(!st.isFile()||st.isSymbolicLink()||(st.mode&0o077)!==0||st.size>65536||
      (typeof process.getuid==='function'&&st.uid!==process.getuid()))throw Error('Unsafe Neo setup state file.');
    return JSON.parse(await fs.readFile(file,'utf8'));
  }catch(error){if(error.code==='ENOENT')return null;throw error}
}
async function publishRecord(file,value){
  const temp=file+'.tmp-'+token();
  try{
    await fs.writeFile(temp,JSON.stringify(value),{mode:0o600,flag:'wx'});
    // Atomic, exclusive publication; never overwrite another active run.
    await fs.link(temp,file);
  }finally{await fs.rm(temp,{force:true})}
}
const alive=pid=>{
  if(!Number.isSafeInteger(pid)||pid<2)return false;
  try{process.kill(pid,0);return true}catch(error){return error.code==='EPERM'}
};
const activeFile=root=>path.join(root,'active.json');
const receiptFile=(root,id)=>path.join(root,'receipt-'+id+'.json');
const cancelFile=(root,id)=>path.join(root,'cancel-'+id);
async function activeRecord(root){
  const run=await readRecord(activeFile(root));
  if(run&&(!validRun(run.run_id)||!Number.isSafeInteger(run.pid)||typeof run.identity!=='string'))
    throw Error('Invalid Neo setup run record.');
  return run;
}
export async function acknowledgeSetup(runId,{root=stateRoot()}={}){
  if(!validRun(runId))throw Error('Invalid Neo setup run identity.');
  await privateRoot(root);
  // Per-run exclusive claim prevents concurrent acknowledgements from
  // removing a newly acquired active record.
  const claim=path.join(root,'ack-'+runId);
  try{await fs.writeFile(claim,'',{mode:0o600,flag:'wx'})}
  catch(error){if(error.code==='EEXIST')return false;throw error}
  try{
    const active=await activeRecord(root);
    if(active?.run_id!==runId)return false;
    await fs.rm(activeFile(root));
    for(const p of [receiptFile(root,runId),cancelFile(root,runId)])await fs.rm(p,{force:true});
    return true;
  }finally{await fs.rm(claim,{force:true})}
}
export async function managedSetup({endpoint,name,requested=null,run,root=stateRoot(),signal}){
  await privateRoot(root);
  const fingerprint=identity(endpoint,name),controller=new AbortController();
  let active,owner=false;
  const proposed={run_id:token(),pid:process.pid,identity:fingerprint,requested};
  try{await publishRecord(activeFile(root),proposed);active=proposed;owner=true}
  catch(error){
    if(error.code!=='EEXIST')throw error;
    active=await activeRecord(root);
    if(!active)throw Error('Setup state changed; reopen Connect Neo.');
    if(active.identity!==fingerprint||
      (requested&&active.requested&&requested!==active.requested)){
      // Never reuse evidence across endpoint changes. A completed/dead
      // old coordinator is safe to retire; a live one retains ownership.
      if(await readRecord(receiptFile(root,active.run_id))||!alive(active.pid)){
        await acknowledgeSetup(active.run_id,{root});
        throw Error('Previous setup used a different connection. Reopen Connect Neo for the new address.');
      }
      throw Error('Another Neo setup belongs to a different connection. Cancel or finish it before starting again.');
    }
  }
  const id=active.run_id;
  const cancel=async()=>{
    controller.abort();
    // Only the already identity-matched run may receive this cancellation.
    await fs.writeFile(cancelFile(root,id),'',{mode:0o600,flag:'wx'}).catch(()=>{});
  };
  let cancelPromise;
  const onCancel=()=>{cancelPromise??=cancel()};
  signal?.addEventListener('abort',onCancel,{once:true});
  if(signal?.aborted)await cancel();
  try{
    if(owner){
      const watcher=setInterval(async()=>{
        try{await fs.lstat(cancelFile(root,id));controller.abort()}catch{}
      },500);
      try{
        const value=await run(controller.signal);
        const receipt={...value,run_id:id};
        await publishRecord(receiptFile(root,id),{receipt});
        return receipt;
      }catch(error){
        // No ambiguous receipt is synthesized. A later run may recheck the
        // provider through its idempotent official setup Action.
        await cancelPromise;
        await acknowledgeSetup(id,{root});
        throw error;
      }finally{clearInterval(watcher)}
    }
    // A restarted Neo.app can reattach by invoking the same coordinator.
    // The original child keeps its WebHelm Session; no second Action runs.
    const until=Date.now()+45*60_000;
    while(Date.now()<until){
      controller.signal.throwIfAborted();
      const terminal=await readRecord(receiptFile(root,id));
      if(terminal?.receipt){
        if(requested&&terminal.receipt.platform!==requested)
          throw Error('The recovered setup selected another AI platform.');
        return terminal.receipt;
      }
      if(!alive(active.pid)){
        await acknowledgeSetup(id,{root});
        throw Error('Previous setup was interrupted. No connection was assumed; reopen Connect Neo to recheck.');
      }
      await pause(500);
    }
    throw Error('Existing Neo setup is still active; reopen Connect Neo to recover its result.');
  }finally{
    signal?.removeEventListener('abort',onCancel);
    await cancelPromise;
  }
}
async function launch(){
  if(process.argv[2]==='--ack'){
    await acknowledgeSetup(process.argv[3]);return;
  }
  const controller=new AbortController();
  process.once('SIGTERM',()=>controller.abort());
  process.once('SIGINT',()=>controller.abort());
  // A terminated native parent may close its stdout. Persist the receipt
  // before reporting it so a later native process can recover it.
  process.stdout.on('error',error=>{if(error.code!=='EPIPE')process.exitCode=1});
  const receipt=await managedSetup({endpoint:endpoint(process.argv[2]),
    name:connectorNameFromConfig(process.argv[3]),requested:requestedPlatform(process.argv[4]),
    signal:controller.signal,run:async signal=>{setupSignal=signal;return main()}});
  console.log(JSON.stringify(receipt));
}
if(process.argv[1]===fileURLToPath(import.meta.url))
  launch().catch(e=>{console.error(String(e.message));process.exitCode=1});
