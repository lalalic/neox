import {useEffect,useRef,useState} from 'react';
import {pairedREST,PairedRESTError,type RESTTransport} from '../services/pairedREST';
import {cachedDotAgents,dotAgents,dotAgentsCacheValue,dotThread,dotTuple,sameDot,firstSpokenReply,type DotAgent,type DotThread} from './dots';

const message=(e:unknown)=>e instanceof PairedRESTError&&e.status===403?'Pair again in Connector to use Dots.':
  e instanceof PairedRESTError&&e.status===409?'This agent changed. Select it again.':'Couldn’t reach Dots. Try again.';

export function useDotsChat(transport:RESTTransport|undefined, session:string, enabled:boolean, scope:string,
 callbacks?:{voice:(id:string,text?:string)=>void;sentFiles:(ids:string[])=>void;cacheAgents?:(value:string)=>void},
 cachedAgents=''){
 const handlers=useRef(callbacks); handlers.current=callbacks;
 const pendingVoice=useRef<{id:string;baseline:Set<string>;text:string;started:number}|null>(null);
 const canUse=!!transport&&enabled;
 const api=useRef(transport);api.current=transport;
 const ep=useRef(0), seq=useRef(0), sendingRef=useRef(false);
 const retry=useRef<{key:string;id:string}|null>(null);
 // Start from the phone's last verified list; a fresh list replaces it in the background.
 const [agents,setAgents]=useState<DotAgent[]>(()=>cachedDotAgents(cachedAgents));
 const [selected,setSelected]=useState<DotAgent|null>(null);
 const listTurn=useRef(0), saved=useRef(cachedAgents);
 const [thread,setThread]=useState<DotThread|null>(null),[error,setError]=useState('');
 const [picker,setPicker]=useState(false),[loading,setLoading]=useState(false),[sending,setSending]=useState(false);
 const [drafts,setDrafts]=useState<Record<string,string>>({});
 const draft=selected?drafts[selected.id]??'':'';
 useEffect(()=>{
  ep.current++;retry.current=null;sendingRef.current=false;pendingVoice.current=null;
  setSelected(null);setThread(null);setDrafts({});setError('');setLoading(false);setSending(false);
  return ()=>{ep.current++;};
 },[canUse,session,scope]);
 // A different Master (or its cache arriving late) replaces the list shown.
 useEffect(()=>{
  if(cachedAgents===saved.current)return;
  saved.current=cachedAgents;
  const cached=cachedDotAgents(cachedAgents);
  setAgents(current=>cached.length||!cachedAgents?cached:current);
 },[cachedAgents]);
 const refreshAgents=async()=>{
  if(!api.current||!canUse)return;
  const turn=++listTurn.current, current=ep.current;
  setLoading(true);
  try{
   const data=await pairedREST(api.current,session,{method:'GET',route:'/dots-agents'});
   if(ep.current!==current||listTurn.current!==turn)return;
   const fresh=dotAgents(data), value=dotAgentsCacheValue(fresh);
   setAgents(fresh);setError('');
   if(value!==saved.current){saved.current=value;handlers.current?.cacheAgents?.(value);}
  }catch(e){if(ep.current===current&&listTurn.current===turn)setError(message(e));}
  finally{if(ep.current===current&&listTurn.current===turn)setLoading(false);}
 };
 // Load the list as soon as the paired Master is usable, not only when the picker opens.
 useEffect(()=>{
  if(!canUse)return;
  void refreshAgents();
 },[canUse,session,scope]);
 const load=async(agent:DotAgent,turn:number)=>{
  if(!api.current)return;
  const data=await pairedREST(api.current,session,{method:'POST',route:'/dots-thread'},dotTuple(agent));
  if(ep.current!==turn)return;
  const view=dotThread(data,agent);
  if(!view)throw new PairedRESTError(409);
  setThread(view);setError('');
  if(pendingVoice.current){
   const voice=pendingVoice.current;
   const reply=firstSpokenReply(view.items,voice.baseline,voice.text);
   if(reply||Date.now()-voice.started>90_000){
    pendingVoice.current=null;handlers.current?.voice(voice.id,reply??undefined);
   }
  }
 };
 useEffect(()=>{
  if(!selected||!canUse)return;
  const turn=ep.current;let timer:ReturnType<typeof setTimeout>|undefined,stopped=false;
  async function check(){
   if(stopped||ep.current!==turn||!selected)return;
   if(!sendingRef.current){
    try{await load(selected,turn);}catch(e){if(!stopped&&ep.current===turn)setError(message(e));}
   }
   if(!stopped&&ep.current===turn)timer=setTimeout(check,2300);
  }
  void check();
  return ()=>{stopped=true;clearTimeout(timer);};
 },[selected,canUse,scope,session]);
 const openPicker=async()=>{
  if(sendingRef.current)return;
  setPicker(true);setError('');
  await refreshAgents();
 };
 const select=(a:DotAgent|null)=>{
  if(sendingRef.current||(a&&!canUse))return;
  setPicker(false);
  if(a&&selected&&sameDot(a,selected))return;
  ep.current++;retry.current=null;pendingVoice.current=null;setLoading(false);setError('');setThread(null);setSelected(a);
 };
 const clear=async(target:DotAgent)=>{
  if(!api.current||!selected||!sameDot(target,selected)||sendingRef.current)return;
  const turn=ep.current;
  sendingRef.current=true;setSending(true);setError('');
  try {
   await pairedREST(api.current,session,{method:'POST',route:'/dots-clear'},{...dotTuple(target),confirmed:true});
   if(ep.current!==turn)return;
   sendingRef.current=false;
   select(null);
  } catch(e){if(ep.current===turn)setError(message(e));}
  finally{if(ep.current===turn||!sendingRef.current){sendingRef.current=false;setSending(false);}}
 };
 const updateDraft=(text:string)=>{if(selected)setDrafts(d=>({...d,[selected.id]:text}));};
 const send=async(attachmentIds:string[]=[], spoken?:{id:string;text:string})=>{
  const text=spoken?.text??draft;
  if(!api.current||!selected||!thread||!sameDot(thread.agent,selected)||sendingRef.current||
      (!thread.questionId&&!thread.canSteer)||(!text.trim()&&!attachmentIds.length)){
   if(spoken)handlers.current?.voice(spoken.id);
   return;
  }
  const target=selected,turn=ep.current;
  const key=JSON.stringify([target.id,target.generation,thread.questionId,text,attachmentIds,spoken?.id]);
  if(retry.current?.key!==key)retry.current={key,id:session+'-'+Date.now()+'-'+(++seq.current)};
  const requestId=retry.current.id;
  sendingRef.current=true;setSending(true);setError('');
  pendingVoice.current=null;
  try{
   await pairedREST(api.current,session,{method:'POST',route:'/dots-send'},
    {...dotTuple(target),questionId:thread.questionId,requestId,text,...(attachmentIds.length?{attachmentIds}:{})});
   if(ep.current!==turn)return;
   retry.current=null;
   if(spoken)pendingVoice.current={id:spoken.id,text,baseline:new Set(thread.items.map(item=>item.id)),started:Date.now()};
   else setDrafts(d=>d[target.id]===text?{...d,[target.id]:''}:d);
   if(attachmentIds.length)handlers.current?.sentFiles(attachmentIds);
   try{await load(target,turn);}catch{if(ep.current===turn)setError('Message saved; waiting for the conversation to refresh.');}
  }catch(e){if(ep.current===turn){setError(message(e));if(spoken)handlers.current?.voice(spoken.id);}}
  finally{if(ep.current===turn){sendingRef.current=false;setSending(false);}}
 };
 return {canUse,agents,selected,thread,draft,error,picker,loading,sending,openPicker,
  closePicker:()=>setPicker(false),select,updateDraft,send,clear};
}
