// Local-only setup coordinator. WebHelm owns all browser state.
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {randomBytes} from 'node:crypto';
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
  instructions:'Recover only the private Neo connector setup. Use its configured name, endpoint, OAuth and All tools contract. The trusted Runtime secure_fill may consume the one-time security_input_file; do not read, copy or invent secret values. Preserve unrelated connectors and verify actual remote Neo status.'
 };
}

export function hasProbe(lines,command){
 const started=new Set();
 for(const line of lines){
  let a;try{a=JSON.parse(line)}catch{continue}
  if(a.tool!=='shell'||a.provenance?.origin!=='remote'||typeof a.call_id!=='string'||!a.call_id)continue;
  if(a.phase==='started'&&a.input?.command==='exec'&&a.input?.args?.command===command)started.add(a.call_id);
  if(a.phase==='terminal'&&a.status==='succeeded'&&started.has(a.call_id)&&(!('exit_code'in a)||a.exit_code===null||a.exit_code===0))return true;
 }
 return false;
}
function endpoint(raw){
 const u=new URL(raw);
 if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.pathname!=='/mcp'||u.port)throw Error('Expected public HTTPS Neo MCP URL.');
 return u.href;
}
export function requiresURLReviewBeforeProbe(result){
 return result?.status==='probe_required' && result?.phase==='probe' &&
  result?.url_review_required===true && typeof result?.message==='string';
}
export function needsFinalProbeAfterHandoff(result){
 // A user-reviewed existing connector URL or newly created connector must
 // be verified by the real remote Neo tool call. Do not equate user Resume
 // with success, and do not keep looping through the same connector form.
 return result?.status==='waiting_user' && result?.phase==='connector';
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
 const action=await cli(['platform','profile',platform,'setup_neo']);
 if(action?.platform!==platform||action?.name!=='setup-neo'||action?.source!=='Official')
  throw Error('Selected platform does not have an installed Official setup-neo Action.');
}
async function readAudit(file){
 const folder=path.dirname(file),base=path.basename(file);
 const entries=(await fs.readdir(folder).catch(()=>[])).filter(n=>n.startsWith(base+'.')||n.startsWith('tool-calls-')).sort().slice(-2);
 let lines=[];
 for(const f of [...entries.map(n=>path.join(folder,n)),file]){
  try{
   const st=await fs.stat(f);if(!st.isFile()||st.size>12*1024*1024)continue;
   lines.push(...(await fs.readFile(f,'utf8')).split('\n'));
  }catch{}
 }
 return lines;
}
async function main(){
 const publicEndpoint=endpoint(process.argv[2]),audit=process.argv[3];
 if(!audit||!path.isAbsolute(audit))throw Error('Local audit path required.');
 dir=await fs.mkdtemp(path.join(os.tmpdir(),'neo-connect-ai-'));await fs.chmod(dir,0o700);
 let sid;
 try{
  const requested=requestedPlatform(process.argv[5]);
  if(requested)await requireOfficialSetupAction(requested);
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
   await requireOfficialSetupAction(platform);
   await browser(sid,'await goto_url('+JSON.stringify(setupStartURL(platform))+'); console.log(await page_info());');
  }
  const connectorName=connectorNameFromConfig(process.argv[4]);
  const config=path.join(dir,'config.json');
  let result,manualHandoffs=0;
  for(let turn=0;turn<8;turn++){
   // Mint only a provider-bound single-use 120-second voucher in the native
   // trusted process. The action receives a pathname, never token contents.
   let inputFile=null;
   if(platform==='claude'||platform==='grok')
     inputFile=await prepareSetupSecurityInput({provider:platform,endpoint:publicEndpoint,sessionId:sid});
   await fs.writeFile(config,JSON.stringify({endpoint:publicEndpoint,connector_name:connectorName,
     ...(inputFile?{security_input_file:inputFile}:{})}),{mode:0o600});
   let response;
   try { response=await cli(['platform','run',platform,'setup_neo','--session-id',sid,'--config',config,'--healagent',JSON.stringify(setupHealagentTemplate(process.execPath,path.join(here,'neo-setup-heal.mjs')))],345000); }
   catch {
    if(inputFile)await fs.rm(inputFile,{force:true}).catch(()=>{});
    if(++manualHandoffs>1)throw Error('Connector setup could not be recovered. Check the platform permissions and Neo setup model authorization.');
    await userWait(sid,'Automatic setup could not finish. In this tab, create or verify the private connector named '+connectorName+' using OAuth and '+publicEndpoint+'. Do not duplicate or replace an existing connector. Complete any required login/authorization, then click Resume.');
    continue;
   }
   // An uncertain Action result is never a reason to reuse a voucher.
   if(inputFile)await fs.rm(inputFile,{force:true}).catch(()=>{});
   result=response.result?.value??response.value;
   if(!result&&response.result?.stdout)result=JSON.parse(response.result.stdout.trim().split('\n').at(-1));
   if(result?.status==='unsupported')throw Error(result.message);
   if(result?.status==='probe_required'){
    // New Official setup-neo Actions can request a one-time review of an
    // existing connector's URL. The old Neo.app contract still sees the
    // same probe_required receipt and remains backward compatible.
    if(requiresURLReviewBeforeProbe(result))await userWait(sid,result.message);
    break;
   }
   if(result?.status==='verified'){
     console.log(JSON.stringify({status:'verified',platform}));
     return;
   }
   if(result?.status!=='waiting_user')throw Error('Unexpected setup Action receipt.');
   if(result.phase==='authorization'&&(platform==='claude'||platform==='grok')){
     // A connector may create an OAuth page in one Action invocation; the
     // next invocation resumes it using a fresh one-time security input.
     continue;
   }
   await userWait(sid,result.message);
   if(needsFinalProbeAfterHandoff(result)){
    result={status:'probe_required',phase:'probe'};
    break;
   }
  }
  if(result?.status!=='probe_required')throw Error('Connector setup did not reach verification.');
  const marker='NEO_SETUP_'+randomBytes(16).toString('hex');
  const command='neo bootstrap && printf "\\n%s\\n" '+marker;
  const prompt='Use my private Neo connector. Call the Neo shell tool with command=exec and args.command exactly: '+command+'. Read the real bootstrap result. Do not simulate this call.';
  await browser(sid,'await goto_url('+JSON.stringify(setupStartURL(platform))+'); console.log(await page_info());');
  await userWait(sid,'Select the '+connectorName+' connector in this chat, send the following verification message, and click Resume after its actual tool call completes:\n'+prompt);
  const deadline=Date.now()+30000;
  while(Date.now()<deadline){
   if(hasProbe(await readAudit(audit),command)){
    console.log(JSON.stringify({status:'verified',platform}));
    return;
   }
   await pause(2000);
  }
  throw Error('No matching successful remote Neo tool call was observed. Connection is not verified.');
 }finally{
  if(sid)try{await cli(['session','stop',sid],65000)}catch{}
  await fs.rm(dir,{recursive:true,force:true});
 }
}
if(process.argv[1]===fileURLToPath(import.meta.url))main().catch(e=>{console.error(String(e.message));process.exitCode=1});
