import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '../lib/types';

type SongPlaySrcResult = { kind: 'file' | 'url'; value: string; fromCache: boolean } | null;
type NativeEventLike =
  | {
      type: 'state';
      playing: boolean;
      playWhenReady: boolean;
      buffering: boolean;
      position: number;
      duration: number;
    }
  | { type: 'ended' }
  | { type: 'error'; message: string }
  | { type: 'remote'; action: 'next' | 'prev' }
  | { type: 'back' }
  | { type: 'library' };

const h = vi.hoisted(() => {
  return {
    isAndroid: false,
    songPlaySrc: vi.fn(),
    prefetchSongAudio: vi.fn(),
    savePlaybackSession: vi.fn(),
    getPlaybackSession: vi.fn(),
    nativeCall: vi.fn(),
    nativeListen: vi.fn(),
    nativeListener: null as ((e: NativeEventLike) => void) | null,
    convertFileSrc: vi.fn(),
    invoke: vi.fn(),
  };
});

vi.mock('../lib/api', () => ({
  api: {
    songPlaySrc: (...args: unknown[]) => h.songPlaySrc(...args),
    prefetchSongAudio: (...args: unknown[]) => h.prefetchSongAudio(...args),
    savePlaybackSession: (...args: unknown[]) => h.savePlaybackSession(...args),
    getPlaybackSession: (...args: unknown[]) => h.getPlaybackSession(...args),
  },
}));

vi.mock('../lib/native', () => ({
  get isAndroid() {
    return h.isAndroid;
  },
  nativeCall: (...args: unknown[]) => h.nativeCall(...args),
  nativeListen: (...args: unknown[]) => h.nativeListen(...args),
}));

vi.mock('@tauri-apps/api/core', () => ({
  convertFileSrc: (...args: unknown[]) => h.convertFileSrc(...args),
  invoke: (...args: unknown[]) => h.invoke(...args),
}));

class FakeAudio {
  private listeners = new Map<string, Set<() => void>>();
  private _src = '';
  srcHistory: string[] = [];
  currentTime = 0;
  duration = Number.NaN;
  paused = true;
  readyState = 0;
  networkState = 1;
  error: { code?: number } | null = null;
  volume = 1;
  playbackRate = 1;
  playCalls = 0;
  pauseCalls = 0;
  loadCalls = 0;

  get src(): string {
    return this._src;
  }

  set src(value: string) {
    this._src = value;
    this.srcHistory.push(value);
  }

  addEventListener(type: string, fn: () => void): void {
    let set = this.listeners.get(type);
    if (!set) {
      set = new Set();
      this.listeners.set(type, set);
    }
    set.add(fn);
  }

  removeEventListener(type: string, fn: () => void): void {
    this.listeners.get(type)?.delete(fn);
  }

  emit(type: string): void {
    for (const fn of [...(this.listeners.get(type) ?? [])]) fn();
  }

  load(): void {
    this.loadCalls++;
    this.readyState = 0;
    this.duration = Number.NaN;
    this.currentTime = 0;
    this.paused = true;
  }

  play(): Promise<void> {
    this.playCalls++;
    const wasPaused = this.paused;
    this.paused = false;
    if (wasPaused) {
      this.emit('play');
      this.emit('playing');
    }
    return Promise.resolve();
  }

  pause(): void {
    this.pauseCalls++;
    if (!this.paused) {
      this.paused = true;
      this.emit('pause');
    }
  }
}

class FakeMediaMetadata {
  title: string;
  artist: string;
  album: string;
  artwork: MediaImage[];

  constructor(init: MediaMetadataInit = {}) {
    this.title = init.title ?? '';
    this.artist = init.artist ?? '';
    this.album = init.album ?? '';
    this.artwork = init.artwork ? [...init.artwork] : [];
  }
}

interface FakeMediaSession {
  metadata: FakeMediaMetadata | null;
  playbackState: MediaSessionPlaybackState;
  setActionHandler: ReturnType<typeof vi.fn>;
  setPositionState: ReturnType<typeof vi.fn>;
}

interface TestEnv {
  audio: FakeAudio;
  session: FakeMediaSession;
  getMetadataWrites: () => number;
}

function installFakeGlobals(): TestEnv {
  const audio = new FakeAudio();
  function AudioCtor(this: unknown) {
    return audio;
  }
  vi.stubGlobal('Audio', AudioCtor);

  let metadata: FakeMediaMetadata | null = null;
  let metadataWrites = 0;
  let playbackState: MediaSessionPlaybackState = 'none';
  const session: FakeMediaSession = {
    get metadata() {
      return metadata;
    },
    set metadata(value: FakeMediaMetadata | null) {
      metadata = value;
      if (value) metadataWrites++;
    },
    get playbackState() {
      return playbackState;
    },
    set playbackState(value: MediaSessionPlaybackState) {
      playbackState = value;
    },
    setActionHandler: vi.fn(),
    setPositionState: vi.fn(),
  };

  vi.stubGlobal('navigator', {
    mediaSession: session,
    userAgent: 'Mozilla/5.0 (X11; Linux x86_64)',
  });
  vi.stubGlobal('MediaMetadata', FakeMediaMetadata);
  vi.stubGlobal('HTMLMediaElement', {
    NETWORK_NO_SOURCE: 3,
    NETWORK_EMPTY: 0,
    NETWORK_IDLE: 1,
    NETWORK_LOADING: 2,
  });

  const fakeWindow = {
    setTimeout: (...args: Parameters<typeof setTimeout>) => globalThis.setTimeout(...args),
    clearTimeout: (id: ReturnType<typeof setTimeout>) => globalThis.clearTimeout(id),
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  };
  const fakeDocument = {
    visibilityState: 'visible',
    createElement: vi.fn((tag: string) => ({
      tagName: tag.toUpperCase(),
      innerHTML: '',
      content: { firstChild: null, appendChild: vi.fn(), removeChild: vi.fn() },
      style: {},
      setAttribute: vi.fn(),
    })),
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  };
  vi.stubGlobal('window', fakeWindow);
  vi.stubGlobal('document', fakeDocument);

  return { audio, session, getMetadataWrites: () => metadataWrites };
}

async function flushAsync(rounds = 20): Promise<void> {
  for (let i = 0; i < rounds; i++) await Promise.resolve();
}

function makeTrack(
  id: string,
  title: string,
  durationMs: number,
  overrides: Partial<Track> = {},
): Track {
  return {
    id,
    source: 'netease',
    title,
    artists: ['歌手'],
    album: '专辑',
    durationMs,
    cover: null,
    path: null,
    ncmId: Number(id.replace(/\D/g, '')) || 1,
    ...overrides,
  };
}

function makeLocalTrack(id: string, title: string, durationMs: number, path: string): Track {
  return {
    id,
    source: 'local',
    title,
    artists: ['本地歌手'],
    album: '本地专辑',
    durationMs,
    cover: null,
    path,
    ncmId: null,
  };
}

function assetUrl(path: string): string {
  return `asset://localhost/${encodeURIComponent(path)}`;
}

async function createPlayer(): Promise<{
  env: TestEnv;
  mod: typeof import('../lib/player');
}> {
  const env = installFakeGlobals();
  vi.resetModules();
  const mod = await import('../lib/player');
  return { env, mod };
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

beforeEach(() => {
  vi.useFakeTimers();
  h.isAndroid = false;
  h.nativeListener = null;
  h.songPlaySrc.mockReset();
  h.prefetchSongAudio.mockReset();
  h.savePlaybackSession.mockReset();
  h.getPlaybackSession.mockReset();
  h.nativeCall.mockReset();
  h.nativeListen.mockReset();
  h.convertFileSrc.mockReset();
  h.invoke.mockReset();

  h.songPlaySrc.mockResolvedValue({
    kind: 'url',
    value: 'https://cdn.test/default.mp3',
    fromCache: false,
  });
  h.prefetchSongAudio.mockResolvedValue(false);
  h.savePlaybackSession.mockResolvedValue(undefined);
  h.getPlaybackSession.mockResolvedValue(null);
  h.invoke.mockResolvedValue(undefined);
  h.convertFileSrc.mockImplementation((path: string) => assetUrl(path));
  h.nativeCall.mockImplementation(async () => undefined);
  h.nativeListen.mockImplementation(async (cb: (e: NativeEventLike) => void) => {
    h.nativeListener = cb;
    return () => {};
  });
});

afterEach(() => {
  vi.clearAllTimers();
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('桌面端切歌立即停旧曲并同步新曲状态', () => {
  it('手动 next 在防抖与 resolveSrc 返回前立即停旧曲、归零并同步 MediaSession，旧源迟到事件被忽略', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('101', '晴天', 269_000);
    const b = makeTrack('102', '七里香', 299_000);
    const c = makeTrack('103', '稻香', 223_000);
    const bDeferred = deferred<SongPlaySrcResult>();

    h.songPlaySrc.mockImplementation((id: number) => {
      if (id === a.ncmId) {
        return Promise.resolve({ kind: 'url', value: 'https://cdn.test/a.mp3', fromCache: false });
      }
      if (id === b.ncmId) return bDeferred.promise;
      return Promise.resolve({ kind: 'url', value: 'https://cdn.test/c.mp3', fromCache: false });
    });

    mod.playList([a, b, c], 0);
    await flushAsync();
    expect(mod.player.playing).toBe(true);
    expect(audio.paused).toBe(false);
    expect(session.metadata?.title).toBe('晴天');

    audio.currentTime = 50;
    audio.duration = 269;
    audio.emit('timeupdate');
    expect(mod.player.currentTime).toBe(50);
    audio.pauseCalls = 0;
    session.setPositionState.mockClear();

    mod.next();

    // 同步立即生效：不需要等待 140ms 防抖与取链
    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.pauseCalls).toBe(1);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(299);
    expect(session.metadata?.title).toBe('七里香');
    expect(session.playbackState).toBe('paused');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 299,
      position: 0,
      playbackRate: 1,
    });
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenLastCalledWith(a.ncmId, false);

    // 旧源迟到事件被 audioStale 忽略
    audio.currentTime = 123;
    audio.duration = 269;
    audio.emit('timeupdate');
    audio.emit('durationchange');
    audio.emit('play');
    audio.emit('playing');
    audio.emit('ended');
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(299);
    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(session.metadata?.title).toBe('七里香');

    // 140ms 前不取链
    await vi.advanceTimersByTimeAsync(139);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(2);
    expect(h.songPlaySrc).toHaveBeenLastCalledWith(b.ncmId, false);
    // 取链未返回仍停旧曲且未替换 audio.src
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.src).toBe('https://cdn.test/a.mp3');

    bDeferred.resolve({ kind: 'url', value: 'https://cdn.test/b.mp3', fromCache: false });
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/b.mp3');
    expect(audio.paused).toBe(false);
    expect(mod.player.playing).toBe(true);
    expect(session.metadata?.title).toBe('七里香');
    expect(session.playbackState).toBe('playing');
    expect(mod.player.duration).toBe(299);
  });

  it('连点 3 次 next 只发一次最终目标曲取链，且每次点击元数据与时长实时跟进', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('201', 'A', 100_000);
    const b = makeTrack('202', 'B', 200_000);
    const c = makeTrack('203', 'C', 210_000);
    const d = makeTrack('204', 'D', 220_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b, c, d], 0);
    await flushAsync();
    h.songPlaySrc.mockClear();
    session.setPositionState.mockClear();

    mod.next();
    expect(mod.player.pos).toBe(1);
    expect(mod.player.duration).toBe(200);
    expect(session.metadata?.title).toBe('B');

    mod.next();
    expect(mod.player.pos).toBe(2);
    expect(mod.player.duration).toBe(210);
    expect(session.metadata?.title).toBe('C');

    mod.next();
    expect(mod.player.pos).toBe(3);
    expect(mod.player.duration).toBe(220);
    expect(session.metadata?.title).toBe('D');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 220,
      position: 0,
      playbackRate: 1,
    });

    expect(h.songPlaySrc).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(139);
    expect(h.songPlaySrc).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenCalledWith(d.ncmId, false);

    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/204.mp3');
    expect(mod.player.playing).toBe(true);
    expect(session.metadata?.title).toBe('D');
    expect(mod.player.duration).toBe(220);
  });

  it('曲末 next(true) 立即停旧曲并重置状态，再立即加载下一首', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('301', 'A', 200_000);
    const b = makeTrack('302', 'B', 300_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b], 0);
    await flushAsync();
    audio.currentTime = 150;
    audio.duration = 200;
    audio.emit('timeupdate');
    audio.pauseCalls = 0;
    session.setPositionState.mockClear();
    h.songPlaySrc.mockClear();

    mod.next(true);

    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.pauseCalls).toBe(1);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(300);
    expect(session.metadata?.title).toBe('B');
    expect(session.playbackState).toBe('paused');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 300,
      position: 0,
      playbackRate: 1,
    });

    await flushAsync();
    expect(h.songPlaySrc).toHaveBeenCalledWith(b.ncmId, false);
    expect(audio.src).toBe('https://cdn.test/302.mp3');
    expect(mod.player.playing).toBe(true);
  });

  it('repeat=one 曲末重播不走停止重置', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('311', 'A', 200_000);
    const b = makeTrack('312', 'B', 300_000);

    mod.playList([a, b], 0);
    await flushAsync();
    mod.player.repeat = 'one';
    audio.currentTime = 120;
    audio.duration = 200;
    audio.emit('timeupdate');

    const metadataBefore = session.metadata;
    const pauseCallsBefore = audio.pauseCalls;
    const durationBefore = mod.player.duration;
    h.songPlaySrc.mockClear();

    mod.next(true);

    expect(mod.player.pos).toBe(0);
    expect(audio.pauseCalls).toBe(pauseCallsBefore);
    expect(session.metadata).toBe(metadataBefore);
    expect(mod.player.duration).toBe(durationBefore);
    expect(mod.player.playing).toBe(true);
    expect(h.songPlaySrc).not.toHaveBeenCalled();

    // 未被置为 stale：后续 timeupdate 仍正常同步
    audio.currentTime = 12;
    audio.emit('timeupdate');
    expect(mod.player.currentTime).toBe(12);
  });

  it('prev 当前已加载且播放超过 3 秒仅 seek(0)，不暂停也不重设元数据', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('401', 'A', 200_000);
    const b = makeTrack('402', 'B', 300_000);

    mod.playList([a, b], 1);
    await flushAsync();
    audio.currentTime = 50;
    audio.duration = 300;
    audio.emit('timeupdate');
    expect(mod.player.currentTime).toBe(50);

    const metadataBefore = session.metadata;
    audio.pauseCalls = 0;
    session.setPositionState.mockClear();
    h.songPlaySrc.mockClear();

    mod.prev();

    expect(mod.player.pos).toBe(1);
    expect(audio.pauseCalls).toBe(0);
    expect(audio.paused).toBe(false);
    expect(session.metadata).toBe(metadataBefore);
    expect(audio.currentTime).toBe(0);
    expect(mod.player.currentTime).toBe(0);
    expect(session.setPositionState).toHaveBeenCalledWith({
      duration: 300,
      position: 0,
      playbackRate: 1,
    });
    expect(h.songPlaySrc).not.toHaveBeenCalled();
  });

  it('刚 next 后旧 audio.currentTime 仍是 50s 时，prev 按新曲进度 0 切回上一首而非 seek 旧音频', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('411', 'A', 200_000);
    const b = makeTrack('412', 'B', 300_000);
    const c = makeTrack('413', 'C', 250_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b, c], 1);
    await flushAsync();
    audio.currentTime = 50;
    audio.duration = 300;
    audio.emit('timeupdate');
    h.songPlaySrc.mockClear();

    mod.next();
    expect(mod.player.pos).toBe(2);
    expect(session.metadata?.title).toBe('C');
    // 旧 audio.currentTime 仍为 50s，仅播放器进度与元数据已切到新曲 0
    expect(audio.currentTime).toBe(50);
    expect(mod.player.currentTime).toBe(0);

    mod.prev();
    expect(mod.player.pos).toBe(1);
    expect(session.metadata?.title).toBe('B');
    expect(mod.player.duration).toBe(300);
    expect(mod.player.currentTime).toBe(0);
    expect(audio.currentTime).toBe(50);
    expect(mod.player.playing).toBe(false);

    await vi.advanceTimersByTimeAsync(140);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenCalledWith(b.ncmId, false);
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/412.mp3');
    expect(mod.player.playing).toBe(true);
  });

  it('playList 切歌单立即停旧曲并预填新歌单首曲状态', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('501', 'A', 200_000);
    const b = makeTrack('502', 'B', 300_000);
    const c = makeLocalTrack('local-c', 'C', 180_000, '/music/c.flac');
    const d = makeLocalTrack('local-d', 'D', 190_000, '/music/d.flac');

    mod.playList([a, b], 0);
    await flushAsync();
    audio.currentTime = 42;
    audio.duration = 200;
    audio.emit('timeupdate');

    audio.pauseCalls = 0;
    session.setPositionState.mockClear();

    mod.playList([c, d], 0);

    expect(mod.player.queue.map((t) => t.id)).toEqual(['local-c', 'local-d']);
    expect(mod.player.pos).toBe(0);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.pauseCalls).toBe(1);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(180);
    expect(session.metadata?.title).toBe('C');
    expect(session.playbackState).toBe('paused');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 180,
      position: 0,
      playbackRate: 1,
    });

    await flushAsync();
    expect(audio.src).toBe(assetUrl('/music/c.flac'));
    expect(audio.paused).toBe(false);
    expect(mod.player.playing).toBe(true);
    expect(session.metadata?.title).toBe('C');
  });

  it('removeQueueTrack 移除当前曲立即停播并切到下一目标', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('511', 'A', 200_000);
    const b = makeTrack('512', 'B', 300_000);
    const c = makeTrack('513', 'C', 250_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b, c], 0);
    await flushAsync();
    audio.currentTime = 20;
    audio.duration = 200;
    audio.emit('timeupdate');
    audio.pauseCalls = 0;
    session.setPositionState.mockClear();

    mod.removeQueueTrack(0);

    expect(mod.player.queue.map((t) => t.id)).toEqual(['512', '513']);
    expect(mod.player.pos).toBe(0);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.pauseCalls).toBe(1);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(300);
    expect(session.metadata?.title).toBe('B');
    expect(session.playbackState).toBe('paused');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 300,
      position: 0,
      playbackRate: 1,
    });

    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/512.mp3');
    expect(mod.player.playing).toBe(true);
  });

  it('removeQueueTrack 移除末首不自动播放', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('521', 'A', 200_000);
    const b = makeTrack('522', 'B', 300_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b], 1);
    await flushAsync();
    audio.currentTime = 30;
    audio.duration = 300;
    audio.emit('timeupdate');
    audio.pauseCalls = 0;
    const playCallsBefore = audio.playCalls;

    mod.removeQueueTrack(1);

    expect(mod.player.queue.map((t) => t.id)).toEqual(['521']);
    expect(mod.player.pos).toBe(0);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.pauseCalls).toBe(1);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(200);
    expect(session.metadata?.title).toBe('A');
    expect(session.playbackState).toBe('paused');

    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/521.mp3');
    expect(audio.playCalls).toBe(playCallsBefore);
    expect(audio.paused).toBe(true);
    expect(mod.player.playing).toBe(false);
  });

  it('removeQueueTrack 移除非当前曲不影响正在播放的音频与进度', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeTrack('531', 'A', 200_000);
    const b = makeTrack('532', 'B', 300_000);
    const c = makeTrack('533', 'C', 250_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b, c], 0);
    await flushAsync();
    audio.currentTime = 20;
    audio.duration = 200;
    audio.emit('timeupdate');
    const metadataBefore = session.metadata;
    const srcBefore = audio.src;
    audio.pauseCalls = 0;
    h.songPlaySrc.mockClear();

    mod.removeQueueTrack(2);

    expect(mod.player.queue.map((t) => t.id)).toEqual(['531', '532']);
    expect(mod.player.pos).toBe(0);
    expect(mod.player.playing).toBe(true);
    expect(audio.paused).toBe(false);
    expect(audio.pauseCalls).toBe(0);
    expect(mod.player.currentTime).toBe(20);
    expect(audio.currentTime).toBe(20);
    expect(audio.src).toBe(srcBefore);
    expect(session.metadata).toBe(metadataBefore);
    expect(h.songPlaySrc).not.toHaveBeenCalled();
  });

  it('durationchange 收到 NaN/0 不覆盖预填时长，有限正值才更新', async () => {
    const { env, mod } = await createPlayer();
    const { audio } = env;
    const a = makeTrack('601', 'A', 200_000);
    const b = makeTrack('602', 'B', 299_000);

    h.songPlaySrc.mockImplementation((id: number) =>
      Promise.resolve({
        kind: 'url',
        value: `https://cdn.test/${id}.mp3`,
        fromCache: false,
      }),
    );

    mod.playList([a, b], 0);
    await flushAsync();
    audio.currentTime = 10;
    audio.emit('timeupdate');

    mod.next();
    expect(mod.player.duration).toBe(299);
    // 切歌 stale 期间有限值也不得污染
    audio.duration = 999;
    audio.emit('durationchange');
    expect(mod.player.duration).toBe(299);

    await vi.advanceTimersByTimeAsync(140);
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/602.mp3');
    expect(mod.player.duration).toBe(299);

    audio.duration = Number.NaN;
    audio.emit('durationchange');
    expect(mod.player.duration).toBe(299);

    audio.duration = 0;
    audio.emit('durationchange');
    expect(mod.player.duration).toBe(299);

    audio.duration = 123.5;
    audio.emit('durationchange');
    expect(mod.player.duration).toBe(123.5);
  });

  it('togglePlay 在 140ms 防抖期间点击播放立即取消防抖并加载', async () => {
    const { env, mod } = await createPlayer();
    const { audio } = env;
    const a = makeTrack('701', 'A', 200_000);
    const b = makeTrack('702', 'B', 300_000);
    const bDeferred = deferred<SongPlaySrcResult>();

    h.songPlaySrc.mockImplementation((id: number) => {
      if (id === a.ncmId) {
        return Promise.resolve({ kind: 'url', value: 'https://cdn.test/a.mp3', fromCache: false });
      }
      return bDeferred.promise;
    });

    mod.playList([a, b], 0);
    await flushAsync();
    h.songPlaySrc.mockClear();

    mod.next();
    expect(h.songPlaySrc).not.toHaveBeenCalled();
    expect(mod.player.playing).toBe(false);

    mod.togglePlay();
    await flushAsync();
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenCalledWith(b.ncmId, false);

    // 原 140ms 防抖已取消，不会重复取链
    await vi.advanceTimersByTimeAsync(200);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);

    bDeferred.resolve({ kind: 'url', value: 'https://cdn.test/b.mp3', fromCache: false });
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/b.mp3');
    expect(mod.player.playing).toBe(true);
  });

  it('resolveSrc 在途且 loadAutoplay=true 时 togglePlay 直接 no-op，不重复取链', async () => {
    const { env, mod } = await createPlayer();
    const { audio } = env;
    const a = makeTrack('711', 'A', 200_000);
    const b = makeTrack('712', 'B', 300_000);
    const bDeferred = deferred<SongPlaySrcResult>();

    h.songPlaySrc.mockImplementation((id: number) => {
      if (id === a.ncmId) {
        return Promise.resolve({ kind: 'url', value: 'https://cdn.test/a.mp3', fromCache: false });
      }
      return bDeferred.promise;
    });

    mod.playList([a, b], 0);
    await flushAsync();
    h.songPlaySrc.mockClear();

    mod.next();
    await vi.advanceTimersByTimeAsync(140);
    await flushAsync(4);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenCalledWith(b.ncmId, false);

    mod.togglePlay();
    await flushAsync();
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(audio.src).toBe('https://cdn.test/a.mp3');
    expect(mod.player.playing).toBe(false);

    bDeferred.resolve({ kind: 'url', value: 'https://cdn.test/b.mp3', fromCache: false });
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/b.mp3');
    expect(mod.player.playing).toBe(true);
  });

  it('loadAutoplay=false 的在途预加载点击播放可升级为开播', async () => {
    const { env, mod } = await createPlayer();
    const { audio } = env;
    const a = makeTrack('721', 'A', 200_000);
    const b = makeTrack('722', 'B', 300_000);
    const aDeferred = deferred<SongPlaySrcResult>();

    h.songPlaySrc.mockImplementation((id: number) => {
      if (id === b.ncmId) {
        return Promise.resolve({ kind: 'url', value: 'https://cdn.test/b.mp3', fromCache: false });
      }
      return aDeferred.promise;
    });

    mod.playList([a, b], 1);
    await flushAsync();
    h.songPlaySrc.mockClear();

    // 移除末首当前曲：加载 A 时 autoplay=false
    mod.removeQueueTrack(1);
    await flushAsync(4);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(1);
    expect(h.songPlaySrc).toHaveBeenCalledWith(a.ncmId, false);
    expect(mod.player.playing).toBe(false);

    // 在途预加载期间点击播放：loadAutoplay=false 不应被 no-op 拦截，升级为 autoplay 加载
    mod.togglePlay();
    await flushAsync(4);
    expect(h.songPlaySrc).toHaveBeenCalledTimes(2);
    expect(h.songPlaySrc).toHaveBeenLastCalledWith(a.ncmId, false);

    aDeferred.resolve({ kind: 'url', value: 'https://cdn.test/a.mp3', fromCache: false });
    await flushAsync();
    expect(audio.src).toBe('https://cdn.test/a.mp3');
    expect(audio.paused).toBe(false);
    expect(mod.player.playing).toBe(true);
  });

  it('restorePlaybackSession 保留恢复进度 seekTo，不被归零', async () => {
    const { env, mod } = await createPlayer();
    const { audio, session } = env;
    const a = makeLocalTrack('local-a', '晴天', 269_000, '/music/a.flac');
    const b = makeLocalTrack('local-b', '七里香', 299_000, '/music/b.flac');

    h.getPlaybackSession.mockResolvedValue({
      queue: [a, b],
      order: [0, 1],
      pos: 0,
      currentTime: 87.5,
      wasPlaying: false,
    });

    const restorePromise = mod.restorePlaybackSession();
    await flushAsync();
    expect(audio.src).toBe(assetUrl('/music/a.flac'));
    expect(audio.pauseCalls).toBe(0);

    audio.duration = 269;
    audio.readyState = 1;
    audio.emit('durationchange');
    audio.emit('loadedmetadata');
    await restorePromise;
    await flushAsync();

    expect(mod.player.pos).toBe(0);
    expect(mod.player.playing).toBe(false);
    expect(audio.paused).toBe(true);
    expect(audio.currentTime).toBe(87.5);
    expect(mod.player.currentTime).toBe(87.5);
    expect(mod.player.duration).toBe(269);
    expect(session.metadata?.title).toBe('晴天');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 269,
      position: 87.5,
      playbackRate: 1,
    });
  });
});

describe('Android NATIVE 切歌保护', () => {
  it('next 立即 native pause；在途旧事件被忽略；load 完成后新曲 state 正常更新', async () => {
    h.isAndroid = true;
    const env = installFakeGlobals();
    const { audio } = env;
    let deferNextLoad = false;
    let resolvePendingLoad: (() => void) | null = null;

    h.nativeCall.mockImplementation((method: string) => {
      if (method === 'load' && deferNextLoad) {
        return new Promise<void>((resolve) => {
          resolvePendingLoad = resolve;
        });
      }
      return Promise.resolve();
    });

    vi.resetModules();
    const mod = await import('../lib/player');
    await flushAsync();
    expect(h.nativeListener).toBeTypeOf('function');
    const listener = h.nativeListener!;

    const a = makeLocalTrack('local-a', '晴天', 200_000, '/music/a.flac');
    const b = makeLocalTrack('local-b', '七里香', 299_000, '/music/b.flac');
    const c = makeLocalTrack('local-c', '稻香', 223_000, '/music/c.flac');

    mod.playList([a, b, c], 0);
    await flushAsync();
    listener({
      type: 'state',
      playing: true,
      playWhenReady: true,
      buffering: false,
      position: 20,
      duration: 200,
    });
    expect(mod.player.playing).toBe(true);
    expect(mod.player.currentTime).toBe(20);
    expect(mod.player.duration).toBe(200);
    expect(audio.playCalls).toBe(0);

    h.nativeCall.mockClear();
    deferNextLoad = true;

    mod.next();

    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(299);
    expect(h.nativeCall).toHaveBeenCalledWith('pause');
    expect(h.nativeCall.mock.calls.filter(([m]) => m === 'load')).toHaveLength(0);

    // 防抖期间旧曲迟到事件全部忽略
    listener({
      type: 'state',
      playing: true,
      playWhenReady: true,
      buffering: false,
      position: 99,
      duration: 123,
    });
    listener({ type: 'ended' });
    listener({ type: 'error', message: 'old error' });
    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(299);
    expect(mod.player.error).toBe('');

    // 140ms 后开始 native load，在途期间旧曲事件仍忽略
    await vi.advanceTimersByTimeAsync(140);
    await flushAsync(10);
    expect(h.nativeCall).toHaveBeenCalledWith(
      'load',
      expect.objectContaining({ id: 'local-b', autoplay: true }),
    );
    expect(resolvePendingLoad).toBeTypeOf('function');

    listener({
      type: 'state',
      playing: true,
      playWhenReady: true,
      buffering: false,
      position: 150,
      duration: 150,
    });
    listener({ type: 'ended' });
    listener({ type: 'error', message: 'old error 2' });
    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(false);
    expect(mod.player.currentTime).toBe(0);
    expect(mod.player.duration).toBe(299);
    expect(mod.player.error).toBe('');

    // load 完成后新曲 state 正常更新
    resolvePendingLoad!();
    await flushAsync();
    listener({
      type: 'state',
      playing: true,
      playWhenReady: true,
      buffering: false,
      position: 10,
      duration: 299,
    });
    expect(mod.player.pos).toBe(1);
    expect(mod.player.playing).toBe(true);
    expect(mod.player.currentTime).toBe(10);
    expect(mod.player.duration).toBe(299);
  });
});
