import {masterCommand,type PreferredMaster,type NearbyBridge} from '../connector/model.ts';
import {nativeReviewTarget,type ReviewGroup} from '../review/model.ts';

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
    case 'createVlog':case 'clearTemp':case 'captureTourStart':case 'captureTourResume':case 'captureTourCancel':
      return command(action);
    default:return null;
  }
}
