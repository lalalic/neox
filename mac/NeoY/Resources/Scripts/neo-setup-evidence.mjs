import {spawn} from 'node:child_process';
import path from 'node:path';

// Only the fixed executable and borrowed Session may be invoked; the model
// controls the JS on stdin, not command-line arguments, paths or environment.
// The WebHelm runtime owns the browser sandbox and Session lifecycle.
export async function executeSessionJS(cli, sid, code, signal) {
 if(!path.isAbsolute(cli)||!sid||sid!==process.env.WEBHELM_HEALAGENT_SESSION_ID||
    typeof code!=='string'||!code.trim()||Buffer.byteLength(code)>12000)
  throw Error('Invalid borrowed Session execution request');
 if(signal?.aborted)throw Error('Setup execution cancelled');
 return await new Promise((resolve,reject)=>{
  // Do not pass the model-service lease to the browser CLI.
  const {NEO_SETUP_MODEL_TOKEN, ...env}=process.env;
  const child=spawn(cli,['session','exec',sid],{stdio:['pipe','pipe','pipe'],shell:false,env});
  let stdout='',size=0,settled=false;
  const finish=(error,value)=>{
   if(settled)return;
   settled=true;clearTimeout(timer);signal?.removeEventListener('abort',abort);
   if(error){child.kill('SIGTERM');reject(error)}else resolve(value);
  };
  const abort=()=>finish(Error('Setup execution cancelled'));
  const timer=setTimeout(()=>finish(Error('WebHelm Session execution timed out')),32000);
  signal?.addEventListener('abort',abort,{once:true});
  child.stdout.on('data',c=>{size+=c.length;if(size>65536)finish(Error('WebHelm result too large; log only relevant page evidence'));else stdout+=c});
  child.stderr.resume();
  child.stdin.on('error',()=>finish(Error('WebHelm input failed')));
  child.on('error',()=>finish(Error('WebHelm CLI could not start')));
  child.on('close',c=>{
   try{
    const envelope=JSON.parse(stdout);
    if(c!==0||envelope.ok!==true) {
     // Retain the JS failure category without forwarding arbitrary diagnostics.
     const category=typeof envelope.error==='string'?envelope.error.match(/^(SyntaxError|ReferenceError|TypeError|RangeError|TimeoutError|Error):/)?.[1]:null;
     return finish(Error('WebHelm Session execution failed'+(category?': '+category:'')));
    }
    finish(null,{ok:true,stdout:typeof envelope.stdout==='string'?envelope.stdout:''});
   }catch{finish(Error('Invalid WebHelm receipt'))}
  });
  child.stdin.end(code);
 });
}

// Require real successful tool execution followed by a final JSON handoff.
// The original Action's independent verifier remains authoritative.
export function parseRecovery(events){
 let last,settled=false,observations=0;
 const pending=new Set();
 for(const e of events){
  if(e.type==='message_end'&&e.message?.role==='assistant')last=e.message;
  if(e.type==='agent_settled'&&!e.aborted)settled=true;
  if(e.type==='tool_execution_start'&&e.toolName==='webhelm_exec')pending.add(e.toolCallId);
  if(e.type==='tool_execution_end'&&e.toolName==='webhelm_exec'&&pending.delete(e.toolCallId)&&e.isError===false){
   try{
    const receipt=JSON.parse(e.result?.content?.find(c=>c.type==='text')?.text);
    if(receipt.ok===true)observations++;
   }catch{}
  }
 }
 if(!observations||pending.size)throw Error('Pi recovery did not complete successful Session JS execution');
 if(!settled||!last||!['stop','end_turn'].includes(last.stopReason))throw Error('Pi recovery did not settle');
 try{
  const value=JSON.parse(last.content.filter(c=>c.type==='text').map(c=>c.text).join('').trim());
  const phases={waiting_user:['login','authorization','connector'],probe_required:['probe'],unsupported:['unsupported']};
  if(value&&Object.hasOwn(phases,value.status)&&phases[value.status].includes(value.phase)&&typeof value.message==='string'&&value.message.length<=1000&&Object.keys(value).every(k=>['status','phase','message'].includes(k)))return value;
 }catch{}
 throw Error('Pi recovery returned an invalid handoff');
}
