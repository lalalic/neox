import {test} from 'node:test';
import assert from 'node:assert/strict';
import {canDecide, groupHasQueuedFeedback, groupReviewEntries, normalizedComments, revisionIdentity, revisionStatus, type ReviewGroup, type ReviewRevision} from '../src/review/model.ts';
const rev=(id:string,createdAt=''):ReviewRevision=>({id,title:id,status:'ready',createdAt});
test('Relay Job task entries group into a single row with newest-first distinct revisions',()=>{
  const groups=groupReviewEntries([{...rev('older','2026-01-01'),jobId:'j',taskId:'t'},{...rev('newer','2026-02-01'),jobId:'j',taskId:'t'},{...rev('newer','2026-02-01'),jobId:'j',taskId:'t'}]);
  assert.equal(groups.length,1);assert.deepEqual(groups[0].revisions.map(r=>r.id),['newer','older']);
});
test('decisions require current actionable deliverable unqueued revision',()=>{
  assert.equal(canDecide(rev('a'),true,false),true);assert.equal(canDecide({...rev('b'),status:'superseded'},true,false),false);assert.equal(canDecide(rev('c'),true,true),false);assert.equal(canDecide({...rev('d'),reviewActionable:false},true,false),false);
});
test('request changes needs a nonblank overall or scene comment',()=>{
  assert.deepEqual(normalizedComments({overall:'  ',scenes:{}}),[]);
  assert.deepEqual(normalizedComments({overall:' needs work ',scenes:{}}).map(c=>c.text),['needs work']);
  assert.deepEqual(normalizedComments({overall:'',scenes:{s:{sceneId:'s',timeSeconds:5,text:' note ',scope:'scene'}}}).map(c=>c.text),['note']);
});
test('revision identity and queued feedback are exact IDs',()=>{
  const group:ReviewGroup={id:'g',title:'G',revisions:[rev('r1'),rev('r2')]};
  assert.equal(revisionIdentity(group.revisions[0]),'r1');assert.equal(groupHasQueuedFeedback(group,['r2']),true);assert.equal(groupHasQueuedFeedback(group,['other']),false);
});
test('history status labels distinguish sent and preview-only revisions',()=>{
  assert.equal(revisionStatus({...rev('a'),decision:{decision:'approved'}}),'Approved · sent');
  assert.equal(revisionStatus({...rev('b'),canDeliver:false}),'Preview only');
});
