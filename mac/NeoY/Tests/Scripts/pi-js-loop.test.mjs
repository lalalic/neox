import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import {spawn} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {parseRecovery} from '../../Resources/Scripts/neo-setup-evidence.mjs';

test('real Pi dispatches two successive JS calls through its sole tool', {timeout:90000}, async()=>{
 const temp=await fs.mkdtemp(path.join(os.tmpdir(),'neo-pi-js-test-'));
 const sid='test-borrowed-session';
 const commands=['console.log(await page_info())','console.log(await js("document.title"))'];
 const receipt={status:'probe_required',phase:'probe',message:'Fixture connector is visible'};
 const cli=path.join(temp,'fixture.mjs');
 const agent=path.join(temp,'agent');
 let turns=0,providerError;
 const server=http.createServer(async(req,res)=>{
  try{
   let raw='';for await(const chunk of req)raw+=chunk;
   const b=JSON.parse(raw);
   assert.equal(req.url,'/v1/chat/completions');
   assert.deepEqual(b.tools.map(t=>t.function.name),['webhelm_exec']);
   assert.deepEqual(Object.keys(b.tools[0].function.parameters.properties),['code']);
   assert.equal(b.model,'neo-setup-fixture');
   const n=turns++;
   assert.ok(n<3);
   if(n){
    const results=b.messages.filter(m=>m.role==='tool');
    assert.equal(results.length,n);
    const last=JSON.parse(results.at(-1).content);
    assert.deepEqual(last,{ok:true,stdout:commands[n-1]});
    assert.equal(results.at(-1).tool_call_id,'call_fixture_'+(n-1));
   }
   const base={id:'chatcmpl-fixture-'+n,object:'chat.completion.chunk',created:1700000000,model:b.model};
   const delta=n<2?{role:'assistant',tool_calls:[{index:0,id:'call_fixture_'+n,type:'function',function:{name:'webhelm_exec',arguments:JSON.stringify({code:commands[n]})}}]}:{role:'assistant',content:JSON.stringify(receipt)};
   const events=[{...base,choices:[{index:0,delta,finish_reason:null}]},{...base,choices:[{index:0,delta:{},finish_reason:n<2?'tool_calls':'stop'}]},{...base,choices:[],usage:{prompt_tokens:100,completion_tokens:30,total_tokens:130}}];
   res.writeHead(200,{'Content-Type':'text/event-stream'});
   res.end(events.map(e=>'data: '+JSON.stringify(e)+'\n\n').join('')+'data: [DONE]\n\n');
  }catch(e){providerError=e;res.writeHead(500,{'Content-Type':'application/json'});res.end(JSON.stringify({error:{message:'Fixture assertion failed'}}))}
 });
 try{
  await fs.mkdir(agent);
  await fs.writeFile(cli,'#!/usr/bin/env node\nlet s="";for await(const c of process.stdin)s+=c;console.log(JSON.stringify({ok:process.argv.slice(2).join(" ")==="session exec '+sid+'",stdout:s}));\n',{mode:0o700});
  await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',resolve)});
  await fs.writeFile(path.join(agent,'models.json'),JSON.stringify({providers:{fixture:{baseUrl:'http://127.0.0.1:'+server.address().port+'/v1',api:'openai-completions',apiKey:'fixture-test-only',models:[{id:'neo-setup-fixture',name:'Local fixture',reasoning:false,input:['text'],contextWindow:32768,maxTokens:768}]}}}));
  const extension=fileURLToPath(new URL('../../Resources/Scripts/neo-setup-pi.ts',import.meta.url));
  const args=['--yes','--ignore-scripts','@earendil-works/pi-coding-agent@1.8.0','--agent-dir',agent,'--no-session','--no-extensions','--no-mcp','--no-skills','--no-context-files','--no-prompt-templates','--no-builtin-tools','--tools','webhelm_exec','--no-approve','--offline','--extension',extension,'--provider','fixture','--model','neo-setup-fixture','--thinking','off','--system-prompt','Use only webhelm_exec.','--mode','json','Inspect the fixture.'];
  const child=spawn('npx',args,{cwd:temp,env:{PATH:process.env.PATH,HOME:process.env.HOME,TMPDIR:process.env.TMPDIR,WEBHELM_HEALAGENT_SESSION_ID:sid,WEBHELM_HEALAGENT_CLI:cli},stdio:['ignore','pipe','pipe']});
  let out='',stderr='';
  const timer=setTimeout(()=>child.kill('SIGTERM'),70000);
  const rc=await new Promise((resolve,reject)=>{child.on('error',reject);child.stdout.on('data',c=>out+=c);child.stderr.on('data',c=>stderr+=c);child.on('close',resolve)}).finally(()=>clearTimeout(timer));
  if(providerError)throw providerError;
  assert.equal(rc,0,stderr);
  assert.equal(turns,3);
  const events=out.split('\n').filter(Boolean).map(line=>JSON.parse(line));
  assert.deepEqual(events.filter(e=>e.type==='tool_execution_start').map(e=>e.toolName),['webhelm_exec','webhelm_exec']);
  assert.deepEqual(parseRecovery(events),receipt);
 }finally{
  server.closeAllConnections?.();await new Promise(r=>server.close(r));
  await fs.rm(temp,{recursive:true,force:true});
 }
});
