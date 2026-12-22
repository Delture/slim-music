import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '../lib/types';
import {
  __resetMediaSessionForTest,
  clearMediaSession,
  initMediaSession,
  syncMediaMetadata,
  syncMediaPlaybackState,
  syncMediaPosition,
  type MediaSessionActions,
} from '../lib/mediaSession';

type ActionHandler = ((details?: MediaSessionActionDetails) => void) | null;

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

type FileReaderMode = 'ok' | 'error' | 'throw';

let fileReaderReads = 0;
let fileReaderMode: FileReaderMode = 'ok';

class FakeFileReader {
  result: string | ArrayBuffer | null = null;
  onload: (() => void) | null = null;
  onerror: (() => void) | null = null;
  onabort: (() => void) | null = null;

  constructor() {
    if (fileReaderMode === 'throw') throw new Error('FileReader unavailable');
  }

  readAsDataURL(blob: Blob): void {
    fileReaderReads++;
    if (fileReaderMode === 'error') {
      this.onerror?.();
      return;
    }
    const type = blob.type || 'application/octet-stream';
    this.result = `data:${type};base64,${Buffer.from('media').toString('base64')}`;
    this.onload?.();
  }
}

function setupSession(throwActions: string[] = []) {
  const handlers = new Map<string, ActionHandler>();
  const events: string[] = [];
  let currentMetadata: FakeMediaMetadata | null = null;
  let currentPlaybackState: MediaSessionPlaybackState = 'none';

  const session = {
    get metadata(): FakeMediaMetadata | null {
      return currentMetadata;
    },
    set metadata(value: FakeMediaMetadata | null) {
      currentMetadata = value;
    },
    get playbackState(): MediaSessionPlaybackState {
      return currentPlaybackState;
    },
    set playbackState(value: MediaSessionPlaybackState) {
      currentPlaybackState = value;
      events.push(`playbackState:${value}`);
    },
    setActionHandler: vi.fn((action: string, handler: ActionHandler) => {
      if (throwActions.includes(action)) throw new Error(`unsupported: ${action}`);
      handlers.set(action, handler);
      events.push(`handler:${action}:${handler ? 'set' : 'null'}`);
    }),
    setPositionState: vi.fn(),
  };

  vi.stubGlobal('navigator', { mediaSession: session });
  vi.stubGlobal('MediaMetadata', FakeMediaMetadata);
  vi.stubGlobal('FileReader', FakeFileReader);
  vi.stubGlobal('window', {
    __TAURI_INTERNALS__: {
      convertFileSrc: (path: string) => `asset://localhost/${encodeURIComponent(path)}`,
    },
  });

  return { session, handlers, events };
}

function makeActions(): MediaSessionActions {
  return {
    play: vi.fn(),
    pause: vi.fn(),
    nextTrack: vi.fn(),
    previousTrack: vi.fn(),
    seekTo: vi.fn(),
  };
}

function makeTrack(overrides: Partial<Track> = {}): Track {
  return {
    id: 'track-1',
    source: 'netease',
    title: '晴天',
    artists: ['周杰伦'],
    album: '叶惠美',
    durationMs: 269_000,
    cover: null,
    path: null,
    ncmId: 1,
    ...overrides,
  };
}

function localTrack(cover: string, title = '本地曲'): Track {
  return makeTrack({
    id: `local:${cover}`,
    source: 'local',
    title,
    path: '/music/track.flac',
    ncmId: null,
    cover,
  });
}

function responseWithBlob(blob: Blob, ok = true): Response {
  return { ok, blob: vi.fn(async () => blob) } as unknown as Response;
}

async function flushAsync(): Promise<void> {
  await new Promise<void>((resolve) => setTimeout(resolve, 0));
}

function expectedDataUrl(type: string): string {
  return `data:${type};base64,${Buffer.from('media').toString('base64')}`;
}

beforeEach(() => {
  fileReaderReads = 0;
  fileReaderMode = 'ok';
  __resetMediaSessionForTest();
  vi.stubGlobal('fetch', vi.fn());
});

afterEach(() => {
  __resetMediaSessionForTest();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('mediaSession 桌面媒体信息同步', () => {
  it('initMediaSession 注册全部控制，禁用快进快退，并过滤非法 seekTime', () => {
    const { session, handlers } = setupSession();
    const actions = makeActions();

    initMediaSession(actions);

    expect(session.setActionHandler.mock.calls.map(([action]) => action)).toEqual([
      'play',
      'pause',
      'nexttrack',
      'previoustrack',
      'seekto',
      'seekbackward',
      'seekforward',
    ]);
    expect(handlers.get('seekbackward')).toBeNull();
    expect(handlers.get('seekforward')).toBeNull();

    handlers.get('play')?.();
    handlers.get('pause')?.();
    handlers.get('nexttrack')?.();
    handlers.get('previoustrack')?.();
    expect(actions.play).toHaveBeenCalledTimes(1);
    expect(actions.pause).toHaveBeenCalledTimes(1);
    expect(actions.nextTrack).toHaveBeenCalledTimes(1);
    expect(actions.previousTrack).toHaveBeenCalledTimes(1);

    const seekto = handlers.get('seekto') as (details?: unknown) => void;
    seekto({ action: 'seekto', seekTime: 0 });
    seekto({ action: 'seekto', seekTime: 42.5 });
    expect(actions.seekTo).toHaveBeenNthCalledWith(1, 0);
    expect(actions.seekTo).toHaveBeenNthCalledWith(2, 42.5);

    seekto();
    seekto({ action: 'seekto', seekTime: undefined });
    seekto({ action: 'seekto', seekTime: null });
    seekto({ action: 'seekto', seekTime: -1 });
    seekto({ action: 'seekto', seekTime: Number.NaN });
    seekto({ action: 'seekto', seekTime: Number.POSITIVE_INFINITY });
    expect(actions.seekTo).toHaveBeenCalledTimes(2);
  });

  it('syncMediaPlaybackState(true) 设置播放态后强制重绑切歌 handler 且回调正常', () => {
    const { session, handlers, events } = setupSession();
    const actions = makeActions();
    initMediaSession(actions);
    events.length = 0;

    syncMediaPlaybackState(true);

    expect(session.playbackState).toBe('playing');
    expect(events).toEqual([
      'playbackState:playing',
      'handler:play:set',
      'handler:pause:set',
      'handler:nexttrack:null',
      'handler:nexttrack:set',
      'handler:previoustrack:null',
      'handler:previoustrack:set',
      'handler:seekto:set',
      'handler:seekbackward:null',
      'handler:seekforward:null',
    ]);

    handlers.get('nexttrack')?.();
    handlers.get('previoustrack')?.();
    expect(actions.nextTrack).toHaveBeenCalledTimes(1);
    expect(actions.previousTrack).toHaveBeenCalledTimes(1);
  });

  it('clearMediaSession 后再次 syncMediaPlaybackState(true) 仍能重绑切歌 handler', () => {
    const { session, handlers, events } = setupSession();
    const actions = makeActions();
    initMediaSession(actions);
    syncMediaPlaybackState(true);
    clearMediaSession();
    events.length = 0;

    syncMediaPlaybackState(true);

    expect(session.playbackState).toBe('playing');
    expect(events).toEqual([
      'playbackState:playing',
      'handler:play:set',
      'handler:pause:set',
      'handler:nexttrack:null',
      'handler:nexttrack:set',
      'handler:previoustrack:null',
      'handler:previoustrack:set',
      'handler:seekto:set',
      'handler:seekbackward:null',
      'handler:seekforward:null',
    ]);

    handlers.get('nexttrack')?.();
    handlers.get('previoustrack')?.();
    expect(actions.nextTrack).toHaveBeenCalledTimes(1);
    expect(actions.previousTrack).toHaveBeenCalledTimes(1);
  });

  it('syncMediaPlaybackState(false) 不重绑 action handlers', () => {
    const { session, events } = setupSession();
    initMediaSession(makeActions());
    syncMediaPlaybackState(true);
    session.setActionHandler.mockClear();
    events.length = 0;

    syncMediaPlaybackState(false);

    expect(session.playbackState).toBe('paused');
    expect(events).toEqual(['playbackState:paused']);
    expect(session.setActionHandler).not.toHaveBeenCalled();
  });

  it('某个 action 注册抛错时仍继续注册后续 action', () => {
    const { session } = setupSession(['play', 'seekto']);

    expect(() => initMediaSession(makeActions())).not.toThrow();
    expect(session.setActionHandler.mock.calls.map(([action]) => action)).toEqual([
      'play',
      'pause',
      'nexttrack',
      'previoustrack',
      'seekto',
      'seekbackward',
      'seekforward',
    ]);
  });

  it('网易云 http/https 封面升 https 并传 512y512，无封面传空 artwork', () => {
    const { session } = setupSession();
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(
      makeTrack({
        title: '七里香',
        artists: ['周杰伦', '方文山'],
        album: '七里香',
        cover: 'http://p1.music.126.net/abc.jpg?x=1',
      }),
    );
    expect(session.metadata?.title).toBe('七里香');
    expect(session.metadata?.artist).toBe('周杰伦 / 方文山');
    expect(session.metadata?.album).toBe('七里香');
    expect(session.metadata?.artwork).toEqual([
      {
        src: 'https://p1.music.126.net/abc.jpg?param=512y512',
        sizes: '512x512',
        type: 'image/jpeg',
      },
    ]);

    syncMediaMetadata(
      makeTrack({
        cover: 'https://p1.music.126.net/xyz.jpg',
      }),
    );
    expect(session.metadata?.artwork).toEqual([
      {
        src: 'https://p1.music.126.net/xyz.jpg?param=512y512',
        sizes: '512x512',
        type: 'image/jpeg',
      },
    ]);

    syncMediaMetadata(
      makeTrack({
        title: '',
        artists: [],
        album: '',
        cover: null,
      }),
    );
    expect(session.metadata?.title).toBe('');
    expect(session.metadata?.artist).toBe('');
    expect(session.metadata?.album).toBe('');
    expect(session.metadata?.artwork).toEqual([]);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('data 封面保留 MIME，blob 封面透传且不带空 type', () => {
    const { session } = setupSession();
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(
      makeTrack({ title: 'Data 封面', cover: 'data:image/png;base64,AAAA' }),
    );
    expect(session.metadata?.artwork).toEqual([
      { src: 'data:image/png;base64,AAAA', type: 'image/png' },
    ]);

    syncMediaMetadata(
      makeTrack({
        title: 'Blob 封面',
        cover: 'blob:https://example.test/cover-1',
      }),
    );
    expect(session.metadata?.artwork).toEqual([
      { src: 'blob:https://example.test/cover-1' },
    ]);
    expect('type' in (session.metadata?.artwork[0] ?? {})).toBe(false);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('本地 asset 封面先同步文字再异步补 data URL，命中缓存不再 fetch', async () => {
    const { session } = setupSession();
    const fetchMock = vi.fn(async () =>
      responseWithBlob(new Blob(['cover'], { type: 'image/png' })),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    const track = localTrack('/music/a.jpg', '本地曲');
    syncMediaMetadata(track);

    expect(session.metadata?.title).toBe('本地曲');
    expect(session.metadata?.artist).toBe('周杰伦');
    expect(session.metadata?.album).toBe('叶惠美');
    expect(session.metadata?.artwork).toEqual([]);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock.mock.calls[0]?.[0]).toMatch(/^asset:\/\/localhost\//);

    await flushAsync();
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/png'), type: 'image/png' },
    ]);

    syncMediaMetadata(localTrack('/music/a.jpg', '下一首'));
    expect(session.metadata?.title).toBe('下一首');
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/png'), type: 'image/png' },
    ]);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it('Windows 本地路径解析为 asset.localhost 时仍走本地 fetch -> data URL 流程', async () => {
    const { session } = setupSession();
    let convertFileSrc = (path: string) =>
      `http://asset.localhost/${encodeURIComponent(path)}`;
    vi.stubGlobal('window', {
      __TAURI_INTERNALS__: {
        convertFileSrc: (path: string) => convertFileSrc(path),
      },
    });
    const fetchMock = vi.fn(async () =>
      responseWithBlob(new Blob(['windows'], { type: 'image/jpeg' })),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(localTrack('C:\\Music\\cover.jpg', 'Windows 曲'));
    expect(session.metadata?.title).toBe('Windows 曲');
    expect(session.metadata?.artwork).toEqual([]);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock.mock.calls[0]?.[0]).toMatch(/^http:\/\/asset\.localhost\//);

    await flushAsync();
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);

    convertFileSrc = (path: string) =>
      `https://asset.localhost/${encodeURIComponent(path)}`;
    syncMediaMetadata(localTrack('D:\\Music\\cover2.jpg', 'HTTPS 曲'));
    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(fetchMock.mock.calls[1]?.[0]).toMatch(/^https:\/\/asset\.localhost\//);
    await flushAsync();
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);
  });

  it('本地封面超过 1MB 或 fetch 失败时跳过封面且不缓存失败结果', async () => {
    const { session } = setupSession();
    const fetchMock = vi.fn(async (url: string) => {
      if (url.includes('big.jpg')) {
        return responseWithBlob({ size: 1024 * 1024 + 1, type: 'image/jpeg' } as unknown as Blob);
      }
      if (url.includes('limit.jpg')) {
        return responseWithBlob({
          size: 1024 * 1024,
          type: 'image/jpeg',
        } as unknown as Blob);
      }
      if (url.includes('fail.jpg')) {
        return responseWithBlob(new Blob(['cover'], { type: 'image/png' }), false);
      }
      throw new Error('network error');
    });
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    const big = localTrack('/music/big.jpg', '大封面');
    syncMediaMetadata(big);
    await flushAsync();
    expect(session.metadata?.title).toBe('大封面');
    expect(session.metadata?.artwork).toEqual([]);

    syncMediaMetadata(big);
    await flushAsync();
    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(session.metadata?.artwork).toEqual([]);
    expect(fileReaderReads).toBe(0);

    const failed = localTrack('/music/fail.jpg', '下载失败');
    syncMediaMetadata(failed);
    await flushAsync();
    expect(session.metadata?.title).toBe('下载失败');
    expect(session.metadata?.artwork).toEqual([]);

    syncMediaMetadata(failed);
    await flushAsync();
    expect(fetchMock).toHaveBeenCalledTimes(4);
    expect(session.metadata?.artwork).toEqual([]);

    const threw = localTrack('/music/throw.jpg', '请求异常');
    syncMediaMetadata(threw);
    await flushAsync();
    expect(session.metadata?.title).toBe('请求异常');
    expect(session.metadata?.artwork).toEqual([]);
    expect(fetchMock).toHaveBeenCalledTimes(5);

    syncMediaMetadata(threw);
    await flushAsync();
    expect(fetchMock).toHaveBeenCalledTimes(6);
    expect(session.metadata?.artwork).toEqual([]);

    const atLimit = localTrack('/music/limit.jpg', '刚好 1MB');
    syncMediaMetadata(atLimit);
    await flushAsync();
    expect(fetchMock).toHaveBeenCalledTimes(7);
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);
    expect(fileReaderReads).toBe(1);
  });

  it('同一本地封面的在途请求会去重', async () => {
    const { session } = setupSession();
    let resolveCover: ((response: Response) => void) | null = null;
    const fetchMock = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          resolveCover = resolve;
        }),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(localTrack('/music/a.jpg', 'A'));
    syncMediaMetadata(localTrack('/music/a.jpg', 'A2'));
    expect(fetchMock).toHaveBeenCalledTimes(1);
    resolveCover?.(responseWithBlob(new Blob(['a'], { type: 'image/png' })));
    await flushAsync();
    expect(session.metadata?.title).toBe('A2');
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/png'), type: 'image/png' },
    ]);
  });

  it('本地封面缓存采用真 LRU，访问最早项后淘汰未访问的旧项', async () => {
    const { session } = setupSession();
    const fetchMock = vi.fn(async () =>
      responseWithBlob(new Blob(['cover'], { type: 'image/jpeg' })),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    for (let i = 0; i < 8; i++) {
      syncMediaMetadata(localTrack(`/music/${i}.jpg`, `曲 ${i}`));
      await flushAsync();
    }
    expect(fetchMock).toHaveBeenCalledTimes(8);

    syncMediaMetadata(localTrack('/music/0.jpg', '访问最早项'));
    expect(fetchMock).toHaveBeenCalledTimes(8);
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);

    syncMediaMetadata(localTrack('/music/8.jpg', '新增超限项'));
    await flushAsync();
    expect(fetchMock).toHaveBeenCalledTimes(9);

    syncMediaMetadata(localTrack('/music/0.jpg', '刚访问项仍命中'));
    expect(fetchMock).toHaveBeenCalledTimes(9);
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);

    syncMediaMetadata(localTrack('/music/1.jpg', '最旧未访问项已淘汰'));
    expect(fetchMock).toHaveBeenCalledTimes(10);
  });

  it('FileReader onerror 或构造抛错时优雅降级且不缓存失败', async () => {
    const { session } = setupSession();
    const fetchMock = vi.fn(async () =>
      responseWithBlob(new Blob(['cover'], { type: 'image/png' })),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    fileReaderMode = 'error';
    syncMediaMetadata(localTrack('/music/reader-error.jpg', '读取失败'));
    await flushAsync();
    expect(session.metadata?.title).toBe('读取失败');
    expect(session.metadata?.artwork).toEqual([]);

    fileReaderMode = 'throw';
    syncMediaMetadata(localTrack('/music/reader-throw.jpg', '构造失败'));
    await flushAsync();
    expect(session.metadata?.title).toBe('构造失败');
    expect(session.metadata?.artwork).toEqual([]);

    fileReaderMode = 'ok';
    syncMediaMetadata(localTrack('/music/reader-error.jpg', '恢复读取'));
    expect(fetchMock).toHaveBeenCalledTimes(3);
    await flushAsync();
    expect(session.metadata?.title).toBe('恢复读取');
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/png'), type: 'image/png' },
    ]);
    expect(fileReaderReads).toBe(2);
  });

  it('快速切歌时上一首封面晚返回不得覆盖当前曲', async () => {
    const { session } = setupSession();
    const resolvers = new Map<string, (response: Response) => void>();
    const fetchMock = vi.fn(
      (url: string) =>
        new Promise<Response>((resolve) => {
          resolvers.set(url, resolve);
        }),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(localTrack('/music/a.jpg', 'A'));
    syncMediaMetadata(localTrack('/music/b.jpg', 'B'));
    expect(session.metadata?.title).toBe('B');
    expect(session.metadata?.artwork).toEqual([]);

    const secondUrl = [...resolvers.keys()].find((url) => url.includes('b.jpg'));
    const firstUrl = [...resolvers.keys()].find((url) => url.includes('a.jpg'));
    expect(secondUrl).toBeTruthy();
    expect(firstUrl).toBeTruthy();

    resolvers.get(secondUrl!)?.(responseWithBlob(new Blob(['b'], { type: 'image/jpeg' })));
    await flushAsync();
    expect(session.metadata?.title).toBe('B');
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);

    resolvers.get(firstUrl!)?.(responseWithBlob(new Blob(['a'], { type: 'image/png' })));
    await flushAsync();
    expect(session.metadata?.title).toBe('B');
    expect(session.metadata?.artwork).toEqual([
      { src: expectedDataUrl('image/jpeg'), type: 'image/jpeg' },
    ]);
  });

  it('clearMediaSession 清空状态，迟到的播放态、进度与封面均不回写', async () => {
    const { session } = setupSession();
    let resolveCover: ((response: Response) => void) | null = null;
    const fetchMock = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          resolveCover = resolve;
        }),
    );
    vi.stubGlobal('fetch', fetchMock);
    initMediaSession(makeActions());

    syncMediaMetadata(localTrack('/music/current.jpg', '当前曲'));
    syncMediaPlaybackState(true);
    syncMediaPosition(200, 50, 1);
    expect(session.metadata?.title).toBe('当前曲');
    expect(session.playbackState).toBe('playing');
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 50,
      playbackRate: 1,
    });

    clearMediaSession();
    expect(session.metadata).toBeNull();
    expect(session.playbackState).toBe('none');
    expect(session.setPositionState).toHaveBeenLastCalledWith();

    session.setPositionState.mockClear();
    syncMediaPlaybackState(false);
    syncMediaPosition(200, 60, 1);
    expect(session.playbackState).toBe('none');
    expect(session.setPositionState).not.toHaveBeenCalled();

    resolveCover?.(responseWithBlob(new Blob(['late'], { type: 'image/png' })));
    await flushAsync();
    expect(session.metadata).toBeNull();
  });

  it('syncMediaPosition 规范化进度、越界 clamp、无效时长与非法速率', () => {
    const { session } = setupSession();
    initMediaSession(makeActions());
    syncMediaMetadata(makeTrack());

    syncMediaPosition(200, 42.5, 1.25);
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 42.5,
      playbackRate: 1.25,
    });

    syncMediaPosition(200, -5);
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 0,
      playbackRate: 1,
    });

    syncMediaPosition(200, 999, 0);
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 200,
      playbackRate: 1,
    });

    syncMediaPosition(200, Number.NaN, -2);
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 0,
      playbackRate: 1,
    });

    syncMediaPosition(200, Number.POSITIVE_INFINITY, Number.NaN);
    expect(session.setPositionState).toHaveBeenLastCalledWith({
      duration: 200,
      position: 0,
      playbackRate: 1,
    });

    for (const duration of [0, Number.NaN, Number.POSITIVE_INFINITY, -10]) {
      session.setPositionState.mockClear();
      syncMediaPosition(duration, 30, 1);
      expect(session.setPositionState).toHaveBeenCalledTimes(1);
      expect(session.setPositionState).toHaveBeenCalledWith();
    }

    delete (session as { setPositionState?: unknown }).setPositionState;
    expect(() => syncMediaPosition(200, 30, 1)).not.toThrow();
  });

  it('未调用 initMediaSession 时所有同步函数均为 no-op', () => {
    const { session } = setupSession();
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);

    syncMediaMetadata(localTrack('/music/a.jpg', 'A'));
    syncMediaPlaybackState(true);
    syncMediaPlaybackState(false);
    syncMediaPosition(100, 20, 1);
    clearMediaSession();

    expect(session.metadata).toBeNull();
    expect(session.playbackState).toBe('none');
    expect(session.setActionHandler).not.toHaveBeenCalled();
    expect(session.setPositionState).not.toHaveBeenCalled();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('navigator 不支持 mediaSession 时初始化后仍为 no-op', () => {
    vi.stubGlobal('navigator', {});
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);

    expect(() => initMediaSession(makeActions())).not.toThrow();
    expect(() => syncMediaMetadata(localTrack('/music/a.jpg'))).not.toThrow();
    expect(() => syncMediaPlaybackState(true)).not.toThrow();
    expect(() => syncMediaPosition(100, 20, 1)).not.toThrow();
    expect(() => clearMediaSession()).not.toThrow();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('navigator.mediaSession 为 undefined 时初始化后 no-op，且已启用时进度同步不抛错', () => {
    vi.stubGlobal('navigator', { mediaSession: undefined });
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);

    expect(() => initMediaSession(makeActions())).not.toThrow();
    expect(() => syncMediaMetadata(localTrack('/music/no-session.jpg'))).not.toThrow();
    expect(() => syncMediaPlaybackState(true)).not.toThrow();
    expect(() => syncMediaPosition(100, 20, 1)).not.toThrow();
    expect(fetchMock).not.toHaveBeenCalled();

    setupSession();
    initMediaSession(makeActions());
    syncMediaMetadata(makeTrack());
    vi.stubGlobal('navigator', { mediaSession: undefined });
    expect(() => syncMediaPosition(200, 30, 1)).not.toThrow();
  });
});
