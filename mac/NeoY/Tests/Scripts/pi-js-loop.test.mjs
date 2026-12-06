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
 const receipt={status:'probe_required',phase:'probe',message:'A remote Neo bootstrap probe is required.'};
 const cli=path.join(temp,'fixture.mjs');
 const agent=path.join(temp,'agent');
 const skill=path.join(temp,'skill'), context=path.join(temp,'context.md'), outside=path.join(temp,'private.md');
 const steps=[
  {name:'read',args:{path:'SKILL.md'}},
  {name:'read',args:{path:'references/healagent.md'}},
  {name:'read',args:{path:'setup-context.md'}},
  {name:'read',args:{path:'references/escape.md'}},
  ...commands.map(code=>({name:'webhelm_exec',args:{code}}))
 ];
 let turns=0,providerError;
 const workerPath=process.env.NEO_SETUP_WORKER_MODULE;
 const worker=workerPath?await import(workerPath):null;
 const states=new Map();

 const env={OPENROUTER_API_KEY:'fixture-test-only',BUDGET:{idFromName:x=>x,get:id=>{if(!states.has(id)){const state=new Map();states.set(id,new worker.SetupBudget({storage:{transaction:fn=>fn({get:k=>state.get(k),put:(k,v)=>state.set(k,v),delete:k=>state.delete(k)})}}));}return {fetch:(url,init)=>states.get(id).fetch(new Request(url,init))};}}};
 const upstream=async(b)=>{
   assert.deepEqual(b.tools.map(t=>t.function.name).sort(),['read','webhelm_exec']);
   assert.deepEqual(Object.keys(b.tools.find(t=>t.function.name==='webhelm_exec').function.parameters.properties),['code']);
   assert.equal(b.model,worker?'deepseek/deepseek-v4-flash':'neo-setup-fixture');
   if(worker){
    assert.ok(b.messages[0].content.startsWith(worker.SYSTEM_PROMPT));
    assert.equal(b.messages.filter(m=>m.role==='system').length,1);
    assert.equal(b.messages[1].content,'neo_setup_v1');
    assert.ok(!b.messages[0].content.includes('CLIENT_OVERRIDE'));
   }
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
   return n;
 };

 const server=http.createServer(async(req,res)=>{
  try{
   let raw='';for await(const chunk of req)raw+=chunk;
   if(worker){
    const result=await worker.handle(new Request('https://api.qili2.com/neo-setup/v1'+req.url.replace(/^\/v1/,''),{method:'POST',headers:{'CF-Connecting-IP':'192.0.2.1',Authorization:req.headers.authorization??''},body:raw}),env,async(url,init)=>{
     const n=await upstream(JSON.parse(init.body)).catch(e=>{providerError=e;throw e});
     return Response.json({choices:[{message:n<steps.length?{tool_calls:[{id:'call_fixture_'+n,type:'function',function:{name:steps[n].name,arguments:JSON.stringify(steps[n].args)}}]}:{content:JSON.stringify(receipt)}}]});
    });
    res.writeHead(result.status,Object.fromEntries(result.headers));
    res.end(await result.text());return;
   }
   const b=JSON.parse(raw);
   assert.equal(req.url,'/v1/chat/completions');
   const n=await upstream(b);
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
  await fs.symlink(outside,path.join(skill,'references','escape.md'));
  await fs.writeFile(cli,'#!/usr/bin/env node\nlet s="";for await(const c of process.stdin)s+=c;console.log(JSON.stringify({ok:process.argv.slice(2).join(" ")==="session exec '+sid+'",stdout:s}));\n',{mode:0o700});
  await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',resolve)});
  const baseUrl='http://127.0.0.1:'+server.address().port+'/v1';
  const lease=worker?await (await fetch(baseUrl+'/session',{method:'POST',body:JSON.stringify({platform:'chatgpt',endpoint:'https://example.test/mcp'})})).json():{token:'fixture-test-only',model:'neo-setup-fixture'};
  assert.ok(lease.token);
  await fs.writeFile(path.join(agent,'models.json'),JSON.stringify({providers:{fixture:{baseUrl,api:'openai-completions',apiKey:lease.token,models:[{id:lease.model,name:'Local fixture',reasoning:false,input:['text'],contextWindow:32768,maxTokens:768}]}}}));
  const extension=fileURLToPath(new URL('../../Resources/Scripts/neo-setup-pi.ts',import.meta.url));
  const args=['--yes','--ignore-scripts','@earendil-works/pi-coding-agent@1.8.0','--agent-dir',agent,'--no-session','--no-extensions','--no-mcp','--no-skills','--no-context-files','--no-prompt-templates','--tools','read,webhelm_exec','--no-approve','--offline','--extension',extension,'--provider','fixture','--model',lease.model,'--thinking','off','--system-prompt','CLIENT_OVERRIDE','--mode','json',worker?'neo_setup_v1':'Inspect the fixture.'];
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
