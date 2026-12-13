import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash,createSign,randomUUID} from 'node:crypto';
import {mkdtemp,mkdir,readFile,writeFile,copyFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync,spawnSync} from 'node:child_process';
import {startPersonalOTA} from './server.mjs';

async function fixture(t) {
  const dir=await mkdtemp(join(tmpdir(),'personal-ota-lifecycle-'));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  const origin='https://updates.example.com',app='example-app',runtimeVersion='native-7',channel='staging';
  const dataRoot=join(dir,'data'),secretsRoot=join(dir,'secrets');
  const current=join(secretsRoot,'apps',app),archive=join(secretsRoot,'retired','old-signer');
  const storage=join(dataRoot,'apps',app),base=join(storage,'channels',runtimeVersion,channel);
  for(const keyDir of [current,archive]){
    await mkdir(keyDir,{recursive:true});
    execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','7',
      '-subj','/CN=Test','-keyout',join(keyDir,'key.pem'),'-out',join(keyDir,'cert.pem')],{stdio:'ignore'});
  }
  const token='fixture'.repeat(8);
  await writeFile(join(current,'publisher-token'),token);
  const server=startPersonalOTA({dataRoot,secretsRoot,origin});
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>new Promise(resolve=>server.close(resolve)));
  const path='/ota/v1/apps/'+app,local='http://127.0.0.1:'+server.address().port+path;
  const scope={platform:'ios',runtimeVersion,channel};
  const get=()=>fetch(local+'/manifest',{headers:{'expo-platform':'ios','expo-protocol-version':'1',
    'expo-channel-name':channel,'expo-runtime-version':runtimeVersion}});
  const post=(action,body)=>fetch(local+'/admin/'+action,{method:'POST',headers:{
    authorization:'Bearer '+token,'content-type':'application/json'},body:JSON.stringify({...scope,...body})});
  const epoch=Date.now();
  const publish=async (n,id=randomUUID(),version=n)=>{
    const bytes=Buffer.from('console.log('+version+')'),hash=createHash('sha256').update(bytes).digest('base64url');
    const launchAsset={url:origin+path+'/assets/'+hash,hash,key:hash,contentType:'application/javascript'};
    const payload=JSON.stringify({id,runtimeVersion,createdAt:new Date(epoch+n*1000).toISOString(),launchAsset,assets:[]});
    const signature=createSign('RSA-SHA256').update(payload).end().sign(await readFile(join(current,'key.pem')),'base64');
    const result=await post('publish',{payload,signature,assets:[{hash,data:bytes.toString('base64')}]});
    return {id,status:result.status,asset:join(storage,'assets',hash),bytes};
  };
  const retire=(id,...flags)=>spawnSync(process.execPath,[join(import.meta.dirname,'retire-release.mjs'),
    app,runtimeVersion,channel,id,'old-signer',...flags],{encoding:'utf8',env:{...process.env,
    NEO_PERSONAL_OTA_DATA_DIR:dataRoot,NEO_PERSONAL_OTA_SECRETS_DIR:secretsRoot,NEO_PERSONAL_OTA_ORIGIN:origin}});
  return {get,post,publish,current,archive,base,retire,server};
}

test('immutable release history and no pointer switch on corrupt rollback assets', async t=>{
  const {get,post,publish}=await fixture(t);
  const one=await publish(1),two=await publish(2);
  assert.equal(one.status,201); assert.equal(two.status,201);
  assert.equal((await publish(3,one.id)).status,409);
  await writeFile(one.asset,'corrupt');
  assert.equal((await post('rollback',{releaseId:one.id})).status,503);
  assert.equal((await publish(4,randomUUID(),1)).status,503,'corrupt reused asset cannot become active');
  assert.equal((await (await get()).json()).id,two.id);
  await writeFile(one.asset,one.bytes);
  assert.equal((await post('rollback',{releaseId:one.id})).status,200);
  assert.equal((await (await get()).json()).id,one.id);
  assert.equal((await publish(1.5)).status,409,'rollback must not reset the publication watermark');
  assert.equal((await publish(3)).status,201);
});

test('only a verified, explicitly retired snapshot yields 204; a newer release remains visible',async t=>{
  const {get,publish,current,archive,base,retire}=await fixture(t);
  const {id,asset,bytes}=await publish(1);
  assert.equal(retire(id,'--apply').status,1,'cannot silence the active signing identity');
  for(const name of ['key.pem','cert.pem']){
    const replacement=await readFile(join(archive,name));
    await copyFile(join(current,name),join(archive,name));
    await writeFile(join(current,name),replacement);
  }
  assert.equal((await get()).status,503,'signature mismatch is not no-update');
  assert.equal(retire(randomUUID(),'--apply').status,1,'wrong release ID');
  const dryRun=retire(id);
  assert.equal(dryRun.status,0,dryRun.stderr);
  assert.equal((await get()).status,503,'dry run is side-effect free');
  const apply=retire(id,'--apply');
  assert.equal(apply.status,0,apply.stderr);
  const result=await get();
  assert.equal(result.status,204); assert.equal(result.headers.get('expo-protocol-version'),'1');
  assert.equal(result.headers.get('expo-signature'),null);assert.equal(await result.text(),'');
  await writeFile(asset,'invalid');
  assert.equal((await get()).status,503,'retirement cannot mask corrupt assets');
  await writeFile(asset,bytes);
  const record=join(base,'releases',id+'.json'),saved=await readFile(record,'utf8');
  await writeFile(record,saved.replace('"signature":"','"signature":"a'));
  assert.equal((await get()).status,503,'retirement cannot mask invalid signatures');
  await writeFile(record,saved);
  assert.equal((await get()).status,204);
  const newer=await publish(2);
  assert.equal(newer.status,201);assert.equal((await (await get()).json()).id,newer.id);
});

test('overlapping rollback and publish serialize; invalid snapshots never move the pointer',async t=>{
  const {get,post,publish,base,server,current}=await fixture(t);
  const first=await publish(1),second=await publish(2);
  // Gate the actual HTTP request body just after the app publisher lock is taken.
  const held=Promise.withResolvers(),resume=Promise.withResolvers();
  server.prependOnceListener('request',req=>{
    const original=req[Symbol.asyncIterator];
    req[Symbol.asyncIterator]=async function*(){
      held.resolve();await resume.promise;yield* original.call(this);
    };
  });
  const rollback=post('rollback',{releaseId:first.id});
  await held.promise;
  try{
    assert.equal((await publish(3)).status,409);
    assert.equal((await (await get()).json()).id,second.id);
  }finally{resume.resolve();}
  assert.equal((await rollback).status,200);
  assert.equal((await (await get()).json()).id,first.id);
  const valid=await publish(4);
  assert.equal(valid.status,201);
  const pointer=join(base,'active.json'),saved=await readFile(pointer,'utf8');
  const file=join(base,'releases',valid.id+'.json');
  const broken=JSON.parse(await readFile(file,'utf8'));
  broken.payload='{';
  broken.signature=createSign('RSA-SHA256').update(broken.payload).end().sign(await readFile(join(current,'key.pem')),'base64');
  await writeFile(file,JSON.stringify(broken));
  assert.equal((await get()).status,503,'even correctly signed malformed manifest JSON is invalid');
  assert.equal(await readFile(pointer,'utf8'),saved);
  await writeFile(file,'{');
  assert.equal((await get()).status,503);
  assert.equal((await post('rollback',{releaseId:valid.id})).status,503);
  assert.equal(await readFile(pointer,'utf8'),saved);
  await writeFile(pointer,'{}');
  assert.equal((await publish(5)).status,503);
  assert.equal(await readFile(pointer,'utf8'),'{}');
});
