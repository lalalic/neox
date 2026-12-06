// A per-Action HealAgent adapter. Never fall back to the user's default Pi profile.
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawn} from 'node:child_process';
import {parseRecovery} from './neo-setup-evidence.mjs';
const here=path.dirname(fileURLToPath(import.meta.url));
const allowed=new Set(['chatgpt','grok','claude','gemini','z']);
async function main(){
 let raw='';for await(const chunk of process.stdin){raw+=chunk;if(raw.length>1_000_000)throw Error('Invalid handoff')}
 const p=JSON.parse(raw);
 if(p.protocol!=='webhelm.healagent.v1'||!['setup_neo','setup-neo'].includes(p.action)||!allowed.has(p.platform)||p.session_id!==process.env.WEBHELM_HEALAGENT_SESSION_ID||!path.isAbsolute(p.cli))throw Error('Neo setup healer accepts only a borrowed setup_neo Session');
 const endpoint=new URL(p.input.endpoint);
 if(endpoint.protocol!=='https:'||endpoint.username||endpoint.password||endpoint.search||endpoint.hash||endpoint.pathname!=='/mcp'||endpoint.port)throw Error('Invalid setup endpoint');
 // Obtain a short-lived, setup-only lease. No user API key or shared owner token.
 const baseUrl='https://api.qili2.com/neo-setup/v1';
 const response=await fetch(baseUrl+'/session',{method:'POST',redirect:'error',signal:AbortSignal.timeout(12000)});
 if(!response.ok)throw Error('Neo setup model lease unavailable (HTTP '+response.status+')');
 const lease=await response.json();
 const token=lease.token,model=lease.model;
 if(!/^[a-f0-9]{64}$/.test(token)||model!=='neo-setup')throw Error('Invalid setup model lease');
 const temp=await fs.mkdtemp(path.join(os.tmpdir(),'neo-setup-pi-'));await fs.chmod(temp,0o700);
 try{
  const agent=path.join(temp,'agent');await fs.mkdir(agent,{mode:0o700});
  await fs.writeFile(path.join(agent,'models.json'),JSON.stringify({providers:{'neo-setup':{baseUrl,api:'openai-completions',apiKey:'$NEO_SETUP_MODEL_TOKEN',models:[{id:model,name:'Neo setup recovery',reasoning:false,input:['text'],contextWindow:32768,maxTokens:768}]}}}),{mode:0o600});
  const skill=await fs.readFile(path.join(os.homedir(),'.agents/skills/webhelm/SKILL.md'),'utf8');
  const prompt='Recover only Neo connector setup. Your FIRST action MUST call neo_setup_browser with operation inspect. Never infer login from the previous error. If the tool shows the selected platform outside connector settings, call open_settings then inspect again before deciding. If a Neo connector is visible, return probe_required. Otherwise use only recognized tool navigation controls, and inspect after each change. Do not return a final answer before you have actual tool evidence. The WebHelm tool is restricted to the original session and setup controls. Do not read credentials, submit consent, replace connectors, or make unrelated changes. Return one JSON object with status, phase, message matching '+JSON.stringify(p.metadata.output)+'. If login or authorization is required, return a waiting_user handoff. UI evidence is not a real MCP probe. Platform: '+p.platform+'; endpoint: '+endpoint.href+'; failure: connector form unavailable.';
  const args=['--yes','--ignore-scripts','@earendil-works/pi-coding-agent@1.8.0','--agent-dir',agent,'--no-session','--no-extensions','--no-mcp','--no-skills','--no-context-files','--no-prompt-templates','--no-builtin-tools','--tools','neo_setup_browser','--no-approve','--offline','--extension',path.join(here,'neo-setup-pi.ts'),'--provider','neo-setup','--model',model,'--thinking','off','--system-prompt',skill+'\nUse only the scoped neo_setup_browser tool. FIRST call inspect; do not guess the browser state. Never request other capabilities.','--mode','json',prompt];
  const child=spawn('npx',args,{cwd:temp,env:{PATH:process.env.PATH,HOME:process.env.HOME,USER:process.env.USER,TMPDIR:process.env.TMPDIR,
   WEBHELM_SOCKET:process.env.WEBHELM_SOCKET,WEBHELM_HEALAGENT_SESSION_ID:p.session_id,WEBHELM_HEALAGENT_CONTEXT_DIR:process.env.WEBHELM_HEALAGENT_CONTEXT_DIR,
   NEO_SETUP_MODEL_TOKEN:token,NEO_SETUP_HEAL_PLATFORM:p.platform,NEO_SETUP_HEAL_ENDPOINT:endpoint.href,WEBHELM_HEALAGENT_CLI:p.cli},stdio:['ignore','pipe','ignore'],shell:false});
  let out='';const timer=setTimeout(()=>child.kill('SIGTERM'),125000);
  await new Promise((resolve,reject)=>{child.on('error',reject);child.stdout.on('data',c=>{out+=c;if(out.length>1000000)child.kill('SIGTERM')});child.on('close',code=>code===0?resolve():reject(Error('Pi setup recovery did not complete'))) }).finally(()=>clearTimeout(timer));
  const value=parseRecovery(out.split('\n').filter(Boolean).map(line=>JSON.parse(line)));
  console.log(JSON.stringify(value));
 }finally{await fs.rm(temp,{recursive:true,force:true})}
}
main().catch(e=>{console.error(e.message);process.exitCode=1});
