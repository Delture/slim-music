import { coverSrc } from './format';
import type { Track } from './types';

export interface MediaSessionActions {
  play(): void;
  pause(): void;
  nextTrack(): void;
  previousTrack(): void;
  seekTo(seconds: number): void;
}

const MAX_LOCAL_COVER_CACHE = 8;
const MAX_LOCAL_COVER_BYTES = 1024 * 1024;

let enabled = false;
let active = false;
let coverSeq = 0;
let boundHandlers: {
  play: MediaSessionActionHandler;
  pause: MediaSessionActionHandler;
  nexttrack: MediaSessionActionHandler;
  previoustrack: MediaSessionActionHandler;
  seekto: MediaSessionActionHandler;
} | null = null;

const localCoverCache = new Map<string, string>();
const localCoverInFlight = new Map<string, Promise<string | null>>();

function pruneOldest<K, V>(map: Map<K, V>, limit: number): void {
  while (map.size > limit) {
    const oldest = map.keys().next();
    if (oldest.done) break;
    map.delete(oldest.value);
  }
}

function extractDataMime(src: string): string | undefined {
  return /^data:([^;,]+)/i.exec(src)?.[1];
}

function getCachedLocalCover(url: string): string | undefined {
  const cached = localCoverCache.get(url);
  if (!cached) return undefined;
  localCoverCache.delete(url);
  localCoverCache.set(url, cached);
  return cached;
}

function readBlobAsDataUrl(blob: Blob): Promise<string | null> {
  return new Promise((resolve) => {
    try {
      const reader = new FileReader();
      reader.onload = () => {
        resolve(
          typeof reader.result === 'string' && reader.result.startsWith('data:')
            ? reader.result
            : null,
        );
      };
      reader.onerror = () => resolve(null);
      reader.onabort = () => resolve(null);
      reader.readAsDataURL(blob);
    } catch {
      resolve(null);
    }
  });
}

async function fetchLocalCover(url: string): Promise<string | null> {
  try {
    const response = await fetch(url);
    if (!response.ok) return null;
    const blob = await response.blob();
    if (!(blob.size > 0 && blob.size <= MAX_LOCAL_COVER_BYTES)) return null;
    return await readBlobAsDataUrl(blob);
  } catch {
    return null;
  }
}

function resolveLocalCover(url: string): Promise<string | null> {
  const cached = getCachedLocalCover(url);
  if (cached) return Promise.resolve(cached);
  const pending = localCoverInFlight.get(url);
  if (pending) return pending;

  let request: Promise<string | null>;
  request = fetchLocalCover(url)
    .then((dataUrl) => {
      if (!dataUrl) {
        if (localCoverInFlight.get(url) === request) localCoverCache.delete(url);
        return null;
      }
      localCoverCache.set(url, dataUrl);
      pruneOldest(localCoverCache, MAX_LOCAL_COVER_CACHE);
      return dataUrl;
    })
    .catch(() => {
      if (localCoverInFlight.get(url) === request) localCoverCache.delete(url);
      return null;
    })
    .finally(() => {
      if (localCoverInFlight.get(url) === request) localCoverInFlight.delete(url);
    });

  localCoverInFlight.set(url, request);
  pruneOldest(localCoverInFlight, MAX_LOCAL_COVER_CACHE);
  return request;
}

function writeMetadata(init: MediaMetadataInit): void {
  if (typeof MediaMetadata === 'undefined') return;
  try {
    navigator.mediaSession.metadata = new MediaMetadata(init);
  } catch {
    /* ignore */
  }
}

function dataArtwork(src: string): MediaImage[] {
  const type = extractDataMime(src);
  return type ? [{ src, type }] : [{ src }];
}

function setActionHandlerSafe(
  action: MediaSessionAction,
  handler: MediaSessionActionHandler | null,
): void {
  try {
    navigator.mediaSession.setActionHandler(action, handler);
  } catch {
    /* ignore */
  }
}

function applyActionHandlers(resetTrackHandlers = false): void {
  if (!enabled || !boundHandlers) return;
  const handlers = boundHandlers;

  setActionHandlerSafe('play', handlers.play);
  setActionHandlerSafe('pause', handlers.pause);
  if (resetTrackHandlers) {
    setActionHandlerSafe('nexttrack', null);
    setActionHandlerSafe('nexttrack', handlers.nexttrack);
    setActionHandlerSafe('previoustrack', null);
    setActionHandlerSafe('previoustrack', handlers.previoustrack);
  } else {
    setActionHandlerSafe('nexttrack', handlers.nexttrack);
    setActionHandlerSafe('previoustrack', handlers.previoustrack);
  }
  setActionHandlerSafe('seekto', handlers.seekto);
  setActionHandlerSafe('seekbackward', null);
  setActionHandlerSafe('seekforward', null);
}

export function initMediaSession(actions: MediaSessionActions): void {
  if (typeof navigator === 'undefined' || !navigator.mediaSession) {
    enabled = false;
    return;
  }
  enabled = true;
  boundHandlers = {
    play: () => actions.play(),
    pause: () => actions.pause(),
    nexttrack: () => actions.nextTrack(),
    previoustrack: () => actions.previousTrack(),
    seekto: (details) => {
      if (
        details?.seekTime != null &&
        Number.isFinite(details.seekTime) &&
        details.seekTime >= 0
      ) {
        actions.seekTo(details.seekTime);
      }
    },
  };
  applyActionHandlers(false);
}

export function syncMediaMetadata(track: Track): void {
  if (!enabled) return;
  active = true;
  const seq = ++coverSeq;
  const title = track.title || '';
  const artist = track.artists.join(' / ');
  const album = track.album || '';
  const base = { title, artist, album };

  if (!track.cover) {
    writeMetadata({ ...base, artwork: [] });
    return;
  }

  const resolved = coverSrc(track.cover, '512y512');
  const rawCover = track.cover.trim();
  const isLocalCover =
    !/^(https?:|\/\/|data:|blob:|content:)/i.test(rawCover) ||
    /^asset:/i.test(resolved) ||
    /^https?:\/\/asset\.localhost(?:\/|$)/i.test(resolved);

  if (isLocalCover) {
    const cached = getCachedLocalCover(resolved);
    if (cached) {
      writeMetadata({ ...base, artwork: dataArtwork(cached) });
      return;
    }

    writeMetadata({ ...base, artwork: [] });
    void resolveLocalCover(resolved).then((dataUrl) => {
      if (!dataUrl || seq !== coverSeq || !active) return;
      writeMetadata({ ...base, artwork: dataArtwork(dataUrl) });
    });
    return;
  }

  if (/^https?:\/\//i.test(resolved)) {
    writeMetadata({
      ...base,
      artwork: [{ src: resolved, sizes: '512x512', type: 'image/jpeg' }],
    });
    return;
  }
  if (/^(data|blob):/i.test(resolved)) {
    writeMetadata({ ...base, artwork: dataArtwork(resolved) });
    return;
  }

  writeMetadata({ ...base, artwork: [] });
}

export function syncMediaPlaybackState(playing: boolean): void {
  if (!enabled) return;
  if (playing) {
    active = true;
  } else if (!active) {
    return;
  }
  try {
    navigator.mediaSession.playbackState = playing ? 'playing' : 'paused';
  } catch {
    /* ignore */
  }
  if (playing) {
    applyActionHandlers(true);
  }
}

export function syncMediaPosition(
  duration: number,
  position: number,
  playbackRate = 1,
): void {
  if (!enabled || !active) return;

  let session: MediaSession | undefined;
  try {
    session = navigator.mediaSession;
  } catch {
    return;
  }
  if (!session || typeof session.setPositionState !== 'function') return;

  if (!Number.isFinite(duration) || duration <= 0) {
    try {
      session.setPositionState();
    } catch {
      /* ignore */
    }
    return;
  }

  const pos = Number.isFinite(position) ? Math.min(Math.max(position, 0), duration) : 0;
  const rate = Number.isFinite(playbackRate) && playbackRate > 0 ? playbackRate : 1;
  try {
    session.setPositionState({ duration, position: pos, playbackRate: rate });
  } catch {
    /* ignore */
  }
}

export function clearMediaSession(): void {
  active = false;
  coverSeq++;
  if (!enabled) return;
  try {
    navigator.mediaSession.metadata = null;
  } catch {
    /* ignore */
  }
  try {
    navigator.mediaSession.playbackState = 'none';
  } catch {
    /* ignore */
  }
  try {
    if (typeof navigator.mediaSession.setPositionState === 'function') {
      navigator.mediaSession.setPositionState();
    }
  } catch {
    /* ignore */
  }
}

export function __resetMediaSessionForTest(): void {
  enabled = false;
  active = false;
  coverSeq = 0;
  boundHandlers = null;
  localCoverCache.clear();
  localCoverInFlight.clear();
}
