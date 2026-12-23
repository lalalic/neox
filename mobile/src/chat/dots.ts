import type {ChatItem} from './model';

export type DotAgent = {id:string;slot:number;generation:number;title:string;state:string;mode:'chat'|'api'};
/** Neos internal seat numbers: Dot seats are 1-40, other hosts use bands of 1000 (muse.1 is 1001). */
export const MAX_DOT_SLOT=99_999;
export const MAX_DOT_AGENTS=100;
export type DotThread = {agent:DotAgent;items:ChatItem[];questionId:string|null;canSteer:boolean;status:string};
const record=(v:unknown):Record<string,unknown>=>v&&typeof v==='object'&&!Array.isArray(v)?v as Record<string,unknown>:{};
const hex=(v:unknown):v is string=>typeof v==='string'&&/^[a-f0-9]{48}$/.test(v)&&v.length===48;
const routing=(v:unknown):DotAgent|null=>{
  const a=record(v);
  if(!hex(a.id)||typeof a.slot!=='number'||!Number.isInteger(a.slot)||a.slot<1||a.slot>MAX_DOT_SLOT||
    typeof a.generation!=='number'||!Number.isSafeInteger(a.generation)||a.generation<1)return null;
  return {id:a.id,slot:a.slot,generation:a.generation,title:typeof a.title==='string'&&a.title.trim()?a.title.slice(0,80):'Agent '+a.slot,
    state:typeof a.state==='string'?a.state.slice(0,24):'offline',mode:a.mode==='api'?'api':'chat'};
};
export const dotTuple=(a:DotAgent)=>({seatId:a.id,slot:a.slot,generation:a.generation});
export const sameDot=(a:DotAgent,b:DotAgent)=>a.id===b.id&&a.slot===b.slot&&a.generation===b.generation;

export function dotAgents(value:Record<string,unknown>):DotAgent[]{
  if(!Array.isArray(value.agents))return [];
  const unique=new Map<number,DotAgent>();
  for(const row of value.agents){
    const agent=routing(row);
    if(agent&&!unique.has(agent.slot))unique.set(agent.slot,agent);
  }
  return [...unique.values()].sort((a,b)=>a.slot-b.slot).slice(0,MAX_DOT_AGENTS);
}

/** The phone keeps the last verified list (titles and seat numbers only) so the
 * picker can show it at once while a fresh list loads in the background. */
export function cachedDotAgents(raw:unknown):DotAgent[]{
  if(typeof raw!=='string'||!raw||raw.length>32768)return [];
  try{
    const value=JSON.parse(raw);
    return Array.isArray(value)?dotAgents({agents:value}):[];
  }catch{return [];}
}
export const dotAgentsCacheValue=(agents:DotAgent[])=>JSON.stringify(agents.map(a=>
  ({id:a.id,slot:a.slot,generation:a.generation,title:a.title,state:a.state,mode:a.mode})));

export function dotAgentStateLabel(agent:DotAgent):string{
  if(agent.mode==='api')return 'API mode';
  return agent.state==='waiting'?'Waiting':agent.state==='working'?'Working':
    agent.state==='disconnected'||agent.state==='stopped'?'Offline':'Unavailable';
}

export function dotThread(value:Record<string,unknown>,requested:DotAgent):DotThread|null{
  const a=routing(value.agent);
  if(!a||!sameDot(a,requested))return null;
  const q=record(value.pending);
  const items:ChatItem[]=Array.isArray(value.messages)?value.messages.slice(-60).flatMap((raw:unknown)=>{
    const row=record(raw);
    if(!hex(row.id)||typeof row.at!=='string'||typeof row.text!=='string'||
      (row.role!=='user'&&row.role!=='assistant'))return [];
    return [{id:row.id, kind:row.role==='user'?'owner':'report',text:row.text,at:row.at,
      dateLabel:'',source:null} as ChatItem];
  }):[];
  const status:Record<string,string>={working:'Agent is working',delivered:'Delivered · waiting for the agent',
    queued:'Saved · waiting for the agent',offline:'Saved · worker not connected'};
  return {agent:a,items,questionId:hex(q.id)?q.id:null,canSteer:value.canSteer===true,
    status: typeof value.ownerProgress==='string' ? status[value.ownerProgress]??'' :
      hex(q.id)?'Waiting for your answer': a.state==='working'?'Agent is working':''};
}


export function dotComposerPlaceholder(thread:DotThread|null, sending:boolean, error:string):string {
  if (sending) return 'Sending…';
  if (error) return error;
  if (!thread) return 'Loading conversation…';
  if (thread.questionId) return 'Answer neo';
  if (thread.agent.mode==='api') return 'In API mode, switch it to chat on Neos';
  return thread.canSteer ? 'Working, steer neo' : 'Neo unavailable';
}

export function firstSpokenReply(items:ChatItem[], baseline:Set<string>, sent:string):string|null {
  const newlyVisible=items.filter(item=>!baseline.has(item.id));
  const own=newlyVisible.filter(item=>item.kind==='owner'&&item.text.trim()===sent.trim());
  if(own.length!==1)return null;
  for(const item of newlyVisible.slice(newlyVisible.indexOf(own[0])+1)) {
    if(item.kind==='owner')return null;
    if(item.kind==='report'&&item.text.trim())return item.text;
  }
  return null;
}
