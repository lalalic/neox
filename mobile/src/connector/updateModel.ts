/** Public Expo result fields only. Never expose raw error text (it can include URLs). */
export type UpdateClient = {
  isEnabled: boolean;
  checkForUpdateAsync(): Promise<{isAvailable:boolean; isRollBackToEmbedded:boolean; reason?:string}>;
  fetchUpdateAsync(): Promise<{isNew:boolean; isRollBackToEmbedded:boolean}>;
};
export type UpdatePhase = 'idle'|'disabled'|'checking'|'downloading'|'ready'|'rollback'|'current'|
  'rejected'|'previousFailure'|'unchanged'|'signature'|'failed'|'restarting'|'restartFailed';
export const updateMessage:Record<UpdatePhase,string> = {
  idle:'',
  disabled:'Updates aren’t available right now.',
  checking:'Checking for updates…',
  downloading:'Downloading the update…',
  ready:'Update downloaded. Restart to apply.',
  rollback:'Restart to return to the previous app version.',
  current:'Already up to date.',
  rejected:'No update is available for this version.',
  previousFailure:'The last update couldn’t start. You’re still on the current version.',
  unchanged:'No new update was downloaded.',
  signature:'This update couldn’t be verified. You’re still on the current version.',
  failed:'Couldn’t check for an update. Please try again.',
  restarting:'Restarting Neo Mobile…',
  restartFailed:'Restart failed. Close and reopen Neo Mobile to apply the pending update.',
};

export function updateFailure(error:unknown):'signature'|'failed' {
  const message=error&&typeof error==='object'&&'message' in error ? String(error.message):'';
  return /signature|certificate|signing/i.test(message)?'signature':'failed';
}

export async function checkSignedUpdate(client:UpdateClient,progress:(state:UpdatePhase)=>void):Promise<UpdatePhase>{
  if (!client.isEnabled) return 'disabled';
  try {
    progress('checking');
    const response=await client.checkForUpdateAsync();
    if (!response.isAvailable&&!response.isRollBackToEmbedded) {
      if (response.reason==='updatePreviouslyFailed') return 'previousFailure';
      return response.reason==='noUpdateAvailableOnServer'?'current':'rejected';
    }
    progress('downloading');
    const download=await client.fetchUpdateAsync();
    if (download.isRollBackToEmbedded) return 'rollback';
    return download.isNew?'ready':'unchanged';
  } catch(error) {return updateFailure(error);}
}

type UpdateSnapshot={
  isUpdatePending:boolean; isChecking:boolean; isDownloading:boolean; isRestarting:boolean;
  isStartupProcedureRunning:boolean; downloadedUpdate?:{type:string};
  downloadError?:unknown; checkError?:unknown;
};

/** Startup may finish off-screen. A fetched bundle is not the running bundle. */
export function updatePresentation(enabled:boolean, snapshot:UpdateSnapshot, local:UpdatePhase){
  const ready=enabled&&(snapshot.isUpdatePending||local==='ready'||local==='rollback'||local==='restartFailed');
  const restarting=snapshot.isRestarting||local==='restarting';
  const downloading=snapshot.isDownloading||local==='downloading';
  const busy=enabled&&(snapshot.isStartupProcedureRunning||snapshot.isChecking||
    local==='checking'||downloading||restarting);
  let phase=local;
  if (!enabled) phase='disabled';
  else if (restarting) phase='restarting';
  else if (local==='restartFailed') phase='restartFailed';
  else if (busy) phase=downloading?'downloading':'checking';
  else if (ready) phase=local==='rollback'||snapshot.downloadedUpdate?.type==='rollback'?'rollback':'ready';
  else if (local==='idle'&&(snapshot.downloadError||snapshot.checkError))
    phase=updateFailure(snapshot.downloadError??snapshot.checkError);
  return {busy,ready,phase,message:updateMessage[phase]};
}

/** Describe only the running bundle, never a downloaded update awaiting restart. */
export function runningVersion(info:{
  runtimeVersion:string|null; createdAt:Date|null;
  isEmbeddedLaunch:boolean; isEnabled:boolean;
}){
  const date=info.createdAt;
  const pad=(n:number)=>String(n).padStart(2,'0');
  const local=date&&Number.isFinite(date.getTime())
    ? `${date.getFullYear()}-${pad(date.getMonth()+1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`
    : null;
  return {
    native:info.runtimeVersion??'Unavailable',
    ui:info.isEmbeddedLaunch?'Built-in':!info.isEnabled?'Unavailable':local??'Unavailable',
  };
}
