// A per-Action HealAgent adapter. Never fall back to the user's default Pi profile.
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawn} from 'node:child_process';
const here=path.dirname(fileURLToPath(import.meta.url));
const allowed=new Set(['chatgpt','grok','claude','gemini','z']);
async function main(){
 let raw='';for await(const chunk of process.stdin){raw+=chunk;if(raw.length>1_000_000)throw Error('Invalid handoff')}
 const p=JSON.parse(raw);
 if(p.protocol!=='webhelm.healagent.v1'||!['setup_neo','setup-neo'].includes(p.action)||!allowed.has(p.platform)||p.session_id!==process.env.WEBHELM_HEALAGENT_SESSION_ID||!path.isAbsolute(p.cli))throw Error('Neo setup healer accepts only a borrowed setup_neo Session');
 const endpoint=new URL(p.input.endpoint);
 if(endpoint.protocol!=='https:'||endpoint.username||endpoint.password||endpoint.search||endpoint.hash||endpoint.pathname!=='/mcp'||endpoint.port)throw Error('Invalid setup endpoint');
 // Explicit operator-provisioned credential only. Never embed a shared owner key.
 let token=process.env.NEO_SETUP_MODEL_TOKEN;
 if(!token){
  const file=path.join(os.homedir(),'.config/neo/setup-model-token');
  try{const st=await fs.lstat(file);if(st.isFile()&&st.uid===process.getuid()&&(st.mode&0o077)===0&&st.size<4096)token=(await fs.readFile(file,'utf8')).trim()}catch{}
 }
 const model=process.env.NEO_SETUP_MODEL_ID||'openrouter/free';
 if(!token||!/^[-a-zA-Z0-9._/:]{3,120}$/.test(model)||['neo','qili2/chatgpt-vlm','toy3d/chatgpt-research'].includes(model))throw Error('Neo setup model authorization is not provisioned; use manual setup.');
 const temp=await fs.mkdtemp(path.join(os.tmpdir(),'neo-setup-pi-'));await fs.chmod(temp,0o700);
 try{
  const agent=path.join(temp,'agent');await fs.mkdir(agent,{mode:0o700});
  await fs.writeFile(path.join(agent,'models.json'),JSON.stringify({providers:{'neo-setup':{baseUrl:'https://api.qili2.com/v1',api:'openai-completions',apiKey:'$NEO_SETUP_MODEL_TOKEN',models:[{id:model}]}}}),{mode:0o600});
  const skill=await fs.readFile(path.join(os.homedir(),'.agents/skills/webhelm/SKILL.md'),'utf8');
  const prompt='Recover only Neo connector setup. The WebHelm tool is restricted to the original session and setup controls. Do not read credentials, submit consent, replace connectors, or make unrelated changes. Return one JSON object with status, phase, message matching '+JSON.stringify(p.metadata.output)+'. If login or authorization is required, return a waiting_user handoff. UI evidence is not a real MCP probe. Platform: '+p.platform+'; endpoint: '+endpoint.href+'; failure: connector form unavailable.';
  const args=['--yes','--ignore-scripts','@earendil-works/pi-coding-agent@1.8.0','--agent-dir',agent,'--no-session','--no-extensions','--no-mcp','--no-skills','--no-context-files','--no-prompt-templates','--no-builtin-tools','--tools','neo_setup_browser','--no-approve','--offline','--extension',path.join(here,'neo-setup-pi.ts'),'--provider','neo-setup','--model',model,'--thinking','off','--system-prompt',skill+'\nUse only the scoped neo_setup_browser tool. Never request other capabilities.','--mode','json',prompt];
  const child=spawn('npx',args,{cwd:temp,env:{...process.env,NEO_SETUP_MODEL_TOKEN:token,NEO_SETUP_HEAL_PLATFORM:p.platform,NEO_SETUP_HEAL_ENDPOINT:endpoint.href,WEBHELM_HEALAGENT_CLI:p.cli},stdio:['ignore','pipe','ignore'],shell:false});
  let out='';const timer=setTimeout(()=>child.kill('SIGTERM'),125000);
  await new Promise((resolve,reject)=>{child.on('error',reject);child.stdout.on('data',c=>{out+=c;if(out.length>1000000)child.kill('SIGTERM')});child.on('close',code=>code===0?resolve():reject(Error('Pi setup recovery did not complete'))) }).finally(()=>clearTimeout(timer));
  let last,settled=false;
  for(const line of out.split('\n').filter(Boolean)){
   const event=JSON.parse(line);
   if(event.type==='message_end'&&event.message?.role==='assistant')last=event.message;
   if(event.type==='agent_settled'&&!event.aborted)settled=true;
  }
  if(!settled||!last||!['stop','end_turn'].includes(last.stopReason))throw Error('Pi did not settle with a final response');
  const value=JSON.parse(last.content.filter(c=>c.type==='text').map(c=>c.text).join('').trim());
  if(!value||!['waiting_user','probe_required','unsupported'].includes(value.status)||typeof value.phase!=='string'||typeof value.message!=='string'||value.message.length>1000||Object.keys(value).some(k=>!['status','phase','message'].includes(k)))throw Error('Invalid Pi setup receipt');
  console.log(JSON.stringify(value));
 }finally{await fs.rm(temp,{recursive:true,force:true})}
}
main().catch(e=>{console.error(e.message);process.exitCode=1});
