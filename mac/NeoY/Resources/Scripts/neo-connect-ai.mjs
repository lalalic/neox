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
const homes={chatgpt:'https://chatgpt.com/',grok:'https://grok.com/',claude:'https://claude.ai/new',gemini:'https://gemini.google.com/app',z:'https://chat.z.ai/'};
export function requestedPlatform(raw){
 if(raw===undefined||raw===null||raw==='')return null;
 if(typeof raw!=='string'||!(/^[a-z][a-z0-9_-]{0,62}$/).test(raw))
  throw Error('Unsupported Connect Neo platform identifier.');
 return raw;
}
export function setupStartURL(platform){
 if(!platform)return 'https://neo.qili2.com/setup';
 // Known platforms open their chat directly. Future Official setup-neo
 // platforms still have a safe scoped handoff until their landing page is
 // defined by their action, not by another Neo.app allowlist.
 return Object.hasOwn(homes,platform) ? homes[platform]
  : 'https://neo.qili2.com/setup?platform='+encodeURIComponent(platform);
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
  let setup=requested?await requireOfficialSetupAction(requested):null;
  const started=await cli(['session','start','--url',setupStartURL(requested)]);
  sid=started.session_id;if(!sid)throw Error('No WebHelm session.');
  await browser(sid,'await activate_tab(); console.log(await page_info());');
  let platform=requested;
  if(!platform){
   const until=Date.now()+5*60_000;
   while(Date.now()<until&&!platform){
    const info=await browser(sid,'console.log(await page_info());');
    platform=selectedPlatform(info.url);
    if(!platform){await cli(['session','heartbeat',sid]);await pause(1000);}
   }
   if(!platform)throw Error('No AI platform selected.');
   setup=await requireOfficialSetupAction(platform);
   await browser(sid,'await goto_url('+JSON.stringify(setupStartURL(platform))+'); console.log(await page_info());');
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
