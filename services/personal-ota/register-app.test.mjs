import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,readFile,rm,stat} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {spawnSync} from 'node:child_process';

test('Neo Personal registers Expo-valid per-app code signing certificates',async t=>{
  const home=await mkdtemp(join(tmpdir(),'neo-personal-cert-'));
  t.after(()=>rm(home,{recursive:true,force:true}));
  const command=join(import.meta.dirname,'register-app.sh');
  const exec=(name)=>spawnSync('bash',[command,name],{env:{...process.env,HOME:home},encoding:'utf8'});
  const done=exec('sample-app');
  assert.equal(done.status,0,done.stderr);
  const directory=join(home,'.neo/secrets/personal-ota/apps/sample-app');
  const certificate=join(directory,'cert.pem');
  const certText=await readFile(certificate,'utf8');
  assert.match(certText,/BEGIN CERTIFICATE/);
  const detail=spawnSync('openssl',['x509','-in',certificate,'-noout','-text'],{encoding:'utf8'});
  assert.equal(detail.status,0);
  assert.match(detail.stdout,/X509v3 Key Usage:[\s\S]*Digital Signature/);
  assert.match(detail.stdout,/X509v3 Extended Key Usage:[\s\S]*Code Signing/);
  const keyStat=await stat(join(directory,'key.pem'));
  assert.equal(keyStat.mode&0o077,0,'private key is not world/group accessible');
  assert.equal(exec('sample-app').status,3,'cannot silently overwrite a registered signing identity');
  assert.equal(exec('../unsafe').status,2,'invalid app IDs rejected');
});
