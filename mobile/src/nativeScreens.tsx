import React from 'react';
import {NativeModules} from 'react-native';
import {ChatScreen} from './chat/ChatScreen';
import {DotsDestinationPicker} from './chat/DotsDestinationPicker';
import {useDotsChat} from './chat/useDotsChat';
import type {ChatItem, ChatVoiceState, ChatDictationState} from './chat/model';
import {ReviewScreen} from './review/ReviewScreen';
import {type ReviewGroup} from './review/model';
import {ConnectorScreen} from './connector/ConnectorScreen';
import {type ConnectorScreenProps} from './connector/model';
import {usePersonalCode} from './connector/usePersonalCode';
import type {RESTTransport} from './services/pairedREST';
import {chatIntent,reviewIntent,connectorIntent} from './services/nativeIntents';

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
    const intent=chatIntent(action,payload);
    if(intent)dispatch(props.session,'chat',intent.action,intent.payload);
  };
  const paired=props.pairedREST && typeof props.pairedREST==='object'?props.pairedREST as Record<string,unknown>:null;
  const bridge=NativeModules.NeoMobileBridge;
  const rest:RESTTransport|undefined=typeof bridge?.rest==='function'
    ? (session,method,route,body)=>bridge.rest(session,method,route,body) : undefined;
  const dots=useDotsChat(rest,str(props.session),paired?.enabled===true,str(paired?.revision));
  const selected=dots.selected;
  const destination=dots.canUse?{label:selected?.title??'Neo Chat',choose:()=>void dots.openPicker()}:undefined;
  return <>
    {selected ? <ChatScreen key={selected.id} items={dots.thread?.items??[]} attachments={[]} draft={dots.draft}
      voiceState={{phase:'idle'}} dictationState={{phase:'idle'}} textOnly destination={destination}
      blocked={dots.sending||!(dots.thread?.canSteer||dots.thread?.questionId)}
      composerStatus={dots.error||(dots.sending?'Sending…':dots.thread?.status||undefined)}
      placeholder={dots.thread?.questionId?'Answer this agent':`Message ${selected.title}`}
      onAction={(action,payload)=>{
        if(action==='draft.change'&&typeof payload?.draft==='string')dots.updateDraft(payload.draft);
        else if(action==='send')void dots.send();
        else if(action==='preview.markcut')onAction(action,payload);
      }}/> : <ChatScreen key="neo-chat" items={items} attachments={attachments} draft={str(props.draft)}
      voiceState={voiceState} dictationState={dictationState} onAction={onAction} destination={destination}/>}
    <DotsDestinationPicker visible={dots.picker} agents={dots.agents} error={dots.error} loading={dots.loading}
      onClose={dots.closePicker} onChoose={agent=>{if(agent)onAction('destination.dots');dots.select(agent);}}/>
  </>;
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
    const intent=reviewIntent(action,payload,groups);
    if(intent)dispatch(props.session,'review',intent.action,intent.payload);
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
  const personal = props.personalSignInCode && typeof props.personalSignInCode === 'object'
    ? props.personalSignInCode as Record<string,unknown> : null;
  const trailing = str(personal?.trailing);
  const personalSignInCode = personal ? {
    available: personal.available === true,
    busy: personal.busy === true,
    trailing: /^[0-9]{6}$/.test(trailing) || ['Pair again','Update Neo.app','Try again'].includes(trailing) ? trailing : '',
  } : undefined;
  const restState=props.pairedREST && typeof props.pairedREST==='object'
    ? props.pairedREST as Record<string,unknown> : null;
  const bridge=NativeModules.NeoMobileBridge;
  const transport:RESTTransport|undefined=typeof bridge?.rest==='function'
    ? (session,method,route,body)=>bridge.rest(session,method,route,body) : undefined;
  const canRunREST=restState?.enabled===true&&personalSignInCode?.available===true;
  const local=usePersonalCode(transport,str(props.session),canRunREST,str(restState?.revision));
  const onAction=(action:string,payload:Record<string,unknown>={})=>{
    if(action==='getPersonalSignInCode'&&transport&&restState){void local.request();return;}
    const intent=connectorIntent(action,payload,preferred,nearby);
    if(intent)dispatch(props.session,'connector',intent.action,intent.payload);
  };
  const codeDisplay=transport&&restState ? {...local.view,available:canRunREST} : personalSignInCode;
  return <ConnectorScreen appVersion={str(props.appVersion)} appBuild={str(props.appBuild)} transaction={transaction} preferredMaster={preferred}
    nearbyBridges={nearby} credentialState={{
      hasCredential:state.hasCredential===true,
      checked:state.checked===true,
      authenticated:state.authenticated===true,
    }}
    hasTemporaryFiles={props.hasTemporaryFiles===true} personalSignInCode={codeDisplay}
    captureTour={{
      state:(['none','pending','ready','recording','completed','cancelled'].includes(tourState)?tourState:'none') as ConnectorScreenProps['captureTour']['state'],
      title:str(tour.title),currentIndex:typeof tour.currentIndex==='number'?tour.currentIndex:0,
      shotCount:typeof tour.shotCount==='number'?tour.shotCount:0,
    }} onAction={onAction}/>;
}
