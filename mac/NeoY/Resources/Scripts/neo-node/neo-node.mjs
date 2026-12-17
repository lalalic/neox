#!/usr/bin/env node
import http from "node:http";
import fs from "node:fs";
import fsp from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync, execFile } from "node:child_process";
import { promisify } from "node:util";
import crypto from "node:crypto";

const VERSION = "0.1.3";
const command = process.argv[2] || "status";
if (["--version", "version"].includes(command)) {
  console.log(VERSION);
  process.exit(0);
}

const HOME = process.env.HOME || os.homedir();
const CONFIG_FILE = process.env.NEO_NODE_CONFIG || path.join(HOME, ".config/neo-node/node.env");
const cfg = {...process.env};
if (fs.existsSync(CONFIG_FILE)) {
  for (const line of fs.readFileSync(CONFIG_FILE,"utf8").split(/\r?\n/)) {
    const raw = line.trim(), i = raw.indexOf("=");
    if (i > 0 && !raw.startsWith("#")) cfg[raw.slice(0,i)] = raw.slice(i+1);
  }
}
const get = (key, fallback = "") => cfg[key] || fallback;
const port = (key, fallback) => {
  const v = get(key, fallback);
  if (!/^\d+$/.test(v) || Number(v) > 65535) throw Error("invalid " + key);
  return Number(v);
};
const NODE_NAME = get("NODE_NAME","node");
const NODE_MODE = get("NODE_MODE","session");
const HUB_SSH_TARGET = get("HUB_SSH_TARGET");
const HUB_SSH_PORT = port("HUB_SSH_PORT","22");
const REVERSE_PORT = get("NODE_REVERSE_PORT") ? port("NODE_REVERSE_PORT","0") : null;
const LOCAL_MCP_PORT = port("LOCAL_MCP_PORT","8789");
const SCREEN_SHARING_PORT = get("NODE_SCREEN_SHARING_PORT") ? port("NODE_SCREEN_SHARING_PORT","0") : null;
const NODE_ROOT = get("NODE_ROOT",path.join(HOME,".local/share/neo-node"));
const TOKEN = get("NODE_ACCESS_TOKEN");
const NODE_SSH_KEY = get("NODE_SSH_KEY");
const NODE_BIN = get("NODE_BIN",process.execPath);
const SSH_BIN = get("SSH_BIN","/usr/bin/ssh");
if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(NODE_NAME)) throw Error("invalid NODE_NAME");
if (!["session","persistent"].includes(NODE_MODE)) throw Error("invalid NODE_MODE");
if (!path.isAbsolute(NODE_ROOT)) throw Error("NODE_ROOT must be absolute");
if (HUB_SSH_TARGET && (!HUB_SSH_TARGET.includes("@") || /\s/.test(HUB_SSH_TARGET))) throw Error("invalid HUB_SSH_TARGET");
if (REVERSE_PORT === 0 || (REVERSE_PORT !== null && !HUB_SSH_TARGET)) throw Error("invalid reverse mode configuration");
if (SCREEN_SHARING_PORT !== null && (REVERSE_PORT === null || SCREEN_SHARING_PORT === 0 || SCREEN_SHARING_PORT === LOCAL_MCP_PORT)) throw Error("NODE_SCREEN_SHARING_PORT requires reverse mode and a distinct nonzero local port");
if (REVERSE_PORT === null && Buffer.byteLength(TOKEN) < 32) throw Error("direct mode requires NODE_ACCESS_TOKEN (at least 32 characters)");

const LOG_DIR = path.join(NODE_ROOT,"logs");
const RUN_DIR = path.join(NODE_ROOT,"run");
const SCRIPT = path.join(NODE_ROOT,"neo-node.mjs");
const CLI = path.join(HOME,".local/bin/neo-node");
const LABEL = "com.neo.node." + NODE_NAME;
const PLIST = path.join(HOME,"Library/LaunchAgents",LABEL+".plist");
const PIDS = Object.fromEntries(["supervisor","server","tunnel"].map(k=>[k,path.join(RUN_DIR,k+".pid")]));
const READY = path.join(RUN_DIR,"tunnel.ready");
const MAX_OUTPUT = 4*1024*1024;
const MAX_SESSIONS = 64;
const sessions = new Map(), executing = new Set();
const sleep = ms => new Promise(r=>setTimeout(r,ms));
const unlink = file => { try {fs.unlinkSync(file)} catch(e) {if(e.code!=="ENOENT")throw e} };
const resolvePath = (v="~") => v==="~"?HOME:v.startsWith("~/")?path.resolve(HOME,v.slice(2)):path.resolve(v);
const required = (a,k) => {if(typeof a[k]!=="string") throw Error("missing "+k);return a[k]};
const field = (a,k,d) => typeof a[k]==="string"?a[k]:d;
const number = (a,k,d,min,max) => Math.min(max,Math.max(min,Number.isSafeInteger(a[k])&&a[k]>=0?a[k]:d));
const readPid = file => {try {const v=Number(fs.readFileSync(file,"utf8").trim());return Number.isSafeInteger(v)&&v>1?v:null}catch{return null}};
const writePid = (file,pid) => fs.writeFileSync(file,String(pid),{mode:0o600});
const alive = pid => {if(!pid)return false;try{process.kill(pid,0);return true}catch{return false}};
const signal = (pid,sig) => {try{process.kill(pid,sig)}catch(e){if(e.code!=="ESRCH")throw e}};
const forward = "127.0.0.1:"+REVERSE_PORT+":127.0.0.1:"+LOCAL_MCP_PORT;
function owned(pid,role,verbs=["run","serve"]) {
  if(!alive(pid)) return false;
  const row=spawnSync("/bin/ps",["-ww","-p",String(pid),"-o","uid=,command="],{encoding:"utf8"}).stdout||"";
  const match=row.trim().match(/^(\d+)\s+(.+)$/);
  if(!match||Number(match[1])!==process.getuid())return false;
  const cmd=match[2];
  if(role==="tunnel")return REVERSE_PORT!==null&&cmd.includes(SSH_BIN)&&cmd.endsWith(" "+tunnelArgs().join(" "));
  // Node upgrades change the interpreter path. Match the script, subcommand
  // and owner instead of the configured interpreter's versioned location.
  return verbs.some(verb=>{
    const suffix=" "+SCRIPT+" "+verb;
    return cmd.endsWith(suffix)&&/(?:^|\/)node(?:js)?$/.test(cmd.slice(0,-suffix.length));
  });
}
function listeningRunPids() {
  const result=spawnSync("/usr/sbin/lsof",["-nP","-t","-iTCP:"+LOCAL_MCP_PORT,"-sTCP:LISTEN"],{encoding:"utf8"});
  if(result.status!==0)return [];
  return [...new Set(result.stdout.trim().split(/\s+/).map(Number))]
    .filter(pid=>Number.isSafeInteger(pid)&&pid>1&&owned(pid,"supervisor",["run"]));
}
function reconcile() {
  for(const [role,file] of Object.entries(PIDS)) if(!owned(readPid(file),role)) unlink(file);
}
function tunnelReady() {
  const pid=readPid(PIDS.tunnel);
  return REVERSE_PORT===null || (pid===readPid(READY)&&owned(pid,"tunnel"));
}
function health() {
  return new Promise(resolve=>{
    const req=http.get({host:"127.0.0.1",port:LOCAL_MCP_PORT,path:"/healthz",timeout:800},r=>{
      let body="";r.on("data",d=>body+=d);r.on("end",()=>resolve(r.statusCode===200&&body==="ok "+NODE_NAME+"\n"));
    });
    req.on("error",()=>resolve(false));req.on("timeout",()=>{req.destroy();resolve(false)});
  });
}
function spawnLogged(cmd,args,log,opts={}) {
  const fd=fs.openSync(path.join(LOG_DIR,log),"a",0o600);
  try {
    const child=spawn(cmd,args,{stdio:["ignore",fd,fd],...opts});
    child.on("error",e=>console.error(e.message));
    return child;
  } finally {fs.closeSync(fd)}
}
function tunnelArgs() {
  const args=["-N","-o","BatchMode=yes","-o","ExitOnForwardFailure=yes","-o","ServerAliveInterval=20","-o","ServerAliveCountMax=3","-o","StrictHostKeyChecking=accept-new","-p",String(HUB_SSH_PORT)];
  if(NODE_SSH_KEY&&fs.existsSync(NODE_SSH_KEY))args.push("-i",NODE_SSH_KEY);
  args.push("-R",forward);
  if(SCREEN_SHARING_PORT!==null) args.push("-L",`127.0.0.1:${SCREEN_SHARING_PORT}:127.0.0.1:5900`);
  return [...args,HUB_SSH_TARGET];
}
async function stopOwned(pid,role,verbs) {
  if(!owned(pid,role,verbs))return;
  signal(pid,"SIGTERM");
  for(let i=0;i<40&&owned(pid,role,verbs);i++)await sleep(100);
  if(owned(pid,role,verbs))signal(pid,"SIGKILL");
}
async function startSupervisor() {
  reconcile();
  if(!owned(readPid(PIDS.supervisor),"supervisor")) {
    if(NODE_MODE==="persistent"&&fs.existsSync(PLIST)) {
      spawnSync("/bin/launchctl",["bootstrap","gui/"+process.getuid(),PLIST]);
      spawnSync("/bin/launchctl",["kickstart","gui/"+process.getuid()+"/"+LABEL]);
    } else {
      const child=spawnLogged(NODE_BIN,[SCRIPT,"run"],"supervisor.log",{detached:true,env:{...process.env,NEO_NODE_CONFIG:CONFIG_FILE}});
      child.unref();
    }
  }
  for(let i=0;i<40;i++){
    if(owned(readPid(PIDS.supervisor),"supervisor")&&await health()&&tunnelReady())return;
    await sleep(250);
  }
  throw Error("cluster node MCP/SSH tunnel did not become healthy");
}
function xml(s){return String(s).replaceAll("&","&amp;").replaceAll("<","&lt;").replaceAll(">","&gt;").replaceAll('"',"&quot;")}
function install() {
  const source=fs.realpathSync(process.argv[1]);
  if(source!==SCRIPT) {
    const tmp=SCRIPT+".install-"+crypto.randomUUID();
    fs.copyFileSync(source,tmp,fs.constants.COPYFILE_EXCL);
    fs.chmodSync(tmp,0o755);fs.renameSync(tmp,SCRIPT);
  }
  fs.mkdirSync(path.dirname(CLI),{recursive:true});unlink(CLI);fs.symlinkSync(SCRIPT,CLI);
  if(NODE_MODE!=="persistent")return;
  fs.mkdirSync(path.dirname(PLIST),{recursive:true});
  const plist='<?xml version="1.0" encoding="UTF-8"?>'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    + '<plist version="1.0"><dict><key>Label</key><string>'+xml(LABEL)+'</string>'
    + '<key>ProgramArguments</key><array><string>'+xml(NODE_BIN)+'</string><string>'+xml(SCRIPT)+'</string><string>run</string></array>'
    + '<key>EnvironmentVariables</key><dict><key>NEO_NODE_CONFIG</key><string>'+xml(CONFIG_FILE)+'</string></dict>'
    + '<key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>5</integer>'
    + '<key>StandardOutPath</key><string>'+xml(path.join(LOG_DIR,"launchd.out.log"))+'</string>'
    + '<key>StandardErrorPath</key><string>'+xml(path.join(LOG_DIR,"launchd.err.log"))+'</string></dict></plist>';
  fs.writeFileSync(PLIST,plist,{mode:0o600});
  bootout();
  const r=spawnSync("/bin/launchctl",["bootstrap","gui/"+process.getuid(),PLIST],{encoding:"utf8"});
  if(r.status!==0)throw Error("launchd bootstrap: "+r.stderr);
}
function bootout(){spawnSync("/bin/launchctl",["bootout","gui/"+process.getuid()+"/"+LABEL],{stdio:"ignore"})}
async function stopAll() {
  if(NODE_MODE==="persistent"&&fs.existsSync(PLIST))bootout();
  // Discover the port owner even if the PID file was lost or points elsewhere.
  const listeners=listeningRunPids();
  await stopOwned(readPid(PIDS.supervisor),"supervisor");
  for(const pid of listeners) await stopOwned(pid,"supervisor",["run"]);
  for(const pid of listeningRunPids()) await stopOwned(pid,"supervisor",["run"]);
  await stopOwned(readPid(PIDS.tunnel),"tunnel");
  // Never signal a process based only on a stale PID file.
  reconcile();unlink(READY);
}
async function status() {
  reconcile();
  console.log("node: "+NODE_NAME+"\nmode: "+NODE_MODE+"\nroot: "+NODE_ROOT);
  for(const [k,f] of Object.entries(PIDS)){
    const pid=readPid(k==="server"?PIDS.supervisor:f);
    console.log(k+" pid: "+(pid??"missing")+" ("+(owned(pid,k)?"alive":"missing/stale")+")");
  }
  console.log("launchd plist: "+(fs.existsSync(PLIST)?"present":"absent"));
  console.log("local MCP: "+(await health()?"healthy":"unavailable"));
  console.log("screen sharing: "+(SCREEN_SHARING_PORT===null?"disabled":`vnc://127.0.0.1:${SCREEN_SHARING_PORT} (${tunnelReady()?"tunnel ready":"tunnel unavailable"})`));
}

function tail(old,chunk) {
  if(chunk.length>=MAX_OUTPUT)return Buffer.from(chunk.subarray(-MAX_OUTPUT));
  const keep=old.subarray(Math.max(0,old.length+chunk.length-MAX_OUTPUT));
  return Buffer.concat([keep,chunk]);
}
function startCommand(a) {
  const command=required(a,"command"),cwd=resolvePath(field(a,"cwd","~"));
  const child=spawn(process.env.SHELL||"/bin/zsh",["-lc",command],{cwd,detached:true,stdio:["ignore","pipe","pipe"]});
  const s={child,command,cwd,stdout:Buffer.alloc(0),stderr:Buffer.alloc(0),done:false,exitCode:null,signal:null};
  child.stdout.on("data",d=>s.stdout=tail(s.stdout,d));
  child.stderr.on("data",d=>s.stderr=tail(s.stderr,d));
  s.finished=new Promise(resolve=>{
    child.once("error",e=>{s.error=e;s.done=true;resolve()});
    child.once("close",(code,sig)=>{s.exitCode=code;s.signal=sig;s.done=true;resolve()});
  });
  return s;
}
function killGroup(s,sig){if(s.child.pid&&!s.done)signal(-s.child.pid,sig)}
function output(s){return {exitCode:s.exitCode,stdout:s.stdout.toString("utf8"),stderr:s.stderr.toString("utf8")}}
async function waitFor(s,ms) {
  if(s.done)return true;
  let timer;
  try{return await Promise.race([s.finished.then(()=>true),new Promise(r=>timer=setTimeout(()=>r(false),ms))])}
  finally{clearTimeout(timer)}
}
async function shellExec(a,res) {
  if(executing.size>=MAX_SESSIONS)throw Error("too many synchronous shell processes");
  const s=startCommand(a);executing.add(s);
  const disconnected=()=>{if(!res.writableEnded)killGroup(s,"SIGKILL")};
  res.once("close",disconnected);
  try {
    const timedOut=!(await waitFor(s,number(a,"timeout_ms",120000,1000,900000)));
    if(timedOut){killGroup(s,"SIGTERM");if(!await waitFor(s,650)){killGroup(s,"SIGKILL");await waitFor(s,3000)}}
    if(s.error)throw s.error;
    return {...output(s),signal:s.signal,timedOut};
  } finally {
    res.removeListener("close",disconnected);executing.delete(s);
    if(!s.done)killGroup(s,"SIGKILL");
  }
}
async function shellStart(a) {
  if(sessions.size>=MAX_SESSIONS)for(const [id,s] of sessions)if(s.done)sessions.delete(id);
  if(sessions.size>=MAX_SESSIONS)throw Error("too many live shell sessions");
  const s=startCommand(a),id=crypto.randomUUID();
  // Spawn failures are delivered before returning a session receipt.
  sessions.set(id,s);
  try {await new Promise((resolve,reject)=>{s.child.once("spawn",resolve);s.child.once("error",reject)})}
  catch(e){sessions.delete(id);throw e}
  return {session_id:id,pid:s.child.pid,command:s.command,cwd:s.cwd};
}
async function shellPoll(a) {
  const id=required(a,"session_id"),s=sessions.get(id);
  if(!s)throw Error("unknown shell session: "+id);
  const wait=number(a,"wait_ms",0,0,30000);
  if(wait)await waitFor(s,wait);
  if(!s.done)return {session_id:id,running:true,pid:s.child.pid,stdout:"",stderr:""};
  sessions.delete(id);return {session_id:id,running:false,pid:s.child.pid,...output(s)};
}
async function fsRead(a) {
  const p=resolvePath(required(a,"path")),max=number(a,"max_bytes",MAX_OUTPUT,1,MAX_OUTPUT);
  const file=await fsp.open(p,"r");
  try{
    const {size}=await file.stat(),buf=Buffer.alloc(max);let read=0;
    while(read<max){const {bytesRead}=await file.read(buf,read,max-read,null);if(!bytesRead)break;read+=bytesRead}
    return {path:p,size,truncated:size>max,content:buf.subarray(0,read).toString("utf8")};
  }finally{await file.close()}
}
async function fsWrite(a) {
  const p=resolvePath(required(a,"path")),content=required(a,"content"),append=a.append===true;
  await fsp.mkdir(path.dirname(p),{recursive:true});
  if(append)await fsp.appendFile(p,content,{mode:0o600});
  else{
    const tmp=p+".neo-temp-"+crypto.randomUUID();
    const mode=await fsp.stat(p).then(s=>s.mode&0o777,e=>{if(e.code!=="ENOENT")throw e;return 0o600});
    const f=await fsp.open(tmp,"wx",0o600);
    try{await f.writeFile(content);await f.chmod(mode);await f.sync();await f.close();await fsp.rename(tmp,p)}
    catch(e){await f.close().catch(()=>{});await fsp.unlink(tmp).catch(()=>{});throw e}
  }
  return {path:p,bytesWritten:Buffer.byteLength(content),append};
}
async function fsList(a) {
  const p=resolvePath(field(a,"path","~")),limit=number(a,"limit",500,1,2000),entries=[];
  const dir=await fsp.opendir(p);let truncated=false;
  for await(const x of dir){if(entries.length===limit){truncated=true;break}entries.push({name:x.name,type:x.isDirectory()?"directory":x.isFile()?"file":x.isSymbolicLink()?"symlink":"other"})}
  return {path:p,entries,truncated};
}
async function processList(a) {
  const {stdout}=await promisify(execFile)("/bin/ps",["-axo","pid=,ppid=,user=,stat=,%cpu=,%mem=,etime=,command="],{maxBuffer:MAX_OUTPUT});
  const q=field(a,"query","").toLowerCase(),limit=number(a,"limit",200,1,1000);
  const rows=stdout.split("\n").filter(x=>x&&(!q||x.toLowerCase().includes(q))).slice(0,limit+1).map(x=>x.trim());
  return {processes:rows.slice(0,limit),truncated:rows.length>limit};
}
const tools=[
["shell_exec","Run a shell command.",{type:"object",properties:{command:{type:"string"},cwd:{type:"string"},timeout_ms:{type:"integer"}},required:["command"]}],
["fs_read","Read a UTF-8 file.",{type:"object",properties:{path:{type:"string"},max_bytes:{type:"integer"}},required:["path"]}],
["fs_write","Write a UTF-8 file.",{type:"object",properties:{path:{type:"string"},content:{type:"string"},append:{type:"boolean"}},required:["path","content"]}],
["fs_list","List a directory.",{type:"object",properties:{path:{type:"string"},limit:{type:"integer"}},required:[]}],
["process_list","List processes.",{type:"object",properties:{query:{type:"string"},limit:{type:"integer"}},required:[]}],
["shell_start","Start a long-running shell command.",{type:"object",properties:{command:{type:"string"},cwd:{type:"string"}},required:["command"]}],
["shell_poll","Poll a shell session.",{type:"object",properties:{session_id:{type:"string"},wait_ms:{type:"integer"}},required:["session_id"]}],
].map(([name,description,inputSchema])=>({name,description:`${description} Node: ${NODE_NAME}.`,inputSchema}));

const handlers={shell_exec:shellExec,fs_read:fsRead,fs_write:fsWrite,fs_list:fsList,process_list:processList,shell_start:shellStart,shell_poll:shellPoll};
function authorized(req){
  if(REVERSE_PORT!==null)return true;
  const supplied=Buffer.from(req.headers["x-neo-node-token"]||""),expected=Buffer.from(TOKEN);
  return supplied.length===expected.length&&crypto.timingSafeEqual(supplied,expected);
}
function send(res,status,data){
  if(res.destroyed||res.writableEnded)return;
  if(res.headersSent){res.end();return}
  res.writeHead(status,data===undefined?{}:{"Content-Type":"application/json"});
  res.end(data===undefined?undefined:JSON.stringify(data));
}
async function handle(req,res) {
  const route=new URL(req.url,"http://localhost").pathname;
  if(req.method==="GET"&&route==="/healthz"){
    res.writeHead(200,{"Content-Type":"text/plain"});res.end("ok "+NODE_NAME+"\n");return;
  }
  if(req.method!=="POST"||route!=="/mcp")return send(res,404);
  if(!authorized(req))return send(res,401);
  if(req.headers.origin!==undefined)return send(res,403);
  if(!/^application\/json(?:;|$)/i.test(req.headers["content-type"]||""))return send(res,415);
  if(Number(req.headers["content-length"])>MAX_OUTPUT){res.setHeader("Connection","close");return send(res,413)}
  let chunks=[],size=0,parsed;
  try{
    for await(const chunk of req.iterator({destroyOnReturn:false})){
      size+=chunk.length;
      if(size>MAX_OUTPUT){res.setHeader("Connection","close");send(res,413);req.resume();return}
      chunks.push(chunk);
    }
    parsed=JSON.parse(Buffer.concat(chunks).toString("utf8"));
  }catch(e){return send(res,400,{jsonrpc:"2.0",id:null,error:{code:-32700,message:e.message}})}
  const id=parsed?.id??null,method=parsed?.method;
  let result;
  try{
    if(method==="notifications/initialized")return send(res,202,{});
    if(method==="initialize")result={protocolVersion:"2025-06-18",capabilities:{tools:{}},serverInfo:{name:NODE_NAME+"-neo-node",version:"1.0.0"}};
    else if(method==="tools/list")result={tools};
    else if(method==="tools/call"){
      const p=parsed.params||{},fn=Object.hasOwn(handlers,p.name)?handlers[p.name]:null;
      if(!fn)throw Error("unknown tool: "+p.name);
      const value=await fn(p.arguments||{},res);
      result={content:[{type:"text",text:JSON.stringify(value,null,2)}],isError:false};
    }else return send(res,200,{jsonrpc:"2.0",id,error:{code:-32601,message:"Method not found"}});
    send(res,200,{jsonrpc:"2.0",id,result});
  }catch(e){send(res,500,{jsonrpc:"2.0",id,error:{code:-32000,message:e.message}})}
}
async function runSupervisor() {
  reconcile();
  if(owned(readPid(PIDS.supervisor),"supervisor"))throw Error("neo-node is already running");
  await stopOwned(readPid(PIDS.tunnel),"tunnel");unlink(PIDS.tunnel);unlink(READY);
  const server=http.createServer((req,res)=>{if(stopping)return send(res,503);handle(req,res).catch(()=>send(res,500))});
  let stopping=false,tunnel=null,backoff=1000,settling,retry;
  await new Promise((resolve,reject)=>{server.once("error",reject);server.listen(LOCAL_MCP_PORT,REVERSE_PORT===null?"0.0.0.0":"127.0.0.1",resolve)});
  writePid(PIDS.supervisor,process.pid);
  function startTunnel(){
    if(stopping||REVERSE_PORT===null)return;
    unlink(READY);
    const child=spawnLogged(SSH_BIN,tunnelArgs(),"tunnel.log");
    tunnel=child;if(child.pid)writePid(PIDS.tunnel,child.pid);
    settling=setTimeout(()=>{if(tunnel===child&&alive(child.pid)){writePid(READY,child.pid);backoff=1000}},1000);
    child.once("close",()=>{
      clearTimeout(settling);unlink(READY);unlink(PIDS.tunnel);tunnel=null;
      if(!stopping){retry=setTimeout(startTunnel,backoff);backoff=Math.min(backoff*2,30000)}
    });
  }
  async function shutdown(){
    if(stopping)return;stopping=true;clearTimeout(settling);clearTimeout(retry);
    server.close();if(tunnel?.pid)signal(tunnel.pid,"SIGTERM");
    const active=[...sessions.values(),...executing];
    for(const s of active)killGroup(s,"SIGTERM");await sleep(650);
    for(const s of active)killGroup(s,"SIGKILL");
    if(tunnel?.pid)signal(tunnel.pid,"SIGKILL");
    server.closeAllConnections?.();unlink(PIDS.tunnel);unlink(READY);
    if(readPid(PIDS.supervisor)===process.pid)unlink(PIDS.supervisor);
    process.exit(0);
  }
  process.on("SIGTERM",shutdown);process.on("SIGINT",shutdown);
  startTunnel();
}
async function main(){
  fs.mkdirSync(LOG_DIR,{recursive:true,mode:0o700});fs.mkdirSync(RUN_DIR,{recursive:true,mode:0o700});
  switch(command){
    case "run":case "serve":return runSupervisor();
    case "install":return install();
    case "uninstall-persistence":bootout();return unlink(PLIST);
    case "start":return startSupervisor();
    case "stop":return stopAll();
    case "restart":await stopAll();return startSupervisor();
    case "status":return status();
    case "doctor":console.log("neo-node doctor\nnode="+NODE_NAME+" mode="+NODE_MODE);return status();
    default:throw Error("usage: neo-node [install|run|start|stop|restart|status|doctor|uninstall-persistence|serve]");
  }
}
main().catch(e=>{console.error("neo-node: "+e.message);process.exitCode=1});
