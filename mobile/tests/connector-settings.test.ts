import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {neoPersonalURLs} from '../src/config/endpoints.ts';

test('Neo Personal service URLs are JS-owned; Expo trust bootstrap stays native',()=>{
  assert.equal(neoPersonalURLs.origin,'https://my.neo.qili2.com');
  assert.equal(neoPersonalURLs.mobileOTAManifest,
    neoPersonalURLs.origin+'/ota/v1/apps/neo-mobile/manifest');
  for(const value of Object.values(neoPersonalURLs)){
    assert.equal(new URL(value).protocol,'https:');
  }
  const app=readFileSync('../mobile/app.config.js','utf8');
  assert.match(app,/codeSigningCertificate/);
  assert.match(app,/fallbackToCacheTimeout:\s*0/);
  assert.doesNotMatch(app,/disableAntiBrickingMeasures:\s*true/);
  const settings=readFileSync('../mobile/src/connector/ConnectorSettingsScreen.tsx','utf8');
  assert.doesNotMatch(settings,/setUpdateURLAndRequestHeadersOverride/);
});

test('Connector settings, privacy, storage and OTA update controls live in RN',()=>{
  const connector=readFileSync('../mobile/src/connector/ConnectorScreen.tsx','utf8');
  const settings=readFileSync('../mobile/src/connector/ConnectorSettingsScreen.tsx','utf8');
  for(const page of ['updates','privacy','storage','about']){
    assert.match(settings,new RegExp("key: '"+page+"'"));
    assert.match(connector,new RegExp('connectorMenu-'));
  }
  assert.match(connector,/ConnectorSettingsScreen page=\{settingsPage\}/);
  const hook=readFileSync('src/connector/useSignedUpdate.ts','utf8');
  const model=readFileSync('src/connector/updateModel.ts','utf8');
  const jobs=readFileSync('src/JobsScreen.tsx','utf8');
  assert.match(settings,/useSignedUpdate\(\)/);
  assert.doesNotMatch(jobs,/QAUpdateFooter|neoReactRevision|Native comparison|neoReactNativeFallback/);
  assert.match(hook,/Updates\.useUpdates\(\)/);
  assert.match(model,/client\.checkForUpdateAsync\(\)/);
  assert.match(model,/client\.fetchUpdateAsync\(\)/);
  assert.match(hook,/Updates\.reloadAsync\(\)/);
  assert.match(settings,/Check for Updates/);
  assert.match(settings,/neoPublicServices\.website/);
  assert.match(settings,/connectorNeoWebsite/);
  assert.match(settings,/Restart to Apply/);
  assert.match(settings,/runningVersion\(Updates\)/);
  assert.match(settings,/connectorAppVersion/);
  assert.match(connector,/Current: \$\{currentVersion\}/);
  assert.doesNotMatch(settings,/title: 'Version'/);
  for(const id of ['connectorNativeVersion','connectorUIVersion']) assert.match(settings,new RegExp(id));
  assert.doesNotMatch(settings,/Release ID|connectorReleaseID/);
  assert.doesNotMatch(settings,/connectorActiveUpdateID|Updates\.(?:updateId|runtimeVersion|channel)|probeUpdateService|neoPersonalURLs|Personal API|Current JS|JavaScript UI|Signing Certificate/i);
  assert.doesNotMatch(settings+hook+model,/setUpdateURLAndRequestHeadersOverride|disableAntiBrickingMeasures/);
  assert.match(settings,/Linking\.openSettings\(\)/);
  assert.match(settings,/connectorConfirmClearTemp/);
  assert.match(settings,/onClearTemp\(\)/);
  assert.match(settings,/connectorSettingsBack/);
  assert.doesNotMatch(connector,/testID="connectorClearTemp"/,
    'storage mutation is in a confirmation page, not on top-level Connector');
});
