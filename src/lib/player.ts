// 播放器：一个 <audio> + 队列。本地文件走 asset 协议，网易云按需取 URL。
// 队列 / 当前曲 / 进度写入 playback.json（防抖），启动时恢复。
// 网易云：边播边后台下载；播放中不换源。卡住 / 回到前台时静默恢复。
// 播放栏错误只显示短中文，不把 ncm-api / OS 英文原文抛给用户。
import { reactive } from 'vue';
import { convertFileSrc } from '@tauri-apps/api/core';
import { api } from './api';
import { isAndroid, nativeCall, nativeListen } from './native';
import type { PlaybackSession, Track } from './types';
import { coverSrc } from './format';
import { playLog, playLogError } from './playLog';
import {
  clearMediaSession,
  initMediaSession,
  syncMediaMetadata,
  syncMediaPlaybackState,
  syncMediaPosition,
} from './mediaSession';
import {
  buildSessionSnapshot,
  clampVolume,
  computeMoveQueue,
  computeOrder,
  computeRemoveQueue,
  friendlyPlayError as formatFriendlyPlayError,
  isNearEnd,
  isTransientPlayError,
  normalizeRestoredSession,
  type Repeat,
} from './playbackCore';

export type { Repeat };

const audio = new Audio();

export const player = reactive({
  queue: [] as Track[],
  /** 播放顺序：queue 的下标序列（随机时被打乱） */
  order: [] as number[],
  /** 在 order 中的位置 */
  pos: -1,
  playing: false,
  shuffle: false,
  repeat: 'off' as Repeat,
  currentTime: 0,
  duration: 0,
  volume: 0.8,
  error: '' as string,
});

export function current(): Track | null {
  const i = player.order[player.pos];
  return i === undefined ? null : player.queue[i] ?? null;
}

function buildOrder(startIndex: number) {
  const { order, pos } = computeOrder(player.queue.length, startIndex, player.shuffle);
  player.order = order;
  player.pos = pos;
}

/** Android：后台播放走原生 Media3 服务（WebView <audio> 熄屏后会被挂起） */
const NATIVE = isAndroid;
/** 原生端最近一次状态 */
const nat = { hasSrc: false, paused: true, time: 0 };

/** 当前桌面端资源是否走远程 URL（缓存未命中） */
let playingFromUrl = false;
let recoverAttempts = 0;
let recovering = false;
/** 正在换源计数：避免并发换源互相覆盖布尔值，忽略 load()/src 赋值触发的 pause */
let swappingCount = 0;
/** 已成功挂到 audio / native 的曲目 id；与 current() 不一致时 togglePlay 应重载而非裸 play */
let loadedId: string | null = null;
/** loadCurrent 进行中：禁止 promote 用 autoplay:false 打断切歌 */
let loadInFlight = false;
/** 当前在途加载是否意图自动播放 */
let loadAutoplay = false;
/** 桌面 audio 仍指向旧源：屏蔽旧源迟到事件 */
let audioStale = false;
/** 连续无源自动跳过计数：达到队列长度立刻停播，杜绝 repeat='all' 全不可播死循环 */
let autoSkipCount = 0;
/** 最近一次取源结果，供红字日志 */
let lastSrcKind: 'file' | 'url' | 'none' | 'error' = 'none';
let lastSrcError = '';
/** 曲末 ended / near-end error 去重，避免连跳两首 */
let lastEndAdvanceAt = 0;
let stallWatchTimer: number | undefined;
/** 用户连点上/下一首时合并为一次 load，避免并发取链 */
let skipLoadTimer: number | undefined;
/** seek 后的短观察定时器，新 seek 或切歌时立即取消 */
let seekWatchTimer: number | undefined;
let seekSeq = 0;
let lastTickTime = 0;
let lastTickAt = 0;
const MAX_RECOVER = 3;
const STALL_MS = 4000;
/** 当前曲剩余约这么多秒时预取下一首（落在 30–45s 窗口） */
const PREFETCH_REMAIN_SEC = 40;
let prefetchTargetId: number | null = null;
let prefetchInFlight = false;

/** 队列中「下一首」曲目（考虑列表循环；单曲循环不预取另一首） */
function peekNextTrack(): Track | null {
  if (!player.order.length || player.pos < 0) return null;
  if (player.repeat === 'one') return null;
  let nextPos = player.pos + 1;
  if (nextPos >= player.order.length) {
    if (player.repeat === 'off') return null;
    nextPos = 0;
  }
  const qi = player.order[nextPos];
  if (qi === undefined || qi === player.order[player.pos]) return null;
  return player.queue[qi] ?? null;
}

/**
 * 预取下一首网易云音频到磁盘缓存。
 * force=true：切歌/进队后立刻尝试；否则仅在剩余时长 ≤ PREFETCH_REMAIN_SEC 时触发。
 * 已缓存 / 已在飞 / 非网易云 → 跳过；invoke 立即返回，下载在 Rust 后台。
 */
function maybePrefetchNext(force = false) {
  const n = peekNextTrack();
  if (!n || n.source !== 'netease' || n.ncmId == null) return;
  if (prefetchInFlight && prefetchTargetId === n.ncmId) return;
  if (!force && prefetchTargetId === n.ncmId) return;
  if (!force) {
    const metaDur = (current()?.durationMs ?? 0) / 1000;
    const dur = player.duration > 0 ? player.duration : metaDur;
    if (!(dur > 0)) return;
    const remain = dur - player.currentTime;
    if (remain > PREFETCH_REMAIN_SEC || remain < 0) return;
  }
  const targetId = n.ncmId;
  prefetchTargetId = targetId;
  prefetchInFlight = true;
  void api
    .prefetchSongAudio(targetId)
    .catch(() => {
      if (prefetchTargetId === targetId) prefetchTargetId = null;
    })
    .finally(() => {
      if (prefetchTargetId === targetId) prefetchInFlight = false;
    });
}


function isAbortError(e: unknown): boolean {
  return (
    (typeof DOMException !== 'undefined' && e instanceof DOMException && e.name === 'AbortError') ||
    (!!e && typeof e === 'object' && 'name' in e && (e as { name: string }).name === 'AbortError')
  );
}

/** 播放栏可见错误：只给需要用户处理的短中文；技术原文进 console。 */
function friendlyPlayError(e: unknown, title?: string | null): string {
  const raw = String(e ?? '').trim();
  if (raw) console.warn('[player]', raw);
  return formatFriendlyPlayError(e, title);
}

function snapshotCtx(extra?: Record<string, unknown>): Record<string, unknown> {
  const t = current();
  return {
    title: t?.title ?? null,
    id: t?.id ?? null,
    ncmId: t?.ncmId ?? null,
    pos: player.pos,
    queueLen: player.queue.length,
    playing: player.playing,
    loadedId,
    loadInFlight,
    swappingSrc: swappingCount > 0,
    playingFromUrl,
    recoverAttempts,
    lastSrcKind,
    lastSrcError: lastSrcError || undefined,
    audioError: !NATIVE && audio.error ? audio.error.code : undefined,
    readyState: NATIVE ? undefined : audio.readyState,
    paused: NATIVE ? nat.paused : audio.paused,
    currentTime: Math.round((NATIVE ? nat.time : audio.currentTime) * 10) / 10,
    duration: Math.round((player.duration || 0) * 10) / 10,
    ...extra,
  };
}

function setVisibleError(msg: string, extra?: Record<string, unknown>) {
  player.error = msg;
  playLogError(msg, snapshotCtx(extra));
}

/** 曲自然结束或近曲末媒体错误：只推进一次 */
function advanceFromEnd() {
  const now = Date.now();
  if (now - lastEndAdvanceAt < 600) {
    playLog('end_dedupe', snapshotCtx({ sinceMs: now - lastEndAdvanceAt }));
    return;
  }
  lastEndAdvanceAt = now;
  autoSkipCount = 0;
  playLog('advance_from_end', snapshotCtx());
  next(true);
}

function nearEnd(): boolean {
  const d = player.duration || audio.duration || 0;
  const t = audio.currentTime || player.currentTime || 0;
  return isNearEnd(t, d);
}

function safeAudioPause() {
  try {
    audio.pause();
  } catch {
    /* ignore */
  }
}

function stopCurrentBeforeTrackSwitch(target: Track) {
  loadInFlight = true;
  loadedId = null;
  clearStallWatch();
  clearSeekWatch();
  player.playing = false;
  player.error = '';
  player.currentTime = 0;
  player.duration = target.durationMs ? target.durationMs / 1000 : 0;
  if (NATIVE) {
    nat.hasSrc = false;
    nat.paused = true;
    nat.time = 0;
    void nativeCall('pause').catch(() => {});
  } else {
    audioStale = true;
    safeAudioPause();
  }
  // 桌面 MediaSession 立即切到新曲元数据与 0 进度（Android 上未 initMediaSession，自动 no-op）
  syncMediaMetadata(target);
  syncMediaPlaybackState(false);
  syncMediaPosition(player.duration, 0);
}

function persistPref(patch: { volume?: number; shuffle?: boolean; repeat?: Repeat }) {
  void import('./session').then(({ session, persistPlaybackSettings }) => {
    Object.assign(session.settings, patch);
    persistPlaybackSettings();
  });
}

function clearSeekWatch() {
  if (seekWatchTimer != null) {
    window.clearTimeout(seekWatchTimer);
    seekWatchTimer = undefined;
  }
}

function wantsPlayback(): boolean {
  return player.playing || !audio.paused;
}

function clearStallWatch() {
  if (stallWatchTimer != null) {
    window.clearTimeout(stallWatchTimer);
    stallWatchTimer = undefined;
  }
}

function noteProgress() {
  lastTickTime = audio.currentTime;
  lastTickAt = Date.now();
}

function armStallWatch(delayMs = STALL_MS) {
  if (NATIVE) return;
  clearStallWatch();
  stallWatchTimer = window.setTimeout(() => {
    stallWatchTimer = undefined;
    void checkStallAndRecover();
  }, delayMs);
}

/**
 * 暂停时静默切到已下完的本地缓存（不打断播放）。
 * 播放中绝不换源——那会造成开头可闻的卡顿。
 */
async function promoteToCacheIfPaused(token: number) {
  if (NATIVE || !playingFromUrl || recovering || swappingCount > 0 || loadInFlight) return;
  // 曲末前后不要 promote，交给 ended / near-end 切歌
  if (nearEnd()) return;
  if (wantsPlayback()) return;
  const t = current();
  if (!t || t.source !== 'netease' || t.ncmId == null) return;
  try {
    const src = await api.songPlaySrc(t.ncmId, false);
    if (token !== loadToken || !src || src.kind !== 'file') return;
    if (wantsPlayback()) return;
    const pos = audio.currentTime || player.currentTime || 0;
    await applyDesktopSrc(convertFileSrc(src.value), false, pos, token);
    if (token !== loadToken) return;
    playingFromUrl = false;
    recoverAttempts = 0;
    noteProgress();
    syncMediaMetadata(t);
    syncMediaPosition(
      audio.duration || (t.durationMs ? t.durationMs / 1000 : 0),
      audio.currentTime || player.currentTime || 0,
      audio.playbackRate,
    );
  } catch {
    /* 下次暂停再试 */
  }
}

async function checkStallAndRecover() {
  if (NATIVE || recovering) return;
  const t = current();
  if (!t) return;
  const wantPlay = player.playing || !audio.paused;
  if (!wantPlay) return;

  const now = Date.now();
  const noProgress = now - lastTickAt > STALL_MS - 500;
  const timeFrozen = Math.abs(audio.currentTime - lastTickTime) < 0.2;
  const networkWait = audio.readyState < 3; // HAVE_FUTURE_DATA
  const frozenPlaying = !audio.paused && noProgress && timeFrozen;
  const uiDesync = player.playing && audio.paused && noProgress;
  const waitingStuck = player.playing && networkWait && noProgress;

  if (!(frozenPlaying || uiDesync || waitingStuck)) return;

  if (recoverAttempts >= MAX_RECOVER) {
    player.playing = false;
    syncMediaPlaybackState(false);
    safeAudioPause();
    setVisibleError(`播放卡住：${t.title}`, { reason: 'stall_max' });
    return;
  }

  // 第一次优先切缓存/重取同曲；其后强制作废缓存
  const forceRefresh = recoverAttempts > 0 || !playingFromUrl;
  recoverAttempts += 1;
  await recoverPlayback(forceRefresh);
}

async function recoverPlayback(forceRefresh: boolean, seekTo?: number) {
  if (NATIVE || recovering) return;
  const t = current();
  if (!t) return;
  recovering = true;
  clearStallWatch();
  const pos =
    seekTo != null && seekTo >= 0
      ? seekTo
      : audio.currentTime || player.currentTime || 0;
  try {
    await loadCurrent(true, pos, { forceRefresh });
  } finally {
    recovering = false;
  }
}

async function resolveSrc(
  t: Track,
  forceRefresh = false,
): Promise<{ src: string; fromUrl: boolean } | null> {
  const fileUrl = (p: string) => (NATIVE ? p : convertFileSrc(p));
  if (t.source === 'local' && t.path) {
    return { src: fileUrl(t.path), fromUrl: false };
  }
  if (t.source === 'netease' && t.ncmId != null) {
    try {
      const got = await api.songPlaySrc(t.ncmId, forceRefresh);
      if (!got) return null;
      if (got.kind === 'file') return { src: fileUrl(got.value), fromUrl: false };
      // 防御：后端已升 https，这里再兜一层，避免旧会话/异常路径残留 http
      return { src: got.value.replace(/^http:\/\//i, 'https://'), fromUrl: true };
    } catch (e) {
      // Rust 侧错误已含 id/level/各端点结果（无 cookie）
      playLog('url_fail', {
        ncmId: t.ncmId,
        forceRefresh,
        err: String(e ?? '').slice(0, 360),
      });
      throw e;
    }
  }
  return null;
}

let loadToken = 0;
let suppressPersist = false;

async function applyDesktopSrc(
  src: string,
  autoplay: boolean,
  target: number,
  token: number,
) {
  // 整个换源 + play/seek 期间计数保护，避免并发换源覆盖或 pause 回调误跑 promote
  swappingCount++;
  try {
    audio.src = src;
    // 显式 load，避免沿用上一曲缓冲状态
    audio.load();
    audioStale = false;
    if (target > 0) {
      await new Promise<void>((resolve) => {
        let settled = false;
        const finish = () => {
          if (settled) return;
          settled = true;
          audio.removeEventListener('loadedmetadata', onMeta);
          window.clearTimeout(timer);
          // 先核对 loadToken，绝不在已作废的加载里改写新曲的 audio.currentTime
          if (token === loadToken) {
            try {
              audio.currentTime = Math.min(target, audio.duration || target);
            } catch {
              /* ignore */
            }
          }
          resolve();
        };
        const onMeta = () => finish();
        const timer = window.setTimeout(finish, 8000);
        if (audio.readyState >= 1) finish();
        else audio.addEventListener('loadedmetadata', onMeta);
      });
      if (token !== loadToken) return;
      player.currentTime = audio.currentTime;
    }
    if (autoplay) {
      try {
        await audio.play();
      } catch (e) {
        // 切歌时前一次 play() 被 abort 是正常的，不当错误
        if (token !== loadToken || isAbortError(e)) return;
        throw e;
      }
    } else if (token === loadToken && !wantsPlayback()) {
      // 预加载到可 seek，界面显示曲目与进度，等用户按播放（若中途用户已点播则不覆盖）
      player.playing = false;
    }
  } finally {
    queueMicrotask(() => {
      swappingCount = Math.max(0, swappingCount - 1);
    });
  }
}

async function loadCurrent(
  autoplay = true,
  seekTo?: number,
  opts?: { forceRefresh?: boolean; retried?: boolean; fromAutoSkip?: boolean },
) {
  const t = current();
  if (!t) {
    loadInFlight = false;
    return;
  }
  if (!opts?.fromAutoSkip) autoSkipCount = 0;
  if (skipLoadTimer != null) {
    window.clearTimeout(skipLoadTimer);
    skipLoadTimer = undefined;
  }
  clearSeekWatch();
  const token = ++loadToken;
  loadAutoplay = autoplay;
  player.error = '';
  clearStallWatch();
  loadInFlight = true;
  lastSrcKind = 'none';
  lastSrcError = '';
  if (!opts?.forceRefresh) recoverAttempts = 0;
  playLog('load', snapshotCtx({
    autoplay,
    seekTo: seekTo ?? 0,
    forceRefresh: !!opts?.forceRefresh,
    retried: !!opts?.retried,
  }));
  try {
    let resolved: { src: string; fromUrl: boolean } | null;
    try {
      resolved = await resolveSrc(t, !!opts?.forceRefresh);
    } catch (e) {
      lastSrcKind = 'error';
      lastSrcError = String(e ?? '');
      throw e;
    }
    if (token !== loadToken) return;
    if (!resolved) {
      loadedId = null;
      lastSrcKind = 'none';
      // 恢复会话（autoplay=false）或单曲循环无源：停播报错，绝不偷跑播放或重播旧音频
      if (!autoplay || player.repeat === 'one' || autoSkipCount + 1 >= player.order.length) {
        player.playing = false;
        syncMediaMetadata(t);
        syncMediaPlaybackState(false);
        syncMediaPosition(0, 0);
        if (!NATIVE) safeAudioPause();
        setVisibleError(`无法播放「${t.title}」（无版权或需要 VIP）`, {
          reason: 'no_url_stop',
          autoSkipCount,
        });
        return;
      }
      autoSkipCount++;
      setVisibleError(`无法播放「${t.title}」（无版权或需要 VIP），已跳过`, {
        reason: 'no_url',
        autoSkipCount,
      });
      return advanceAutoSkip();
    }
    autoSkipCount = 0;
    lastSrcKind = resolved.fromUrl ? 'url' : 'file';
    playingFromUrl = resolved.fromUrl;
    if (NATIVE) {
      const target = seekTo != null && seekTo > 0 ? seekTo : 0;
      await nativeCall('load', {
        url: resolved.src,
        id: t.id,
        title: t.title,
        artist: t.artists.join(' / '),
        album: t.album,
        artwork: !t.cover
          ? ''
          : /^(https?:|\/\/|content:)/i.test(t.cover)
            ? coverSrc(t.cover, '512y512')
            : 'file://' + t.cover,
        position: target,
        autoplay,
      });
      if (token !== loadToken) return;
      nat.hasSrc = true;
      nat.time = target;
      player.currentTime = target;
      if (t.durationMs) player.duration = t.durationMs / 1000;
      loadedId = t.id;
      if (!autoplay) player.playing = false;
      maybePrefetchNext(true);
      return;
    }
    const target = seekTo != null && seekTo > 0 ? seekTo : 0;
    syncMediaMetadata(t);
    await applyDesktopSrc(resolved.src, autoplay, target, token);
    if (token !== loadToken) return;
    loadedId = t.id;
    syncMediaMetadata(t);
    syncMediaPlaybackState(!audio.paused);
    syncMediaPosition(
      audio.duration || (t.durationMs ? t.durationMs / 1000 : 0),
      audio.currentTime || player.currentTime || 0,
      audio.playbackRate,
    );
    noteProgress();
    // 切歌/进队后立刻预取下一首（已缓存则跳过）
    maybePrefetchNext(true);
  } catch (e) {
    if (token !== loadToken || isAbortError(e)) return;
    // 搜索 / 切歌取直链偶发 Invalid parameter：静默重试一次
    if (!opts?.retried && isTransientPlayError(e)) {
      playLog('load_retry', snapshotCtx({ err: String(e ?? '') }));
      await new Promise((r) => window.setTimeout(r, 220));
      if (token !== loadToken) return;
      return loadCurrent(autoplay, seekTo, {
        forceRefresh: true,
        retried: true,
        fromAutoSkip: opts?.fromAutoSkip,
      });
    }
    if (token === loadToken) {
      loadedId = null;
      player.playing = false;
      syncMediaMetadata(t);
      syncMediaPlaybackState(false);
      syncMediaPosition(0, 0);
      safeAudioPause();
    }
    setVisibleError(friendlyPlayError(e, current()?.title), {
      reason: 'load_fail',
      raw: String(e ?? ''),
    });
  } finally {
    if (token === loadToken) {
      loadInFlight = false;
      loadAutoplay = false;
      schedulePersist(400);
    }
  }
}

function advanceAutoSkip() {
  if (!player.order.length) return;
  if (player.pos + 1 < player.order.length) {
    player.pos++;
  } else if (player.repeat === 'all') {
    player.pos = 0;
  } else {
    player.playing = false;
    if (!NATIVE) safeAudioPause();
    const cur = current();
    if (cur) syncMediaMetadata(cur);
    syncMediaPlaybackState(false);
    syncMediaPosition(0, 0);
    schedulePersist(300);
    return;
  }
  void loadCurrent(true, undefined, { fromAutoSkip: true });
}

/** 把整张列表设为队列，并从 startIndex 开始往后播放 */
export function playList(list: Track[], startIndex = 0) {
  autoSkipCount = 0;
  if (!list.length) {
    applyDisplayedQueue([], -1);
    haltPlayback();
    schedulePersist(200);
    return;
  }
  player.queue = [...list];
  buildOrder(startIndex);
  const target = current();
  if (target) stopCurrentBeforeTrackSwitch(target);
  playLog('play_list', { len: list.length, startIndex, shuffle: player.shuffle });
  void loadCurrent();
}

/** 追加到队列末尾（可混合本地与网易云歌曲） */
export function enqueue(t: Track) {
  player.queue.push(t);
  player.order.push(player.queue.length - 1);
  if (player.pos < 0) {
    player.pos = player.order.length - 1;
    void loadCurrent();
  } else {
    maybePrefetchNext(true);
    schedulePersist(400);
  }
}

/** 当前队列的显示顺序（随机时为打乱后的播放序） */
function displayedQueue(): Track[] {
  if (!player.order.length) return player.queue.slice();
  return player.order.map((i) => player.queue[i]).filter(Boolean) as Track[];
}

function applyDisplayedQueue(list: Track[], pos: number) {
  player.queue = list;
  player.order = list.map((_, i) => i);
  player.pos = pos;
}

function haltPlayback() {
  loadToken++;
  loadInFlight = false;
  loadAutoplay = false;
  loadedId = null;
  autoSkipCount = 0;
  player.playing = false;
  player.error = '';
  player.currentTime = 0;
  player.duration = 0;
  clearStallWatch();
  clearSeekWatch();
  clearMediaSession();
  if (skipLoadTimer != null) {
    window.clearTimeout(skipLoadTimer);
    skipLoadTimer = undefined;
  }
  if (NATIVE) {
    nat.hasSrc = false;
    nat.time = 0;
    void nativeCall('pause').catch(() => {});
  } else {
    audioStale = true;
    safeAudioPause();
  }
}

/**
 * 按正在播放列表的显示顺序移动一首。
 * 只改队列顺序，不重新加载当前曲、不重置进度。
 */
export function moveQueueTrack(from: number, to: number) {
  const moved = computeMoveQueue(displayedQueue(), player.pos, from, to);
  if (!moved) return;
  applyDisplayedQueue(moved.list, moved.pos);
  maybePrefetchNext(true);
  schedulePersist(300);
}

/**
 * 按显示顺序从当前播放队列移除一首。
 * 移除的不是当前曲：只改队列，不重置正在播的进度。
 * 移除当前曲：跳到下一项并按原播放状态加载；若已是最后一项则停在新的末首（不自动播放）；队列空则停止。
 * 不会写入本机播放列表或网易云歌单。
 */
export function removeQueueTrack(displayIndex: number) {
  const wasPlaying = player.playing;
  const res = computeRemoveQueue(displayedQueue(), player.pos, displayIndex);
  if (!res) return;
  if (!res.list.length) {
    applyDisplayedQueue([], -1);
    haltPlayback();
    schedulePersist(200);
    return;
  }
  applyDisplayedQueue(res.list, res.pos);
  if (res.shouldReload) {
    const target = current();
    if (target) stopCurrentBeforeTrackSwitch(target);
    void loadCurrent(res.autoplayNext && wasPlaying);
    return;
  }
  maybePrefetchNext(true);
  schedulePersist(300);
}

export function togglePlay() {
  const cur = current();
  if (!player.playing && loadInFlight && skipLoadTimer == null && loadAutoplay) return;
  if (NATIVE) {
    if (!nat.hasSrc || !cur || loadedId !== cur.id) return void loadCurrent(true);
    void nativeCall(player.playing ? 'pause' : 'play').catch((e) => {
      setVisibleError(friendlyPlayError(e, current()?.title), { reason: 'native_toggle' });
    });
    schedulePersist(300);
    return;
  }
  // 媒体已坏 / 未对齐当前曲：必须重载（曲末 error 后裸 play 只会再失败）
  const mediaBroken = !!audio.error || audio.networkState === HTMLMediaElement.NETWORK_NO_SOURCE;
  if (!audio.src || !cur || loadedId !== cur.id || mediaBroken) {
    playLog('toggle_reload', snapshotCtx({ mediaBroken }));
    return void loadCurrent(true, undefined, { forceRefresh: mediaBroken });
  }
  if (audio.paused) {
    playLog('toggle_play', snapshotCtx());
    void audio.play().catch((e) => {
      if (isAbortError(e)) return;
      playLog('toggle_play_fail', snapshotCtx({ err: String(e ?? '') }));
      // 元素可能已卡死：强制重取源
      void recoverPlayback(true);
    });
  } else {
    playLog('toggle_pause', snapshotCtx());
    audio.pause();
  }
  schedulePersist(300);
}

/** 用户连点切歌：立刻作废在途 load，短暂合并后再取链 */
function scheduleUserSkipLoad() {
  loadToken++;
  loadInFlight = true;
  loadAutoplay = true;
  player.error = '';
  clearStallWatch();
  if (skipLoadTimer != null) window.clearTimeout(skipLoadTimer);
  skipLoadTimer = window.setTimeout(() => {
    skipLoadTimer = undefined;
    void loadCurrent(true);
  }, 140);
}

export function next(auto = false) {
  if (!player.order.length) return;
  if (auto && player.repeat === 'one') {
    if (NATIVE) {
      void nativeCall('seek', { position: 0 }).then(() => nativeCall('play'));
      return;
    }
    audio.currentTime = 0;
    return void audio.play().catch(() => {});
  }
  if (player.pos + 1 < player.order.length) player.pos++;
  else if (player.repeat !== 'off' || !auto) player.pos = 0;
  else {
    player.playing = false;
    syncMediaPlaybackState(false);
    schedulePersist(300);
    return;
  }
  const target = current();
  if (target) stopCurrentBeforeTrackSwitch(target);
  // 曲末自动切歌立即加载；手动连点合并，减少 Invalid parameter
  if (auto) void loadCurrent();
  else scheduleUserSkipLoad();
}

export function prev() {
  if (!player.order.length) return;
  if (curTime() > 3) {
    seek(0);
    schedulePersist(300);
    return;
  }
  player.pos = player.pos > 0 ? player.pos - 1 : player.order.length - 1;
  const target = current();
  if (target) stopCurrentBeforeTrackSwitch(target);
  scheduleUserSkipLoad();
}

function curTime(): number {
  if (loadedId !== current()?.id) return player.currentTime;
  return NATIVE ? nat.time : audio.currentTime;
}

export function seek(sec: number) {
  if (NATIVE) {
    nat.time = sec;
    player.currentTime = sec;
    void nativeCall('seek', { position: sec });
    schedulePersist(400);
    return;
  }
  clearSeekWatch();
  const mySeq = ++seekSeq;
  const myToken = loadToken;
  const wantPlay = player.playing || !audio.paused;
  try {
    audio.currentTime = sec;
    syncMediaPosition(audio.duration || player.duration, sec, audio.playbackRate);
  } catch {
    void recoverPlayback(true, sec);
    schedulePersist(400);
    return;
  }
  player.currentTime = sec;
  noteProgress();
  // 卡死后同曲 seek 常无效果：短暂观察，仍不到位则重挂载（新 seek 或切歌立刻失效）
  seekWatchTimer = window.setTimeout(() => {
    seekWatchTimer = undefined;
    if (mySeq !== seekSeq || myToken !== loadToken || recovering || loadToken === 0) return;
    if (!wantPlay && audio.paused) return;
    const missed = Math.abs(audio.currentTime - sec) > 1.25;
    const stuck = player.playing && (audio.paused || audio.readyState < 2);
    if (missed || stuck) {
      void recoverPlayback(true, sec);
    } else if (wantPlay && audio.paused) {
      void audio.play().catch(() => recoverPlayback(true, sec));
    }
  }, 700);
  schedulePersist(400);
}

export function setVolume(v: number, opts?: { persist?: boolean }) {
  const n = clampVolume(v);
  player.volume = n;
  audio.volume = n;
  if (NATIVE) void nativeCall('setVolume', { volume: n }).catch(() => {});
  if (opts?.persist !== false) persistPref({ volume: n });
}

/** 启动时从 settings 恢复随机/循环（不写回磁盘） */
export function applyPlaybackPrefs(shuffle: boolean, repeat: Repeat) {
  player.shuffle = !!shuffle;
  player.repeat = repeat === 'all' || repeat === 'one' ? repeat : 'off';
}

export function toggleShuffle() {
  const cur = player.order[player.pos] ?? 0;
  player.shuffle = !player.shuffle;
  if (player.queue.length) buildOrder(cur);
  persistPref({ shuffle: player.shuffle });
  schedulePersist(400);
}

export function cycleRepeat() {
  player.repeat = player.repeat === 'off' ? 'all' : player.repeat === 'all' ? 'one' : 'off';
  persistPref({ repeat: player.repeat });
}

function snapshot(): PlaybackSession {
  return buildSessionSnapshot(player, curTime() || player.currentTime || 0);
}

let persistTimer: number | undefined;
let lastTimePersist = 0;

export function schedulePersist(delayMs = 800) {
  if (suppressPersist) return;
  if (persistTimer) window.clearTimeout(persistTimer);
  persistTimer = window.setTimeout(() => {
    void api.savePlaybackSession(snapshot()).catch(() => {});
  }, delayMs);
}

/** 从 playback.json 恢复队列与进度；一律暂停在已存进度，不自动播放 */
export async function restorePlaybackSession() {
  suppressPersist = true;
  try {
    const snap = await api.getPlaybackSession();
    const restored = normalizeRestoredSession(snap, player.shuffle);
    if (!restored) return;
    player.queue = restored.queue;
    player.order = restored.order;
    player.pos = restored.pos;
    await loadCurrent(false, restored.seekTo);
  } catch (e) {
    console.warn('restore playback failed', e);
  } finally {
    suppressPersist = false;
    schedulePersist(1000);
  }
}

audio.addEventListener('play', () => {
  if (audioStale) return;
  player.playing = true;
  player.error = '';
  const cur = current();
  if (cur) syncMediaMetadata(cur);
  syncMediaPlaybackState(true);
  syncMediaPosition(
    audio.duration || player.duration,
    audio.currentTime,
    audio.playbackRate,
  );
  noteProgress();
  schedulePersist(500);
  playLog('playing', snapshotCtx());
});
audio.addEventListener('playing', () => {
  if (audioStale) return;
  player.error = '';
  noteProgress();
  clearStallWatch();
  if (!audio.paused) {
    syncMediaPlaybackState(true);
  }
  syncMediaPosition(
    audio.duration || player.duration,
    audio.currentTime,
    audio.playbackRate,
  );
});
audio.addEventListener('pause', () => {
  player.playing = false;
  clearStallWatch();
  schedulePersist(300);
  syncMediaPlaybackState(false);
  if (swappingCount === 0 && !loadInFlight && loadedId === current()?.id) {
    syncMediaPosition(
      audio.duration || player.duration,
      audio.currentTime,
      audio.playbackRate,
    );
  }
  // 换源 / 加载中 / 恢复中的 pause 不 promote
  if (swappingCount > 0 || recovering || loadInFlight) return;
  playLog('pause', snapshotCtx({ nearEnd: nearEnd() }));
  // 暂停间隙切到本地缓存，恢复播放时不再依赖直链
  void promoteToCacheIfPaused(loadToken);
});
audio.addEventListener('timeupdate', () => {
  if (audioStale) return;
  player.currentTime = audio.currentTime;
  noteProgress();
  if (recoverAttempts > 0) recoverAttempts = 0;
  maybePrefetchNext(false);
  const now = Date.now();
  // 进度约每 2s 落盘一次，避免狂写
  if (now - lastTimePersist > 2000) {
    lastTimePersist = now;
    schedulePersist(1500);
  }
});
audio.addEventListener('durationchange', () => {
  if (audioStale) return;
  if (Number.isFinite(audio.duration) && audio.duration > 0) {
    player.duration = audio.duration;
  }
  if (!loadInFlight && swappingCount === 0 && loadedId === current()?.id) {
    syncMediaPosition(audio.duration, audio.currentTime, audio.playbackRate);
  }
});
audio.addEventListener('seeked', () => {
  if (!loadInFlight && swappingCount === 0 && loadedId === current()?.id) {
    syncMediaPosition(
      audio.duration || player.duration,
      audio.currentTime,
      audio.playbackRate,
    );
  }
});
audio.addEventListener('ended', () => {
  if (audioStale) return;
  advanceFromEnd();
});
audio.addEventListener('waiting', () => {
  if (!player.playing && audio.paused) return;
  armStallWatch(STALL_MS);
});
audio.addEventListener('stalled', () => {
  if (!player.playing && audio.paused) return;
  armStallWatch(2500);
});
audio.addEventListener('emptied', () => {
  // 主动 load()/换源时也会 emptied，交给 loadToken 屏蔽；仅在播放意图下监视
  if (recovering) return;
  if (player.playing) armStallWatch(STALL_MS);
});
audio.addEventListener('error', () => {
  // 1 = MEDIA_ERR_ABORTED（切歌打断），忽略
  const code = audio.error?.code;
  if (code === 1) return;
  if (recovering || swappingCount > 0 || loadInFlight) {
    playLog('media_error_ignored', snapshotCtx({ code }));
    return;
  }
  playLog('media_error', snapshotCtx({ code, wants: wantsPlayback(), nearEnd: nearEnd() }));
  // 流式直链在曲末常抛 error 且不再触发 ended → 以前会静默停住，点播放再红字
  if (nearEnd()) {
    player.error = '';
    advanceFromEnd();
    return;
  }
  // 本就暂停（如后台挂起）：不弹红字、不强制打网易云
  if (!wantsPlayback()) {
    player.playing = false;
    player.error = '';
    return;
  }
  if (recoverAttempts < MAX_RECOVER) {
    recoverAttempts += 1;
    // 先尝试已下完的缓存；再失败才作废重取
    void recoverPlayback(recoverAttempts > 1 || !playingFromUrl);
    return;
  }
  player.playing = false;
  syncMediaPlaybackState(false);
  setVisibleError(friendlyPlayError('playback error', current()?.title), {
    reason: 'media_error_max',
    code,
  });
});
audio.volume = player.volume;

if (NATIVE) {
  let lastPlaying = false;
  void nativeListen((e) => {
    switch (e.type) {
      case 'state':
        if (loadInFlight || !nat.hasSrc || loadedId !== current()?.id) break;
        nat.time = e.position;
        nat.paused = !e.playWhenReady;
        player.currentTime = e.position;
        if (e.duration > 0) player.duration = e.duration;
        // 缓冲中仍视为播放态，避免按钮闪烁
        player.playing = e.playing || (e.playWhenReady && e.buffering);
        if (player.playing !== lastPlaying) {
          lastPlaying = player.playing;
          if (player.playing) player.error = '';
          schedulePersist(400);
        } else {
          const now = Date.now();
          if (now - lastTimePersist > 2000) {
            lastTimePersist = now;
            schedulePersist(1500);
          }
        }
        maybePrefetchNext(false);
        break;
      case 'ended':
        if (loadInFlight || !nat.hasSrc || loadedId !== current()?.id) break;
        advanceFromEnd();
        break;
      case 'error':
        if (!nat.hasSrc || loadedId !== current()?.id) break;
        console.warn(e.message);
        setVisibleError(friendlyPlayError(e.message || 'playback error', current()?.title), {
          reason: 'native_error',
        });
        break;
      case 'remote':
        if (e.action === 'next') next();
        else prev();
        break;
      case 'back':
        // 播放页打开时先关闭，否则退到后台（不销毁，播放继续）
        void import('./session').then(({ session, closeNowPlaying }) => {
          if (session.nowPlaying) closeNowPlaying();
          else void nativeCall('moveToBack');
        });
        break;
    }
  }).catch((e) => console.warn('native player listen failed', e));
} else {
  initMediaSession({
    play: () => {
      if (!player.playing) togglePlay();
    },
    pause: () => {
      if (player.playing) togglePlay();
    },
    nextTrack: () => next(),
    previousTrack: prev,
    seekTo: (sec) => seek(sec),
  });
}

/** 回到前台：清掉过期红字；若仍在播且媒体已坏，静默重挂（不中途换源逻辑：仅 recover）。 */
function onAppForeground() {
  if (typeof document !== 'undefined' && document.visibilityState === 'hidden') return;
  if (!player.error && !(audio.error && wantsPlayback())) return;
  if (!wantsPlayback() || nearEnd()) {
    player.error = '';
    return;
  }
  if (NATIVE) {
    player.error = '';
    return;
  }
  if (audio.error || audio.networkState === HTMLMediaElement.NETWORK_NO_SOURCE || audio.readyState === 0) {
    player.error = '';
    void recoverPlayback(playingFromUrl ? recoverAttempts > 0 : false);
  } else {
    player.error = '';
  }
}
if (typeof window !== 'undefined') {
  window.addEventListener('focus', onAppForeground);
  document.addEventListener('visibilitychange', onAppForeground);
}

