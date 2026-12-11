import test from 'node:test';
import assert from 'node:assert/strict';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {fileURLToPath} from 'node:url';
import {setupHealagentTemplate,requestedPlatform,setupStartURL,providerStartURL,selectedPlatform,validateSetupReceipt,supportsPilot,connectorNameFromConfig,validateSetupCatalog,setupCatalogPayload,setupCatalogBridgeCode,catalogAfterSetup,autoRebindMode} from '../../Resources/Scripts/neo-connect-ai.mjs';
test('every platform enters via the one Neo.app-driven /setup page',()=>{
 for(const p of ['chatgpt','grok','claude','gemini']){
  assert.equal(requestedPlatform(p),p);
  assert.equal(setupStartURL(p),'https://neo.qili2.com/setup/?platform='+p);
 }
 assert.equal(requestedPlatform(''),null);
 assert.equal(requestedPlatform(undefined),null);
 assert.equal(setupStartURL(requestedPlatform('')),'https://neo.qili2.com/setup/');
 assert.equal(setupStartURL('future_provider'),'https://neo.qili2.com/setup/?platform=future_provider');
 assert.equal(providerStartURL('chatgpt'),'https://chatgpt.com/');
 assert.equal(providerStartURL('future_provider'),null);
 for(const invalid of ['Grok','__proto__','https://grok.com','claude?login','../evil'])
  assert.throws(()=>requestedPlatform(invalid),/Unsupported/);
});
test('only native validated Official Actions populate /setup, with bool connection states',()=>{
 const platforms=validateSetupCatalog({version:1,platforms:[
  {id:'chatgpt',title:'ChatGPT',connected:true},
  {id:'claude',title:'Claude',connected:false}
 ]});
 assert.equal(platforms[0].state,'connected');
 assert.equal(platforms[1].state,'not_verified');
 const payload=setupCatalogPayload(platforms,{selected:'chatgpt',phase:'ready'});
 assert.equal(payload.platforms.length,2);
 assert.equal(payload.platforms[0].connected,true);
 assert.equal(payload.protocol,'neo.setup.catalog.v1');
 const script=setupCatalogBridgeCode(payload);
 assert.match(script,/neo:setup-catalog/);
 assert.match(script,/neoSetupReady/);
 assert.doesNotMatch(script,/neo\.qili2\.com\/mcp|operator\.token/);
 for(const bad of [
  {version:1,platforms:[{id:'z',title:'Z.ai',connected:'true'}]},
  {version:1,platforms:[{id:'chatgpt',title:'ChatGPT',connected:true},
   {id:'chatgpt',title:'Duplicate',connected:false}]},
  {version:1,platforms:[{id:'__proto__',title:'unsafe',connected:false}]},
  {version:1,platforms:[{id:'chatgpt',title:'',connected:false}]},
 ]){
  assert.throws(()=>validateSetupCatalog(bad));
 }
 assert.throws(()=>setupCatalogPayload(platforms,{selected:'not_installed'}),/not in/);
});
test('the current setup stage is displayed without creating a false Connected state',()=>{
 const catalog=[
  {id:'chatgpt',title:'ChatGPT',connected:false,state:'not_verified'},
  {id:'claude',title:'Claude',connected:true,state:'connected'}
 ];
 const pending=catalogAfterSetup(catalog,'chatgpt',{mcp_ready:null,setup_stage:'authorization_required'});
 assert.deepEqual(pending[0],{id:'chatgpt',title:'ChatGPT',connected:false,state:'authorization_required'});
 assert.equal(pending[1].state,'connected');
 const verified=catalogAfterSetup(pending,'chatgpt',{mcp_ready:true,setup_stage:'connected'});
 assert.equal(verified[0].connected,true);
 assert.equal(verified[0].state,'connected');
 assert.equal(catalog[0].state,'not_verified');
 assert.throws(()=>catalogAfterSetup(catalog,'chatgpt',{mcp_ready:null,setup_stage:'connected'}));
 const downgraded=catalogAfterSetup(verified,'chatgpt',{mcp_ready:false,setup_stage:'authorization_required'});
 assert.equal(downgraded[0].connected,false);
 assert.equal(downgraded[0].state,'authorization_required');
});

test('only explicit selector result determines platform',()=>{
 for(const p of ['chatgpt','grok','claude','gemini','z'])assert.equal(selectedPlatform('https://neo.qili2.com/setup/?platform='+p),p);
 for(const u of ['https://accounts.google.com/','https://chatgpt.com/','https://evil.example/setup/?platform=chatgpt','https://neo.qili2.com/setup/?platform=chatgpt&platform=grok','https://neo.qili2.com/setup/?platform=__proto__'])assert.equal(selectedPlatform(u),null);
});
test('only the new typed setup receipt can establish readiness',()=>{
 const ready={status:'ready',connector_name:'neo',mcp_ready:true,message:'Verified through real MCP challenge'};
 assert.deepEqual(validateSetupReceipt(ready,'neo'),ready);
 assert.equal(validateSetupReceipt({...ready,setup_stage:'connected'},'neo').setup_stage,'connected');
 assert.throws(()=>validateSetupReceipt({...ready,setup_stage:'unauthorized_access'},'neo'));
 assert.throws(()=>validateSetupReceipt({...ready,mcp_ready:null,setup_stage:'connected',status:'probe_required',message:'incomplete'},'neo'));
 assert.throws(()=>validateSetupReceipt({...ready,setup_stage:'authorization_required'},'neo'));
 assert.equal(validateSetupReceipt({...ready,message:'MCP proof verified'},'neo').mcp_ready,true);
 assert.throws(()=>validateSetupReceipt({...ready,message:''},'neo'));
 assert.equal(validateSetupReceipt({...ready,status:'failed',message:'Connector failed'},'neo').mcp_ready,true);
 assert.equal(validateSetupReceipt({...ready,status:'waiting_user',message:'Consent required'},'neo').status,'waiting_user');
 assert.equal(validateSetupReceipt({...ready,status:'probe_required',message:'Remove obsolete connector'},'neo').status,'probe_required');
 for(const bad of [
  {status:'verified'}, {...ready,connector_name:'other'}, {...ready,mcp_ready:false},
  {...ready,mcp_ready:'true'}
 ])assert.throws(()=>validateSetupReceipt(bad,'neo'));
});
test('profile checks reject the legacy ABI and untrusted Actions',()=>{
 const setup={platform:'claude',name:'setup-neo',source:'Official',fields:{endpoint:{},connector_name:{}},output:{required:['status','connector_name','mcp_ready','message']}};
 const status={platform:'claude',name:'status-neo',source:'Official',fields:{connector_name:{}}};
 assert.equal(supportsPilot(setup,status,'claude'),true);
 assert.equal(supportsPilot(setup,{...status,fields:{connector_name:{},endpoint:{}}},'claude'),false);
 assert.equal(supportsPilot({...setup,source:'Local'},status,'claude'),false);
 assert.equal(supportsPilot({...setup,name:'setup_neo'},status,'claude'),false);
 assert.equal(supportsPilot({...setup,output:{required:['status','message']}},status,'claude'),false);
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

test('AI connector name is a validated configuration input, not hardcoded',()=>{
 for(const name of ['neo','neo-new','neo_dev'])assert.equal(connectorNameFromConfig(name),name);
 for(const name of ['',undefined,'Neo',' bad','neo/new','a'.repeat(64)])assert.throws(()=>connectorNameFromConfig(name));
});

test('Neo setup accepts composed HealAgent prompts and minimizes model context',async()=>{
 const {setupPromptContext}=await import('../../Resources/Scripts/neo-setup-evidence.mjs');
 const config=setupHealagentTemplate('/path with spaces/node','/path/adapter.mjs');
 assert.match(config.template,/--system-prompt "\{system_prompt\}"/);
 assert.match(config.template,/--user-prompt "\{user_prompt\}"/);
 const payload={protocol:'webhelm.healagent.v1',instructions:'Use the existing Session.',input:{endpoint:'https://neo.example/mcp',connector_name:'neo'},platform:'chatgpt',action:'setup-neo',metadata:{output:{type:'object'}},source:'PRIVATE_SOURCE',logs:['PRIVATE_LOG']};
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

test('coordinator uses canonical setup Action and never launches its own probe',async()=>{
 const d=await fs.mkdtemp(path.join(os.tmpdir(),'neo-coordinator-test-'));
 try{
  const fake=path.join(d,'webhelm.mjs'),log=path.join(d,'calls.jsonl');
  await fs.writeFile(fake,`#!/usr/bin/env node
import fs from 'node:fs';
const a=process.argv.slice(2),mode=process.env.FIXTURE_MODE;
fs.appendFileSync(process.env.FIXTURE_LOG,JSON.stringify(a)+'\\n');
let result;
if(a[0]==='platform'&&a[1]==='profile'){
 const name=a[3];
 result={platform:a[2],name,source:'Official',fields:name==='setup-neo'?{endpoint:{},connector_name:{}}:mode==='legacy'?{endpoint:{},connector_name:{}}:{connector_name:{}},output:{required:['status','connector_name','mcp_ready','message']}};
}else if(a[0]==='session'&&a[1]==='start')result={session_id:'fixture-session'};
else if(a[0]==='session'&&a[1]==='exec'){
 const body=fs.readFileSync(a[a.indexOf('--code-file')+1],'utf8');
 if(body.includes('neoSetupReady ==='))result={stdout:'true'};
 else if(body.includes('neo:setup-catalog'))result={stdout:JSON.stringify({ok:true,count:1})};
 else if(body.includes('page_info'))result={stdout:JSON.stringify({url:mode==='moved-preview'?'https://example.invalid/':'https://neo.qili2.com/setup/?platform=chatgpt'})};
 else result={stdout:'true'};
}
else if(a[0]==='session'&&a[1]==='stop')result={ok:true};
else if(a[0]==='platform'&&a[1]==='run'&&a[3]==='setup-neo'){
 const config=JSON.parse(fs.readFileSync(a[a.indexOf('--config')+1],'utf8'));
 if(JSON.stringify(config)!==JSON.stringify({endpoint:'https://neo.example/mcp',connector_name:'neo'}))process.exit(9);
 result={result:{value:mode==='bad-receipt'?{status:'verified'}:mode.startsWith('needs-review')?{status:'waiting_user',connector_name:'neo',mcp_ready:null,setup_stage:'authorization_required',message:'Existing connector URL differs; review before replacing.'}:{status:'ready',connector_name:'neo',mcp_ready:true,message:'MCP proof verified'}}};
}else process.exit(8);
console.log(JSON.stringify(result));
`,{mode:0o700});
  const script=fileURLToPath(new URL('../../Resources/Scripts/neo-connect-ai.mjs',import.meta.url));
  const run=async (mode,preview='',automatic=false)=>{
   await fs.writeFile(log,'');
   const env={...process.env,NEO_SETUP_WEBHELM_BIN:fake,FIXTURE_MODE:mode,FIXTURE_LOG:log,NEO_SETUP_STATE_DIR:path.join(d,'state-'+mode)};
   const catalogFile=path.join(d,'native-catalog.json');
   await fs.writeFile(catalogFile,JSON.stringify({version:1,platforms:[
     {id:'chatgpt',title:'ChatGPT',connected:false}
   ]}));
   return promisify(execFile)(process.execPath,[script,'https://neo.example/mcp','neo','chatgpt',catalogFile,preview,automatic?'--auto-rebind':''],{env});
  };
  const calls=async()=> (await fs.readFile(log,'utf8')).trim().split('\n').map(JSON.parse);
  const good=await run('ready');
  const {run_id,...receipt}=JSON.parse(good.stdout);
  assert.match(run_id,/^[a-f0-9]{32}$/);
  assert.deepEqual(receipt,{status:'ready',platform:'chatgpt',connector_name:'neo',mcp_ready:true,message:'MCP proof verified'});
  const invoked=(await calls()).map(a=>a.slice(0,2).join(' '));
  assert.equal(invoked[0],'platform profile');
  assert.equal(invoked[1],'platform profile');
  assert.equal(invoked[2],'session start');
  assert.ok(invoked.filter(x=>x==='session exec').length>=5);
  assert.ok(invoked.includes('platform run'));
  assert.equal(invoked.at(-1),'session stop');
  assert.equal((await calls())[2].at(-1),'https://neo.qili2.com/setup/?platform=chatgpt');
  await assert.rejects(run('auto-visible-preview','1234567890abcdef',true),
    /cannot reuse a visible setup preview/);
  const automatic=JSON.parse((await run('automatic','',true)).stdout);
  assert.equal(automatic.status,'ready');
  assert.equal(automatic.mcp_ready,true);
  const autoCalls=await calls();
  assert.equal(autoCalls.filter(a=>a[0]==='session'&&a[1]==='start').length,1);
  assert.equal(autoCalls.find(a=>a[0]==='session'&&a[1]==='start').at(-1),
      'https://chatgpt.com/');
  assert.equal(autoCalls.filter(a=>a[0]==='session'&&a[1]==='exec').length,0,
      'auto-rotation must not activate a tab, show setup UI, or navigate');
  assert.equal(autoCalls.filter(a=>a[0]==='platform'&&a[1]==='run').length,1);
  assert.equal(autoCalls.at(-1)[1],'stop');
  // A provider requiring OAuth remains explicitly unverified.
  const manualReview=JSON.parse((await run('needs-review-automatic','',true)).stdout);
  assert.equal(manualReview.status,'probe_required');
  assert.equal(manualReview.mcp_ready,null);
  assert.equal(manualReview.setup_stage,'authorization_required');
  assert.equal((await calls()).filter(a=>a[0]==='session'&&a[1]==='exec').length,0);
  await assert.rejects(run('legacy'),/do not yet support/);
  assert.equal((await calls()).length,2);
  const review=JSON.parse((await run('needs-review')).stdout);
  assert.equal(review.status,'probe_required');
  assert.equal(review.mcp_ready,null);
  assert.equal(review.setup_stage,'authorization_required');
  assert.match(review.message,/URL differs/);
  const reviewCalls=await calls();
  assert.equal(reviewCalls.filter(a=>a[0]==='platform'&&a[1]==='run').length,1);
  assert.equal(reviewCalls.some(a=>a[1]==='ask-user'),false);
  assert.equal(reviewCalls.at(-1)[1],'stop');
  const adopted=JSON.parse((await run('adopted','1234567890abcdef')).stdout);
  assert.equal(adopted.status,'ready');
  const adoptedCalls=await calls();
  assert.equal(adoptedCalls.some(a=>a[0]==='session'&&a[1]==='start'),false);
  assert.ok(adoptedCalls.some(a=>a[0]==='platform'&&a[1]==='run'&&a.includes('1234567890abcdef')));
  assert.equal(adoptedCalls.at(-1)[2],'1234567890abcdef');
  await assert.rejects(run('invalid-preview','another-session'),/Invalid native setup preview/);
  await assert.rejects(run('moved-preview','1234567890abcdef'),/Setup preview navigated away/);
  assert.equal((await calls()).some(a=>a[0]==='platform'&&a[1]==='run'),false);
  assert.equal((await calls()).at(-1)[2],'1234567890abcdef');
  await assert.rejects(run('bad-receipt'),/incompatible receipt/);
  assert.equal((await calls()).at(-1)[1],'stop');
 }finally{await fs.rm(d,{recursive:true,force:true});}
});

import {managedSetup,acknowledgeSetup} from '../../Resources/Scripts/neo-connect-ai.mjs';
test('one coordinator, concurrent reattach and durable receipt acknowledgement',async()=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'neo-managed-test-'));
 try{
  let starts=0,finish;
  const done=new Promise(r=>finish=r);
  const args={root,endpoint:'https://neo.example/mcp',name:'neo',requested:'chatgpt',
    run:async()=>{starts++;await done;return {status:'ready',platform:'chatgpt',connector_name:'neo',mcp_ready:true,bootstrap:'configured'}}};
  const first=managedSetup(args);
  while(!starts)await new Promise(r=>setTimeout(r,10));
  const second=managedSetup({...args,run:async()=>assert.fail('duplicate setup')});
  finish();
  const a=await first,b=await second;
  assert.deepEqual(a,b);assert.equal(starts,1);
  const recovered=await managedSetup({...args,run:async()=>assert.fail('receipt replay only')});
  assert.deepEqual(recovered,a);
  assert.equal(await acknowledgeSetup(a.run_id,{root}),true);
  assert.equal(await acknowledgeSetup(a.run_id,{root}),false);
 }finally{await fs.rm(root,{recursive:true,force:true})}
});
test('cancel signals the original run without a second Action',async()=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'neo-cancel-test-'));
 try{
  let started=false;
  const controller=new AbortController();
  const p=managedSetup({root,endpoint:'https://neo.example/mcp',name:'neo',signal:controller.signal,run:async signal=>{
    started=true;
    await new Promise((resolve,reject)=>signal.addEventListener('abort',()=>reject(Error('cancelled')),{once:true}));
  }});
  while(!started)await new Promise(r=>setTimeout(r,10));
  controller.abort();
  await assert.rejects(p,/cancelled/);
  assert.equal(await fs.stat(path.join(root,'active.json')).catch(()=>null),null);
 }finally{await fs.rm(root,{recursive:true,force:true})}
});

test('automatic URL rebind mode is opt-in and requires a selected provider',()=>{
 const args=['node','neo-connect-ai.mjs','https://my.example.com/mcp','neo','chatgpt','/tmp/catalog','','--auto-rebind'];
 assert.equal(autoRebindMode(args),true);
 assert.equal(autoRebindMode([...args.slice(0,7),'']),false);
 assert.throws(()=>autoRebindMode([...args.slice(0,4),'','/tmp/catalog','','--auto-rebind']));
 assert.throws(()=>autoRebindMode([...args.slice(0,4),'bad platform','/tmp/catalog','','--auto-rebind']));
});
