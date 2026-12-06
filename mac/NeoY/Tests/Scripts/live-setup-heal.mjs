// Opt-in live model test: uses an isolated fixture CLI, never touches a real browser.
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const dir=await fs.mkdtemp(path.join(os.tmpdir(),'neo-setup-live-test-'));
try{
 const cli=path.join(dir,'fixture');
 await fs.writeFile(cli,`#!/bin/bash
[[ "$1" == session && "$2" == exec && "$3" == neo_setup_fixture ]] || exit 1
code=$(cat)
[[ -n "$code" ]] || exit 1
echo call >> "\${0}.calls"
n=$(wc -l < "\${0}.calls" | tr -d ' ')
if [[ "$n" == 1 ]]; then
  printf '%s\\n' '{"ok":true,"stdout":"{\\"origin\\":\\"https://chatgpt.com\\",\\"path\\":\\"other\\",\\"controls\\":[],\\"endpointField\\":false,\\"endpointFilled\\":false}"}'
else
  printf '%s\\n' '{"ok":true,"stdout":"{\\"origin\\":\\"https://chatgpt.com\\",\\"path\\":\\"settings\\",\\"controls\\":[\\"neo\\",\\"disconnect\\"],\\"endpointField\\":false,\\"endpointFilled\\":false}"}'
fi
`,{mode:0o700});
 const payload={protocol:'webhelm.healagent.v1',cli,action:'setup_neo',platform:'chatgpt',session_id:'neo_setup_fixture',input:{endpoint:'https://example.test/mcp'},metadata:{output:{type:'object',properties:{status:{enum:['waiting_user','probe_required','unsupported']},phase:{enum:['login','authorization','connector','probe','unsupported']},message:{type:'string'}},required:['status','phase','message']}}};
 const healer=fileURLToPath(new URL('../../Resources/Scripts/neo-setup-heal.mjs',import.meta.url));
 const r=spawnSync(process.execPath,[healer],{env:{...process.env,WEBHELM_HEALAGENT_SESSION_ID:'neo_setup_fixture'},input:JSON.stringify(payload),encoding:'utf8',timeout:145000});
 const calls=(await fs.readFile(cli+'.calls','utf8').catch(()=>'' )).trim().split('\n').filter(Boolean).length;
 console.log(JSON.stringify({exit:r.status,tool_calls:calls,receipt:r.stdout.trim(),error:r.stderr.trim()}));
 assert.equal(r.status,0);assert.ok(calls>=2,'need multiple real Pi JS dispatches');assert.equal(JSON.parse(r.stdout).status,'probe_required');
}finally{await fs.rm(dir,{recursive:true,force:true})}
