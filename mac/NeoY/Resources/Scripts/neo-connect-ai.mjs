// Local-only setup coordinator. WebHelm owns all browser state.
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {prepareSetupSecurityInput} from './neo-setup-security-input.mjs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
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
    return {id:item.id,title:item.title.trim(),connected:item.connected};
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
 const bootstrap=['configured','unsupported','waiting_user','failed','pending'];
 if(!value||!states.includes(value.status)||value.connector_name!==connectorName||
    ![true,false,null].includes(value.mcp_ready)||!bootstrap.includes(value.bootstrap))
  throw Error('Official setup-neo returned an incompatible receipt. Update the WebHelm Action pack.');
 if(value.status==='ready'&&(value.mcp_ready!==true||!['configured','unsupported'].includes(value.bootstrap)))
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
async function cli(args,timeout=45000){
 const {stdout}=await exec(webhelm,args,{timeout,maxBuffer:1024*1024});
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
async function userWait(sid,message){
 const r=await cli(['session','ask-user',sid,'--message',message]);
 if(r.status!=='waiting_user')throw Error('User handoff was not accepted.');
 const until=Date.now()+15*60_000;
 while(Date.now()<until){
  await pause(2000);
  const state=(await cli(['session','list'])).sessions.find(s=>s.session_id===sid);
  if(!state)throw Error('Setup session was cancelled or expired.');
  if(!state.user_action)return;
  await cli(['session','heartbeat',sid]);
 }
 throw Error('User action timed out. Restart Connect your AI when ready.');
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
 const publicEndpoint=endpoint(process.argv[2]);
 dir=await fs.mkdtemp(path.join(os.tmpdir(),'neo-connect-ai-'));await fs.chmod(dir,0o700);
 let sid;
 try{
  const requested=requestedPlatform(process.argv[4]);
  const catalogPath=process.argv[5];
  if(typeof catalogPath!=='string'||!path.isAbsolute(catalogPath))
    throw Error('Missing Neo.app-owned local platform catalog.');
  const platforms=validateSetupCatalog(JSON.parse(await fs.readFile(catalogPath,'utf8')));
  if(requested&&!platforms.some(item=>item.id===requested))
    throw Error('This platform has no installed Official Neo setup Action.');
  let setup=requested?await requireOfficialSetupAction(requested):null;
  const started=await cli(['session','start','--url',setupStartURL(requested)]);
  sid=started.session_id;if(!sid)throw Error('No WebHelm session.');
  await browser(sid,'await activate_tab(); console.log(await page_info());');
  await showSetupCatalog(sid,platforms,{selected:requested,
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
  if(providerURL){
    await browser(sid,'await goto_url('+JSON.stringify(providerURL)+'); console.log(await page_info());');
  }
  const connectorName=connectorNameFromConfig(process.argv[3]);
  const config=path.join(dir,'config.json');
  let result;
  for(let turn=0;turn<8;turn++){
   // Only mint a provider-bound voucher when the installed Action declares
   // this input. The Action receives a pathname, never credential contents.
   let inputFile=null;
   if(Object.hasOwn(setup.fields,'security_input_file')){
    inputFile=await prepareSetupSecurityInput({provider:platform,endpoint:publicEndpoint,sessionId:sid});
   }
   try {
    await fs.writeFile(config,JSON.stringify({endpoint:publicEndpoint,connector_name:connectorName,
      ...(inputFile?{security_input_file:inputFile}:{})}),{mode:0o600});
    const response=await cli(['platform','run',platform,'setup-neo','--session-id',sid,'--config',config,'--healagent',JSON.stringify(setupHealagentTemplate(process.execPath,path.join(here,'neo-setup-heal.mjs')))],345000);
    result=response.result?.value??response.value;
    if(!result&&response.result?.stdout)result=JSON.parse(response.result.stdout.trim().split('\n').at(-1));
    result=validateSetupReceipt(result,connectorName);
   } finally {
    if(inputFile)await fs.rm(inputFile,{force:true}).catch(()=>{});
   }
   if(result.status!=='waiting_user'){
    // Never synthesize success, run a second verification conversation or
    // retry an ambiguous write. The Action owns status-neo and bootstrap.
    // Return to the website that Neo.app opened, without writing any local
    // verification record. Only the native receiver can persist MCP proof.
    const finished=platforms.map(item=>item.id===platform
      ?{...item,connected:item.connected||result.mcp_ready===true}:item);
    try{
      await browser(sid,'await goto_url('+JSON.stringify(setupURL)+'); console.log(await page_info());');
      await showSetupCatalog(sid,finished,{selected:platform,
        phase:result.status==='ready'?'ready':'attention',
        message:result.mcp_ready===true
          ?'MCP is connected. Finish the remaining setup steps in Neo.app.'
          :'Connection is not fully verified yet. Review Neo.app for the next step.'});
    }catch(error){
      // Never turn a real successful Action into failure over optional UI.
      console.error('Neo Setup status page unavailable: '+String(error?.message||error));
    }
    console.log(JSON.stringify({status:result.status,platform,connector_name:connectorName,
      mcp_ready:result.mcp_ready,bootstrap:result.bootstrap,message:result.message}));
    return;
   }
   await userWait(sid,result.message);
  }
  throw Error('Connector setup did not finish after the authorized handoffs.');
 }finally{
  if(sid)try{await cli(['session','stop',sid],65000)}catch{}
  await fs.rm(dir,{recursive:true,force:true});
 }
}
if(process.argv[1]===fileURLToPath(import.meta.url))main().catch(e=>{console.error(String(e.message));process.exitCode=1});
