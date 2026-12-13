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
  disabled:'UI updates are not enabled in this build. The bundled version is in use.',
  checking:'Checking Neo Personal for a signed update…',
  downloading:'Downloading and verifying the update…',
  ready:'Update downloaded. Restart to apply.',
  rollback:'A rollback is ready. Restart to return to the bundled version.',
  current:'Already up to date.',
  rejected:'No newer compatible update was accepted. Current version retained.',
  previousFailure:'The available update failed to launch previously. Current version retained.',
  unchanged:'No new update was downloaded. Current version retained.',
  signature:'Update signature verification failed. Existing version retained.',
  failed:'Update unavailable. Existing version retained.',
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
