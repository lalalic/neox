import {test} from 'node:test';
import assert from 'node:assert/strict';
import {pairedREST,PairedRESTError,type RESTTransport} from '../src/services/pairedREST.ts';
import {dotAgents,dotThread,dotTuple,dotComposerPlaceholder,firstSpokenReply} from '../src/chat/dots.ts';
const session='01234567-1234-1234-1234-012345678901';

test('REST carries typed server actions only; URLs, queries and nested paths never reach Swift',async()=>{
 const calls:unknown[][]=[];
 const transport:RESTTransport=async(...args)=>{calls.push(args);return '{"code":"012345"}';};
 assert.deepEqual(await pairedREST(transport,session,{route:'/get-code',method:'POST'}),{code:'012345'});
 assert.deepEqual(calls,[[session,'POST','/get-code','{}']]);
 for(const route of ['https://example.invalid/get-code','//example.invalid','/../get-code','/get-code?token=x',
                     '/mcp/tools','/get-code\n','/%67et-code','/get-code#abc']){
  await assert.rejects(pairedREST(transport,session,{route,method:'POST'}),e=>e instanceof PairedRESTError&&e.status===400);
 }
 await assert.rejects(pairedREST(transport,session,{route:'/get-code',method:'GET'},{secret:'no'}));
 assert.equal(calls.length,1);
});

test('REST status is preserved without server error bodies or native credentials',async()=>{
 const transport:RESTTransport=async()=>{throw Object.assign(Error('unrelated native detail'),{code:'403'});};
 await assert.rejects(pairedREST(transport,session,{route:'/dots-agents',method:'GET'}),
  e=>e instanceof PairedRESTError&&e.status===403&&!e.message.includes('detail'));
});

test('Dots requires an exact selected slot and generation; one seat reply cannot populate another',()=>{
 const a={id:'a'.repeat(48),slot:1,generation:2,title:'Research',state:'waiting',mode:'chat' as const};
 const b={id:'b'.repeat(48),slot:2,generation:3,title:'Review',state:'working',mode:'chat' as const};
 assert.deepEqual(dotAgents({agents:[a,b,{id:'invalid'}]}),[a,b]);
 assert.deepEqual(dotTuple(b),{seatId:b.id,slot:2,generation:3});
 const record={agent:b,messages:[{id:'c'.repeat(48),role:'assistant',kind:'question',text:'Question?',at:'2026-12-18T15:00:00Z'}],
  pending:{id:'e'.repeat(48)},canSteer:false};
 assert.equal(dotThread(record,a),null);
 assert.equal(dotThread(record,{...b,generation:4}),null);
 assert.equal(dotThread(record,b)?.items[0].text,'Question?');
 assert.equal(dotThread(record,b)?.questionId,'e'.repeat(48));
});

test('Neos shows web-compatible state in the input placeholder',()=>{
 const a={id:'a'.repeat(48),slot:1,generation:1,title:'Research',state:'waiting',mode:'chat' as const};
 const base={agent:a,items:[],questionId:null,canSteer:false,status:''};
 assert.equal(dotComposerPlaceholder(null,false,''),'Loading conversation…');
 assert.equal(dotComposerPlaceholder({...base,questionId:'e'.repeat(48)},false,''),'Answer neo');
 assert.equal(dotComposerPlaceholder({...base,canSteer:true},false,''),'Working, steer neo');
 assert.equal(dotComposerPlaceholder(base,false,''),'Neo unavailable');
 assert.equal(dotComposerPlaceholder(base,true,''),'Sending…');
 assert.equal(dotComposerPlaceholder(base,false,'Try again.'),'Try again.');
});

test('spoken reply waits for this sent message in the selected transcript',()=>{
 const row=(id:string,kind:'owner'|'report',text:string)=>({id,kind,text,at:'',dateLabel:'',source:null});
 const original=row('original','report','Old report');
 const ours=row('ours','owner','Spoken text');
 const next=row('next','report','Reply');
 const seen=new Set(['original']);
 assert.equal(firstSpokenReply([original,next],seen,'Spoken text'),null);
 assert.equal(firstSpokenReply([original,next,ours],seen,'Spoken text'),null);
 assert.equal(firstSpokenReply([original,ours,next],seen,'Spoken text'),'Reply');
 assert.equal(firstSpokenReply([original,ours,{...ours,id:'duplicate'},next],seen,'Spoken text'),null);
});
