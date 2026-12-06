import test from 'node:test';
import assert from 'node:assert/strict';
import {selectedPlatform,hasProbe} from '../../Resources/Scripts/neo-connect-ai.mjs';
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

import {parseRecovery} from '../../Resources/Scripts/neo-setup-evidence.mjs';
test('recovery requires observed local tool receipt and does not claim connection',()=>{
 const start={type:'tool_execution_start',toolName:'neo_setup_browser'};
 const end={type:'tool_execution_end',toolName:'neo_setup_browser',isError:false,result:{content:[{type:'text',text:JSON.stringify({origin:'https://chatgpt.com',path:'settings',controls:['neo']})}]}};
 const modelError={type:'message_end',message:{role:'assistant',stopReason:'error'}};
 assert.equal(parseRecovery([start,end,modelError]).status,'probe_required');
 assert.throws(()=>parseRecovery([modelError]));
 assert.throws(()=>parseRecovery([start,end,start,modelError]));
 assert.throws(()=>parseRecovery([start,{...end,isError:true},modelError]));
});
