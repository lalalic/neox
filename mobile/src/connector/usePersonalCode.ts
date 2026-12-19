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
    const current=++version.current;
    clearTimeout(timer.current);active.current=true;
    setView({busy:true,trailing:''});
    try{
      let started=Date.now();
      const get=(bind=false)=>pairedREST(transport,session,getPersonalSignInCode.request,bind?{bindExisting:'true'}:{});
      let result:Record<string,unknown>;
      try {result=await get();}
      catch(error){
        if(!(error instanceof PairedRESTError)||error.status!==403||version.current!==current)throw error;
        started=Date.now();
        result=await get(true);
      }
      const deadline=started+75_000;
      while(result.status==='approval_required'){
        if(version.current!==current)return;
        const verification=result.verificationCode;
        if(typeof verification!=='string'||!/^\d{6}$/.test(verification))throw new PairedRESTError(502);
        setView({busy:true,trailing:'Confirm on Mac: '+verification});
        await new Promise<void>(resolve=>setTimeout(resolve,1500));
        if(version.current!==current)return;
        if(Date.now()>=deadline){setView({busy:false,trailing:'Confirmation expired'});return;}
        started=Date.now();
        result=await get(true);
      }
      if(version.current!==current)return;
      if(result.status==='denied'){setView({busy:false,trailing:'Not approved'});return;}
      const code=result.code,ttl=result.expiresIn;
      if(typeof code!=='string'||!/^\d{6}$/.test(code)||typeof ttl!=='number'||!Number.isInteger(ttl)||
          ttl<1||ttl>120||started+ttl*1000<=Date.now())throw new PairedRESTError(502);
      setView({busy:false,trailing:code});
      timer.current=setTimeout(()=>{if(version.current===current)setView({busy:false,trailing:''});},
        Math.max(0,started+ttl*1000-Date.now()));
    }catch(error){
      if(version.current!==current)return;
      const status=error instanceof PairedRESTError?error.status:0;
      setView({busy:false,trailing:status===401||status===403?'Sign-in access unavailable':status===404?'Update Neo.app':'Try again'});
    }finally{if(version.current===current)active.current=false;}
  };
  return {view,request};
}
