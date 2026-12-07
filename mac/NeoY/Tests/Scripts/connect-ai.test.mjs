import test from 'node:test';
import assert from 'node:assert/strict';
import {setupHealagentTemplate,requestedPlatform,setupStartURL,selectedPlatform,hasProbe,connectorNameFromConfig,needsFinalProbeAfterHandoff,requiresURLReviewBeforeProbe} from '../../Resources/Scripts/neo-connect-ai.mjs';
test('menu directly selects exact declared platform without a second selection page',()=>{
 for(const p of ['chatgpt','grok','claude','gemini','z']){
  assert.equal(requestedPlatform(p),p);
  assert.ok(setupStartURL(p).startsWith('https://'));
  assert.notEqual(setupStartURL(p),'https://neo.qili2.com/setup');
 }
 assert.equal(requestedPlatform(''),null);
 assert.equal(requestedPlatform(undefined),null);
 assert.equal(setupStartURL(requestedPlatform('')),'https://neo.qili2.com/setup');
 assert.equal(requestedPlatform('future_provider'),'future_provider');
 assert.equal(setupStartURL('future_provider'),'https://neo.qili2.com/setup?platform=future_provider');
 for(const invalid of ['Grok','__proto__','https://grok.com','claude?login','../evil']){
  assert.throws(()=>requestedPlatform(invalid),/Unsupported/);
 }
});
test('only explicit selector result determines platform',()=>{
 for(const p of ['chatgpt','grok','claude','gemini','z'])assert.equal(selectedPlatform('https://neo.qili2.com/setup/?platform='+p),p);
 for(const u of ['https://accounts.google.com/','https://chatgpt.com/','https://evil.example/setup/?platform=chatgpt','https://neo.qili2.com/setup/?platform=chatgpt&platform=grok','https://neo.qili2.com/setup/?platform=__proto__'])assert.equal(selectedPlatform(u),null);
});
test('probe needs exact remote start and successful terminal receipt',()=>{
 const command='neo bootstrap && printf TOKEN';
 const start={tool:'shell',provenance:{origin:'remote'},phase:'started',call_id:'a',input:{command:'exec',args:{command}}};
 const end={tool:'shell',provenance:{origin:'remote'},phase:'terminal',call_id:'a',status:'succeeded',exit_code:0};
 const check=(...args)=>hasProbe(args.map(x=>JSON.stringify(x)),command);
 assert.equal(check(start,end),true);
 assert.equal(check(start),false);
 assert.equal(check(end),false);
 assert.equal(check({...start,provenance:{origin:'local'}},end),false);
 assert.equal(check(start,{...end,status:'warning',exit_code:1}),false);
 assert.equal(check(start,{...end,call_id:'b'}),false);
});


import {parseRecovery,executeSessionJS,allowedReadPath} from '../../Resources/Scripts/neo-setup-evidence.mjs';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
test('only real successful JS receipts plus a settled final handoff qualify',()=>{
 const start={type:'tool_execution_start',toolName:'webhelm_exec',toolCallId:'a'};
 const end={type:'tool_execution_end',toolName:'webhelm_exec',toolCallId:'a',isError:false,result:{content:[{type:'text',text:JSON.stringify({ok:true,stdout:'observed connector'})}]}};
 const value={status:'probe_required',phase:'probe',message:'Verify through Neo'};
 const final={type:'message_end',message:{role:'assistant',stopReason:'stop',content:[{type:'text',text:JSON.stringify(value)}]}};
 const settled={type:'agent_settled',aborted:false};
 assert.deepEqual(parseRecovery([start,end,final,settled]),value);
 assert.throws(()=>parseRecovery([final,settled]));
 assert.throws(()=>parseRecovery([start,end,final]));
 assert.throws(()=>parseRecovery([start,end,{...start,toolCallId:'b'},final,settled]));
 assert.throws(()=>parseRecovery([start,{...end,isError:true},final,settled]));
 assert.throws(()=>parseRecovery([start,end,{...final,message:{...final.message,content:[{type:'text',text:'{"status":"verified","phase":"probe","message":"no"}'}]}},settled]));
});
test('JS runner fixes CLI argv and Session; code is passed unchanged on stdin',async()=>{
 const d=await fs.mkdtemp(path.join(os.tmpdir(),'neo-js-test-'));
 const prev=process.env.WEBHELM_HEALAGENT_SESSION_ID,prevToken=process.env.NEO_SETUP_MODEL_TOKEN;
 process.env.WEBHELM_HEALAGENT_SESSION_ID='test-session';
 process.env.NEO_SETUP_MODEL_TOKEN='fixture-only';
 try{
  const cli=path.join(d,'fixture.mjs');
  await fs.writeFile(cli,'#!/usr/bin/env node\nlet s="";for await(const c of process.stdin)s+=c;console.log(JSON.stringify({ok:process.argv.slice(2).join(" ")==="session exec test-session"&&!process.env.NEO_SETUP_MODEL_TOKEN,stdout:s}));\n',{mode:0o700});
  const code='console.log(await js("document.title"));\nawait wait(0.1);';
  assert.deepEqual(await executeSessionJS(cli,'test-session',code),{ok:true,stdout:code});
  await assert.rejects(executeSessionJS(cli,'another-session',code));
  await assert.rejects(executeSessionJS(cli,'test-session','a'.repeat(12001)));
  await assert.rejects(executeSessionJS(cli,'test-session',' '));
 }finally{
  if(prev===undefined)delete process.env.WEBHELM_HEALAGENT_SESSION_ID;else process.env.WEBHELM_HEALAGENT_SESSION_ID=prev;
  if(prevToken===undefined)delete process.env.NEO_SETUP_MODEL_TOKEN;else process.env.NEO_SETUP_MODEL_TOKEN=prevToken;
  await fs.rm(d,{recursive:true,force:true});
 }
});

test('native read canonicalizes Skill paths and rejects escape, non-docs and unrelated context',async()=>{
 const d=await fs.mkdtemp(path.join(os.tmpdir(),'neo-read-test-'));
 try{
  const root=path.join(d,'webhelm'),context=path.join(d,'setup-context.md'),outside=path.join(d,'private.md');
  await fs.mkdir(root);
  for(const f of [path.join(root,'SKILL.md'),path.join(root,'script.js'),context,outside])await fs.writeFile(f,'fixture');
  await fs.symlink(outside,path.join(root,'escape.md'));
  assert.equal(await allowedReadPath(root,context,path.join(root,'SKILL.md')),await fs.realpath(path.join(root,'SKILL.md')));
  assert.equal(await allowedReadPath(root,context,context),await fs.realpath(context));
  assert.equal(await allowedReadPath(root,context,'SKILL.md'),await fs.realpath(path.join(root,'SKILL.md')));
  assert.equal(await allowedReadPath(root,context,'setup-context.md'),await fs.realpath(context));
  for(const f of [outside,path.join(root,'..','private.md'),path.join(root,'escape.md'),path.join(root,'script.js'),root])await assert.rejects(allowedReadPath(root,context,f));
 }finally{await fs.rm(d,{recursive:true,force:true})}
});

test('current Official Action requests URL review without changing binary status',()=>{
 assert.equal(requiresURLReviewBeforeProbe({status:'probe_required',phase:'probe',url_review_required:true,message:'Update MCP URL'}),true);
 for(const value of [
  {status:'probe_required',phase:'probe'},
  {status:'probe_required',phase:'probe',url_review_required:false,message:'old'},
  {status:'waiting_user',phase:'connector',url_review_required:true,message:'old'},
  null])assert.equal(requiresURLReviewBeforeProbe(value),false);
});
test('updated MCP URL handoff still requires actual remote tool proof',()=>{
 assert.equal(needsFinalProbeAfterHandoff({status:'waiting_user',phase:'connector'}),true);
 for(const result of [
  {status:'waiting_user',phase:'authorization'},
  {status:'probe_required',phase:'probe'},
  {status:'unsupported',phase:'unsupported'},
  undefined])assert.equal(needsFinalProbeAfterHandoff(result),false);
});
test('AI connector name is a validated configuration input, not hardcoded',()=>{
 for(const name of ['neo','neo-new','neo_dev'])assert.equal(connectorNameFromConfig(name),name);
 for(const name of ['',undefined,'Neo',' bad','neo/new','a'.repeat(64)])assert.throws(()=>connectorNameFromConfig(name));
});

test('Neo setup accepts composed HealAgent prompts and minimizes model context',async()=>{
 const {setupPromptContext}=await import('../../Resources/Scripts/neo-setup-evidence.mjs');
 const config=setupHealagentTemplate('/path with spaces/node','/path/adapter.mjs');
 assert.match(config.template,/--system-prompt "\{system_prompt\}"/);
 assert.match(config.template,/--user-prompt "\{user_prompt\}"/);
 const payload={protocol:'webhelm.healagent.v1',instructions:'Use the existing Session.',input:{endpoint:'https://neo.example/mcp',connector_name:'neo'},platform:'chatgpt',action:'neo_setup',metadata:{output:{type:'object'}},source:'PRIVATE_SOURCE',logs:['PRIVATE_LOG']};
 const system='Mandatory WebHelm HealAgent contract: '+payload.instructions;
 const user=config.instructions+'\n\nCurrent Action context (JSON):\n'+JSON.stringify(payload);
 const result=setupPromptContext(['--system-prompt',system,'--user-prompt',user]);
 assert.deepEqual(result.payload,payload);
 assert.equal(result.systemPrompt,system);
 assert.match(result.contextText,/"connector_name": "neo"/);
 assert.match(result.contextText,/Continue actual setup/);
 assert.doesNotMatch(result.contextText,/PRIVATE_SOURCE|PRIVATE_LOG/);
 assert.throws(()=>setupPromptContext(['--system-prompt','custom only','--user-prompt',user]));
 assert.throws(()=>setupPromptContext(['--system-prompt',system,'--user-prompt','invalid']));
});
