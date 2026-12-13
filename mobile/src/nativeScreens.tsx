import React from 'react';
import {NativeModules} from 'react-native';
import {ChatScreen} from './chat/ChatScreen';
import type {ChatItem, ChatVoiceState, ChatDictationState} from './chat/model';
import {ReviewScreen} from './review/ReviewScreen';
import {nativeReviewTarget, type ReviewGroup} from './review/model';
import {ConnectorScreen} from './connector/ConnectorScreen';
import type {ConnectorScreenProps} from './connector/model';

type NativePayload = Record<string,string|number|boolean|null>;
type NativeProps = Record<string,unknown>;

function str(value: unknown, fallback = ''):string {
  return typeof value === 'string'?value:fallback;
}
function rows(value:unknown): Record<string,unknown>[] {
  return Array.isArray(value)?value.filter(item=>item!==null && typeof item==='object' && !Array.isArray(item)):[];
}
// The only native entry point is a narrow Obj-C module with per-tab session
// validation. JS never receives Keychain tokens, file paths, or direct gateway
// capabilities. Missing module => no fake success.
function dispatch(session:unknown, area:'chat'|'review'|'connector', action:string, payload:NativePayload={}) {
  if (typeof session !== 'string'||!/^[0-9a-f-]{36}$/i.test(session))return;
  NativeModules.NeoMobileBridge?.dispatch?.(session,area,action,payload);
}
export function ReactChatRoot(props:NativeProps) {
  const items:ChatItem[]=rows(props.items).map(item=>({
    id:str(item.id), kind:['owner','report','job'].includes(str(item.kind))?str(item.kind) as ChatItem['kind']:'report',
    text:str(item.text), at:str(item.at),status:typeof item.status==='string'?item.status:null,
    level:typeof item.level==='string'?item.level:null,
    jobId:typeof item.jobId==='string'?item.jobId:null,
    source:typeof item.source==='string'?item.source:null,
    repository:typeof item.repository==='string'?item.repository:null,
    dateLabel:str(item.dateLabel),
  }));
  const attachments=rows(props.attachments).map(item=>({id:str(item.id),name:str(item.name)}));
  const phase=str(props.voicePhase,'idle');
  const voiceState:ChatVoiceState={
    phase: (['idle','starting','listening','thinking','speaking','stopped','error'].includes(phase)?phase:'idle') as ChatVoiceState['phase'],
    error:str(props.voiceError)||null,
  };
  const dictationState:ChatDictationState={
    phase:props.dictationRecording===true?'recording':props.dictationStarting===true?'starting':
      str(props.dictationError)?'error':'idle',
    error:str(props.dictationError)||null,
  };
  const onAction=(action:string,payload:Record<string,unknown>={})=>{
    switch(action){
    case 'draft.change':
      if(typeof payload.draft==='string' && Array.from(payload.draft).length<=2000)
        dispatch(props.session,'chat','setDraft',{text:payload.draft});
      break;
    case 'send':dispatch(props.session,'chat','send');break;
    case 'attachment.add':
      if(payload.source==='photo'||payload.source==='file')
        dispatch(props.session,'chat',payload.source==='photo'?'attachPhoto':'attachFile');
      break;
    case 'attachment.remove':
      if(typeof payload.id==='string')dispatch(props.session,'chat','removeAttachment',{id:payload.id});
      break;
    case 'history.clear':dispatch(props.session,'chat','clearHistory');break;
    case 'voice.toggle':dispatch(props.session,'chat','toggleVoice');break;
    case 'dictation.toggle':dispatch(props.session,'chat','toggleDictation');break;
    case 'preview.markcut':
      if(typeof payload.hash==='string'&&/^[a-f0-9]{64}$/i.test(payload.hash))
        dispatch(props.session,'chat','openMarkcut',{hash:payload.hash});
      break;
    default:break;
    }
  };
  return <ChatScreen items={items} attachments={attachments} draft={str(props.draft)}
    voiceState={voiceState} dictationState={dictationState} onAction={onAction}/>;
}

export function ReactReviewRoot(props:NativeProps) {
  const safeText=(value:unknown):string=>{
    if(typeof value!=='string'||value.length>512||/[\\/]/.test(value)||/https?:|bearer\s/i.test(value))return '';
    return value;
  };
  const groups:ReviewGroup[]=rows(props.groups).map(raw=>({
    id:safeText(raw.id),title:safeText(raw.title)||'Review',
    ...(safeText(raw.subtitle)?{subtitle:safeText(raw.subtitle)}:{}),
    ...(typeof raw.pendingCount==='number'?{pendingCount:raw.pendingCount}:{}),
    revisions:rows(raw.revisions).map(item=>({
      id:safeText(item.id),title:safeText(item.title)||'Revision',
      subtitle:safeText(item.subtitle)||undefined,status:safeText(item.status)||'unknown',
      ...(typeof item.reviewActionable==='boolean'?{reviewActionable:item.reviewActionable}:{}),
      ...(typeof item.canDeliver==='boolean'?{canDeliver:item.canDeliver}:{}),
      ...(item.mode==='questions'||item.mode==='comments'?{mode:item.mode as 'questions'|'comments'}:{}),
      ...(typeof item.createdAt==='string'&&/^\d{4}-\d\d-\d\dT/.test(item.createdAt)?{createdAt:item.createdAt}:{}),
      ...(item.decision&&typeof item.decision==='object'&&['approved','changes_requested'].includes(str((item.decision as Record<string,unknown>).decision))?{
        decision:{decision:str((item.decision as Record<string,unknown>).decision) as 'approved'|'changes_requested',
          ...(typeof (item.decision as Record<string,unknown>).submittedAt==='string'?{submittedAt:safeText((item.decision as Record<string,unknown>).submittedAt)}:{})}
      }:{}),
    })),
  })).filter(group=>group.id.length>0);
  const onAction=(action:string,payload:Record<string,unknown>={})=>{
    switch(action){
    case 'refresh':case 'retrySync':
      dispatch(props.session,'review',action);break;
    case 'removeGroup':
      if(typeof payload.groupId==='string')dispatch(props.session,'review','remove',{id:payload.groupId});
      break;
    case 'openNativeReview': {
      const target=nativeReviewTarget(groups,payload.groupId,payload.revisionId);
      // Bind the explicit native-only action to the exact currently rendered
      // group and revision. JS cannot submit or queue a decision.
      if(target)dispatch(props.session,'review','openPreview',{id:target.revisionId,groupId:target.groupId});
      break;
    }
    default:break;
    }
  };
  return <ReviewScreen groups={groups} syncStatus={{syncing:props.syncing===true,error:str(props.syncError)||undefined}}
    selectedRevisionId={typeof props.requestedPreviewID==='string'?props.requestedPreviewID:undefined}
    queuedFeedbackIds={Array.isArray(props.queuedFeedbackIds)?props.queuedFeedbackIds.filter((x):x is string=>typeof x==='string'):[]}
    refreshing={props.syncing===true} onAction={onAction}/>;
}

export function ReactConnectorRoot(props:NativeProps) {
  const preferred=props.preferredMaster && typeof props.preferredMaster==='object' && 'name' in props.preferredMaster
    ? {name:str((props.preferredMaster as {name:unknown}).name)}:null;
  const nearby=rows(props.nearbyBridges).map(item=>({name:str(item.name),displayName:str(item.displayName,str(item.name))}));
  const state=(props.credentialState && typeof props.credentialState==='object'
    ? props.credentialState: {}) as Record<string,unknown>;
  const allowedState=['active','completed','failed','cancelled','timeout'];
  const tx=props.transaction && typeof props.transaction==='object' && !Array.isArray(props.transaction)
    ? props.transaction as Record<string,unknown>:null;
  const transaction:ConnectorScreenProps['transaction']=tx&&allowedState.includes(str(tx.state))?{
    id:str(tx.id),state:str(tx.state) as NonNullable<ConnectorScreenProps['transaction']>['state'],
    label:str(tx.label,'Phone work'),startedAt:str(tx.startedAt),expiresAt:str(tx.expiresAt),
    ...(typeof tx.endedAt==='string'?{endedAt:tx.endedAt}:{}),
  }:null;
  const tour=props.captureTour && typeof props.captureTour==='object' ?props.captureTour as Record<string,unknown>:{};
  const tourState=str(tour.state);
  const onAction=(action:string,payload:Record<string,unknown>={})=>{
    switch(action){
    case 'selectMaster':
      if(typeof payload.masterName==='string')dispatch(props.session,'connector','selectMaster',{masterName:payload.masterName});
      break;
    case 'pairMaster':
      if(typeof payload.masterName==='string')dispatch(props.session,'connector','pairMaster',{masterName:payload.masterName});
      break;
    case 'openRemoteSetup':dispatch(props.session,'connector','showRemote');break;
    case 'createVlog':dispatch(props.session,'connector','createVlog');break;
    case 'clearTemp':dispatch(props.session,'connector','clearTemp');break;
    case 'captureTourStart':case 'captureTourResume':case 'captureTourCancel':
      dispatch(props.session,'connector',action);break;
    default:break;
    }
  };
  return <ConnectorScreen transaction={transaction} preferredMaster={preferred}
    nearbyBridges={nearby} credentialState={{
      hasCredential:state.hasCredential===true,
      checked:state.checked===true,
      authenticated:state.authenticated===true,
    }} requestsLog={Array.isArray(props.requestsLog)?props.requestsLog.filter((x):x is string=>typeof x==='string'):[]}
    registeredTools={Array.isArray(props.registeredTools)?props.registeredTools.filter((x):x is string=>typeof x==='string'):[]}
    hasTemporaryFiles={props.hasTemporaryFiles===true}
    captureTour={{
      state:(['none','pending','ready','recording','completed','cancelled'].includes(tourState)?tourState:'none') as ConnectorScreenProps['captureTour']['state'],
      title:str(tour.title),currentIndex:typeof tour.currentIndex==='number'?tour.currentIndex:0,
      shotCount:typeof tour.shotCount==='number'?tour.shotCount:0,
    }} onAction={onAction}/>;
}
