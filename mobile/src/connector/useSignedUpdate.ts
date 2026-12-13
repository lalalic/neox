import {useRef,useState} from 'react';
import * as Updates from 'expo-updates';
import {checkSignedUpdate,updatePresentation,type UpdatePhase} from './updateModel';

/** Both the normal Connector page and the opt-in QA footer use the native SDK. */
export function useSignedUpdate() {
  const snapshot=Updates.useUpdates();
  const [local,setLocal]=useState<UpdatePhase>('idle');
  const locked=useRef(false);
  const state=updatePresentation(Updates.isEnabled,snapshot,local);
  const check=async()=>{
    if (locked.current || state.busy || state.ready || !Updates.isEnabled) return;
    locked.current=true;
    try {setLocal(await checkSignedUpdate(Updates,setLocal));}
    finally {locked.current=false;}
  };
  const restart=async()=>{
    if (locked.current || state.busy || !state.ready || !Updates.isEnabled) return;
    locked.current=true;
    setLocal('restarting');
    try {await Updates.reloadAsync();}
    catch {setLocal('restartFailed');}
    finally {locked.current=false;}
  };
  return {...state,check,restart,canCheck:Updates.isEnabled&&!state.busy&&!state.ready};
}
