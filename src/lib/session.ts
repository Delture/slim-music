import { reactive } from 'vue';
import { api } from './api';
import type { AccentId, Profile, Settings, ThemeAppearance } from './types';
import { applyPlaybackPrefs, restorePlaybackSession, setVolume } from './player';
import { clampVolume } from './playbackCore';
import { refreshLocalPlaylists } from './localPlaylists';
import { clearLyricMemory } from './lyrics';
import { clearPlaylistTrackMemory } from './playlistCache';
import { applyTheme, normalizeAccent, normalizeAppearance } from './theme';
import { setNowPlayingTitlebar } from './titlebar';

const defaultSettings = (): Settings => ({
  quality: 'exhigh',
  localFolders: [],
  volume: 0.8,
  shuffle: false,
  repeat: 'off',
  cacheEnabled: true,
  audioCacheMaxMb: 2048,
  accent: 'red',
  themeAppearance: 'system',
});

export const session = reactive({
  profile: null as Profile | null,
  settings: defaultSettings(),
  /** 已红心的网易云歌曲 id */
  likedIds: new Set<number>(),
  /** 全屏播放页是否打开 */
  nowPlaying: false,
});

let persistTimer: number | undefined;

export async function initSession() {
  const loaded = await api.getSettings();
  session.settings = {
    ...defaultSettings(),
    ...loaded,
    volume: clampVolume(loaded.volume),
    shuffle: !!loaded.shuffle,
    repeat: normalizeRepeat(loaded.repeat),
    accent: normalizeAccent(loaded.accent) as AccentId,
    themeAppearance: normalizeAppearance(loaded.themeAppearance) as ThemeAppearance,
  };
  applyTheme({
    accent: session.settings.accent,
    themeAppearance: session.settings.themeAppearance,
  });
  setVolume(session.settings.volume, { persist: false });
  applyPlaybackPrefs(session.settings.shuffle, session.settings.repeat);
  // 音频元数据预载异步进行，不阻塞首屏挂载；资料与本地播放列表并行拉取
  void restorePlaybackSession().catch(console.warn);
  await Promise.all([
    refreshProfile(),
    refreshLocalPlaylists().catch(() => {}),
  ]);
}

function normalizeRepeat(r: unknown): Settings['repeat'] {
  return r === 'all' || r === 'one' || r === 'off' ? r : 'off';
}

export async function refreshProfile() {
  try {
    session.profile = await api.profile();
    if (session.profile) await refreshLikedIds();
    else session.likedIds = new Set();
  } catch {
    session.profile = null;
    session.likedIds = new Set();
  }
}

export async function refreshLikedIds() {
  try {
    const ids = await api.likedIds();
    session.likedIds = new Set(ids);
  } catch {
    /* 未登录等 */
  }
}

export function isLiked(ncmId: number | null | undefined): boolean {
  return ncmId != null && session.likedIds.has(ncmId);
}

const likeOpSeq = new Map<number, number>();
let likeSeq = 0;

/** 乐观更新红心；按单曲独立回滚，绝不覆盖并发成功的其他歌曲红心状态 */
export async function toggleLike(ncmId: number): Promise<boolean> {
  const next = !session.likedIds.has(ncmId);
  const seq = ++likeSeq;
  likeOpSeq.set(ncmId, seq);
  const updated = new Set(session.likedIds);
  if (next) updated.add(ncmId);
  else updated.delete(ncmId);
  session.likedIds = updated;
  try {
    await api.likeTrack(ncmId, next);
    return next;
  } catch (e) {
    // 仅当该曲没有更新的并发操作且用户未登出时才回滚该曲
    if (likeOpSeq.get(ncmId) === seq) {
      const rolled = new Set(session.likedIds);
      if (next) rolled.delete(ncmId);
      else rolled.add(ncmId);
      session.likedIds = rolled;
    }
    throw e;
  } finally {
    if (likeOpSeq.get(ncmId) === seq) likeOpSeq.delete(ncmId);
  }
}

/** 退出登录并清空所有用户态内存缓存（红心集合、歌单缓存、歌词内存） */
export async function logoutSession(): Promise<void> {
  likeOpSeq.clear();
  await api.logout();
  session.profile = null;
  session.likedIds = new Set();
  clearPlaylistTrackMemory();
  clearLyricMemory();
}

export async function saveSettings() {
  applyTheme({
    accent: session.settings.accent,
    themeAppearance: session.settings.themeAppearance,
  });
  await api.saveSettings(session.settings);
}

/** 设置外观 / 强调色并立即持久化 */
export async function setAppearance(partial: {
  accent?: AccentId;
  themeAppearance?: ThemeAppearance;
}) {
  if (partial.accent) session.settings.accent = partial.accent;
  if (partial.themeAppearance) session.settings.themeAppearance = partial.themeAppearance;
  await saveSettings();
}

/** 把当前播放器音量/随机/循环写回 settings.json（防抖） */
export function persistPlaybackSettings(delayMs = 250) {
  session.settings.volume = clampVolume(session.settings.volume);
  if (persistTimer) window.clearTimeout(persistTimer);
  persistTimer = window.setTimeout(() => {
    void saveSettings().catch(() => {});
  }, delayMs);
}

export function openNowPlaying() {
  void setNowPlayingTitlebar(true);
  session.nowPlaying = true;
}
export function closeNowPlaying() {
  session.nowPlaying = false;
}

/** 窗口聚焦 / 回到前台时的同步信号（防抖：距上次 >60s 才触发；无轮询） */
export const resumeSync = reactive({ tick: 0 });
let lastResumeSync = Date.now();
function onResume() {
  if (document.visibilityState === 'hidden') return;
  if (Date.now() - lastResumeSync < 60_000) return;
  lastResumeSync = Date.now();
  if (!session.profile) return;
  void refreshLikedIds();
  resumeSync.tick++;
}
if (typeof window !== 'undefined') {
  window.addEventListener('focus', onResume);
  document.addEventListener('visibilitychange', onResume);
}
