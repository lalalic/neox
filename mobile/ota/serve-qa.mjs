// Local Wi-Fi test server. The signing private key is never loaded by the server.
import {createServer} from 'node:http';
import {readFileSync,existsSync} from 'node:fs';
import {join} from 'node:path';
const [root,host,port,runtime]=process.argv.slice(2);
if(!root||!/^10\.|^192\.168\.|^172\.(1[6-9]|2[0-9]|3[01])\./.test(host)||!port||!runtime)
  throw Error('Usage: serve-qa ROOT PRIVATE_LAN_IP PORT RUNTIME');
const common={'expo-protocol-version':'1','expo-sfv-version':'0','cache-control':'no-store'};
const server=createServer((req,res)=>{
  res.on('finish',()=>console.log(new Date().toISOString(),req.method,req.url,res.statusCode));
  if(req.method!=='GET'){res.writeHead(405).end();return;}
  if(req.url==='/manifest'){
    if(req.headers['expo-protocol-version']!=='1'||req.headers['expo-platform']!=='ios'||
       req.headers['expo-runtime-version']!==runtime||!req.headers['expo-expect-signature']){
      res.writeHead(400,common).end();return;
    }
    if(!existsSync(join(root,'release.json'))){res.writeHead(204,common).end();return;}
    const {manifest,signature}=JSON.parse(readFileSync(join(root,'release.json'),'utf8'));
    if(JSON.parse(manifest).runtimeVersion!==runtime){res.writeHead(204,common).end();return;}
    res.writeHead(200,{...common,'content-type':'application/expo+json',
      'expo-signature':'sig="'+signature+'", keyid="main", alg="rsa-v1_5-sha256"'}).end(manifest);
    return;
  }
  const match=/^\/assets\/([A-Za-z0-9_-]{43})$/.exec(req.url??'');
  if(match&&existsSync(join(root,'assets',match[1]))){
    res.writeHead(200,{'content-type':'application/javascript','cache-control':'public, max-age=31536000, immutable'}).end(readFileSync(join(root,'assets',match[1])));return;
  }
  res.writeHead(404).end();
});
server.listen(Number(port),host,()=>console.log('Signed OTA QA server listening'));
