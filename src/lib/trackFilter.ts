import type { LocalTrack, Track } from './types';

/** 小写 + 全角转半角，与后端 normalize 对齐 */
export function normalizeSearch(s: string): string {
  return s
    .replace(/[\uFF01-\uFF5E]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0))
    .replace(/\u3000/g, ' ')
    .toLowerCase();
}

const haystackCache = new WeakMap<
  Track,
  { title: string; artists: string[]; artistCount: number; album: string; norm: string }
>();

function haystack(t: Track): string {
  const key = (t as LocalTrack).searchKey;
  if (key) return key;
  const hit = haystackCache.get(t);
  if (
    hit &&
    hit.title === t.title &&
    hit.album === t.album &&
    hit.artists === t.artists &&
    hit.artistCount === t.artists.length
  ) {
    return hit.norm;
  }
  const norm = normalizeSearch(`${t.title} ${t.artists.join(' ')} ${t.album}`);
  haystackCache.set(t, {
    title: t.title,
    artists: t.artists,
    artistCount: t.artists.length,
    album: t.album,
    norm,
  });
  return norm;
}

/** 歌单内筛选：多关键词 AND；有 searchKey（拼音）时用，否则用 WeakMap 缓存的标题/艺人/专辑。 */
export function filterTracks<T extends Track>(tracks: T[], query: string): T[] {
  const terms = normalizeSearch(query).split(/\s+/).filter(Boolean);
  if (!terms.length) return tracks;
  const n = terms.length;
  if (n === 1) {
    const q0 = terms[0];
    return tracks.filter((t) => haystack(t).includes(q0));
  }
  return tracks.filter((t) => {
    const h = haystack(t);
    for (let i = 0; i < n; i++) {
      if (!h.includes(terms[i])) return false;
    }
    return true;
  });
}
