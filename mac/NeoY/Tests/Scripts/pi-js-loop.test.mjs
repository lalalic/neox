import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import {spawn} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {parseRecovery} from '../../Resources/Scripts/neo-setup-evidence.mjs';

test('real Pi native read is scoped and two JS calls retain their Session', {timeout:90000}, async()=>{
 const temp=await fs.mkdtemp(path.join(os.tmpdir(),'neo-pi-js-test-'));
 const sid='test-borrowed-session';
 const commands=['console.log(await page_info())','console.log(await js("document.title"))'];
 const receipt={status:'probe_required',phase:'probe',message:'Fixture connector is visible'};
 const cli=path.join(temp,'fixture.mjs');
 const agent=path.join(temp,'agent');
 const skill=path.join(temp,'skill'), context=path.join(temp,'context.md'), outside=path.join(temp,'private.md');
 const steps=[
  {name:'read',args:{path:path.join(skill,'SKILL.md')}},
  {name:'read',args:{path:path.join(skill,'references','healagent.md')}},
  {name:'read',args:{path:context}},
  {name:'read',args:{path:path.join(skill,'escape.md')}},
  ...commands.map(code=>({name:'webhelm_exec',args:{code}}))
 ];
 let turns=0,providerError;
 const server=http.createServer(async(req,res)=>{
  try{
   let raw='';for await(const chunk of req)raw+=chunk;
   const b=JSON.parse(raw);
   assert.equal(req.url,'/v1/chat/completions');
   assert.deepEqual(b.tools.map(t=>t.function.name).sort(),['read','webhelm_exec']);
   assert.deepEqual(Object.keys(b.tools.find(t=>t.function.name==='webhelm_exec').function.parameters.properties),['code']);
   assert.equal(b.model,'neo-setup-fixture');
   const n=turns++;
   assert.ok(n<=steps.length);
   if(n){
    const results=b.messages.filter(m=>m.role==='tool');
    assert.equal(results.length,n);
    const last=results.at(-1).content;
    if(n===1)assert.match(last,/WEBHELM_SKILL_FIXTURE/);
    else if(n===2)assert.match(last,/HEAL_REFERENCE_FIXTURE/);
    else if(n===3)assert.match(last,/SETUP_CONTEXT_FIXTURE/);
    else if(n===4){assert.match(last,/Read is restricted/);assert.doesNotMatch(last,/PRIVATE_FIXTURE/);}
    else assert.deepEqual(JSON.parse(last),{ok:true,stdout:commands[n-5]});
    assert.equal(results.at(-1).tool_call_id,'call_fixture_'+(n-1));
   }
   const base={id:'chatcmpl-fixture-'+n,object:'chat.completion.chunk',created:1700000000,model:b.model};
   const delta=n<steps.length?{role:'assistant',tool_calls:[{index:0,id:'call_fixture_'+n,type:'function',function:{name:steps[n].name,arguments:JSON.stringify(steps[n].args)}}]}:{role:'assistant',content:JSON.stringify(receipt)};
   const events=[{...base,choices:[{index:0,delta,finish_reason:null}]},{...base,choices:[{index:0,delta:{},finish_reason:n<steps.length?'tool_calls':'stop'}]},{...base,choices:[],usage:{prompt_tokens:100,completion_tokens:30,total_tokens:130}}];
   res.writeHead(200,{'Content-Type':'text/event-stream'});
   res.end(events.map(e=>'data: '+JSON.stringify(e)+'\n\n').join('')+'data: [DONE]\n\n');
  }catch(e){providerError=e;res.writeHead(500,{'Content-Type':'application/json'});res.end(JSON.stringify({error:{message:'Fixture assertion failed'}}))}
 });
 try{
  await fs.mkdir(agent);
  await fs.mkdir(path.join(skill,'references'),{recursive:true});
  await fs.writeFile(path.join(skill,'SKILL.md'),'WEBHELM_SKILL_FIXTURE');
  await fs.writeFile(path.join(skill,'references','healagent.md'),'HEAL_REFERENCE_FIXTURE');
  await fs.writeFile(context,'SETUP_CONTEXT_FIXTURE');
  await fs.writeFile(outside,'PRIVATE_FIXTURE');
  await fs.symlink(outside,path.join(skill,'escape.md'));
  await fs.writeFile(cli,'#!/usr/bin/env node\nlet s="";for await(const c of process.stdin)s+=c;console.log(JSON.stringify({ok:process.argv.slice(2).join(" ")==="session exec '+sid+'",stdout:s}));\n',{mode:0o700});
  await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',resolve)});
  await fs.writeFile(path.join(agent,'models.json'),JSON.stringify({providers:{fixture:{baseUrl:'http://127.0.0.1:'+server.address().port+'/v1',api:'openai-completions',apiKey:'fixture-test-only',models:[{id:'neo-setup-fixture',name:'Local fixture',reasoning:false,input:['text'],contextWindow:32768,maxTokens:768}]}}}));
  const extension=fileURLToPath(new URL('../../Resources/Scripts/neo-setup-pi.ts',import.meta.url));
  const args=['--yes','--ignore-scripts','@earendil-works/pi-coding-agent@1.8.0','--agent-dir',agent,'--no-session','--no-extensions','--no-mcp','--no-skills','--no-context-files','--no-prompt-templates','--tools','read,webhelm_exec','--no-approve','--offline','--extension',extension,'--provider','fixture','--model','neo-setup-fixture','--thinking','off','--system-prompt','Use only read and webhelm_exec.','--mode','json','Inspect the fixture.'];
  const child=spawn('npx',args,{cwd:temp,env:{PATH:process.env.PATH,HOME:process.env.HOME,TMPDIR:process.env.TMPDIR,WEBHELM_HEALAGENT_SESSION_ID:sid,WEBHELM_HEALAGENT_CLI:cli,NEO_SETUP_SKILL_ROOT:skill,NEO_SETUP_CONTEXT_FILE:context},stdio:['ignore','pipe','pipe']});
  let out='',stderr='';
  const timer=setTimeout(()=>child.kill('SIGTERM'),70000);
  const rc=await new Promise((resolve,reject)=>{child.on('error',reject);child.stdout.on('data',c=>out+=c);child.stderr.on('data',c=>stderr+=c);child.on('close',resolve)}).finally(()=>clearTimeout(timer));
  if(providerError)throw providerError;
  assert.equal(rc,0,stderr);
  assert.equal(turns,steps.length+1);
  const events=out.split('\n').filter(Boolean).map(line=>JSON.parse(line));
  assert.deepEqual(events.filter(e=>e.type==='tool_execution_start').map(e=>e.toolName),steps.map(s=>s.name));
  assert.deepEqual(parseRecovery(events),receipt);
 }finally{
  server.closeAllConnections?.();await new Promise(r=>server.close(r));
  await fs.rm(temp,{recursive:true,force:true});
 }
});
