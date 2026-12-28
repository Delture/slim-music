<script setup lang="ts">
import { dialog } from '../lib/dialog';
import { computed, onMounted, reactive, ref, shallowRef, watch } from 'vue';
import { useAppMenuDismiss } from '../lib/appMenu';
import { moveQueueTrack, playList, player, removeQueueTrack } from '../lib/player';
import {
  createLocalPlaylist,
  deleteLocalPlaylist,
  localPl,
  moveLocalTrack,
  refreshLocalPlaylists,
  renameLocalPlaylist,
} from '../lib/localPlaylists';
import type { LocalPlaylist, Track } from '../lib/types';
import { api } from '../lib/api';
import { filterTracks } from '../lib/trackFilter';
import { useNarrow } from '../lib/useNarrow';
import TrackList from '../components/TrackList.vue';
import TrackFilter from '../components/TrackFilter.vue';
import Icon from '../components/Icon.vue';

/** 特殊 id：镜像当前播放队列，不落盘 */
const NOW_PLAYING = '__now_playing__';

const activeId = ref<string>(NOW_PLAYING);
const err = ref('');
/** 窄屏：列表 ↔ 详情 叠层导航 */
const mobileDetail = ref(false);
const narrow = useNarrow(() => {
  mobileDetail.value = false;
});

const menu = reactive({
  show: false,
  x: 0,
  y: 0,
  /** null = 正在播放 row; otherwise a user playlist */
  target: null as LocalPlaylist | null,
  isNow: false,
});
const menuEl = ref<HTMLElement | null>(null);
const { openMenuAt, closeMenu: hideMenu } = useAppMenuDismiss(menu, menuEl);

const nowPlayingTracks = computed<Track[]>(() => {
  if (!player.order.length) return [...player.queue];
  return player.order.map((i) => player.queue[i]).filter(Boolean) as Track[];
});

const isNowPlaying = computed(() => activeId.value === NOW_PLAYING);

const activeUser = computed(
  () => localPl.lists.find((p) => p.id === activeId.value) ?? null,
);

const activeTracks = computed(() =>
  isNowPlaying.value ? nowPlayingTracks.value : activeUser.value?.tracks ?? [],
);

const filter = ref('');
/** 带拼音 searchKey 的副本；失败则用 activeTracks */
const keyedTracks = shallowRef<Track[] | null>(null);
const shown = computed(() => filterTracks(keyedTracks.value ?? activeTracks.value, filter.value));

let enrichSeq = 0;

async function enrichActive() {
  const seq = ++enrichSeq;
  const id = activeId.value;
  const list = activeTracks.value.slice();
  keyedTracks.value = null;
  if (!list.length) return;
  try {
    const enriched = await api.localEnrich(list);
    if (seq === enrichSeq && activeId.value === id) keyedTracks.value = enriched;
  } catch {
    /* ignore */
  }
}

async function ensure() {
  try {
    await refreshLocalPlaylists();
  } catch (e) {
    err.value = String(e);
  }
}

function openNow() {
  activeId.value = NOW_PLAYING;
  filter.value = '';
  if (narrow.value) mobileDetail.value = true;
}
function open(p: LocalPlaylist) {
  activeId.value = p.id;
  filter.value = '';
  if (narrow.value) mobileDetail.value = true;
}
function backToLists() {
  mobileDetail.value = false;
}

function closeMenu() {
  hideMenu();
  menu.target = null;
  menu.isNow = false;
}

function openMenuNow(e: MouseEvent) {
  menu.target = null;
  menu.isNow = true;
  openMenuAt(e);
}

function openMenuPl(e: MouseEvent, p: LocalPlaylist) {
  menu.target = p;
  menu.isNow = false;
  openMenuAt(e);
}

function menuPlayAll() {
  const tracks = menu.isNow
    ? nowPlayingTracks.value
    : menu.target?.tracks ?? [];
  closeMenu();
  if (tracks.length) playList(tracks);
}

async function onCreate() {
  const name = await dialog.prompt('新建列表', '新播放列表');
  if (!name?.trim()) return;
  try {
    const pl = await createLocalPlaylist(name.trim());
    activeId.value = pl.id;
    if (narrow.value) mobileDetail.value = true;
  } catch (e) {
    void dialog.alert(String(e));
  }
}

async function menuRename() {
  const p = menu.target;
  closeMenu();
  if (!p) return;
  const name = await dialog.prompt('重命名', p.name);
  if (!name?.trim() || name.trim() === p.name) return;
  try {
    await renameLocalPlaylist(p.id, name.trim());
  } catch (e) {
    void dialog.alert(String(e));
  }
}

async function menuDelete() {
  const p = menu.target;
  closeMenu();
  if (!p) return;
  if (!(await dialog.confirm('删除播放列表', `「${p.name}」`, { danger: true, confirmText: '删除' }))) return;
  try {
    await deleteLocalPlaylist(p.id);
    if (activeId.value === p.id) {
      activeId.value = NOW_PLAYING;
      if (narrow.value) mobileDetail.value = false;
    }
  } catch (e) {
    void dialog.alert(String(e));
  }
}

async function onReorder(e: { from: number; to: number }) {
  if (isNowPlaying.value) {
    moveQueueTrack(e.from, e.to);
    return;
  }
  if (!activeUser.value) return;
  try {
    await moveLocalTrack(activeUser.value.id, e.from, e.to);
  } catch (err) {
    void dialog.alert(String(err));
  }
}

/** 筛选后的下标映射回完整队列显示下标（同一首歌可能出现多次） */
function queueDisplayIndex(shownIdx: number): number {
  const t = shown.value[shownIdx];
  if (!t) return -1;
  const full = nowPlayingTracks.value;
  if (!filter.value.trim()) {
    return shownIdx >= 0 && shownIdx < full.length ? shownIdx : -1;
  }
  const id = t.id;
  let k = 0;
  for (let i = 0; i < shownIdx; i++) {
    if (shown.value[i].id === id) k++;
  }
  let seen = 0;
  for (let i = 0; i < full.length; i++) {
    if (full[i].id === id) {
      if (seen === k) return i;
      seen++;
    }
  }
  return -1;
}

function onRemoveFromQueue(shownIdx: number) {
  if (!isNowPlaying.value) return;
  const idx = queueDisplayIndex(shownIdx);
  if (idx >= 0) removeQueueTrack(idx);
}

onMounted(() => {
  void ensure();
});
watch(
  () => localPl.lists.map((p) => p.id).join(','),
  () => {
    if (
      activeId.value !== NOW_PLAYING &&
      !localPl.lists.some((p) => p.id === activeId.value)
    ) {
      activeId.value = NOW_PLAYING;
      filter.value = '';
      if (narrow.value) mobileDetail.value = false;
    }
  },
);
watch(
  () => [activeId.value, activeTracks.value.map((t) => t.id).join('\n')] as const,
  () => void enrichActive(),
  { immediate: true },
);
</script>

<template>
  <section class="pl split-view" :class="{ 'mobile-detail': mobileDetail }">
    <aside class="side">
      <div class="side-head">
        <span>播放列表</span>
        <button class="btn-icon link" type="button" title="新建" aria-label="新建播放列表" @click="onCreate">
          <Icon name="plus" :size="16" />
        </button>
      </div>

      <div
        class="list-row item"
        :class="{ on: isNowPlaying }"
        @click="openNow"
        @contextmenu.prevent="openMenuNow($event)"
      >
        <span class="name">正在播放</span>
        <small class="muted count">{{ nowPlayingTracks.length }}</small>
        <button
          type="button"
          class="item-more"
          title="队列操作"
          aria-label="队列操作"
          @click.stop="openMenuNow($event)"
        >
          <Icon name="more" :size="16" />
        </button>
      </div>

      <div class="sep"></div>

      <div
        v-for="p in localPl.lists"
        :key="p.id"
        class="list-row item"
        :class="{ on: activeId === p.id }"
        @click="open(p)"
        @contextmenu.prevent="openMenuPl($event, p)"
      >
        <span class="name" :title="p.name">{{ p.name }}</span>
        <small class="muted count">{{ p.tracks.length }}</small>
        <button
          type="button"
          class="item-more"
          title="歌单操作"
          aria-label="歌单操作"
          @click.stop="openMenuPl($event, p)"
        >
          <Icon name="more" :size="16" />
        </button>
      </div>
    </aside>

    <div class="body">
      <!-- Mobile only: back. No large title / action buttons — middle selection is enough. -->
      <header v-if="narrow" class="mobile-bar">
        <button class="back btn-ghost" type="button" @click="backToLists">
          <Icon name="chevron-left" :size="14" /> 列表
        </button>
      </header>
      <p v-if="err" class="error">{{ err }}</p>
      <TrackFilter v-if="activeTracks.length || filter.trim()" v-model="filter" />
      <!-- Soft fade/slide when switching selected playlist (not only row highlight). -->
      <Transition name="tracks-swap" mode="out-in">
        <p
          v-if="isNowPlaying && !activeTracks.length"
          :key="'empty-' + activeId"
          class="muted empty-hint"
        >队列为空，去别处点一首歌开始听</p>
        <p
          v-else-if="filter.trim() && !shown.length"
          :key="'nofilt-' + activeId"
          class="muted empty-hint"
        >没有匹配「{{ filter.trim() }}」的歌曲</p>
        <div v-else :key="activeId" class="tracks-scroll">
          <TrackList
            :tracks="shown"
            :local-playlist-id="isNowPlaying ? null : activeUser?.id"
            :queue-editable="isNowPlaying"
            :show-reorder="(isNowPlaying || !!activeUser) && !filter.trim()"
            @reorder="onReorder"
            @remove="onRemoveFromQueue"
          />
        </div>
      </Transition>
    </div>

    <Teleport to="body">
    <Transition name="sm-pop">
    <div
      v-if="menu.show"
      ref="menuEl"
      class="sm-ctx"
      :style="{ left: menu.x + 'px', top: menu.y + 'px' }"
      @click.stop
      @pointerdown.stop
    >
      <div @click="menuPlayAll">播放全部</div>
      <template v-if="menu.target">
        <div @click="menuRename">重命名</div>
        <div class="danger" @click="menuDelete">删除歌单</div>
      </template>
    </div>
    </Transition>
    </Teleport>
  </section>
</template>

<style scoped>
.sep {
  height: 0;
  border-top: var(--panel-divider);
  margin: var(--space-2) var(--row-px);
}
</style>
