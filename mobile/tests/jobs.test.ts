import {test} from 'node:test';
import assert from 'node:assert/strict';
import {identity,visibleJobs,visibleActivity,type Job,selectedJob,activityView,jobBridgePayload,type JobActivitySnapshot} from '../src/jobs.ts';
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

test('detail selection uses repository and job ID, including colliding IDs',()=>{
  const first=row('782','RUNNING','2026-12-12','neo');
  const second=row('782','COMPLETED','2026-12-11','vlog');
  assert.equal(selectedJob([first,second],'vlog','782'),second);
  assert.equal(selectedJob([first,second],'stale','782'),undefined);
  assert.equal(selectedJob([first,second],'neo','missing'),undefined);
});

test('detail bridge actions carry session and exact job identity',()=>{
  const job=row('782','RUNNING','','vlog');
  assert.deepEqual(jobBridgePayload('session-1','open',job),{
    session:'session-1',action:'open',repository:'vlog',jobID:'782'
  });
  assert.deepEqual(jobBridgePayload('session-1','activityRefresh',job),{
    session:'session-1',action:'activityRefresh',repository:'vlog',jobID:'782'
  });
  assert.deepEqual(jobBridgePayload('session-1','refresh'),{
    session:'session-1',action:'refresh',repository:'',jobID:''
  });
});

test('activity empty state requires a completed successful history read',()=>{
  const job=row('782','RUNNING','','neo');
  assert.equal(activityView({job,state:'notRequested',error:''}),'loading');
  assert.equal(activityView({job,state:'loading',error:''}),'loading');
  assert.equal(activityView({job,state:'error',error:'retry'}),'error');
  assert.equal(activityView({job,state:'loaded',error:'',events:[]}),'empty');
  const previous:JobActivitySnapshot={job,state:'error',error:'transient',events:[{
    id:'evt-1',title:'Task started',content:'Worker started',timestamp:'10:12 AM',taskCaption:'4: Build',symbol:'play.circle',tint:'secondary'
  }]};
  assert.equal(activityView(previous),'events');
  assert.equal(previous.events?.[0].content,'Worker started');
});

test('detail waits for the native selection and never shows a removed or colliding Job',()=>{
  const a=row('8','RUNNING','','neo');
  const b=row('8','COMPLETED','','music');
  const snapshot:JobActivitySnapshot={job:b,state:'loaded',error:'',events:[]};
  assert.equal(visibleActivity([a,b],null),undefined);
  assert.equal(visibleActivity([a,b],snapshot),snapshot);
  assert.equal(visibleActivity([a],snapshot),undefined);
  assert.equal(visibleActivity(visibleJobs([a,{...b,status:'CANCELLED'}],'all',''),snapshot),undefined);
});
