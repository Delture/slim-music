<script setup lang="ts">
import { dialog } from '../lib/dialog';
import { computed, onActivated, onMounted, reactive, ref, watch } from 'vue';
import { useAppMenuDismiss } from '../lib/appMenu';
import { api } from '../lib/api';
import { playList } from '../lib/player';
import { sameTrackIds } from '../lib/playbackCore';
import {
  forgetCachedPlaylistTracks,
  playlistCacheEpoch,
  setCachedPlaylistTracks,
  usableCachedPlaylistTracks,
} from '../lib/playlistCache';
import { resumeSync, session } from '../lib/session';
import type { Playlist, Track } from '../lib/types';
import { filterTracks } from '../lib/trackFilter';
import { useNarrow } from '../lib/useNarrow';
import TrackList from '../components/TrackList.vue';
import TrackSkeleton from '../components/TrackSkeleton.vue';
import TrackFilter from '../components/TrackFilter.vue';
import Icon from '../components/Icon.vue';

const lists = ref<Playlist[]>([]);
const active = ref<Playlist | null>(null);
const tracks = ref<Track[]>([]);
const filter = ref('');
const err = ref('');
const loading = ref(false);
const busy = ref(false);
const fromCache = ref(false);
/** 窄屏：列表 ↔ 详情 叠层导航 */
const mobileDetail = ref(false);
const narrow = useNarrow(() => {
  mobileDetail.value = false;
});

const menu = reactive({
  show: false,
  x: 0,
  y: 0,
  target: null as Playlist | null,
});
const menuEl = ref<HTMLElement | null>(null);
const { openMenuAt, closeMenu: hideMenu } = useAppMenuDismiss(menu, menuEl);

const menuCanUnsubscribe = computed(
  () => !!menu.target && menu.target.subscribed && !menu.target.isLiked,
);
const menuCanDelete = computed(
  () => !!menu.target && menu.target.owned && !menu.target.isLiked,
);

const shown = computed(() => filterTracks(tracks.value, filter.value));

/** 后台补拼音搜索键（保留歌单原有顺序，含「我喜欢的音乐」收藏时间序）；失败不影响列表显示 */
async function enrichInPlace(list: Track[], playlistId: number) {
  if (!list.length) return;
  try {
    const enriched = await api.localEnrich(list);
    if (active.value?.id !== playlistId) return;
    // 后台刷新若已换了更新的曲目，不要用旧列表的拼音结果覆盖
    if (tracks.value !== list && !sameTrackIds(tracks.value, list)) return;
    tracks.value = enriched;
    setCachedPlaylistTracks(playlistId, enriched);
  } catch {
    /* ignore */
  }
}

function tracksUid(p: Playlist): number | undefined {
  return p.creatorId || session.profile?.userId || undefined;
}

function rememberTracks(p: Playlist, list: Track[]) {
  // 预期有曲目却拿到空列表：不要把空结果当成有效缓存
  if (!list.length && p.trackCount > 0) {
    forgetCachedPlaylistTracks(p.id);
    return;
  }
  setCachedPlaylistTracks(p.id, list);
}

function showTracks(p: Playlist, list: Track[], cached: boolean) {
  if (active.value?.id !== p.id) return;
  tracks.value = list;
  fromCache.value = cached;
  loading.value = false;
}

const inflight = new Map<number, Promise<void>>();
const refreshInflight = new Map<number, Promise<void>>();

function loadTracks(p: Playlist, refresh: boolean, backgroundRefresh: boolean) {
  const existing = !refresh ? inflight.get(p.id) : undefined;
  if (existing) return existing;
  let req!: Promise<void>;
  req = (async () => {
    try {
      const hit = await api.playlistTracks(p.id, refresh, p.isLiked, tracksUid(p));
      const unexpectedEmpty = !hit.data.length && p.trackCount > 0;
      if (unexpectedEmpty) {
        forgetCachedPlaylistTracks(p.id);
        if (!refresh && backgroundRefresh) {
          await refreshTracks(p);
          return;
        }
        if (active.value?.id === p.id) {
          err.value = '歌单曲目暂时未加载出来，请重试';
          showTracks(p, [], false);
        }
        return;
      }
      rememberTracks(p, hit.data);
      if (active.value?.id === p.id) {
        err.value = '';
        showTracks(p, hit.data, hit.fromCache);
        void enrichInPlace(hit.data, p.id);
        if (backgroundRefresh && !refresh && (hit.fromCache || hit.ageSecs > 0)) {
          void refreshTracks(p);
        }
      }
    } catch (e) {
      if (active.value?.id === p.id) {
        err.value = String(e);
        loading.value = false;
      }
    } finally {
      if (inflight.get(p.id) === req) inflight.delete(p.id);
    }
  })();
  if (!refresh) inflight.set(p.id, req);
  return req;
}

async function loadLists(refresh = false) {
  err.value = '';
  try {
    const hit = await api.myPlaylists(refresh);
    lists.value = hit.data;
    fromCache.value = hit.fromCache;
    const keep =
      lists.value.find((l) => l.id === active.value?.id) ||
      lists.value.find((l) => l.isLiked) ||
      lists.value[0];
    if (keep) {
      // 窄屏只预选，不自动钻进详情，避免侧栏占满宽度
      await open(keep, true, !narrow.value);
    } else {
      active.value = null;
      tracks.value = [];
      mobileDetail.value = false;
    }
    if (!refresh && hit.fromCache) {
      void api.myPlaylists(true).then((h) => applyFreshLists(h.data)).catch(() => {});
    }
  } catch (e) {
    err.value = String(e);
  }
}

/** 新歌单列表到达：替换列表；若当前歌单 trackCount 变化则重拉曲目 */
function applyFreshLists(fresh: Playlist[]) {
  const cur = active.value;
  lists.value = fresh;
  fromCache.value = false;
  if (!cur) return;
  const next = fresh.find((l) => l.id === cur.id);
  if (!next) return;
  active.value = next;
  if (next.trackCount !== cur.trackCount || next.trackCount !== tracks.value.length) {
    void refreshTracks(next);
  }
}

/** 强制从网络拉取曲目并替换 UI（新数组，保证虚拟列表重渲染） */
function refreshTracks(p: Playlist) {
  const existing = refreshInflight.get(p.id);
  if (existing) return existing;
  let req!: Promise<void>;
  req = (async () => {
    try {
      const h = await api.playlistTracks(p.id, true, p.isLiked, tracksUid(p));
      if (!h.data.length && p.trackCount > 0) {
        forgetCachedPlaylistTracks(p.id);
        if (active.value?.id === p.id && !tracks.value.length) {
          err.value = '歌单曲目暂时未加载出来，请重试';
          showTracks(p, [], false);
        }
        return;
      }
      const list = h.data.slice();
      rememberTracks(p, list);
      if (active.value?.id === p.id) {
        err.value = '';
        showTracks(p, list, false);
        void enrichInPlace(list, p.id);
      }
    } catch (e) {
      // 已有曲目时保留画面；首次仍是空的则露出错误并结束「加载中…」
      if (active.value?.id === p.id && !tracks.value.length) {
        err.value = String(e);
        loading.value = false;
      }
    } finally {
      if (refreshInflight.get(p.id) === req) refreshInflight.delete(p.id);
    }
  })();
  refreshInflight.set(p.id, req);
  return req;
}

/** 静默刷新：歌单列表 + 当前歌单曲目 */
async function syncNow() {
  if (!session.profile) return;
  try {
    applyFreshLists((await api.myPlaylists(true)).data);
  } catch {
    /* ignore */
  }
  if (active.value) await refreshTracks(active.value);
}

async function open(p: Playlist, doBackgroundRefresh = true, enterDetail = true) {
  const switched = active.value?.id !== p.id;
  const needRetryCurrent = !switched && !tracks.value.length && (p.trackCount > 0 || !!err.value);
  active.value = p;
  if (switched) filter.value = '';
  if (enterDetail && narrow.value) mobileDetail.value = true;
  err.value = '';

  // 先换壳并开始过渡，不把动画和点击卡在曲目接口上。
  const cached = needRetryCurrent ? undefined : usableCachedPlaylistTracks(p.id, p.trackCount);
  if (cached) {
    showTracks(p, cached, true);
    void enrichInPlace(cached, p.id);
    if (doBackgroundRefresh) void refreshTracks(p);
    return;
  }

  if (switched) tracks.value = [];
  loading.value = true;
  await loadTracks(p, needRetryCurrent, doBackgroundRefresh);
}

function retryActive() {
  if (!session.profile) return;
  if (!lists.value.length || !active.value) {
    void loadLists(true);
    return;
  }
  err.value = '';
  loading.value = true;
  void refreshTracks(active.value);
}

function backToLists() {
  mobileDetail.value = false;
}

function closeMenu() {
  hideMenu();
  menu.target = null;
}

async function openMenu(e: MouseEvent, p: Playlist) {
  menu.target = p;
  openMenuAt(e);
}

async function onCreate() {
  const name = await dialog.prompt('新建歌单', '新歌单');
  if (!name?.trim() || busy.value) return;
  busy.value = true;
  try {
    const id = await api.playlistCreate(name.trim());
    const hit = await api.myPlaylists(true);
    lists.value = hit.data;
    fromCache.value = false;
    const created = lists.value.find((l) => l.id === id);
    if (created) await open(created, false, true);
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    busy.value = false;
  }
}

async function menuPlayAll() {
  const p = menu.target;
  closeMenu();
  if (!p) return;
  // Ensure tracks for that playlist
  if (active.value?.id !== p.id) await open(p, false, false);
  if (tracks.value.length) playList(tracks.value);
}

async function menuRefresh() {
  const p = menu.target;
  closeMenu();
  if (!p || busy.value) return;
  busy.value = true;
  try {
    if (active.value?.id !== p.id) await open(p, false, false);
    await syncNow();
  } finally {
    busy.value = false;
  }
}

async function menuUnsubscribe() {
  const p = menu.target;
  closeMenu();
  if (!p || !p.subscribed || p.isLiked) return;
  if (!(await dialog.confirm('取消收藏', `「${p.name}」`, { danger: true, confirmText: '取消收藏' }))) return;
  busy.value = true;
  try {
    await api.playlistSubscribe(p.id, false);
    forgetCachedPlaylistTracks(p.id);
    if (active.value?.id === p.id) mobileDetail.value = false;
    await loadLists(true);
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    busy.value = false;
  }
}

async function menuDelete() {
  const p = menu.target;
  closeMenu();
  if (!p || !p.owned || p.isLiked) return;
  if (!(await dialog.confirm('删除歌单', `「${p.name}」
此操作不可恢复`, { danger: true, confirmText: '删除' }))) return;
  busy.value = true;
  try {
    await api.playlistDelete(p.id);
    forgetCachedPlaylistTracks(p.id);
    if (active.value?.id === p.id) {
      active.value = null;
      tracks.value = [];
      mobileDetail.value = false;
    }
    await loadLists(true);
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    busy.value = false;
  }
}

let mountedOnce = false;
onMounted(() => {
  mountedOnce = true;
  if (session.profile) void loadLists(false);
});
onActivated(() => {
  if (mountedOnce) {
    mountedOnce = false;
    return;
  }
  if (!session.profile) return;
  if (!lists.value.length) {
    void loadLists(false);
    return;
  }
  if (active.value && active.value.trackCount > 0 && !tracks.value.length && !loading.value) {
    void open(active.value, true, false);
  }
});
watch(
  () => session.profile?.userId ?? 0,
  (uid, prev) => {
    if (!uid) {
      lists.value = [];
      active.value = null;
      tracks.value = [];
      err.value = '';
      loading.value = false;
      mobileDetail.value = false;
      return;
    }
    if (uid !== prev || !lists.value.length) {
      void loadLists(false);
    }
  },
);
watch(() => resumeSync.tick, () => void syncNow());
watch(playlistCacheEpoch, () => {
  if (!session.profile || !active.value) return;
  tracks.value = [];
  loading.value = true;
  void open(active.value, true, false);
});
</script>

<template>
  <section class="pl split-view" :class="{ 'mobile-detail': mobileDetail }">
    <div v-if="!session.profile" class="login-hint muted">请先点击头像进入「设置」扫码登录网易云。</div>
    <aside v-else class="side">
      <div class="side-head">
        <span>我的歌单</span>
        <button class="btn-icon link" type="button" title="新建歌单" aria-label="新建歌单" @click="onCreate">
          <Icon name="plus" :size="16" />
        </button>
      </div>
      <div
        v-for="p in lists"
        :key="p.id"
        class="list-row item"
        :class="{ on: active?.id === p.id }"
        @click="open(p)"
        @contextmenu.prevent="openMenu($event, p)"
      >
        <span class="name">{{ p.isLiked ? '我喜欢的音乐' : p.name }}</span>
        <small class="muted count">{{ p.trackCount }}</small>
        <button
          type="button"
          class="item-more"
          title="歌单操作"
          aria-label="歌单操作"
          @click.stop="openMenu($event, p)"
        >
          <Icon name="more" :size="16" />
        </button>
      </div>
    </aside>
    <Transition name="panel-reveal">
    <div v-if="active" class="body">
      <!-- Mobile only: back + tiny status. No large title / action buttons — selection in middle panel is enough. -->
      <header v-if="narrow" class="mobile-bar">
        <button class="back btn-ghost" type="button" @click="backToLists">
          <Icon name="chevron-left" :size="14" /> 歌单
        </button>
        <span v-if="fromCache" class="sm-badge muted-chip">缓存</span>
        <span v-if="loading && !tracks.length" class="muted tiny">加载中…</span>
      </header>
      <div v-if="err" class="err-bar">
        <p class="error">{{ err }}</p>
        <button v-if="!tracks.length && !loading" type="button" class="btn-secondary" @click="retryActive">重试</button>
      </div>
      <TrackFilter v-model="filter" />
      <!-- Soft fade/slide when switching selected playlist (not only row highlight). -->
      <Transition name="tracks-swap" mode="out-in">
        <p
          v-if="filter.trim() && !shown.length"
          :key="'empty-' + active.id"
          class="muted empty-hint"
        >没有匹配「{{ filter.trim() }}」的歌曲</p>
        <div v-else :key="active.id" class="tracks-scroll">
          <TrackSkeleton v-if="loading && !tracks.length" />
          <TrackList v-else :tracks="shown" />
        </div>
      </Transition>
    </div>
    </Transition>

    <Teleport to="body">
    <Transition name="sm-pop">
    <div
      v-if="menu.show && menu.target"
      ref="menuEl"
      class="sm-ctx"
      :style="{ left: menu.x + 'px', top: menu.y + 'px' }"
      @click.stop
      @pointerdown.stop
    >
      <div @click="menuPlayAll">播放全部</div>
      <div :class="{ disabled: busy }" @click="menuRefresh">刷新</div>
      <div v-if="menuCanUnsubscribe" :class="{ disabled: busy }" @click="menuUnsubscribe">取消收藏</div>
      <div v-if="menuCanDelete" class="danger" :class="{ disabled: busy }" @click="menuDelete">删除歌单</div>
    </div>
    </Transition>
    </Teleport>
  </section>
</template>

<style scoped>
.panel-reveal-enter-active {
  transition:
    opacity 220ms var(--ease-enter) 55ms,
    transform 220ms var(--ease-enter) 55ms;
}
.panel-reveal-leave-active {
  transition:
    opacity 130ms var(--ease-out),
    transform 130ms var(--ease-out);
}
.panel-reveal-enter-from { opacity: 0; transform: translateX(14px) scale(0.994); }
.panel-reveal-leave-to { opacity: 0; transform: translateX(-6px); }
.err-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: var(--space-3);
  margin-bottom: var(--space-2);
}
.err-bar .error { margin: 0; min-width: 0; }
.login-hint {
  grid-column: 1 / -1;
  padding: var(--space-5);
  display: flex;
  align-items: center;
}
.tiny { font-size: 12px; }
</style>
