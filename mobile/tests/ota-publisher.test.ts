import test, {type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,createHash,verify} from 'node:crypto';
import {existsSync,mkdirSync,mkdtempSync,readFileSync,rmSync,symlinkSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {spawnSync} from 'node:child_process';
import {fileURLToPath,URL} from 'node:url';

const publisher=fileURLToPath(new URL('../ota/publish-personal.mjs',import.meta.url));
const origin='https://updates.example.org';
const {privateKey,publicKey}=generateKeyPairSync('rsa',{modulusLength:2048});
function fixture(t: TestContext){
  const dir=mkdtempSync(join(tmpdir(),'neo-ota-prepare-')),dist=join(dir,'dist');
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const out=join(dir,'release.json'),key=join(dir,'key.pem'),bundle='_expo/static/js/ios/example.hbc';
  mkdirSync(join(dist,'_expo/static/js/ios'),{recursive:true});
  mkdirSync(join(dist,'assets'));
  writeFileSync(key,privateKey.export({format:'pem',type:'pkcs8'}),{mode:0o600});
  writeFileSync(join(dist,bundle),'console.log("fixture")');
  const prepare=(assets:unknown[])=>{
    writeFileSync(join(dist,'metadata.json'),JSON.stringify({version:0,bundler:'metro',fileMetadata:{ios:{bundle,assets}}}));
    return spawnSync(process.execPath,[publisher,'prepare',dist,out,origin,key,'example-native','staging','example-app'],{encoding:'utf8'});
  };
  return {prepare,dist,out,dir};
}

test('prepare signs SDK 58 Metro records and legacy strings, preserving launch and deduping bytes',t=>{
  const {dist,prepare,out}=fixture(t);
  const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lGQAAAAASUVORK5CYII=','base64');
  const key=createHash('md5').update(png).digest('hex'),hash=createHash('sha256').update(png).digest('base64url');
  // Expo CLI createMetadataJson writes {path: "assets/<fileHash>", ext: "png"}.
  const image={path:'assets/'+key,ext:'png'};
  writeFileSync(join(dist,image.path),png);
  writeFileSync(join(dist,'assets/duplicate.PNG'),png);
  writeFileSync(join(dist,'assets/regular.ttf'),'test-font');
  writeFileSync(join(dist,'assets/no-extension'),'test-binary');
  const result=prepare([image,image,'assets/duplicate.PNG','assets/regular.ttf','assets/no-extension']);
  assert.equal(result.status,0,result.stderr);
  const release=JSON.parse(readFileSync(out,'utf8')),manifest=JSON.parse(release.payload);
  assert(verify('RSA-SHA256',Buffer.from(release.payload),publicKey,Buffer.from(release.signature,'base64')));
  assert.equal(manifest.launchAsset.contentType,'application/javascript');
  assert.equal(manifest.launchAsset.key,manifest.launchAsset.hash);
  assert.equal(manifest.assets.length,3);
  assert.deepEqual(manifest.assets[0],{key,hash,fileExtension:'.png',contentType:'image/png',
    url:origin+'/ota/v1/apps/example-app/assets/'+hash});
  assert.equal(manifest.assets[1].fileExtension,'.ttf');
  assert.equal(manifest.assets[1].contentType,'font/ttf');
  assert.equal(typeof manifest.assets[2].fileExtension,'string');
  assert.equal(manifest.assets[2].contentType,'application/octet-stream');
  assert.equal(release.assets.length,4);
  assert.equal(release.assets[1].data,png.toString('base64'));
});

test('prepare rejects invalid object names, extension injection and paths escaping the export',t=>{
  const {prepare,dist,out,dir}=fixture(t);
  const outside=join(dir,'outside.png');
  writeFileSync(outside,'not an export');
  writeFileSync(join(dist,'assets/valid'),'valid');
  symlinkSync(outside,join(dist,'assets/link'));
  for(const entry of [null,{}, {path:42,ext:'png'}, {path:'assets/valid',ext:'../png'},
    {path:'assets/valid',ext:42}, {path:'../outside.png',ext:'png'}, 'assets/link',
    {path:join(dist,'assets/valid'),ext:'png'}, {path:'assets/../assets/valid',ext:'png'}]){
    const result=prepare([entry]);
    assert.notEqual(result.status,0,JSON.stringify(entry));
    assert.equal(existsSync(out),false);
  }
});
