import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {prepareSetupSecurityInput} from '../../Resources/Scripts/neo-setup-security-input.mjs';

async function fixture(){
 const home=await fs.mkdtemp(path.join(os.tmpdir(),'neoy-one-use-'));
 const app=path.join(home,'.neo','data','app');
 await fs.mkdir(app,{recursive:true,mode:0o700});
 await fs.writeFile(path.join(app,'core-token'),'synthetic-private-local-consent-token',{mode:0o600});
 await fs.writeFile(path.join(app,'deployment.json'),
   JSON.stringify({mcpPort:6767,tunnelMode:'named',publicHostname:'neo.example.test'}),{mode:0o600});
 return {home,clean:()=>fs.rm(home,{recursive:true,force:true})};
}
test('Neo.app prepares one-use private input by authenticated loopback issuer; Action only gets path',async()=>{
 const f=await fixture();
 try{
  let inspected=false;
  const http=async (url,options)=>{
    assert.equal(url,'http://127.0.0.1:6767/setup/security-input/v1/issue');
    assert.equal(options.method,'POST');
    assert.equal(options.headers.authorization,'Bearer synthetic-private-local-consent-token');
    assert.deepEqual(JSON.parse(options.body),{provider:'claude'});
    inspected=true;
    return {status:200,json:async()=>({provider:'claude',secret:'synthetic-one-time-setup-123456789',
      expires_at:new Date(Date.now()+110000).toISOString()})};
  };
  const result=await prepareSetupSecurityInput({
    provider:'claude',endpoint:'https://neo.example.test/mcp',
    sessionId:'c381a4fadd21e7bd',home:f.home,http});
  assert.ok(inspected);
  assert.ok(result.startsWith(path.join(f.home,'.local','webhelm','security-inputs','neo-')));
  const file=JSON.parse(await fs.readFile(result,'utf8'));
  assert.equal(file.fields.token,'synthetic-one-time-setup-123456789');
  assert.equal(file.redirect_uri,'https://claude.ai/api/mcp/auth_callback');
  assert.equal(file.session_id,'c381a4fadd21e7bd');
  assert.equal((await fs.stat(result)).mode&0o077,0);
  assert.equal((await fs.stat(path.dirname(result))).mode&0o077,0);
 }finally{await f.clean()}
});
test('Neo.app refuses unsafe local credentials and mismatched response',async()=>{
 const f=await fixture();
 try{
  await fs.chmod(path.join(f.home,'.neo','data','app','core-token'),0o644);
  await assert.rejects(prepareSetupSecurityInput({provider:'claude',
    endpoint:'https://neo.example.test/mcp',sessionId:'c381a4fadd21e7bd',home:f.home,
    http:async()=>assert.fail('never call the issuer with an unsafe token')}));
  await fs.chmod(path.join(f.home,'.neo','data','app','core-token'),0o600);
  await assert.rejects(prepareSetupSecurityInput({provider:'unapproved',
    endpoint:'https://neo.example.test/mcp',sessionId:'c381a4fadd21e7bd',home:f.home,
    http:async()=>assert.fail('unapproved provider')}));
  await assert.rejects(prepareSetupSecurityInput({provider:'claude',
    endpoint:'https://neo.example.test/mcp',sessionId:'c381a4fadd21e7bd',home:f.home,
    http:async()=>({status:200,json:async()=>({provider:'grok',secret:'synthetic-secret-12345678',
      expires_at:new Date(Date.now()+110000).toISOString()})})}));
 }finally{await f.clean()}
});

import {deferredSetupSecurityInput} from '../../Resources/Scripts/neo-setup-security-input.mjs';
test('deferred OAuth input is minted only on exact non-secret request and cleaned',async()=>{
 const f=await fixture();let lease,calls=0;
 try{
  lease=await deferredSetupSecurityInput({
   provider:'claude',endpoint:'https://neo.example.test/mcp',sessionId:'c381a4fadd21e7bd',home:f.home,
   http:async()=>{calls++;return {status:200,json:async()=>({provider:'claude',secret:'synthetic-deferred-voucher-123456789',expires_at:new Date(Date.now()+110000).toISOString()})}}});
  await new Promise(r=>setTimeout(r,300));
  assert.equal(calls,0);
  await assert.rejects(fs.stat(lease.path),{code:'ENOENT'});
  await fs.writeFile(lease.path+'.request','',{flag:'wx',mode:0o600});
  let data=null;
  for(let i=0;i<40&&!data;i++){await new Promise(r=>setTimeout(r,50));data=await fs.readFile(lease.path,'utf8').catch(()=>null)}
  assert.ok(data);assert.equal(calls,1);
  assert.equal(JSON.parse(data).session_id,'c381a4fadd21e7bd');
  await lease.close();await assert.rejects(fs.stat(lease.path),{code:'ENOENT'});
  await assert.rejects(fs.stat(lease.path+'.request'),{code:'ENOENT'});
 }finally{await lease?.close().catch(()=>{});await f.clean()}
});

test('ChatGPT quick tunnel issues a provider-bound short-lived input using the selected layout',async()=>{
 const f=await fixture();
 try{
  const source=path.join(f.home,'.neo','data','app'),selected=path.join(f.home,'legacy');
  await fs.rename(source,selected);
  await fs.writeFile(path.join(selected,'deployment.json'),
    JSON.stringify({mcpPort:6767,tunnelMode:'quick'}),{mode:0o600});
  await fs.writeFile(path.join(selected,'public-url'),'https://current.trycloudflare.com',{mode:0o600});
  const config={provider:'chatgpt',endpoint:'https://current.trycloudflare.com/mcp',
    sessionId:'c381a4fadd21e7bd',home:f.home,supportDirectory:selected,
    http:async()=>({status:200,json:async()=>({provider:'chatgpt',
      secret:'synthetic-short-lived-one-use-secret-12345678',
      expires_at:new Date(Date.now()+110000).toISOString()})})};
  const file=await prepareSetupSecurityInput(config);
  const content=JSON.parse(await fs.readFile(file,'utf8'));
  assert.equal(content.redirect_uri,'https://chatgpt.com/connector_platform_oauth_redirect');
  assert.equal(content.session_id,'c381a4fadd21e7bd');
  await assert.rejects(prepareSetupSecurityInput({...config,
    endpoint:'https://old.trycloudflare.com/mcp',
    http:async()=>assert.fail('Never request for stale endpoint')}));
 }finally{await f.clean()}
});

test('Gemini vouchers are exactly bound to the dynamic Google relay callback',async()=>{
  const callback='https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-d34d03a6c281870b96979948';
  const f=await fixture();let lease;
  try{
    let body;
    const http=async(_,options)=>{
      body=JSON.parse(options.body);
      return {status:200,json:async()=>({provider:'gemini',
        secret:'synthetic-gemini-short-lived-voucher-12345678',
        expires_at:new Date(Date.now()+110000).toISOString()})};
    };
    lease=await deferredSetupSecurityInput({provider:'gemini',endpoint:'https://neo.example.test/mcp',
      sessionId:'c381a4fadd21e7bd',home:f.home,http});
    await fs.writeFile(lease.path+'.request',JSON.stringify({redirect_uri:callback}),{flag:'wx',mode:0o600});
    let document;
    for(let i=0;i<40&&!document;i++){
      await new Promise(r=>setTimeout(r,50));
      document=await fs.readFile(lease.path,'utf8').catch(()=>null);
    }
    assert.ok(document);assert.deepEqual(body,{provider:'gemini',redirect_uri:callback});
    const input=JSON.parse(document);
    assert.equal(input.redirect_uri,callback);
    assert.equal(input.session_id,'c381a4fadd21e7bd');
  }finally{await lease?.close();await f.clean()}
});
test('Gemini voucher issuer rejects spoofed callback before reaching local HTTP',async()=>{
  const f=await fixture();
  try{
    const cfg={provider:'gemini',endpoint:'https://neo.example.test/mcp',
      sessionId:'c381a4fadd21e7bd',home:f.home,
      http:async()=>assert.fail('issuer must never receive unsafe redirect')};
    for(const redirectURI of [null,'https://evil.test/r/user_bound_custom-mcp-d34d03a6c281870b96979948',
      'https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-INVALID',
      'https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-d34d03a6c281870b96979948?foo=1']){
      await assert.rejects(prepareSetupSecurityInput({...cfg,redirectURI}));
    }
  }finally{await f.clean()}
});
