import {test} from 'node:test';
import assert from 'node:assert/strict';
import {identity,visibleJobs,type Job} from '../src/jobs.ts';
const row=(id:string,status:string,updatedAt:string,repository='neo'):Job=>({id,status,updatedAt,repository,title:'Job '+id,createdAt:'2026-11-12'});
const rows=[row('3','COMPLETED','2026-12-12'),row('1','RUNNING','2026-12-10'),row('2','PAUSED','2026-12-11'),row('4','CANCELLED','2026-12-12'),row('5','UNKNOWN','2026-12-13')];
test('active first; canceled hidden; durable update ordering',()=>assert.deepEqual(visibleJobs(rows,'all','').map(j=>j.id),['2','1','5','3']));
test('filters and search, unknown is not finished',()=>{assert.deepEqual(visibleJobs(rows,'active','job 1').map(j=>j.id),['1']);assert.deepEqual(visibleJobs(rows,'finished','').map(j=>j.id),['3']);});
test('repository-scoped identity and no mutation',()=>{assert.notEqual(identity(row('1','RUNNING','','neo')),identity(row('1','RUNNING','','vlog')));visibleJobs(rows,'all','');assert.equal(rows[0].id,'3');});

import {rowActions,statusPresentation,type JobRow} from '../src/jobs.ts';
test('status names and SF symbols follow native Swift lifecycle',()=>{
  assert.deepEqual(statusPresentation(row('1','MERGE_PENDING','')),{title:'Merge pending',symbol:'arrow.triangle.merge',tint:'accent'});
  assert.equal(statusPresentation(row('1','AWAITING_DECISION','')).title,'Paused');
  assert.equal(statusPresentation(row('1','DRAFT','')).title,'Queued');
  assert.equal(statusPresentation(row('1','UNKNOWN','')).title,'Status unavailable');
});
test('actions are based on native capability receipts, not guessed from status',()=>{
  const job:JobRow={...row('1','RUNNING',''),creationDisplay:'Nov 12',canCancel:false,canPause:false,canRecover:false,canOpenJEL:false,busy:false};
  assert.deepEqual(rowActions(job),[]);
  assert.deepEqual(rowActions({...job,canCancel:true,canPause:true}),['cancel','pause']);
  assert.deepEqual(rowActions({...job,canRecover:true}),['recover']);
  assert.deepEqual(rowActions({...job,canOpenJEL:true}),['jel']);
});
