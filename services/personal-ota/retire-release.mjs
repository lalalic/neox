// Local operator only. Never serve an expired or retired signer as a fallback.
import {homedir} from 'node:os';
import {join} from 'node:path';
import {retireRelease} from './server.mjs';

const [app,runtime,channel,id,retired,flag,...extra]=process.argv.slice(2);
if(!retired||extra.length||(flag!==undefined&&flag!=='--apply')){
  console.error('Usage: node retire-release.mjs APP RUNTIME CHANNEL ACTIVE_ID RETIRED_SIGNER_DIRECTORY_NAME [--apply]');
  process.exitCode=2;
}else{
  const apply=flag==='--apply';
  try{
    await retireRelease({app,runtime,channel,id,retired,apply,
      dataRoot:process.env.NEO_PERSONAL_OTA_DATA_DIR??join(homedir(),'.neo/data/personal-ota'),
      secretsRoot:process.env.NEO_PERSONAL_OTA_SECRETS_DIR??join(homedir(),'.neo/secrets/personal-ota'),
      origin:process.env.NEO_PERSONAL_OTA_ORIGIN??'https://my.neo.qili2.com'});
    console.log(app,runtime,channel,id,apply?'retired':'verified only (no changes)');
  }catch(e){
    console.error('Retirement refused:',e.code??e.message);
    process.exitCode=1;
  }
}
