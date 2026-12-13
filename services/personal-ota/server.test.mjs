import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,mkdir,writeFile,rm,readFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash,createSign,randomUUID} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {startPersonalOTA} from './server.mjs';

const h=bytes=>createHash('sha256').update(bytes).digest();
const origin='https://my.neo.qili2.com';
const base=app=>'/ota/v1/apps/'+app;
const makeAsset=(app,bytes)=>{
 const dig=h(bytes);
 return {hash:dig.toString('base64url'),key:dig.toString('base64url'),url:origin+base(app)+'/assets/'+dig.toString('base64url'),contentType:'application/javascript'};
};
test('Neo Personal signed OTA isolates apps, runtimes, channels, token and rollback',async t=>{
 const dir=await mkdtemp(join(tmpdir(),'neo-personal-ota-'));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 const secret=join(dir,'secrets'),data=join(dir,'data');
 for(const app of ['neo-mobile','example-app']){
  const dest=join(secret,'apps',app);
  await mkdir(dest,{recursive:true});
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','7',
    '-subj','/CN=Neo Personal '+app,'-keyout',join(dest,'key.pem'),'-out',join(dest,'cert.pem')],{stdio:'ignore'});
  await writeFile(join(dest,'publisher-token'),'a'.repeat(48)+app);
 }
 const server=startPersonalOTA({dataRoot:data,secretsRoot:secret,origin});
 await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
 t.after(()=>new Promise(resolve=>server.close(resolve)));
 const localhost='http://127.0.0.1:'+server.address().port;
 const get=(p,opts)=>fetch(localhost+p,opts);
 const secretToken=app=>'a'.repeat(48)+app;
 const envelope=(app,at=new Date(),runtime='neo-mobile-native-6',channel='staging',js='console.log("version 1")')=>{
  const bytes=Buffer.from(js),asset=makeAsset(app,bytes);
  const id=randomUUID();
  const payload=JSON.stringify({id,createdAt:at.toISOString(),runtimeVersion:runtime,launchAsset:asset,assets:[],metadata:{},extra:{}});
  return {platform:'ios',runtimeVersion:runtime,channel,payload,
    signature:createSign('RSA-SHA256').update(payload).end().sign(
      requireKey(app),'base64'),
    assets:[{hash:asset.hash,data:bytes.toString('base64')}],id};
 };
 const requireKey=app=>readKey(app);
 const keys={};
 for(const a of ['neo-mobile','example-app'])keys[a]=await readFile(join(secret,'apps',a,'key.pem'));
 function readKey(a){return keys[a];}
 const publish=(app,env,token=secretToken(app))=>get(base(app)+'/admin/publish',{
  method:'POST',headers:{authorization:'Bearer '+token,'content-type':'application/json'},
  body:JSON.stringify(env)
 });
 const expo=(app,runtime='neo-mobile-native-6',channel='staging')=>get(base(app)+'/manifest',{
  headers:{'expo-platform':'ios','expo-protocol-version':'1','expo-runtime-version':runtime,'expo-channel-name':channel}
 });
 assert.equal((await get('/ota/v1/health')).status,200);
 assert.equal((await expo('neo-mobile')).status,404);
 const one=envelope('neo-mobile');
 assert.equal((await publish('neo-mobile',one,'wrong'.repeat(16))).status,401);
 assert.equal((await publish('example-app',one,secretToken('neo-mobile'))).status,401);
 const invalid={...one,signature:'A'.repeat(400)};
 assert.equal((await publish('neo-mobile',invalid)).status,400);
 assert.equal((await publish('neo-mobile',one)).status,201);
 let actual=await expo('neo-mobile');
 assert.equal(actual.status,200);
 assert.equal(actual.headers.get('expo-protocol-version'),'1');
 assert.ok(actual.headers.get('expo-signature').includes('keyid="main"'));
 assert.equal((await actual.json()).id,one.id);
 assert.equal((await expo('neo-mobile','other-runtime')).status,404);
 assert.equal((await expo('neo-mobile','neo-mobile-native-6','production')).status,404);
 assert.equal((await expo('example-app')).status,404);
 const asset=(await JSON.parse(one.payload)).launchAsset;
 const got=await get(new URL(asset.url).pathname);
 assert.equal(got.status,200);
 assert.equal(h(Buffer.from(await got.arrayBuffer())).toString('base64url'),asset.hash);
 assert.equal((await get(new URL(asset.url).pathname,{method:'HEAD'})).status,200);
 const second=envelope('neo-mobile',new Date(Date.now()+1000),'neo-mobile-native-6','staging','console.log("version 2")');
 assert.equal((await publish('neo-mobile',second)).status,201);
 assert.equal((await (await expo('neo-mobile')).json()).id,second.id);
 assert.equal((await publish('neo-mobile',one)).status,409);
 const rollback=await get(base('neo-mobile')+'/admin/rollback',{
  method:'POST',headers:{authorization:'Bearer '+secretToken('neo-mobile'),'content-type':'application/json'},
  body:JSON.stringify({platform:'ios',runtimeVersion:'neo-mobile-native-6',channel:'staging',releaseId:one.id})
 });
 assert.equal(rollback.status,200);
 assert.equal((await (await expo('neo-mobile')).json()).id,one.id);
 // Independent apps may publish with their own certificate and token.
 const other=envelope('example-app');
 assert.equal((await publish('example-app',other)).status,201);
 assert.equal((await (await expo('example-app')).json()).id,other.id);
 assert.equal((await (await expo('neo-mobile')).json()).id,one.id);
 assert.equal((await get(base('neo-mobile')+'/assets/%2e%2e')).status,404);
 assert.equal((await get(base('neo-mobile')+'/manifest?x=y')).status,400);
});
