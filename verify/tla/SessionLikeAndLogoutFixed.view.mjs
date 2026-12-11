export const title = 'Session Like Rollback, Logout & Lyric Sequencing (Fixed)';

export function state(v) {
  return [
    v.loggedIn ? 'in' : 'out',
    `A:${v.likedA ? '♥' : '·'} B:${v.likedB ? '♥' : '·'}`,
    `t=${v.curTrack} lrc=${v.displayedLyric}`,
  ].join(' ');
}

export function step(action) {
  const labels = {
    StartToggleA: 'optimistic like A',
    ToggleBCommits: 'concurrent like B succeeds',
    ToggleAFailsRollback: 'A fails -> per-ID rollback only',
    LogoutFixed: 'logoutSession clears all user state',
    SwitchToTrack2: 'switch track 1 -> 2 (bump seq)',
    StaleLyricAArrives: 'stale lyric 1 discarded (seq mismatch)',
    Done: 'idle',
  };
  return labels[action] ?? action;
}

export function group(v) {
  if (!v.loggedIn) return 'LoggedOut';
  if (v.opAPending) return 'PendingLike';
  return 'LoggedIn';
}

export const colors = {
  LoggedOut: 'tan',
  PendingLike: 'purple',
  LoggedIn: 'teal',
};
