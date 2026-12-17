import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../neo-node.mjs', import.meta.url));

test('neo-node status reconciles stale PID files without killing unrelated processes', () => {
  const root=fs.mkdtempSync(path.join(os.tmpdir(),'neo-node-pid-test-'));
  const executable=path.join(root,'neo-node.mjs');
  fs.copyFileSync(script,executable);
  const run=path.join(root,'run');fs.mkdirSync(run);
  for(const component of ['supervisor','server','tunnel']) fs.writeFileSync(path.join(run,component+'.pid'),'99999999');
  const config=path.join(root,'node.env');
  fs.writeFileSync(config,`NODE_ACCESS_TOKEN=00000000000000000000000000000000\nNODE_NAME=isolated-test\nNODE_ROOT=${root}\nNODE_BIN=${process.execPath}\nLOCAL_MCP_PORT=59781\nHUB_MCP_PORT=59782\nHUB_SSH_TARGET=test@example.invalid\n`);
  const result=spawnSync(process.execPath,[executable,'status'],{encoding:'utf8',env:{...process.env,NEO_NODE_CONFIG:config}});
  assert.equal(result.status,0,result.stderr);
  assert.match(result.stdout,/supervisor pid: missing/);
  assert.match(result.stdout,/server pid: missing/);
  assert.match(result.stdout,/tunnel pid: missing/);
  for(const component of ['supervisor','server','tunnel']) assert.equal(fs.existsSync(path.join(run,component+'.pid')),false);
  fs.rmSync(root,{recursive:true,force:true});
});

test('stop finds the 8789 listener after a Node version change and lost PID file', async () => {
  const {spawn} = await import('node:child_process');
  const net = await import('node:net');
  const root=fs.mkdtempSync(path.join(os.tmpdir(),'neo-node-listener-test-'));
  const executable=path.join(root,'neo-node.mjs');
  fs.copyFileSync(script,executable);
  fs.mkdirSync(path.join(root,'run'));
  const reserved=net.createServer();
  await new Promise(resolve=>reserved.listen(0,'127.0.0.1',resolve));
  const port=reserved.address().port;
  await new Promise(resolve=>reserved.close(resolve));
  const config=path.join(root,'node.env');
  fs.writeFileSync(config,`NODE_ACCESS_TOKEN=00000000000000000000000000000000\nNODE_NAME=isolated-test\nNODE_ROOT=${root}\nNODE_BIN=/opt/homebrew/Cellar/node/other-version/bin/node\nLOCAL_MCP_PORT=${port}\n`);
  const env={...process.env,NEO_NODE_CONFIG:config};
  const child=spawn(process.execPath,[executable,'run'],{env,stdio:'ignore'});
  try {
    const pidFile=path.join(root,'run','supervisor.pid');
    for(let i=0;i<100&&!fs.existsSync(pidFile);i++) await new Promise(r=>setTimeout(r,50));
    assert.equal(fs.readFileSync(pidFile,'utf8'),String(child.pid));
    fs.unlinkSync(pidFile);
    const stopped=spawnSync(process.execPath,[executable,'stop'],{encoding:'utf8',env,timeout:10000});
    assert.equal(stopped.status,0,stopped.stderr);
    await new Promise((resolve,reject)=>{
      if(child.exitCode!==null || child.signalCode!==null)return resolve();
      const timer=setTimeout(()=>reject(Error('listener was not stopped')),5000);
      child.once('exit',()=>{clearTimeout(timer);resolve()});
    });
    assert.ok(child.exitCode===0 || child.signalCode==='SIGTERM');
    assert.equal(fs.existsSync(pidFile),false);
  } finally {
    if(child.exitCode===null && child.signalCode===null)child.kill('SIGKILL');
    fs.rmSync(root,{recursive:true,force:true});
  }
});

test('stop preserves a different listener on the configured port', async () => {
  const net=await import('node:net');
  const server=net.createServer();
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  const root=fs.mkdtempSync(path.join(os.tmpdir(),'neo-node-foreign-listener-'));
  try {
    const executable=path.join(root,'neo-node.mjs');
    fs.copyFileSync(script,executable);
    const config=path.join(root,'node.env');
    fs.writeFileSync(config,`NODE_ACCESS_TOKEN=00000000000000000000000000000000\nNODE_NAME=isolated-test\nNODE_ROOT=${root}\nLOCAL_MCP_PORT=${server.address().port}\n`);
    const result=spawnSync(process.execPath,[executable,'stop'],{encoding:'utf8',env:{...process.env,NEO_NODE_CONFIG:config}});
    assert.equal(result.status,0,result.stderr);
    assert.equal(server.listening,true);
  } finally {
    await new Promise(resolve=>server.close(resolve));
    fs.rmSync(root,{recursive:true,force:true});
  }
});
