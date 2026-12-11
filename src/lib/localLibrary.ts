// 统一本机曲库缓存（供本地音乐页与搜索页共享）：桌面读索引+增量扫描+文件夹监听；Android 走 MediaStore+enrich+后台封面回填。
import { ref, shallowRef } from 'vue';
import { listen } from '@tauri-apps/api/event';
import { api } from './api';
import { invalidateLocalLyric } from './lyrics';
import { generateAlbumCovers, isAndroid, nativeListen, queryLocalAudio } from './native';
import { normalizeSearch } from './trackFilter';
import type { LocalLibraryEvent, LocalTrack, Track } from './types';

const MIME: Record<string, string> = {
  mp3: 'audio/mpeg',
  flac: 'audio/flac',
  m4a: 'audio/mp4',
  aac: 'audio/aac',
  wav: 'audio/wav',
  ogg: 'audio/ogg',
  oga: 'audio/ogg',
  opus: 'audio/ogg; codecs="opus"',
  aiff: 'audio/aiff',
  aif: 'audio/aiff',
  ape: 'audio/ape',
  wma: 'audio/x-ms-wma',
  wv: 'audio/wavpack',
};
const ANDROID_DENY = new Set(['ape', 'wma', 'wv']);
const playCache = new Map<string, boolean>();
let probe: HTMLAudioElement | null = null;

function extOf(p: string) {
  const m = /\.([a-z0-9]+)$/i.exec(p);
  return m ? m[1].toLowerCase() : '';
}

function canPlayExt(ext: string): boolean {
  if (!ext) return true;
  if (isAndroid) return !ANDROID_DENY.has(ext);
  let ok = playCache.get(ext);
  if (ok == null) {
    probe ??= document.createElement('audio');
    ok = !!MIME[ext] && probe.canPlayType(MIME[ext]) !== '';
    playCache.set(ext, ok);
  }
  return ok;
}

export function dirOf(p: string) {
  const i = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
  return i > 0 ? p.slice(0, i) : p;
}

export function baseName(p: string) {
  const i = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
  return i >= 0 ? p.slice(i + 1) : p;
}

export const localLibraryTracks = shallowRef<LocalTrack[]>([]);
/** 曲目 id → 所在文件夹（Android 播放 path 是 content://，文件夹另存） */
export const localLibraryFolders = new Map<string, string>();
export const localLibraryHidden = ref<{ count: number; exts: string[] }>({ count: 0, exts: [] });
export const localLibraryReady = ref(false);
export const localLibraryScanning = ref(false);
export const localLibraryError = ref('');
export const localLibraryAutoNote = ref('');

let autoNoteTimer = 0;
let inflight: Promise<boolean> | null = null;
let listening = false;

function flashNote(msg: string) {
  localLibraryAutoNote.value = msg;
  if (autoNoteTimer) window.clearTimeout(autoNoteTimer);
  autoNoteTimer = window.setTimeout(() => {
    autoNoteTimer = 0;
    localLibraryAutoNote.value = '';
  }, 2500);
}

function fingerprint(list: LocalTrack[]) {
  return list.map((t) => `${t.id}\t${t.title}\t${t.album}\t${t.cover ?? ''}\t${t.durationMs}`).join('\n');
}

function applyList(list: LocalTrack[], filePath: (t: LocalTrack) => string) {
  const out: LocalTrack[] = [];
  const bad = new Set<string>();
  let hiddenCount = 0;
  localLibraryFolders.clear();
  for (const t of list) {
    const fp = filePath(t);
    const ext = extOf(fp);
    if (!canPlayExt(ext)) {
      hiddenCount++;
      bad.add(ext);
      continue;
    }
    localLibraryFolders.set(t.id, dirOf(fp));
    out.push(t);
  }
  localLibraryHidden.value = { count: hiddenCount, exts: [...bad] };
  localLibraryTracks.value = out;
  localLibraryReady.value = true;
}

function applyLyricsChanged(paths: string[]) {
  for (const p of paths) {
    invalidateLocalLyric('local:' + p);
    window.dispatchEvent(new CustomEvent('slim-local-lyrics', { detail: { path: p } }));
  }
}

async function loadAndroid(): Promise<void> {
  const list = await queryLocalAudio();
  const fileOf = new Map<string, string>();
  const albumOf = new Map<string, number>();
  const tracks: Track[] = list.map((a) => {
    const id = 'local:' + a.uri;
    fileOf.set(id, a.path || a.uri);
    if (a.albumId != null) albumOf.set(id, a.albumId);
    const tr = a.track ?? 0;
    return {
      id,
      source: 'local' as const,
      title: a.title,
      artists: a.artist ? [a.artist] : [],
      album: a.album,
      durationMs: a.durationMs,
      cover: a.cover || a.albumArt || null,
      path: a.uri,
      ncmId: null,
      trackNo: tr % 1000 || null,
      discNo: Math.floor(tr / 1000) || null,
      year: a.year || null,
      addedMs: a.addedMs || null,
    };
  });
  let enriched: LocalTrack[];
  try {
    enriched = await api.localEnrich(tracks);
  } catch (e) {
    console.warn('localEnrich failed', e);
    enriched = tracks.map((t) => ({
      ...t,
      searchKey: normalizeSearch([t.title, ...t.artists, t.album].join(' ')),
      sortKey: normalizeSearch(t.title),
    }));
  }
  applyList(enriched, (t) => fileOf.get(t.id) ?? t.path ?? '');
  // 封面在列表显示后再后台生成，完成后一次性回填
  void generateAlbumCovers().then((covers) => {
    if (!Object.keys(covers).length) return;
    localLibraryTracks.value = localLibraryTracks.value.map((t) => {
      const aid = albumOf.get(t.id);
      const c = aid != null ? covers[String(aid)] : undefined;
      return c && c !== t.cover ? { ...t, cover: c } : t;
    });
  });
}

/** 从桌面持久化索引秒开读取（不触发磁盘扫描） */
export async function loadCachedLocalLibrary(): Promise<void> {
  if (isAndroid) return;
  try {
    applyList(await api.localCached(), (t) => t.path ?? '');
  } catch {
    /* 索引尚未写好 */
  }
}

/** 扫描或刷新本机曲库；并发调用复用同一次请求。 */
export function scanLocalLibrary(opts?: { quiet?: boolean; fullScan?: boolean }): Promise<boolean> {
  if (inflight) return inflight;
  const quiet = !!opts?.quiet;
  const fullScan = opts?.fullScan ?? true;
  if (!quiet) {
    localLibraryScanning.value = true;
    localLibraryError.value = '';
  }
  const before = quiet ? fingerprint(localLibraryTracks.value) : '';
  inflight = (async () => {
    try {
      if (isAndroid) {
        await loadAndroid();
      } else {
        const list = fullScan ? await api.scanLocal() : await api.localCached();
        applyList(list, (t) => t.path ?? '');
      }
      return quiet ? fingerprint(localLibraryTracks.value) !== before : true;
    } catch (e) {
      if (!quiet) localLibraryError.value = String(e);
      if (!localLibraryTracks.value.length) localLibraryTracks.value = [];
      return false;
    } finally {
      localLibraryReady.value = true;
      if (!quiet) localLibraryScanning.value = false;
    }
  })().finally(() => {
    inflight = null;
  });
  return inflight;
}

/** 注册全局曲库变更监听（只注册一次），并确保已有数据。 */
export async function ensureLocalLibrary(opts?: { fullScan?: boolean }): Promise<void> {
  if (!listening) {
    listening = true;
    void listen<LocalLibraryEvent>('local-library-updated', (e) => {
      const ev = e.payload;
      if (!ev) return;
      if (ev.libraryChanged && !isAndroid) {
        const before = fingerprint(localLibraryTracks.value);
        void loadCachedLocalLibrary().then(() => {
          if (fingerprint(localLibraryTracks.value) !== before) flashNote('曲库已自动更新');
        });
      }
      if (ev.lyricsChanged?.length) applyLyricsChanged(ev.lyricsChanged);
    }).catch(() => {});
    if (isAndroid) {
      void nativeListen((ne) => {
        if (ne.type !== 'library' || localLibraryScanning.value) return;
        void scanLocalLibrary({ quiet: true }).then((changed) => {
          if (changed) flashNote('曲库已自动更新');
        });
      }).catch(() => {});
    }
  }
  if (opts?.fullScan) {
    if (!isAndroid) await loadCachedLocalLibrary();
    void scanLocalLibrary({ fullScan: true });
    return;
  }
  if (localLibraryReady.value && !inflight) return;
  await scanLocalLibrary({ fullScan: false });
}
