// Development-only publisher for a single signed iOS JavaScript bundle.
// Do not use for production distribution or asset-bearing exports.
import {readFileSync,writeFileSync,mkdirSync,renameSync} from 'node:fs';
import {join,resolve,dirname} from 'node:path';
import {createHash,createSign,randomUUID} from 'node:crypto';
const [dist,root,origin,keyPath,runtime] = process.argv.slice(2);
if (!dist || !root || !origin || !keyPath || !runtime) throw Error('Usage: publish-qa DIST ROOT ORIGIN PRIVATE_KEY RUNTIME');
const url = new URL(origin);
if (url.protocol !== 'http:' || !url.hostname.endsWith('.local') || url.pathname !== '/') throw Error('Local QA .local origin only');
const metadata=JSON.parse(readFileSync(join(dist,'metadata.json'),'utf8')).fileMetadata.ios;
if (metadata.assets.length!==0) throw Error('QA publisher does not support additional assets');
const file=resolve(dist,metadata.bundle);
if (!file.startsWith(resolve(dist)+'/')) throw Error('Invalid bundle path');
const bundle=readFileSync(file);
const hash=createHash('sha256').update(bundle).digest('base64url');
const assetDir=join(root,'assets');
mkdirSync(assetDir,{recursive:true,mode:0o700});
writeFileSync(join(assetDir,hash),bundle);
const manifest=JSON.stringify({id:randomUUID(),createdAt:new Date().toISOString(),runtimeVersion:runtime,
  launchAsset:{hash,key:hash,contentType:'application/javascript',url:new URL('/assets/'+hash,url).href},assets:[],metadata:{},extra:{}});
const signature=createSign('RSA-SHA256').update(manifest).end().sign(readFileSync(keyPath),'base64');
const release=JSON.stringify({manifest,signature});
writeFileSync(join(root,'release.tmp'),release,{mode:0o600});
renameSync(join(root,'release.tmp'),join(root,'release.json'));
console.log('Published signed local QA bundle:',hash);
