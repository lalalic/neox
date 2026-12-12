// Keep the update trust root in the native binary, not in JavaScript.
const fs=require('node:fs');
const config=require('./app.config.js')();
const u=config.updates;
const plist=require('@expo/plist').default;
const out={EXUpdatesEnabled:u.enabled, EXUpdatesRuntimeVersion:config.runtimeVersion,
  EXUpdatesHasEmbeddedUpdate:true, EXUpdatesCheckOnLaunch:'ALWAYS', EXUpdatesLaunchWaitMs:0};
if(u.enabled) Object.assign(out,{EXUpdatesURL:u.url,
  EXUpdatesCodeSigningCertificate:fs.readFileSync(u.codeSigningCertificate,'utf8'),
  EXUpdatesCodeSigningMetadata:u.codeSigningMetadata,
  EXUpdatesCodeSigningAllowUnsignedManifests:false,
  EXUpdatesRequestHeaders:u.requestHeaders||{}});
fs.writeFileSync('../Neox/Resources/Expo.plist',plist.build(out));
