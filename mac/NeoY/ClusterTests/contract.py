#!/usr/bin/env python3
"""Run the same HTTP/CLI acceptance suite against both Neo Node runtimes.
Usage: python3 contract.py <rust executable> [<node executable>]
No existing node config, processes, or LaunchAgents are modified.
"""
import json
import http.client
import os
import pathlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
RUST = pathlib.Path(sys.argv[1]).resolve()
NODE = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else shutil.which('node')).resolve()
JS = ROOT / 'Resources/Scripts/neo-node/neo-node.mjs'
TOKEN = 'contract-test-token-0123456789abcdef'
MAX = 4 * 1024 * 1024

def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

def check(kind, root):
    home = root / 'home'
    home.mkdir(parents=True)
    port = free_port()
    config = root / 'node.env'
    config.write_text(f'NODE_NAME=contract-test\nNODE_MODE=session\nNODE_ROOT={root}\nLOCAL_MCP_PORT={port}\nNODE_ACCESS_TOKEN={TOKEN}\nNODE_BIN={NODE}\n')
    dest = root / ('neo-cluster-rust' if kind == 'rust' else 'neo-node.mjs')
    shutil.copy2(RUST if kind == 'rust' else JS, dest)
    cli = [str(dest)] if kind == 'rust' else [str(NODE), str(dest)]
    env = dict(os.environ, HOME=str(home), NEO_NODE_CONFIG=str(config))
    def command(verb, timeout=20):
        r = subprocess.run(cli + [verb], env=env, capture_output=True, text=True, timeout=timeout)
        assert r.returncode == 0, (kind,verb,r.stdout,r.stderr)
        return r.stdout
    url = f'http://127.0.0.1:{port}'
    def request(method, params=None, token=TOKEN, extra=None, body=None):
        h = {'Content-Type':'application/json'}
        if token is not None: h['x-neo-node-token'] = token
        if extra: h.update(extra)
        data = body if body is not None else json.dumps(dict(jsonrpc='2.0',id='contract',method=method,params=params or {})).encode()
        try:
            with urllib.request.urlopen(urllib.request.Request(url+'/mcp',data=data,headers=h),timeout=12) as resp:
                raw=resp.read()
                return resp.status, json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            raw=e.read()
            try: value=json.loads(raw)
            except ValueError: value=None
            return e.code,value
    def tool(name, **a):
        status,res=request('tools/call',{'name':name,'arguments':a})
        assert status==200 and res['id']=='contract', (kind,name,status,res)
        assert res['result']['isError'] is False
        return json.loads(res['result']['content'][0]['text'])
    def healthy():
        try:
            with urllib.request.urlopen(url+'/healthz',timeout=1) as r:
                return r.read()==b'ok contract-test\n'
        except Exception:return False
    def stopped():
        for _ in range(50):
            if not healthy():return
            time.sleep(.1)
        raise AssertionError(f'{kind} did not stop')
    version = command('--version').strip()
    try:
        command('start')
        assert healthy(),kind
        assert 'local MCP: healthy' in command('status')
        status,init=request('initialize')
        assert status==200 and init['result']['protocolVersion']=='2025-06-18'
        status,schemas=request('tools/list')
        assert status==200
        assert {t['name'] for t in schemas['result']['tools']}=={'shell_exec','shell_start','shell_poll','fs_read','fs_write','fs_list','process_list'}
        assert request('notifications/initialized')[0]==202
        assert request('initialize',token=None)[0]==401
        assert request('initialize',token='wrong')[0]==401
        assert request('initialize',extra={'Origin':'https://example.invalid'})[0]==403
        assert request('initialize',extra={'Content-Type':'text/plain'})[0]==415
        assert request('initialize',body=b'{')[0]==400
        conn=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
        try:
            conn.putrequest('POST','/mcp')
            conn.putheader('Content-Type','application/json')
            conn.putheader('x-neo-node-token',TOKEN)
            conn.putheader('Content-Length',str(MAX+1))
            conn.endheaders()
            assert conn.getresponse().status==413
        finally: conn.close()
        assert request('bad-method')[1]['error']['code']==-32601
        assert request('tools/call',{'name':'unknown'})[1]['id']=='contract'
        print(kind, 'PASS handshake, schemas, request security, errors', flush=True)
        r=tool('shell_exec',command='printf out; printf err >&2; exit 7',cwd=str(root))
        assert r==dict(exitCode=7,stdout='out',stderr='err',signal=None,timedOut=False),r
        r=tool('shell_exec',command='sleep 8',timeout_ms=1000)
        assert r['timedOut'] is True,r
        r=tool('shell_start',command='sleep .3; printf async-output')
        sid=r['session_id']
        p=tool('shell_poll',session_id=sid,wait_ms=3000)
        assert p['running'] is False and p['stdout']=='async-output',p
        r=tool('shell_start',command='kill -TERM $$')
        p=tool('shell_poll',session_id=r['session_id'],wait_ms=3000)
        assert p['running'] is False and p['exitCode'] is None,p
        assert isinstance(tool('process_list',limit=1)['processes'],list)
        print(kind, 'PASS shell execution, timeout, signal, async session, process list', flush=True)
        f=root/'files'/'private.txt'
        assert tool('fs_write',path=str(f),content='hello')['bytesWritten']==5
        assert f.stat().st_mode & 0o777 == 0o600
        f.chmod(0o640)
        tool('fs_write',path=str(f),content='hello')
        assert f.stat().st_mode & 0o777 == 0o640
        tool('fs_write',path=str(f),content='-append',append=True)
        r=tool('fs_read',path=str(f),max_bytes=5)
        assert r['content']=='hello' and r['size']==12 and r['truncated'] is True,r
        assert not tool('fs_list',path=str(f.parent),limit=1)['truncated']
        tool('fs_write',path=str(f.parent/'another'),content='x')
        assert tool('fs_list',path=str(f.parent),limit=1)['truncated']
        print(kind, 'PASS file permissions, atomic replacement, bounded read, append, list', flush=True)
        command('restart')
        assert healthy()
        # Shutdown owns async process groups, not just the server.
        marker=root/'should-not-exist'
        tool('shell_start',command=f'sleep 3; touch "{marker}"')
        command('stop'); stopped()
        time.sleep(3)
        assert not marker.exists(),kind
        print(kind, 'PASS start/restart/stop, shutdown cleanup', flush=True)
        return version,init['result'],schemas['result']
    finally:
        subprocess.run(cli+['stop'],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
        stopped()

def reverse_check(kind, root, screen_sharing=False):
    root.mkdir()
    home=root/'home'; home.mkdir()
    port=free_port()
    ssh=root/'fake-ssh'
    # Controlled transport stand-in; never opens a network connection.
    args_file=root/'ssh-args.json'
    ssh.write_text('#!'+sys.executable+'\nimport json, sys, time\nfrom pathlib import Path\nPath('+repr(str(args_file))+').write_text(json.dumps(sys.argv[1:]))\ntime.sleep(120)\n')
    ssh.chmod(0o700)
    config=root/'node.env'
    config.write_text(f'NODE_NAME=reverse-contract\nNODE_MODE=session\nNODE_ROOT={root}\nLOCAL_MCP_PORT={port}\nNODE_REVERSE_PORT=28785\nHUB_SSH_TARGET=test@example.invalid\nSSH_BIN={ssh}\nNODE_BIN={NODE}\n')
    screen_port=free_port()
    if screen_sharing:
        with config.open('a') as f: f.write(f'NODE_SCREEN_SHARING_PORT={screen_port}\n')
    dest=root/('neo-cluster-rust' if kind=='rust' else 'neo-node.mjs')
    shutil.copy2(RUST if kind=='rust' else JS,dest)
    cli=[str(dest)] if kind=='rust' else [str(NODE),str(dest)]
    env=dict(os.environ,HOME=str(home),NEO_NODE_CONFIG=str(config))
    def command(verb):
        r=subprocess.run(cli+[verb],env=env,capture_output=True,text=True,timeout=20)
        assert r.returncode==0,(kind,verb,r.stdout,r.stderr)
        return r.stdout
    marker=root/'run'/'tunnel.ready'
    def ready_pid():
        try:return int(marker.read_text())
        except (FileNotFoundError,ValueError):return None
    original_config=config.read_text()
    for invalid in ('0',str(port),'65536','bad'):
        config.write_text(original_config.replace(f'NODE_SCREEN_SHARING_PORT={screen_port}\n','')+f'NODE_SCREEN_SHARING_PORT={invalid}\n')
        rejected=subprocess.run(cli+['status'],env=env,capture_output=True,text=True,timeout=5)
        assert rejected.returncode!=0 and 'NODE_SCREEN_SHARING_PORT' in rejected.stderr,(kind,invalid,rejected.stderr)
    config.write_text(original_config.replace('NODE_REVERSE_PORT=28785\n','').replace(f'NODE_SCREEN_SHARING_PORT={screen_port}\n','')+f'NODE_SCREEN_SHARING_PORT={screen_port}\nNODE_ACCESS_TOKEN={TOKEN}\n')
    rejected=subprocess.run(cli+['status'],env=env,capture_output=True,text=True,timeout=5)
    assert rejected.returncode!=0 and 'NODE_SCREEN_SHARING_PORT' in rejected.stderr,(kind,rejected.stderr)
    config.write_text(original_config)
    try:
        command('start')
        first=ready_pid()
        assert first is not None
        def check_args():
            args=json.loads(args_file.read_text())
            assert args[args.index('-R')+1]==f'127.0.0.1:28785:127.0.0.1:{port}'
            if screen_sharing:
                assert args.count('-L')==1 and args[args.index('-L')+1]==f'127.0.0.1:{screen_port}:127.0.0.1:5900'
                assert f'vnc://127.0.0.1:{screen_port}' in command('status')
            else:
                assert '-L' not in args
                assert 'screen sharing: disabled' in command('status')
        check_args()
        os.kill(first,15)
        for _ in range(120):
            new=ready_pid()
            if new and new!=first: break
            time.sleep(.1)
        else: raise AssertionError(f'{kind} tunnel did not recover')
        check_args()
        req=urllib.request.Request(f'http://127.0.0.1:{port}/mcp',data=b'{"jsonrpc":"2.0","id":1,"method":"initialize"}',headers={'Content-Type':'application/json'})
        with urllib.request.urlopen(req,timeout=5) as r: assert json.load(r)['result']['protocolVersion']=='2025-06-18'
    finally:
        command('stop')
        for _ in range(50):
            if not marker.exists() and not (root/'run'/'supervisor.pid').exists():break
            time.sleep(.1)
        assert not marker.exists() and not (root/'run'/'supervisor.pid').exists()
    print(kind,'PASS reverse SSH readiness, reconnect, loopback MCP and shutdown; screen sharing',screen_sharing,flush=True)

with tempfile.TemporaryDirectory(prefix='neo-node-contract-',dir=os.environ.get('NEO_TEST_TMP')) as tmp:
    root=pathlib.Path(tmp)
    results=[]
    for kind in ('nodejs','rust'):
        d=root/kind; d.mkdir()
        results.append(check(kind,d))
        reverse_check(kind,root/(kind+'-reverse'))
        reverse_check(kind,root/(kind+'-screen-sharing'),screen_sharing=True)
    assert results[0]==results[1], 'Runtime version, MCP initialize or tool schema mismatch'
    print('PASS identical MCP initialization and all seven tool schemas',flush=True)
