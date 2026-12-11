export const title = 'NetCache Download vs Clear & Quality Fallback (Fixed)';

export function state(v) {
  return [
    `dl:${v.dlPhase} (e=${v.clearEpoch})`,
    `file:${v.audioFile} lru:${v.lruHasFile ? 'yes' : 'no'}`,
    `lookup:${v.lookupRes}`,
  ].join('\n');
}

export function step(action) {
  const labels = {
    StartDownload: 'start download (capture epoch)',
    CommitDownloadPass: 'atomic commit under commit_lock',
    CommitDownloadAbort: 'abort stale download (epoch mismatch)',
    CacheClear: 'atomic clear under commit_lock',
    LookupHigherFixed: 'skip corrupt lossless -> hit hires',
    Done: 'idle',
  };
  return labels[action] ?? action;
}

export function group(v) {
  if (v.clearedAt) return 'Cleared';
  if (v.dlPhase === 'streaming') return 'Downloading';
  if (v.lookupRes === 'found_hires') return 'Verified';
  return 'Idle';
}

export const colors = {
  Cleared: 'orange',
  Downloading: 'blue',
  Verified: 'teal',
  Idle: 'tan',
};
