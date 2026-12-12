export type Job = {
  id: string; repository: string; title: string; status: string;
  updatedAt: string; createdAt: string;
};
export type Filter = 'all' | 'active' | 'finished';
const active = new Set(['PLANNING','QUEUED','DRAFT','ACTIVE','IDLE','WAITING','RUNNING','REVIEWING','MERGE_PENDING','PAUSED','AWAITING_DECISION','BLOCKED']);
const terminal = new Set(['MERGED','COMPLETED','SUCCEEDED','FAILED']);
export function jobStatus(job: Job): string { return job.status.trim().toUpperCase(); }
export function isActive(job: Job): boolean { return active.has(jobStatus(job)); }
export function identity(job: Job): string { return JSON.stringify([job.repository, job.id]); }
export function visibleJobs(jobs: readonly Job[], filter: Filter, query: string): Job[] {
  const search = query.trim().toLowerCase();
  return jobs.filter(job => {
    const status = jobStatus(job);
    if (status === 'CANCELLED' || status === 'CANCELED') return false;
    if (filter === 'active' && !active.has(status)) return false;
    if (filter === 'finished' && !terminal.has(status)) return false;
    return !search || [job.title,job.repository,job.id].some(s => s.toLowerCase().includes(search));
  }).sort((a,b) => Number(isActive(b))-Number(isActive(a)) ||
    (a.updatedAt === b.updatedAt ? 0 : a.updatedAt > b.updatedAt ? -1 : 1) ||
    (a.id === b.id ? 0 : a.id < b.id ? -1 : 1) ||
    (a.repository === b.repository ? 0 : a.repository < b.repository ? -1 : 1));
}

export type JobAction = 'open' | 'jel' | 'cancel' | 'pause' | 'recover';
export type JobRow = Job & {
  creationDisplay: string; canCancel: boolean; canPause: boolean;
  canRecover: boolean; canOpenJEL: boolean; busy: boolean;
};
export function rowActions(job: JobRow): JobAction[] {
  return [
    ...(job.canOpenJEL ? ['jel' as const] : []),
    ...(job.canCancel ? ['cancel' as const] : []),
    ...(job.canPause ? ['pause' as const] : []),
    ...(job.canRecover ? ['recover' as const] : []),
  ];
}
export function statusPresentation(job: Job): {title:string; symbol:string; tint:'accent'|'secondary'|'green'|'red'} {
  switch (jobStatus(job)) {
    case 'PLANNING': return {title:'Planning',symbol:'clock',tint:'accent'};
    case 'QUEUED': case 'DRAFT': return {title:'Queued',symbol:'clock',tint:'accent'};
    case 'ACTIVE': return {title:'Active',symbol:'ellipsis.circle',tint:'accent'};
    case 'IDLE': return {title:'Idle',symbol:'hourglass',tint:'secondary'};
    case 'WAITING': return {title:'Waiting',symbol:'hourglass',tint:'secondary'};
    case 'RUNNING': return {title:'Running',symbol:'arrow.trianglehead.2.clockwise.rotate.90',tint:'accent'};
    case 'REVIEWING': return {title:'Reviewing',symbol:'eye',tint:'accent'};
    case 'MERGE_PENDING': return {title:'Merge pending',symbol:'arrow.triangle.merge',tint:'accent'};
    case 'PAUSED': case 'AWAITING_DECISION': return {title:'Paused',symbol:'pause.circle',tint:'secondary'};
    case 'BLOCKED': return {title:'Blocked',symbol:'hand.raised.circle',tint:'secondary'};
    case 'MERGED': return {title:'Merged',symbol:'checkmark.circle',tint:'green'};
    case 'COMPLETED': return {title:'Completed',symbol:'checkmark.circle',tint:'green'};
    case 'SUCCEEDED': return {title:'Succeeded',symbol:'checkmark.circle',tint:'green'};
    case 'FAILED': return {title:'Failed',symbol:'exclamationmark.triangle',tint:'red'};
    case 'CANCELED': case 'CANCELLED': return {title:'Cancelled',symbol:'xmark.circle',tint:'secondary'};
    default: return {title:'Status unavailable',symbol:'questionmark.circle',tint:'secondary'};
  }
}
