export const title = 'Playback Queue & Auto-Skip State Machine (Fixed)';

export function state(v) {
  return `q=${v.qLen} pos=${v.pos} skip=${v.skipCount} ${v.playing ? 'play' : 'pause'}${v.loadInFlight ? ' loading' : ''}`;
}

export function step(action) {
  const labels = {
    PlayEmptyList: 'playList([]) -> halt',
    AutoSkipUnplayable: 'auto-skip bounded',
    MediaSessionPause: 'mediaSession pause (idempotent)',
    ScheduleSkipThenEmpty: 'skip scheduled then emptied',
    SkipTimerFiresEmpty: 'timer fires on empty -> clear loadInFlight',
    Done: 'idle',
  };
  return labels[action] ?? action;
}

export function group(v) {
  if (v.qLen === 0) return 'Empty';
  if (v.skipCount >= v.qLen) return 'Stopped';
  return 'Queued';
}

export const colors = {
  Empty: 'tan',
  Stopped: 'orange',
  Queued: 'blue',
};
