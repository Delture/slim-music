// 纯播放领域逻辑（无 DOM/Audio 依赖）：队列排列、移动、移除、快照截断、错误归类与歌词行定位。
import type { LyricLine, PlaybackSession, Track } from './types';

export type Repeat = 'off' | 'all' | 'one';

export const MAX_SAVED_QUEUE = 500;

export const TRANSIENT_ERROR_RE =
  /invalid parameter|unknown error|failed to fetch|networkerror|timeout|timed out|http request failed|api error|json error|crypto error/;

export function isTransientPlayError(e: unknown): boolean {
  const raw = String(e ?? '');
  return TRANSIENT_ERROR_RE.test(raw.toLowerCase()) || /取直链失败/.test(raw);
}

/** 播放栏可见错误：只给需要用户处理的短中文；技术原文进 console。 */
export function friendlyPlayError(e: unknown, title?: string | null): string {
  const raw = String(e ?? '').trim();
  const lower = raw.toLowerCase();
  const tip = title?.trim() ? `「${title.trim()}」` : '';
  if (
    /authentication required|auth required|请先登录|未登录|301/.test(lower) ||
    (/登录/.test(raw) && /过期|失效|重新/.test(raw))
  ) {
    return '登录已过期，请到「设置」重新扫码登录';
  }
  if (/无版权|需要 vip|需要vip|\bvip\b/.test(lower) || /copyright/i.test(raw)) {
    return tip ? `无法播放${tip}（无版权或需要 VIP）` : '无法播放（无版权或需要 VIP）';
  }
  if (/rate limit|rate limited|风控|限流|503/.test(lower)) {
    return '请求过于频繁，请稍后再试';
  }
  if (isTransientPlayError(raw)) {
    return tip ? `暂时无法播放${tip}，请稍后重试` : '暂时无法播放，请稍后重试';
  }
  // 纯英文 / 技术堆栈 → 泛化
  if (!raw || /^[\x00-\x7F]+$/.test(raw)) {
    return tip ? `播放出错：${title!.trim()}` : '播放出错';
  }
  return raw.length > 60 ? (tip ? `播放出错：${title!.trim()}` : '播放出错') : raw;
}

export function isNearEnd(currentTime: number, duration: number): boolean {
  return duration > 0 && currentTime >= duration - 0.85;
}

export function clampRatio(x: number, left: number, width: number): number {
  if (!(width > 0) || !Number.isFinite(x) || !Number.isFinite(left)) return 0;
  return Math.max(0, Math.min(1, (x - left) / width));
}

export function clampVolume(v: unknown, fallback = 0.8): number {
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() !== '' ? Number(v) : NaN;
  if (!Number.isFinite(n)) return fallback;
  return Math.min(1, Math.max(0, n));
}

export interface QueueState {
  queue: Track[];
  order: number[];
  pos: number;
}

/** 生成 0..len-1 的严格双射排列；空队列恒返回 order=[], pos=-1。 */
export function computeOrder(
  len: number,
  startIndex: number,
  shuffle: boolean,
  rng: () => number = Math.random,
): { order: number[]; pos: number } {
  if (len <= 0) return { order: [], pos: -1 };
  const clampedStart = Math.max(0, Math.min(Math.trunc(startIndex), len - 1));
  const idx = Array.from({ length: len }, (_, i) => i);
  if (!shuffle) {
    return { order: idx, pos: clampedStart };
  }
  const rest = idx.filter((i) => i !== clampedStart);
  for (let i = rest.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1));
    [rest[i], rest[j]] = [rest[j], rest[i]];
  }
  return { order: [clampedStart, ...rest], pos: 0 };
}

/** 按显示顺序移动一首：用槽位下标算术更新 pos，重复曲目下也不会跳到第一个副本。 */
export function computeMoveQueue(
  list: Track[],
  curPos: number,
  from: number,
  to: number,
): { list: Track[]; pos: number } | null {
  const n = list.length;
  if (from === to || from < 0 || to < 0 || from >= n || to >= n) return null;
  const nextList = list.slice();
  const [item] = nextList.splice(from, 1);
  if (!item) return null;
  nextList.splice(to, 0, item);
  let pos = curPos;
  if (curPos >= 0 && curPos < n) {
    if (curPos === from) pos = to;
    else if (from < curPos && curPos <= to) pos = curPos - 1;
    else if (to <= curPos && curPos < from) pos = curPos + 1;
  } else {
    pos = -1;
  }
  return { list: nextList, pos };
}

/** 按显示顺序移除一首，返回更新后的列表、pos 与加载决策。 */
export function computeRemoveQueue(
  list: Track[],
  curPos: number,
  displayIndex: number,
): { list: Track[]; pos: number; removingCurrent: boolean; shouldReload: boolean; autoplayNext: boolean } | null {
  if (displayIndex < 0 || displayIndex >= list.length) return null;
  const nextList = list.slice();
  const removingCurrent = displayIndex === curPos;
  nextList.splice(displayIndex, 1);
  if (!nextList.length) {
    return { list: [], pos: -1, removingCurrent, shouldReload: false, autoplayNext: false };
  }
  if (removingCurrent) {
    if (displayIndex < nextList.length) {
      return { list: nextList, pos: displayIndex, removingCurrent: true, shouldReload: true, autoplayNext: true };
    }
    return { list: nextList, pos: nextList.length - 1, removingCurrent: true, shouldReload: true, autoplayNext: false };
  }
  const pos = displayIndex < curPos ? curPos - 1 : curPos;
  return { list: nextList, pos, removingCurrent: false, shouldReload: false, autoplayNext: false };
}

/** 构造持久化快照：超出上限时以当前曲目为锚点截取窗口并重映射 order/pos，恒保证当前曲不丢失。 */
export function buildSessionSnapshot(
  state: QueueState,
  currentTime: number,
  maxQueue = MAX_SAVED_QUEUE,
): PlaybackSession {
  const safeTime = Number.isFinite(currentTime) && currentTime > 0 ? currentTime : 0;
  const n = state.queue.length;
  if (n === 0 || maxQueue <= 0) {
    return { queue: [], order: [], pos: -1, currentTime: 0, wasPlaying: false };
  }
  // 规范化播放序（若 order 缺失则按自然顺序）
  const fullOrder =
    state.order.length === n ? state.order : Array.from({ length: n }, (_, i) => i);
  const safePos = state.pos >= 0 && state.pos < fullOrder.length ? state.pos : 0;

  if (n <= maxQueue) {
    return {
      queue: state.queue.slice(),
      order: fullOrder.slice(),
      pos: safePos,
      currentTime: safeTime,
      wasPlaying: false,
    };
  }
  // 在播放序中取包含 safePos 的连续窗口（尽量把当前曲放在靠前位置以便继续往后播）
  const winStart = Math.max(0, Math.min(safePos, fullOrder.length - maxQueue));
  const winOrder = fullOrder.slice(winStart, winStart + maxQueue);
  const compacted = winOrder.map((qi) => state.queue[qi]).filter(Boolean) as Track[];
  const newOrder = compacted.map((_, i) => i);
  const newPos = Math.max(0, Math.min(safePos - winStart, compacted.length - 1));
  return {
    queue: compacted,
    order: newOrder,
    pos: newPos,
    currentTime: safeTime,
    wasPlaying: false,
  };
}

/** 净化从磁盘恢复的会话：去重并补全 order 为严格双射，校正 pos，且一律暂停不自动播放。 */
export function normalizeRestoredSession(
  snap: PlaybackSession | null | undefined,
  shuffle: boolean,
  rng: () => number = Math.random,
): { queue: Track[]; order: number[]; pos: number; seekTo: number; wasPlaying: false } | null {
  if (!snap?.queue?.length) return null;
  const queue = snap.queue;
  const n = queue.length;
  const rawOrder = Array.isArray(snap.order) ? snap.order : [];
  const origCurQi =
    snap.pos >= 0 && snap.pos < rawOrder.length && rawOrder[snap.pos] >= 0 && rawOrder[snap.pos] < n
      ? rawOrder[snap.pos]
      : null;

  const seen = new Uint8Array(n);
  const deduped: number[] = [];
  for (const idx of rawOrder) {
    if (Number.isInteger(idx) && idx >= 0 && idx < n && !seen[idx]) {
      seen[idx] = 1;
      deduped.push(idx);
    }
  }
  let finalOrder: number[];
  let pos: number;
  if (deduped.length > 0) {
    for (let i = 0; i < n; i++) {
      if (!seen[i]) deduped.push(i);
    }
    finalOrder = deduped;
    if (origCurQi != null) {
      const found = finalOrder.indexOf(origCurQi);
      pos = found >= 0 ? found : 0;
    } else {
      pos = snap.pos >= 0 && snap.pos < finalOrder.length ? snap.pos : 0;
    }
  } else {
    const built = computeOrder(n, Math.max(0, Math.min(snap.pos ?? 0, n - 1)), shuffle, rng);
    finalOrder = built.order;
    pos = built.pos;
  }
  const rawTime = Number(snap.currentTime);
  const seekTo = Number.isFinite(rawTime) && rawTime > 0 ? rawTime : 0;
  return { queue, order: finalOrder, pos, seekTo, wasPlaying: false };
}

/** 相同曲目序列判断 */
export function sameTrackIds(a: Pick<Track, 'id'>[], b: Pick<Track, 'id'>[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i].id !== b[i].id) return false;
  return true;
}

/** O(log N) 二分查找当前时间戳对应的最新歌词行下标（与线性扫描等价） */
export function findActiveLyricIndex(lines: Pick<LyricLine, 'timeMs'>[], curMs: number): number {
  let lo = 0;
  let hi = lines.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (lines[mid].timeMs <= curMs) lo = mid + 1;
    else hi = mid;
  }
  return lo - 1;
}
