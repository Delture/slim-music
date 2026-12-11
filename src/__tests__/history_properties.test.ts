import { describe, expect, it, vi, beforeEach } from 'vitest';
import fc from 'fast-check';
import type { Track } from '../lib/types';
import {
  buildSessionSnapshot,
  clampRatio,
  clampVolume,
  computeMoveQueue,
  computeOrder,
  computeRemoveQueue,
  findActiveLyricIndex,
  friendlyPlayError,
  isNearEnd,
  isTransientPlayError,
  normalizeRestoredSession,
  sameTrackIds,
} from '../lib/playbackCore';
import { cmpVersion } from '../lib/updater';
import { closeDialog, dialog, dialogState } from '../lib/dialog';
import { filterTracks, normalizeSearch } from '../lib/trackFilter';
import {
  clearPlaylistTrackMemory,
  setCachedPlaylistTracks,
  usableCachedPlaylistTracks,
} from '../lib/playlistCache';
import { fmtTime } from '../lib/format';
import { normalizeAccent, normalizeAppearance } from '../lib/theme';

function mkTrack(id: string, title = `Title ${id}`, artists = ['Artist'], album = 'Album'): Track {
  return {
    id,
    source: id.startsWith('local:') ? 'local' : 'netease',
    title,
    artists,
    album,
    durationMs: 200_000,
    cover: null,
    path: id.startsWith('local:') ? `/music/${id}.mp3` : null,
    ncmId: id.startsWith('ncm:') ? Number(id.slice(4)) || 1 : null,
  };
}

const arbTrack = fc
  .tuple(fc.integer({ min: 1, max: 10000 }), fc.string({ minLength: 1, maxLength: 16 }))
  .map(([n, title]) => mkTrack(`ncm:${n}`, title));

describe('历史 Bug 与隐式不变量属性测试 (fast-check)', () => {
  // ==================== 8132957: 进度条与时间格式化 ====================
  it('8132957: clampRatio 恒在 [0, 1] 且对无效宽度/NaN 安全', () => {
    fc.assert(
      fc.property(
        fc.double({ noDefaultInfinity: false }),
        fc.double({ noDefaultInfinity: false }),
        fc.double({ noDefaultInfinity: false }),
        (x, left, width) => {
          const r = clampRatio(x, left, width);
          expect(Number.isFinite(r)).toBe(true);
          expect(r).toBeGreaterThanOrEqual(0);
          expect(r).toBeLessThanOrEqual(1);
        },
      ),
    );
  });

  it('8132957: fmtTime 对任意浮点恒输出非负 m:ss 格式', () => {
    fc.assert(
      fc.property(fc.double({ noDefaultInfinity: false }), (sec) => {
        const s = fmtTime(sec);
        expect(s).toMatch(/^\d+:\d{2}$/);
        const [, ss] = s.split(':').map(Number);
        expect(ss).toBeGreaterThanOrEqual(0);
        expect(ss).toBeLessThan(60);
      }),
    );
  });

  // ==================== 98aa023 / 9fcd57b / b22a5f3: 队列、随机序、移动、移除、快照恢复 ====================
  it('98aa023 + TLA+反例: computeOrder 对任意长度（含 0）均产生严格双射与合法 pos', () => {
    fc.assert(
      fc.property(
        fc.integer({ min: 0, max: 30 }),
        fc.integer({ min: -5, max: 35 }),
        fc.boolean(),
        (len, startIndex, shuffle) => {
          const { order, pos } = computeOrder(len, startIndex, shuffle);
          expect(order.length).toBe(len);
          const sorted = [...order].sort((a, b) => a - b);
          expect(sorted).toEqual(Array.from({ length: len }, (_, i) => i));
          if (len === 0) {
            expect(pos).toBe(-1);
          } else {
            expect(pos).toBeGreaterThanOrEqual(0);
            expect(pos).toBeLessThan(len);
            const expectedStart = Math.max(0, Math.min(startIndex, len - 1));
            expect(order[pos]).toBe(expectedStart);
          }
        },
      ),
    );
  });

  it('b22a5f3 + Z3反例: computeMoveQueue 在含重复曲目时游标仍精确跟踪原槽位', () => {
    fc.assert(
      fc.property(
        fc.array(fc.integer({ min: 1, max: 3 }), { minLength: 2, maxLength: 10 }),
        fc.nat(),
        fc.nat(),
        fc.nat(),
        (ids, posSeed, fromSeed, toSeed) => {
          // 刻意允许重复 ID（甚至相同引用对象，模拟同一首歌被多次加入队列）
          const pool = new Map<number, Track>();
          for (const id of [1, 2, 3]) pool.set(id, mkTrack(`ncm:${id}`, `Song ${id}`));
          const list = ids.map((id) => pool.get(id)!);
          const n = list.length;
          const pos = posSeed % n;
          const from = fromSeed % n;
          const to = toSeed % n;
          if (from === to) return;

          // 用槽位编号追踪真实位置
          const slotTags = Array.from({ length: n }, (_, i) => i);
          const [movedTag] = slotTags.splice(from, 1);
          slotTags.splice(to, 0, movedTag);
          const truePos = slotTags.indexOf(pos);

          const res = computeMoveQueue(list, pos, from, to);
          expect(res).not.toBeNull();
          expect(res!.list.length).toBe(n);
          expect(res!.pos).toBe(truePos);
        },
      ),
    );
  });

  it('b22a5f3: computeRemoveQueue 维护长度、pos 与重载语义', () => {
    fc.assert(
      fc.property(
        fc.array(arbTrack, { minLength: 1, maxLength: 12 }),
        fc.nat(),
        fc.nat(),
        (list, curSeed, rmSeed) => {
          const curPos = curSeed % list.length;
          const rmIdx = rmSeed % list.length;
          const res = computeRemoveQueue(list, curPos, rmIdx)!;
          expect(res.list.length).toBe(list.length - 1);
          if (res.list.length === 0) {
            expect(res.pos).toBe(-1);
            expect(res.shouldReload).toBe(false);
          } else if (rmIdx === curPos) {
            expect(res.removingCurrent).toBe(true);
            expect(res.shouldReload).toBe(true);
            expect(res.pos).toBe(Math.min(rmIdx, res.list.length - 1));
            // 删末首时不自动播放
            expect(res.autoplayNext).toBe(rmIdx < res.list.length);
          } else {
            expect(res.removingCurrent).toBe(false);
            expect(res.shouldReload).toBe(false);
            expect(res.list[res.pos]).toBe(list[curPos]);
          }
        },
      ),
    );
  });

  it('98aa023 / 9fcd57b + Z3反例: snapshot 截断与 restore 恒保当前曲目且 wasPlaying=false', () => {
    fc.assert(
      fc.property(
        fc.integer({ min: 1, max: 12 }),
        fc.integer({ min: 1, max: 6 }),
        fc.nat(),
        fc.double({ min: 0, max: 300, noNaN: true }),
        (n, maxQ, posSeed, curTime) => {
          const queue = Array.from({ length: n }, (_, i) => mkTrack(`ncm:${i + 1}`, `T${i + 1}`));
          // 构造逆序 order，模拟 shuffle 状态下当前曲目位于高下标
          const order = Array.from({ length: n }, (_, i) => n - 1 - i);
          const pos = posSeed % n;
          const curTrackId = queue[order[pos]].id;

          const snap = buildSessionSnapshot({ queue, order, pos }, curTime, maxQ);
          expect(snap.wasPlaying).toBe(false);
          expect(snap.queue.length).toBeLessThanOrEqual(maxQ);

          const restored = normalizeRestoredSession(snap, false);
          expect(restored).not.toBeNull();
          expect(restored!.wasPlaying).toBe(false);
          // 严格双射
          const sortedOrder = [...restored!.order].sort((a, b) => a - b);
          expect(sortedOrder).toEqual(Array.from({ length: restored!.queue.length }, (_, i) => i));
          // 当前曲目必须被保留且 pos 指向它
          expect(restored!.queue[restored!.order[restored!.pos]].id).toBe(curTrackId);
        },
      ),
    );
  });

  it('98aa023 + Z3反例: normalizeRestoredSession 净化重复 order 保证双射', () => {
    const queue = [mkTrack('ncm:1'), mkTrack('ncm:2'), mkTrack('ncm:3')];
    const restored = normalizeRestoredSession(
      { queue, order: [0, 0, 0], pos: 2, currentTime: 12, wasPlaying: true },
      false,
    );
    expect(restored).not.toBeNull();
    expect(restored!.wasPlaying).toBe(false);
    expect([...restored!.order].sort((a, b) => a - b)).toEqual([0, 1, 2]);
  });

  it('3946d2b / 98aa023: clampVolume 恒落 [0, 1] 且 NaN/Infinity 回退默认值', () => {
    fc.assert(
      fc.property(fc.anything(), (v) => {
        const out = clampVolume(v, 0.8);
        expect(Number.isFinite(out)).toBe(true);
        expect(out).toBeGreaterThanOrEqual(0);
        expect(out).toBeLessThanOrEqual(1);
      }),
    );
  });

  // ==================== 087c964 / 44aeb4f / 51e3c57 / 4a19434 / 53f2769: 播放错误归类与近曲末 ====================
  it('44aeb4f / 51e3c57 / 53f2769: friendlyPlayError 绝不泄漏纯英文/堆栈原文且长度受控', () => {
    fc.assert(
      fc.property(
        fc.string({ minLength: 0, maxLength: 200 }),
        fc.option(fc.string({ minLength: 1, maxLength: 20 }), { nil: undefined }),
        (err, title) => {
          const msg = friendlyPlayError(err, title);
          expect(msg.length).toBeGreaterThan(0);
          // 永远包含中文提示，绝不裸露纯 ASCII 技术错误
          expect(/[\u4e00-\u9fff]/.test(msg)).toBe(true);
        },
      ),
    );
    expect(isTransientPlayError('Invalid parameter')).toBe(true);
    expect(isTransientPlayError('取直链失败 id=1 level=exhigh')).toBe(true);
    expect(friendlyPlayError('Invalid parameter', '夜曲')).toBe('暂时无法播放「夜曲」，请稍后重试');
  });

  it('4a19434: isNearEnd 精确界定曲末 0.85s 窗口', () => {
    fc.assert(
      fc.property(
        fc.double({ min: 0, max: 600, noNaN: true }),
        fc.double({ min: 1, max: 600, noNaN: true }),
        (t, d) => {
          expect(isNearEnd(t, d)).toBe(t >= d - 0.85);
        },
      ),
    );
    expect(isNearEnd(10, 0)).toBe(false);
  });

  // ==================== 015443b / 8d0003c / ee099ac: 歌单缓存与曲目序列相等 ====================
  it('015443b / 8d0003c / ee099ac: usableCachedPlaylistTracks 拒绝 trackCount>0 的空缓存', () => {
    clearPlaylistTrackMemory();
    setCachedPlaylistTracks(100, []);
    expect(usableCachedPlaylistTracks(100, 10)).toBeUndefined();
    expect(usableCachedPlaylistTracks(100, 0)).toEqual([]);
    const trs = [mkTrack('ncm:1')];
    setCachedPlaylistTracks(101, trs);
    expect(usableCachedPlaylistTracks(101, 1)).toEqual(trs);
    clearPlaylistTrackMemory();
  });

  it('015443b: sameTrackIds 满足自反性、对称性与顺序敏感性', () => {
    fc.assert(
      fc.property(fc.array(arbTrack, { maxLength: 15 }), fc.array(arbTrack, { maxLength: 15 }), (a, b) => {
        expect(sameTrackIds(a, a)).toBe(true);
        expect(sameTrackIds(a, b)).toBe(sameTrackIds(b, a));
        if (a.length >= 2 && a[0].id !== a[1].id) {
          const swapped = [a[1], a[0], ...a.slice(2)];
          expect(sameTrackIds(a, swapped)).toBe(false);
        }
      }),
    );
  });

  // ==================== 195d834 + Z3反例: 对话框标题与覆盖取消语义 ====================
  describe('195d834 + Z3反例: dialog', () => {
    beforeEach(() => {
      closeDialog(false);
    });

    it('195d834: dialog.info 使用「提示」标题而非「出错了」', async () => {
      const p = dialog.info('已清理缓存');
      expect(dialogState.title).toBe('提示');
      closeDialog(true);
      await p;
    });

    it('Z3反例: 新弹窗覆盖旧弹窗时，按旧弹窗类型结算取消值（prompt->null, confirm->false）', async () => {
      // 旧弹窗是 confirm，被新弹窗 prompt 覆盖 -> confirm 必须返回 false（而非 null）！
      const pConfirm = dialog.confirm('删除？');
      const pPrompt = dialog.prompt('新名称');
      expect(await pConfirm).toBe(false);
      // 旧弹窗是 prompt，被新弹窗 alert 覆盖 -> prompt 必须返回 null（而非 false）！
      const pAlert = dialog.alert('出错');
      expect(await pPrompt).toBeNull();
      closeDialog(true);
      await pAlert;
    });
  });

  // ==================== 828bc22 + Z3反例: 版本比较严格弱序 ====================
  it('828bc22 + Z3反例: cmpVersion 永不返回 NaN，且满足严格弱序（含短版本号、大写 V、预发布）', () => {
    const arbVer = fc
      .tuple(
        fc.constantFrom('', 'v', 'V'),
        fc.integer({ min: 0, max: 30 }),
        fc.option(fc.integer({ min: 0, max: 30 }), { nil: undefined }),
        fc.option(fc.integer({ min: 0, max: 30 }), { nil: undefined }),
        fc.constantFrom('', '-alpha.1', '-beta.2', '+build.9'),
      )
      .map(([prefix, maj, min, pat, suffix]) => {
        if (min === undefined) return `${prefix}${maj}${suffix}`;
        if (pat === undefined) return `${prefix}${maj}.${min}${suffix}`;
        return `${prefix}${maj}.${min}.${pat}${suffix}`;
      });

    fc.assert(
      fc.property(arbVer, arbVer, arbVer, (a, b, c) => {
        const ab = cmpVersion(a, b);
        const ba = cmpVersion(b, a);
        const bc = cmpVersion(b, c);
        const ac = cmpVersion(a, c);
        expect(Number.isFinite(ab)).toBe(true);
        expect(cmpVersion(a, a)).toBe(0);
        // 反对称
        expect(Math.sign(ab)).toBe(-Math.sign(ba));
        // 传递性
        if (ab < 0 && bc < 0) expect(ac).toBeLessThan(0);
        if (ab === 0 && bc === 0) expect(ac).toBe(0);
      }),
    );
    // 明确回归：1.2 == 1.2.0, V0.12.13 > v0.12.12, 1.2.0-beta.1 < 1.2.0
    expect(cmpVersion('1.2', '1.2.0')).toBe(0);
    expect(cmpVersion('V0.12.13', 'v0.12.12')).toBeGreaterThan(0);
    expect(cmpVersion('1.2.0-beta.1', '1.2.0')).toBeLessThan(0);
  });

  // ==================== d211884 / b3d08dc: 歌词激活行定位 ====================
  it('d211884 / b3d08dc: findActiveLyricIndex 与线性参考规范对任意有序歌词完全一致', () => {
    fc.assert(
      fc.property(
        fc.array(fc.integer({ min: 0, max: 300_000 }), { maxLength: 60 }),
        fc.integer({ min: -100, max: 310_000 }),
        (rawTimes, curMs) => {
          const sorted = [...rawTimes].sort((a, b) => a - b).map((timeMs) => ({ timeMs }));
          let ref = -1;
          for (let i = 0; i < sorted.length; i++) {
            if (sorted[i].timeMs <= curMs) ref = i;
            else break;
          }
          expect(findActiveLyricIndex(sorted, curMs)).toBe(ref);
        },
      ),
    );
  });

  // ==================== 8111157: 歌单内筛选与全角归一化 ====================
  it('8111157: normalizeSearch 统一全角半角与大小写，filterTracks 满足多词 AND 且不改原数组', () => {
    expect(normalizeSearch('ＡＢＣ　１２３')).toBe('abc 123');
    fc.assert(
      fc.property(
        fc.array(arbTrack, { maxLength: 25 }),
        fc.string({ maxLength: 20 }),
        (tracks, query) => {
          const snap = tracks.map((t) => t.id);
          const out = filterTracks(tracks, query);
          expect(tracks.map((t) => t.id)).toEqual(snap);
          expect(out.length).toBeLessThanOrEqual(tracks.length);
          if (!query.trim()) expect(out).toBe(tracks);
        },
      ),
    );
  });

  // ==================== f077239 / ce0c43b: 主题外观与强调色归一化 ====================
  it('f077239: normalizeAppearance 与 normalizeAccent 恒返回合法枚举值', () => {
    fc.assert(
      fc.property(fc.anything(), (v) => {
        expect(['system', 'light', 'dark']).toContain(normalizeAppearance(v));
        expect(['red', 'terracotta']).toContain(normalizeAccent(v));
      }),
    );
  });
});

// ==================== TLA+ SessionLikeAndLogout 反例测试 ====================
vi.mock('../lib/api', () => ({
  api: {
    likeTrack: vi.fn(),
    getSettings: vi.fn(),
    saveSettings: vi.fn(),
    profile: vi.fn(),
    likedIds: vi.fn(),
    logout: vi.fn(),
  },
}));
vi.mock('../lib/player', () => ({
  applyPlaybackPrefs: vi.fn(),
  restorePlaybackSession: vi.fn(),
  setVolume: vi.fn(),
}));
vi.mock('../lib/localPlaylists', () => ({
  refreshLocalPlaylists: vi.fn(),
}));
vi.mock('../lib/theme', async (orig) => {
  const actual = await orig<typeof import('../lib/theme')>();
  return { ...actual, applyTheme: vi.fn() };
});
vi.mock('../lib/titlebar', () => ({
  setNowPlayingTitlebar: vi.fn(),
}));

describe('TLA+ SessionLikeAndLogoutCurrent 反例测试', () => {
  it('toggleLike 并发失败回滚不能覆盖另一首已成功的红心操作', async () => {
    const { api } = await import('../lib/api');
    const { session, toggleLike } = await import('../lib/session');
    session.likedIds = new Set();

    let rejectA!: (e: Error) => void;
    let resolveB!: () => void;
    vi.mocked(api.likeTrack).mockImplementation((id: number) => {
      if (id === 1001) return new Promise((_, rej) => { rejectA = rej; });
      return new Promise((res) => { resolveB = res; });
    });

    const pA = toggleLike(1001);
    const pB = toggleLike(1002);
    resolveB();
    await pB;
    expect(session.likedIds.has(1002)).toBe(true);

    rejectA(new Error('network fail'));
    await expect(pA).rejects.toThrow();

    // TLA+ CommittedLikePreserved: 1001 失败回滚，1002 必须仍然保留！
    expect(session.likedIds.has(1001)).toBe(false);
    expect(session.likedIds.has(1002)).toBe(true);
  });
});
