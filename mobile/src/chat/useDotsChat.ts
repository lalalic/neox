import {useEffect,useRef,useState} from 'react';
import {pairedREST,PairedRESTError,type RESTTransport} from '../services/pairedREST';
import {dotAgents,dotThread,dotTuple,sameDot,type DotAgent,type DotThread} from './dots';

const message=(e:unknown)=>e instanceof PairedRESTError&&e.status===403?'Pair again in Connector to use Dots.':
  e instanceof PairedRESTError&&e.status===409?'This agent changed. Select it again.':'Couldn’t reach Dots. Try again.';

export function useDotsChat(transport:RESTTransport|undefined, session:string, enabled:boolean, scope:string){
 const canUse=!!transport&&enabled;
 const api=useRef(transport);api.current=transport;
 const ep=useRef(0), seq=useRef(0), sendingRef=useRef(false);
 const retry=useRef<{key:string;id:string}|null>(null);
 const [agents,setAgents]=useState<DotAgent[]>([]),[selected,setSelected]=useState<DotAgent|null>(null);
 const [thread,setThread]=useState<DotThread|null>(null),[error,setError]=useState('');
 const [picker,setPicker]=useState(false),[loading,setLoading]=useState(false),[sending,setSending]=useState(false);
 const [drafts,setDrafts]=useState<Record<string,string>>({});
 const draft=selected?drafts[selected.id]??'':'';
 useEffect(()=>{
  ep.current++;retry.current=null;sendingRef.current=false;
  setAgents([]);setSelected(null);setThread(null);setDrafts({});setError('');
  setPicker(false);setLoading(false);setSending(false);
  return ()=>{ep.current++;};
 },[canUse,session,scope]);
 const load=async(agent:DotAgent,turn:number)=>{
  if(!api.current)return;
  const data=await pairedREST(api.current,session,{method:'POST',route:'/dots-thread'},dotTuple(agent));
  if(ep.current!==turn)return;
  const view=dotThread(data,agent);
  if(!view)throw new PairedRESTError(409);
  setThread(view);setError('');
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
  if(!api.current||!canUse||sendingRef.current)return;
  setPicker(true);setAgents([]);setLoading(true);setError('');
  const current=ep.current;
  try{
   const data=await pairedREST(api.current,session,{method:'GET',route:'/dots-agents'});
   if(ep.current===current)setAgents(dotAgents(data));
  }catch(e){if(ep.current===current)setError(message(e));}
  finally{if(ep.current===current)setLoading(false);}
 };
 const select=(a:DotAgent|null)=>{
  if(sendingRef.current)return;
  setPicker(false);
  if(a&&selected&&sameDot(a,selected))return;
  ep.current++;retry.current=null;setLoading(false);setError('');setThread(null);setSelected(a);
 };
 const updateDraft=(text:string)=>{if(selected)setDrafts(d=>({...d,[selected.id]:text}));};
 const send=async()=>{
  if(!api.current||!selected||!thread||!sameDot(thread.agent,selected)||sendingRef.current||
      (!thread.questionId&&!thread.canSteer)||!draft.trim())return;
  const target=selected,turn=ep.current,text=draft;
  const key=JSON.stringify([target.id,target.generation,thread.questionId,text]);
  if(retry.current?.key!==key)retry.current={key,id:session+'-'+Date.now()+'-'+(++seq.current)};
  const requestId=retry.current.id;
  sendingRef.current=true;setSending(true);setError('');
  try{
   await pairedREST(api.current,session,{method:'POST',route:'/dots-send'},
    {...dotTuple(target),questionId:thread.questionId,requestId,text});
   if(ep.current!==turn)return;
   retry.current=null;
   setDrafts(d=>d[target.id]===text?{...d,[target.id]:''}:d);
   try{await load(target,turn);}catch{if(ep.current===turn)setError('Message saved; waiting for the conversation to refresh.');}
  }catch(e){if(ep.current===turn)setError(message(e));}
  finally{if(ep.current===turn){sendingRef.current=false;setSending(false);}}
 };
 return {canUse,agents,selected,thread,draft,error,picker,loading,sending,openPicker,
  closePicker:()=>setPicker(false),select,updateDraft,send};
}
