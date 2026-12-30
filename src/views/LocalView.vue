<script setup lang="ts">
// 本地音乐：左侧分组（专辑 / 艺人 / 文件夹，虚拟列表）+ 右侧歌曲（虚拟列表）。
// 与搜索页共用 localLibrary 唯一状态源。
import { computed, nextTick, onActivated, onDeactivated, onMounted, ref, watch } from 'vue';
import { useVirtualizer } from '@tanstack/vue-virtual';
import { playList } from '../lib/player';
import { session } from '../lib/session';
import type { LocalTrack, Track } from '../lib/types';
import {
  baseName,
  ensureLocalLibrary,
  localLibraryAutoNote,
  localLibraryError,
  localLibraryFolders,
  localLibraryHidden,
  localLibraryScanning,
  localLibraryTracks,
  scanLocalLibrary,
} from '../lib/localLibrary';
import { normalizeSearch } from '../lib/trackFilter';
import { useNarrow } from '../lib/useNarrow';
import TrackList from '../components/TrackList.vue';
import CoverThumb from '../components/CoverThumb.vue';
import Icon from '../components/Icon.vue';
import SmSelect from '../components/SmSelect.vue';
import { isAndroid } from '../lib/native';

type Grouping = 'album' | 'artist' | 'folder';
type SortBy = 'smart' | 'title' | 'artist' | 'album' | 'duration' | 'added';
interface Group {
  key: string;
  name: string;
  sub: string;
  cover: string | null;
  tracks: LocalTrack[];
}

const ALL = '\u0000all';
const SORT_LABELS: Record<SortBy, string> = {
  smart: '默认排序',
  title: '按标题',
  artist: '按歌手',
  album: '按专辑',
  duration: '按时长',
  added: '最近添加',
};
const sorts = Object.keys(SORT_LABELS) as SortBy[];
const GROUP_LABELS: Record<Grouping, string> = { album: '专辑', artist: '艺人', folder: '文件夹' };
const GROUP_ICONS: Record<Grouping, string> = { album: 'album', artist: 'artist', folder: 'folder' };

const filter = ref('');
const grouping = ref<Grouping>('album');
const selected = ref(ALL);
const sortBy = ref<SortBy>('smart');
const mobileDetail = ref(false);
const narrow = useNarrow(() => {
  mobileDetail.value = false;
});

const collator = new Intl.Collator('zh-Hans-CN-u-co-pinyin', { sensitivity: 'base', numeric: true });

// ---------- 分组 ----------
const groups = computed<Group[]>(() => {
  const m = new Map<string, Group>();
  const g = grouping.value;
  const add = (key: string, name: string, sub: string, t: LocalTrack) => {
    let x = m.get(key);
    if (!x) {
      x = { key, name, sub, cover: null, tracks: [] };
      m.set(key, x);
    }
    if (!x.cover && t.cover) x.cover = t.cover;
    x.tracks.push(t);
  };
  for (const t of localLibraryTracks.value) {
    if (g === 'album') {
      const who = t.albumArtist || t.artists[0] || '';
      add(
        `${(t.artistKeys?.[0] ?? who).toLowerCase()}\u0001${t.album.toLowerCase()}`,
        t.album || '未知专辑',
        who || '未知歌手',
        t,
      );
    } else if (g === 'artist') {
      if (!t.artists.length) add('', '未知歌手', '', t);
      t.artists.forEach((a, i) => add(t.artistKeys?.[i] ?? a, a, '', t));
    } else {
      const d = localLibraryFolders.get(t.id) ?? '';
      add(d, baseName(d) || d, d, t);
    }
  }
  return [...m.values()].sort((a, b) => collator.compare(a.name, b.name));
});

const groupMap = computed(() => new Map(groups.value.map((g) => [g.key, g])));
const current = computed(() => (selected.value === ALL ? null : groupMap.value.get(selected.value) ?? null));
const title = computed(() => current.value?.name ?? '全部歌曲');

watch(grouping, () => {
  selected.value = ALL;
  void nextTick(() => sideV.value.scrollToOffset(0));
});
watch(groupMap, (m) => {
  if (selected.value !== ALL && !m.has(selected.value)) selected.value = ALL;
});

// ---------- 筛选 + 排序 ----------
function cmpAlbumOrder(a: Track, b: Track) {
  return (a.discNo ?? 0) - (b.discNo ?? 0) || (a.trackNo ?? 0) - (b.trackNo ?? 0) || 0;
}
const shown = computed<LocalTrack[]>(() => {
  let list = current.value?.tracks ?? localLibraryTracks.value;
  const terms = normalizeSearch(filter.value).split(/\s+/).filter(Boolean);
  if (terms.length) list = list.filter((t) => terms.every((q) => t.searchKey.includes(q)));
  const s = sortBy.value;
  const byTitle = (a: LocalTrack, b: LocalTrack) =>
    a.sortKey < b.sortKey ? -1 : a.sortKey > b.sortKey ? 1 : 0;
  let cmp: (a: LocalTrack, b: LocalTrack) => number;
  if (s === 'smart') {
    cmp =
      grouping.value === 'album' && current.value
        ? (a, b) => cmpAlbumOrder(a, b) || byTitle(a, b)
        : byTitle;
  } else if (s === 'title') cmp = byTitle;
  else if (s === 'artist')
    cmp = (a, b) => collator.compare(a.artists[0] ?? '', b.artists[0] ?? '') || byTitle(a, b);
  else if (s === 'album')
    cmp = (a, b) => collator.compare(a.album, b.album) || cmpAlbumOrder(a, b) || byTitle(a, b);
  else if (s === 'duration') cmp = (a, b) => a.durationMs - b.durationMs;
  else cmp = (a, b) => (b.addedMs ?? 0) - (a.addedMs ?? 0);
  return list.slice().sort(cmp);
});

// ---------- 左侧虚拟列表 ----------
const sideEl = ref<HTMLElement | null>(null);
const sideActive = ref(true);
let sideDeactivated = false;
let sideSavedTop = 0;
const SIDE_ROW = 42;
const sideV = useVirtualizer(
  computed(() => ({
    count: groups.value.length + 1,
    getScrollElement: () => sideEl.value,
    estimateSize: () => SIDE_ROW,
    overscan: 10,
    enabled: sideActive.value,
  })),
);
const sideRows = computed(() => sideV.value.getVirtualItems());

function open(key: string) {
  selected.value = key;
  if (narrow.value) mobileDetail.value = true;
}

onMounted(() => {
  if (isAndroid || session.settings.localFolders.length) {
    void ensureLocalLibrary({ fullScan: true });
  }
});
onDeactivated(() => {
  sideDeactivated = true;
  sideSavedTop = sideEl.value?.scrollTop ?? 0;
  sideActive.value = false;
});
onActivated(() => {
  if (!sideDeactivated) return;
  sideDeactivated = false;
  sideActive.value = true;
  void nextTick(() => {
    const el = sideEl.value;
    if (!el) return;
    if (sideSavedTop > 0) el.scrollTop = sideSavedTop;
    sideV.value._willUpdate();
    const target = el.scrollTop;
    if (target > 0 || (sideV.value.scrollOffset ?? 0) !== 0) {
      sideV.value.scrollToOffset(target);
    }
    sideV.value.measure();
  });
});
watch(
  () => session.settings.localFolders.join('\n'),
  () => {
    if (!isAndroid) void scanLocalLibrary({ fullScan: true });
  },
);
</script>

<template>
  <section class="lv split-view" :class="{ 'mobile-detail': mobileDetail }">
    <aside class="side">
      <div class="side-head">
        <div class="seg lv-seg" role="group" aria-label="分组">
          <button
            v-for="g in (['album', 'artist', 'folder'] as Grouping[])"
            :key="g"
            type="button"
            :class="{ on: grouping === g }"
            @click="grouping = g"
          >
            {{ GROUP_LABELS[g] }}
          </button>
        </div>
      </div>
      <div ref="sideEl" class="side-scroll">
        <Transition name="tracks-swap" mode="out-in">
          <div :key="grouping" class="virt" :style="{ height: sideV.getTotalSize() + 'px' }">
            <div
              v-for="r in sideRows"
              :key="r.index === 0 ? ALL : groups[r.index - 1]?.key"
              class="list-row item"
              :class="{ on: (r.index === 0 ? ALL : groups[r.index - 1]?.key) === selected }"
              :style="{ top: r.start + 'px', height: SIDE_ROW - 4 + 'px' }"
              @click="open(r.index === 0 ? ALL : groups[r.index - 1].key)"
            >
              <template v-if="r.index === 0">
                <span class="gicon"><Icon name="music" :size="16" /></span>
                <span class="name">全部歌曲</span>
                <small class="muted count">{{ localLibraryTracks.length }}</small>
              </template>
              <template v-else-if="groups[r.index - 1]">
                <CoverThumb
                  v-if="grouping === 'album'"
                  class="gcover"
                  :src="groups[r.index - 1].cover"
                  :icon-size="14"
                />
                <span v-else class="gicon"><Icon :name="GROUP_ICONS[grouping]" :size="16" /></span>
                <span class="name">
                  {{ groups[r.index - 1].name }}
                  <small v-if="grouping === 'album'" class="muted gsub">{{ groups[r.index - 1].sub }}</small>
                </span>
                <small class="muted count">{{ groups[r.index - 1].tracks.length }}</small>
              </template>
            </div>
          </div>
        </Transition>
      </div>
    </aside>

    <div class="body">
      <header class="head lv-head">
        <div class="lv-head-top">
          <button v-if="narrow" class="back btn-ghost" type="button" @click="mobileDetail = false">
            <Icon name="chevron-left" :size="14" /> {{ GROUP_LABELS[grouping] }}
          </button>
          <h2 class="head-title">{{ title }}</h2>
        </div>
        <div class="lv-head-bar">
          <input v-model="filter" class="grow" placeholder="筛选（支持拼音 / 首字母）" />
          <div class="head-actions">
            <SmSelect
              class="sort"
              v-model="sortBy"
              :options="sorts"
              :labels="SORT_LABELS"
              icon="sort"
            />
            <button class="btn-primary" :disabled="!shown.length" @click="playList(shown)">播放全部</button>
            <button class="btn-secondary" :disabled="localLibraryScanning" @click="() => scanLocalLibrary()">
              {{ localLibraryScanning ? '扫描中…' : isAndroid ? '刷新' : '重新扫描' }}
            </button>
          </div>
        </div>
      </header>
      <p v-if="!isAndroid && !session.settings.localFolders.length" class="muted note">
        还没有添加文件夹，去「设置」里添加。
      </p>
      <p v-if="localLibraryAutoNote" class="muted note">{{ localLibraryAutoNote }}</p>
      <p v-if="localLibraryHidden.count" class="muted note">
        已隐藏 {{ localLibraryHidden.count }} 首当前平台无法播放的文件（{{ localLibraryHidden.exts.join(' / ') }}）
      </p>
      <p v-if="localLibraryError" class="error">{{ localLibraryError }}</p>
      <Transition name="tracks-swap" mode="out-in">
        <div :key="grouping + selected" class="tracks-scroll">
          <TrackList :tracks="shown" />
        </div>
      </Transition>
    </div>
  </section>
</template>

<style scoped>
.lv > .side {
  display: flex;
  flex-direction: column;
  overflow: hidden;
}
.lv .side-head {
  margin-bottom: var(--space-2);
  padding: 0 2px;
}
.lv-seg {
  width: 100%;
  height: 30px;
  background: var(--hover);
  border: 0;
  border-radius: 9px;
  padding: 2px;
}
.lv-seg button {
  flex: 1;
  padding: 0 4px;
  border-radius: 7px;
  font-size: 12.5px;
}
@media (max-width: 700px) {
  .lv-seg {
    height: 38px;
  }
}
.side-scroll { flex: 1; min-height: 0; overflow-y: auto; overflow-x: hidden; }
.virt { position: relative; width: 100%; }
.item { position: absolute; top: 0; left: 0; width: 100%; box-sizing: border-box; gap: var(--space-2); }
.gcover { width: 28px; height: 28px; }
.gicon {
  width: 28px;
  height: 28px;
  flex-shrink: 0;
  display: grid;
  place-items: center;
  border-radius: var(--radius-sm);
  background: transparent;
  color: var(--muted);
}
.item .name { display: flex; flex-direction: column; line-height: 1.28; gap: 1px; }
.gsub { font-size: 11px; font-weight: 400; overflow: hidden; text-overflow: ellipsis; }
.head .head-title { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.lv-head { flex-direction: column; align-items: stretch; gap: 8px; }
.lv-head-top { display: flex; align-items: center; gap: 6px; min-width: 0; }
.lv-head-bar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
.sort :deep(.sm-select-trigger) { gap: var(--space-1); }
.note { font-size: 13px; margin: 0 0 var(--space-2); }
</style>
