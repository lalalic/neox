import {masterCommand,type PreferredMaster,type NearbyBridge} from '../connector/model.ts';
import {nativeReviewTarget,type ReviewGroup} from '../review/model.ts';
import {cleanTopic,type SpeakingPlan} from '../practice/plan.ts';
import {liveConfig,type HistoryEntry} from '../practice/analysis.ts';

/** JS-owned workflow-to-native adapter. The Swift bridge independently checks
 * the current tab session and action/capability; this module never grants
 * permission or handles an OAuth token, URL or private media path. */
type NativeValue = string|number|boolean|null;
export type NativeIntent = {action:string;payload:Record<string,NativeValue>};
const command=(action:string,payload:Record<string,NativeValue>={}):NativeIntent=>({action,payload});

export function chatIntent(action:string,payload:Record<string,unknown>={}):NativeIntent|null {
  switch(action){
    case 'draft.change':
      return typeof payload.draft==='string'&&Array.from(payload.draft).length<=2000
        ? command('setDraft',{text:payload.draft}) : null;
    case 'send':return command('send');
    case 'destination.dots':return command('stopChatAudio');
    case 'attachment.add':
      return payload.source==='photo'?command('attachPhoto'):payload.source==='file'?command('attachFile'):null;
    case 'attachment.remove':return typeof payload.id==='string'?command('removeAttachment',{id:payload.id}):null;
    case 'history.clear':return command('clearHistory');
    case 'voice.toggle':return command('toggleVoice');
    case 'dictation.toggle':return command('toggleDictation');
    case 'preview.markcut':
      return typeof payload.hash==='string'&&/^[a-f0-9]{64}$/.test(payload.hash)
        ? command('openMarkcut',{hash:payload.hash}) : null;
    default:return null;
  }
}

export function reviewIntent(action:string,payload:Record<string,unknown>,groups:readonly ReviewGroup[]):NativeIntent|null {
  switch(action){
    case 'refresh':case 'retrySync':return command(action);
    case 'removeGroup':return typeof payload.groupId==='string'?command('remove',{id:payload.groupId}):null;
    case 'openNativeReview':{
      const target=nativeReviewTarget(groups,payload.groupId,payload.revisionId);
      return target?command('openPreview',{id:target.revisionId,groupId:target.groupId}):null;
    }
    default:return null;
  }
}

export function connectorIntent(
  action:string,payload:Record<string,unknown>,preferred:PreferredMaster,nearby:NearbyBridge[],
):NativeIntent|null {
  switch(action){
    case 'selectMaster':case 'pairMaster':case 'openRemoteSetup':{
      const selected=masterCommand(action,payload,preferred,nearby);
      return selected?command(selected.action,selected.payload):null;
    }
    case 'getPersonalSignInCode':case 'reauthorizePersonalCode':
      return preferred&&Object.keys(payload).length===0?command(action):null;
    case 'createVlog':case 'openPractice':case 'clearTemp':case 'captureTourStart':case 'captureTourResume':case 'captureTourCancel':
      return command(action);
    default:return null;
  }
}

const UUID=/^[0-9A-Fa-f-]{36}$/;
const lang=(v:unknown)=>v==='en'?'en':'zh';
/** 口播 practice: plan/config travel as bounded JSON strings; native records
 * and measures only, and never receives a URL, path or credential from JS. */
export function practiceIntent(action:string,payload:Record<string,unknown>={}):NativeIntent|null {
  switch(action){
    case 'coach.script':{
      const topic=cleanTopic(payload.topic);
      if(!topic)return null;
      const seconds=typeof payload.seconds==='number'?Math.round(payload.seconds):60;
      const framework=typeof payload.framework==='string'?payload.framework.slice(0,64):'';
      return command('generateScript',{topic,language:lang(payload.language),seconds,framework});
    }
    case 'speak':
      return typeof payload.text==='string'&&payload.text.trim()&&payload.text.length<=4000
        ? command('speak',{text:payload.text,language:lang(payload.language)}) : null;
    case 'speak.stop':return command('stopSpeaking');
    case 'record.start':{
      const plan=payload.plan as SpeakingPlan|undefined;
      if(!plan||!Array.isArray(plan.sections))return null;
      const live=liveConfig(plan.language);
      const cues=JSON.stringify({
        sections:plan.sections.map(s=>({title:s.title,prompt:s.prompt,seconds:s.seconds})),
        points:plan.points,
      });
      if(cues.length>8000)return null;
      return command('startRecording',{topic:plan.topic,language:plan.language,seconds:plan.seconds,cues,
        fillers:JSON.stringify(live.fillers),paceMin:live.paceMin,paceMax:live.paceMax,paceUnit:live.paceUnit});
    }
    case 'playback':
      return typeof payload.attemptId==='string'&&UUID.test(payload.attemptId)?command('openPlayback',{attemptId:payload.attemptId}):null;
    case 'coach.feedback':
      return typeof payload.summary==='string'&&payload.summary.length<=8000?command('aiFeedback',{summary:payload.summary}):null;
    case 'history.save':{
      const entry=payload.entry as HistoryEntry|undefined;
      if(!entry||typeof entry.id!=='string'||!UUID.test(entry.id))return null;
      const json=JSON.stringify(entry);
      return json.length<=2000?command('saveAttempt',{entry:json}):null;
    }
    case 'history.clear':return command('clearHistory');
    default:return null;
  }
}
