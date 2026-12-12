export type ReviewDecision = 'approved' | 'changes_requested';
export type ReviewComment = {sceneId?: string; sceneName?: string; timeSeconds: number; text: string; scope: 'overall' | 'scene'};
export type ReviewRevision = {
  id: string; title: string; subtitle?: string; status: string; reviewActionable?: boolean;
  decision?: {decision: ReviewDecision; feedback?: string; submittedAt?: string};
  delivery?: 'event' | 'text'; mode?: 'questions' | 'comments'; canDeliver?: boolean;
  createdAt?: string; preview?: string; error?: string;
};
export type ReviewGroup = {id: string; title: string; subtitle?: string; pendingCount?: number; jobId?: string; taskId?: string; revisions: ReviewRevision[]};
export type ReviewQuestion = {id: string; name: string; markdown: string};
export type PlaybackContext = {sceneId?: string; sceneName?: string; timeSeconds: number; sceneStart: number};
export type ReviewDraft = {overall: string; scenes: Record<string, ReviewComment>};

export function revisionIdentity(revision: Pick<ReviewRevision, 'id'>): string { return revision.id; }

/** Groups Relay entries by Job/task and standalone entries by source; revision IDs remain unique. */
export function groupReviewEntries(entries: readonly (ReviewRevision & {jobId?: string; taskId?: string; sourceKey?: string; groupTitle?: string})[]): ReviewGroup[] {
  const groups = new Map<string, ReviewGroup>();
  for (const entry of entries) {
    const key = entry.jobId ? `job:${entry.jobId}${entry.taskId ? `:task:${entry.taskId}` : ''}` : `source:${entry.sourceKey || entry.id}`;
    let group = groups.get(key);
    if (!group) {
      group = {id: key, title: entry.groupTitle || (entry.jobId ? `Job #${entry.jobId}` : 'Markcut video'), jobId: entry.jobId, taskId: entry.taskId, revisions: []};
      groups.set(key, group);
    }
    if (!group.revisions.some(revision => revision.id === entry.id)) group.revisions.push(entry);
  }
  return [...groups.values()].map(group => ({...group, revisions: [...group.revisions].sort((a,b) => (b.createdAt || '').localeCompare(a.createdAt || '') || a.id.localeCompare(b.id))}));
}

export function revisionStatus(revision: ReviewRevision): string {
  if (revision.decision) return revision.decision.decision === 'approved' ? 'Approved · sent' : 'Changes requested · sent';
  if (revision.status === 'ready') return revision.reviewActionable === false || revision.canDeliver === false ? 'Preview only' : 'Pending review';
  return ({superseded:'Historical revision', compiling:'Compiling', failed:'Preview failed', decided:'Decision recorded'} as Record<string,string>)[revision.status] || revision.status;
}
export function canDecide(revision: ReviewRevision, canDeliver: boolean, queuedFeedback: boolean): boolean {
  return revision.status === 'ready' && !revision.decision && revision.reviewActionable !== false && revision.canDeliver !== false && canDeliver && !queuedFeedback;
}
export function normalizedComments(draft: ReviewDraft): ReviewComment[] {
  const comments: ReviewComment[] = [];
  const overall = draft.overall.trim();
  if (overall) comments.push({scope:'overall', timeSeconds:0, text:overall});
  for (const comment of Object.values(draft.scenes).filter(item => item.text.trim()).sort((a,b) => a.timeSeconds-b.timeSeconds || (a.sceneId || '').localeCompare(b.sceneId || '')))
    comments.push({...comment, text:comment.text.trim()});
  return comments;
}
export function groupHasQueuedFeedback(group: ReviewGroup, queuedIds: readonly string[]): boolean {
  const queued = new Set(queuedIds);
  return group.revisions.some(revision => queued.has(revision.id));
}
