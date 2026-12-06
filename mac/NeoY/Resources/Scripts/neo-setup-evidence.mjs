// Convert only trusted local tool execution evidence to a handoff. The
// WebHelm Action's independent verify() still must pass after this returns.
export function observedReceipt(state){
 if(!state||typeof state.origin!=='string'||!Array.isArray(state.controls))return null;
 const controls=state.controls.map(s=>typeof s==='string'?s.toLowerCase():'');
 if(state.path==='settings'&&controls.some(s=>s==='neo'||s==='neo\nneo')){
  return {status:'probe_required',phase:'probe',message:'An existing Neo connector was observed. A real remote Neo bootstrap probe is still required.'};
 }
 if(state.path==='settings'&&state.endpointField===true&&state.endpointFilled===true){
  return {status:'waiting_user',phase:'authorization',message:'The Neo MCP endpoint is filled. Review the connector and complete authorization, then resume.'};
 }
 if(controls.some(s=>s==='sign in'||s==='log in')&&!controls.some(s=>s==='neo'||s==='neo\nneo'||s==='disconnect'||s==='refresh tools')){
  return {status:'waiting_user',phase:'login',message:'Sign in on the selected platform, then resume setup.'};
 }
 return null;
}
export function parseRecovery(events){
 let last,settled=false,observations=0,checkpoint=null;
 for(const event of events){
  if(event.type==='message_end'&&event.message?.role==='assistant')last=event.message;
  if(event.type==='agent_settled'&&!event.aborted)settled=true;
  if(event.type==='tool_execution_start'&&event.toolName==='neo_setup_browser')checkpoint=null;
  if(event.type==='tool_execution_end'&&event.toolName==='neo_setup_browser'&&event.isError===false){
   observations++;
   const t=event.result?.content?.find(c=>c.type==='text')?.text;
   try{checkpoint=observedReceipt(JSON.parse(t))}catch{checkpoint=null}
  }
 }
 if(!observations)throw Error('Pi setup recovery had no successful tool evidence (model stop: '+(last?.stopReason||'none')+')');
 if(settled&&last&&['stop','end_turn'].includes(last.stopReason)){
  try{
   const value=JSON.parse(last.content.filter(c=>c.type==='text').map(c=>c.text).join('').trim());
   if(value&&['waiting_user','probe_required','unsupported'].includes(value.status)&&typeof value.phase==='string'&&typeof value.message==='string'&&value.message.length<=1000&&Object.keys(value).every(k=>['status','phase','message'].includes(k)))return value;
  }catch{}
 }
 // A provider outage or invalid final message does not invalidate an actual
 // terminal browser observation. No checkpoint -> fail closed. Never infer
 // "connected" or "verified" here.
 if(checkpoint)return checkpoint;
 throw Error('Pi recovery did not settle with a verifiable browser handoff');
}
