import {test} from 'node:test';
import assert from 'node:assert/strict';
import {chatIntent,reviewIntent,connectorIntent} from '../src/services/nativeIntents.ts';

test('Chat workflow remains OTA-owned while native receives only exact allowlisted commands',()=>{
  assert.deepEqual(chatIntent('draft.change',{draft:'hello'}),{action:'setDraft',payload:{text:'hello'}});
  assert.equal(chatIntent('draft.change',{draft:'🙂'.repeat(2001)}),null);
  assert.deepEqual(chatIntent('send'),{action:'send',payload:{}});
  assert.deepEqual(chatIntent('attachment.add',{source:'photo'}),{action:'attachPhoto',payload:{}});
  assert.deepEqual(chatIntent('attachment.add',{source:'file'}),{action:'attachFile',payload:{}});
  assert.equal(chatIntent('attachment.add',{source:'url'}),null);
  assert.deepEqual(chatIntent('attachment.remove',{id:'a'}),{action:'removeAttachment',payload:{id:'a'}});
  assert.deepEqual(chatIntent('history.clear'),{action:'clearHistory',payload:{}});
  assert.deepEqual(chatIntent('voice.toggle'),{action:'toggleVoice',payload:{}});
  assert.deepEqual(chatIntent('dictation.toggle'),{action:'toggleDictation',payload:{}});
  assert.deepEqual(chatIntent('preview.markcut',{hash:'a'.repeat(64)}),{action:'openMarkcut',payload:{hash:'a'.repeat(64)}});
  assert.equal(chatIntent('preview.markcut',{hash:'https://evil.invalid/'}),null);
  assert.equal(chatIntent('oauth.token',{token:'secret'}),null);
});

test('Review UI intents cannot fabricate or submit native decisions',()=>{
  const groups=[{id:'g',title:'Review',revisions:[{id:'v',title:'Revision',status:'ready'}]}];
  assert.deepEqual(reviewIntent('openNativeReview',{groupId:'g',revisionId:'v'},groups),
    {action:'openPreview',payload:{id:'v',groupId:'g'}});
  assert.equal(reviewIntent('openNativeReview',{groupId:'g',revisionId:'wrong'},groups),null);
  assert.deepEqual(reviewIntent('removeGroup',{groupId:'g'},groups),{action:'remove',payload:{id:'g'}});
  assert.deepEqual(reviewIntent('retrySync',{},groups),{action:'retrySync',payload:{}});
  assert.equal(reviewIntent('approve',{revisionId:'v'},groups),null);
});

test('Connector preserves current Master and stages only known nearby candidates',()=>{
  const preferred={name:'chengli'},nearby=[{name:'nearby-mac'}];
  assert.deepEqual(connectorIntent('selectMaster',{masterName:'nearby-mac'},preferred,nearby),
    {action:'selectMaster',payload:{masterName:'nearby-mac'}});
  assert.deepEqual(connectorIntent('openRemoteSetup',{masterName:'chengli'},preferred,nearby),
    {action:'openRemoteSetup',payload:{masterName:'chengli'}});
  assert.equal(connectorIntent('selectMaster',{masterName:'unknown'},preferred,nearby),null);
  assert.equal(connectorIntent('openRemoteSetup',{masterName:'nearby-mac'},preferred,nearby),null);
  assert.deepEqual(connectorIntent('clearTemp',{},preferred,nearby),{action:'clearTemp',payload:{}});
  assert.equal(connectorIntent('readSecrets',{},preferred,nearby),null);
  assert.deepEqual(connectorIntent('getPersonalSignInCode',{},preferred,nearby),{action:'getPersonalSignInCode',payload:{}});
  assert.equal(connectorIntent('getPersonalSignInCode',{url:'https://other.invalid'},preferred,nearby),null);
});
