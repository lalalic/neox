import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {canDecide, groupHasQueuedFeedback, groupReviewEntries, nativeReviewTarget, normalizedComments, revisionHasQueuedFeedback, revisionIdentity, revisionStatus, revisionNumber, selectedReviewRevision, type ReviewGroup, type ReviewRevision} from '../src/review/model.ts';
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
test('opening a group selects its newest revision and version selection stays within that group',()=>{
  const groups=groupReviewEntries([{...rev('old','2026-01-01'),jobId:'job-a',taskId:'task-a'},{...rev('new','2026-02-01'),jobId:'job-a',taskId:'task-a'},{...rev('other','2026-03-01'),jobId:'job-b',taskId:'task-b'}]);
  const group=groups.find(item=>item.jobId==='job-a')!;
  assert.equal(selectedReviewRevision(group)?.id,'new');
  assert.equal(selectedReviewRevision(group,'old')?.id,'old');
  assert.equal(selectedReviewRevision(group,'removed')?.id,'new');
  assert.equal(nativeReviewTarget(groups,group.id,'old')?.revisionId,'old');
  assert.equal(nativeReviewTarget(groups,group.id,'other'),undefined);
});
test('queued revisions remain queued and expose only an explicit protected native target',()=>{
  const groups=groupReviewEntries([{...rev('queued'),jobId:'job',taskId:'task'}]);
  const group=groups[0];
  assert.equal(revisionHasQueuedFeedback(group.revisions[0],['queued']),true);
  assert.deepEqual(nativeReviewTarget(groups,group.id,'queued'),{groupId:group.id,revisionId:'queued'});
  const screen=readFileSync('src/review/ReviewScreen.tsx',{encoding:'utf8'});
  assert.match(screen,/p\.onAction\('openNativeReview',\{groupId:item\.id,revisionId:newest\.id\}\)/,
    'tapping the row requests the protected native preview directly');
  assert.match(screen,/onPress=\{\(\)=>selectGroup\(item\)\}/);
  assert.match(screen,/markcutReviewVersions-/,'multi-revision history remains an explicit secondary action');
  assert.match(screen,/Open video & review/);
  assert.doesNotMatch(screen,/<Modal\b|onAction\(['"](?:approve|requestChanges|questionsSubmit)['"]/);
  const bridge=readFileSync('src/nativeScreens.tsx',{encoding:'utf8'});
  assert.match(bridge,/reviewIntent\(action,payload,groups\)/);
  const intents=readFileSync('src/services/nativeIntents.ts','utf8');
  assert.match(intents,/case 'openNativeReview'/);
  assert.match(intents,/id:target\.revisionId,groupId:target\.groupId/);
});

test('newest-first history uses matching version numbers and never calls queued feedback sent',()=>{
  const newest={...rev('b'),decision:{decision:'approved' as const}};
  const older=rev('a');
  const group:ReviewGroup={id:'group',title:'Review',revisions:[newest,older]};
  assert.equal(revisionNumber(group,newest),2);
  assert.equal(revisionNumber(group,older),1);
  assert.equal(revisionNumber(group,rev('unknown')),undefined);
  assert.equal(revisionStatus(newest,true),'Feedback queued');
  assert.equal(revisionStatus(newest,false),'Approved · sent');
  assert.equal(nativeReviewTarget([{...group,revisions:[rev('')]}],group.id,''),undefined);
  const tooLong='r'.repeat(129);
  assert.equal(nativeReviewTarget([{...group,revisions:[rev(tooLong)]}],group.id,tooLong),undefined);
});
