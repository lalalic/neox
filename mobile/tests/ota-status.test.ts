import {test} from 'node:test';
import assert from 'node:assert/strict';
import {checkSignedUpdate,updatePresentation,updateMessage,runningVersion,type UpdateClient,type UpdatePhase} from '../src/connector/updateModel.ts';
import {neoPersonalURLs,personalServiceURLs,neoPublicServices,servicePolicy} from '../src/config/services.ts';
import {probeUpdateService} from '../src/services/updateService.ts';

const idle={
  isUpdatePending:false,isChecking:false,isDownloading:false,isRestarting:false,
  isStartupProcedureRunning:false,
};
const client:UpdateClient={
  isEnabled:true,
  async checkForUpdateAsync(){return {isAvailable:true,isRollBackToEmbedded:false};},
  async fetchUpdateAsync(){return {isNew:true,isRollBackToEmbedded:false};},
};
const available=(reason:string)=>async()=>({isAvailable:false,isRollBackToEmbedded:false,reason});

test('only a real verified fetch exposes Restart, never a check or an empty fetch',async()=>{
  const states:UpdatePhase[]=[];
  const phase=await checkSignedUpdate(client,state=>states.push(state));
  assert.deepEqual(states,['checking','downloading']);
  assert.equal(phase,'ready');
  assert.equal(updatePresentation(true,idle,phase).ready,true);
  assert.equal(await checkSignedUpdate({...client,fetchUpdateAsync:async()=>({isNew:false,isRollBackToEmbedded:false})},()=>{}),'unchanged');
  assert.equal(updatePresentation(true,idle,'unchanged').ready,false);
});

test('disabled and rejected updates never fetch or masquerade as installed',async()=>{
  let count=0;
  const unavailable={...client,fetchUpdateAsync:async()=>{count++;throw Error('Must not download');}};
  assert.equal(await checkSignedUpdate({...unavailable,isEnabled:false},()=>{}),'disabled');
  for (const [reason,phase] of [
    ['noUpdateAvailableOnServer','current'],['updatePreviouslyFailed','previousFailure'],
    ['updateRejectedBySelectionPolicy','rejected'],['rollbackNoEmbeddedConfiguration','rejected'],
  ]) {
    assert.equal(await checkSignedUpdate({...unavailable,checkForUpdateAsync:available(reason)},()=>{}),phase);
  }
  assert.equal(count,0);
  assert.equal(updatePresentation(false,{...idle,isUpdatePending:true},'ready').ready,false);
});

test('signed rollback to the embedded app needs an explicit restart',async()=>{
  const result=await checkSignedUpdate({...client,
    checkForUpdateAsync:async()=>({isAvailable:false,isRollBackToEmbedded:true}),
    fetchUpdateAsync:async()=>({isNew:false,isRollBackToEmbedded:true}),
  },()=>{});
  assert.equal(result,'rollback');
  const restored=updatePresentation(true,{...idle,isUpdatePending:true,downloadedUpdate:{type:'rollback'}},'idle');
  assert.equal(restored.phase,'rollback');
  assert.equal(restored.ready,true);
});

test('native startup and remounted Connector restore pending state without a duplicate check',()=>{
  assert.equal(updatePresentation(true,{...idle,isStartupProcedureRunning:true},'idle').busy,true);
  assert.equal(updatePresentation(true,{...idle,isDownloading:true},'idle').phase,'downloading');
  const pending={...idle,isUpdatePending:true};
  for(const local of ['idle','current','unchanged'] as const){
    const ui=updatePresentation(true,pending,local);
    assert.equal(ui.ready,true);
    assert.equal(ui.phase,'ready');
  }
  const error=updatePresentation(true,pending,'restartFailed');
  assert.equal(error.ready,true);
  assert.equal(error.phase,'restartFailed');
});

test('all failure surfaces redact the error text and distinguish signature failures',async()=>{
  const error=Error('certificate mismatch at https://test.invalid/secret?token=private');
  const failed=await checkSignedUpdate({...client,fetchUpdateAsync:async()=>{throw error;}},()=>{});
  assert.equal(failed,'signature');
  assert.doesNotMatch(updateMessage[failed],/secret|private|https/);
  assert.equal(updatePresentation(true,{...idle,downloadError:error},'idle').phase,'signature');
  assert.equal(updatePresentation(true,{...idle,checkError:Error('network')},'idle').phase,'failed');
});

test('JS origin config is coherent and actually drives the optional unauthenticated probe',async()=>{
  const endpoints=personalServiceURLs('https://candidate.example.test');
  assert.equal(endpoints.mobileOTAManifest,endpoints.origin+'/ota/v1/apps/neo-mobile/manifest');
  assert.equal(endpoints.personalMCP,endpoints.origin+'/mcp');
  assert.notEqual(endpoints.mobileOTAHealth,neoPersonalURLs.mobileOTAHealth);
  for(const bad of ['http://invalid.test','https://x.test:443','https://user@x.test','https://a.test/foo','https://a.test?k=secret','https://a.test#fragment']){
    assert.throws(()=>personalServiceURLs(bad));
  }
  let captured:RequestInit|undefined;
  let target='';
  const result=await probeUpdateService(async(url,options)=>{
    captured=options;
    target=url;
    return {ok:true,url,json:async()=>({status:'ok',owner:'neo-personal'})};
  },endpoints);
  assert.equal(result,'reachable');
  assert.equal(target,endpoints.mobileOTAHealth);
  assert.equal(captured?.method,'GET');
  assert.equal(captured?.credentials,'omit');
  assert.equal(captured?.redirect,'error');
  assert.deepEqual(captured?.headers,{Accept:'application/json'});
});

test('misrouted, malformed, redirected and timed-out service checks do not report success',async()=>{
  assert.equal(await probeUpdateService(async url=>({ok:true,url,json:async()=>({status:'ok',owner:'other'})})),'unexpected');
  assert.equal(await probeUpdateService(async()=>({ok:true,url:'https://elsewhere.invalid/',json:async()=>({status:'ok',owner:'neo-personal'})})),'unexpected');
  assert.equal(await probeUpdateService(async()=>{throw new Error('unavailable');}),'unavailable');
  assert.equal(await probeUpdateService(async(_url,options)=>new Promise((_resolve,reject)=>{
    options.signal?.addEventListener('abort',()=>reject(new Error('timeout')));
  }),neoPersonalURLs,2),'unavailable');
});

test('OTA-owned public service registry carries no secret or native override',()=>{
  assert.equal(neoPublicServices.website,'https://neo.qili2.com/');
  assert.equal(neoPublicServices.setupHelp,'https://neo.qili2.com/setup');
  assert.equal(servicePolicy.publicHealthTimeoutMs,6000);
  assert.equal(Object.isFrozen(neoPublicServices),true);
  assert.equal(Object.isFrozen(neoPersonalURLs),true);
  for(const key of Object.keys(neoPublicServices)) assert.match(neoPublicServices[key as keyof typeof neoPublicServices],/^https:\/\//);
});

test('version shows the running UI in local time, never a release ID or pending update',()=>{
  const original=process.env.TZ;
  try {
    process.env.TZ='America/Toronto';
    const info={runtimeVersion:'neo-mobile-native-7',updateId:'e1c4e239-86ec-45b6-aeed-688df289d0a9',
      createdAt:new Date('2026-12-14T02:03:04Z'),isEmbeddedLaunch:false,isEnabled:true};
    assert.deepEqual(runningVersion(info),{native:'neo-mobile-native-7',ui:'2026-12-13 21:03:04'});
    assert.equal(runningVersion({...info,createdAt:new Date('2026-07-14T02:03:04Z')}).ui,'2026-07-13 22:03:04');
    assert.equal(runningVersion({...info,isEmbeddedLaunch:true}).ui,'Built-in');
    assert.equal(runningVersion({...info,createdAt:null}).ui,'Unavailable');
    assert.equal(runningVersion({...info,createdAt:new Date('invalid')}).ui,'Unavailable');
    assert.deepEqual(runningVersion({runtimeVersion:null,createdAt:null,isEmbeddedLaunch:false,isEnabled:false}),
      {native:'Unavailable',ui:'Unavailable'});
  } finally {
    if(original===undefined) delete process.env.TZ;
    else process.env.TZ=original;
  }
});
