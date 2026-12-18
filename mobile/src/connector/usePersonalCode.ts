import {useEffect,useRef,useState} from 'react';
import {getPersonalSignInCode} from './actions';
import {pairedREST,PairedRESTError,type RESTTransport} from '../services/pairedREST';
export function usePersonalCode(transport:RESTTransport|undefined, session:string, available:boolean, scope:string) {
  const [view,setView]=useState({busy:false,trailing:''});
  const version=useRef(0),active=useRef(false);
  const timer=useRef<ReturnType<typeof setTimeout>|undefined>(undefined);
  useEffect(()=>{
    version.current++;active.current=false;clearTimeout(timer.current);
    setView({busy:false,trailing:''});
    return ()=>{version.current++;active.current=false;clearTimeout(timer.current);};
  },[session,available,scope,!!transport]);
  const request=async()=>{
    if(!transport||!available||active.current)return;
    const started=Date.now(),current=++version.current;
    clearTimeout(timer.current);active.current=true;
    setView({busy:true,trailing:''});
    try{
      const result=await pairedREST(transport,session,getPersonalSignInCode.request);
      if(version.current!==current)return;
      const code=result.code,ttl=result.expiresIn;
      if(typeof code!=='string'||!/^\d{6}$/.test(code)||typeof ttl!=='number'||!Number.isInteger(ttl)||
          ttl<1||ttl>120||started+ttl*1000<=Date.now())throw new PairedRESTError(502);
      setView({busy:false,trailing:code});
      timer.current=setTimeout(()=>{if(version.current===current)setView({busy:false,trailing:''});},
        Math.max(0,started+ttl*1000-Date.now()));
    }catch(error){
      if(version.current!==current)return;
      const status=error instanceof PairedRESTError?error.status:0;
      setView({busy:false,trailing:status===401||status===403?'Pair again':status===404?'Update Neo.app':'Try again'});
    }finally{if(version.current===current)active.current=false;}
  };
  return {view,request};
}
