<script setup lang="ts">
import { dialog } from '../lib/dialog';
import { isMobile } from '../lib/native';
// 通用歌曲列表（高性能虚拟列表 + 零行级模糊/零逐行 will-change + 触屏底部操作表）
import { computed, nextTick, onActivated, onDeactivated, onMounted, onUnmounted, reactive, ref, watch } from 'vue';
import { useVirtualizer } from '@tanstack/vue-virtual';
import { useAppMenuDismiss } from '../lib/appMenu';
import type { Track } from '../lib/types';
import { current, enqueue, playList } from '../lib/player';
import { isNarrowViewport, useNarrow } from '../lib/useNarrow';
import { fmtTime } from '../lib/format';
import CoverThumb from './CoverThumb.vue';
import { isLiked, session, toggleLike } from '../lib/session';
import {
  addTrackToLocal,
  localPl,
  refreshLocalPlaylists,
  removeTrackFromLocal,
} from '../lib/localPlaylists';
import SourceBadge from './SourceBadge.vue';
import Icon from './Icon.vue';

const PLAY_ON_SINGLE_CLICK = isMobile;

const props = withDefaults(
  defineProps<{
    tracks: Track[];
    /** 当前若在某本机播放列表内，菜单可「从本列表删除」 */
    localPlaylistId?: string | null;
    showReorder?: boolean;
    /** 当前若为正在播放队列，菜单可「从播放队列删除」 */
    queueEditable?: boolean;
  }>(),
  { localPlaylistId: null, showReorder: false, queueEditable: false },
);

const emit = defineEmits<{
  reorder: [{ from: number; to: number }];
  remove: [index: number];
}>();

const menu = reactive({
  show: false,
  x: 0,
  y: 0,
  index: -1,
  sheet: false,
  /** add | remove | null */
  sub: null as null | 'add' | 'remove',
});
const menuEl = ref<HTMLElement | null>(null);
const { openMenuAt, closeMenu: hideMenu } = useAppMenuDismiss(menu, menuEl);
function closeMenu() {
  hideMenu();
  menu.sub = null;
  menu.sheet = false;
}

const busy = ref(false);
const rootEl = ref<HTMLElement | null>(null);
const scrollEl = ref<HTMLElement | null>(null);

const menuTrack = computed(() =>
  menu.index >= 0 ? props.tracks[menu.index] ?? null : null,
);

const playingId = computed(() => current()?.id ?? null);

const playingIndex = computed(() => {
  const id = playingId.value;
  if (id == null) return -1;
  const cur = current();
  if (cur) {
    const exact = props.tracks.indexOf(cur);
    if (exact >= 0) return exact;
  }
  return props.tracks.findIndex((tr) => tr.id === id);
});

const viewH = ref(0);
const scrollMargin = ref(0);
const scrollPaddingBottom = ref(0);
const playingInView = ref(true);

const LOCATE_PAD = 72;

function updatePlayingInView() {
  const idx = playingIndex.value;
  const el = scrollEl.value;
  if (idx < 0 || !el || viewH.value <= 0) {
    playingInView.value = true;
    return;
  }
  const size = estimateRowSize();
  const top = scrollMargin.value + idx * size;
  const viewTop = el.scrollTop;
  const viewBottom = viewTop + viewH.value;
  playingInView.value = top >= viewTop - 1 && top + size <= viewBottom + 1;
}

const showLocate = computed(
  () => playingIndex.value >= 0 && viewH.value > 0 && !playingInView.value,
);

function locatePlaying() {
  const idx = playingIndex.value;
  if (idx < 0) return;
  virtualizer.value.scrollToIndex(idx, { align: 'center', behavior: 'smooth' });
}

function findScrollParent(el: HTMLElement | null): HTMLElement | null {
  let p = el?.parentElement ?? null;
  while (p && p !== document.documentElement) {
    const { overflowY } = getComputedStyle(p);
    if (overflowY === 'auto' || overflowY === 'scroll' || overflowY === 'overlay') return p;
    p = p.parentElement;
  }
  return null;
}

function layoutTop(el: HTMLElement): number {
  let top = el.offsetTop;
  for (let parent = el.offsetParent; parent instanceof HTMLElement; parent = parent.offsetParent) {
    top += parent.offsetTop + parent.clientTop;
  }
  return top;
}

const narrow = useNarrow();
function estimateRowSize() {
  return isNarrowViewport() ? 64 : 58;
}

const active = ref(true);
let deactivated = false;
let savedScrollTop = 0;
let ownsScrollEl = false;
let layoutRaf: number | null = null;
let scrollTickRaf = 0;

const virtualizer = useVirtualizer(
  computed(() => ({
    count: props.tracks.length,
    getScrollElement: () => scrollEl.value,
    initialOffset: () => scrollEl.value?.scrollTop ?? 0,
    estimateSize: estimateRowSize,
    overscan: narrow.value ? 6 : 10,
    paddingEnd: LOCATE_PAD,
    scrollMargin: scrollMargin.value,
    enabled: active.value && scrollEl.value !== null,
    getItemKey: (i: number) => `${props.tracks[i]?.id ?? i}-${i}`,
  })),
);

const virtualRows = computed(() => virtualizer.value.getVirtualItems());
const totalSize = computed<number>((previous) =>
  scrollEl.value ? virtualizer.value.getTotalSize() : previous ?? 0,
);

let boundScroll: HTMLElement | null = null;
let scrollRo: ResizeObserver | null = null;

function cancelLayoutSync() {
  if (layoutRaf != null) {
    window.cancelAnimationFrame(layoutRaf);
    layoutRaf = null;
  }
  if (scrollTickRaf) {
    window.cancelAnimationFrame(scrollTickRaf);
    scrollTickRaf = 0;
  }
}

function onListScroll() {
  if (scrollTickRaf) return;
  scrollTickRaf = window.requestAnimationFrame(() => {
    scrollTickRaf = 0;
    updatePlayingInView();
  });
}

function syncScrollLayout() {
  const el = scrollEl.value;
  const root = rootEl.value;
  if (!el || !root) return;
  viewH.value = el.clientHeight;
  scrollMargin.value = layoutTop(root) - layoutTop(el) - el.clientTop;
  scrollPaddingBottom.value = parseFloat(getComputedStyle(el).paddingBottom) || 0;
  updatePlayingInView();
}

function bindScrollEl(el: HTMLElement | null) {
  if (boundScroll === el) return;
  if (boundScroll) boundScroll.removeEventListener('scroll', onListScroll);
  scrollRo?.disconnect();
  scrollRo = null;
  boundScroll = el;
  if (el) {
    el.addEventListener('scroll', onListScroll, { passive: true });
    if (typeof ResizeObserver !== 'undefined') {
      scrollRo = new ResizeObserver(syncScrollLayout);
      scrollRo.observe(el);
      for (let node = rootEl.value; node && node !== el; node = node.parentElement) {
        scrollRo.observe(node);
      }
    }
  }
}

function refreshScrollParent() {
  if (!active.value) return;
  scrollEl.value = findScrollParent(rootEl.value);
  viewH.value = scrollEl.value?.clientHeight ?? 0;
  bindScrollEl(scrollEl.value);
  virtualizer.value.measure();
  syncScrollLayout();
}

function scheduleLayoutSync() {
  cancelLayoutSync();
  layoutRaf = window.requestAnimationFrame(() => {
    layoutRaf = null;
    if (!active.value) return;
    const el = findScrollParent(rootEl.value);
    const h = el?.clientHeight ?? 0;
    if (el !== scrollEl.value || h !== viewH.value) {
      refreshScrollParent();
    } else {
      syncScrollLayout();
    }
  });
}

onMounted(() => {
  void nextTick(() => {
    refreshScrollParent();
    scheduleLayoutSync();
  });
  window.addEventListener('resize', refreshScrollParent);
});
onDeactivated(() => {
  deactivated = true;
  cancelLayoutSync();
  const el = scrollEl.value;
  savedScrollTop = el?.scrollTop ?? 0;
  ownsScrollEl = !!el && !el.classList.contains('content');
  active.value = false;
  scrollEl.value = null;
  bindScrollEl(null);
});
onActivated(() => {
  if (!deactivated) return;
  deactivated = false;
  active.value = true;
  void nextTick(() => {
    if (!active.value) return;
    refreshScrollParent();
    const el = scrollEl.value;
    if (el && ownsScrollEl && savedScrollTop > 0) {
      el.scrollTop = savedScrollTop;
      updatePlayingInView();
    }
    scheduleLayoutSync();
  });
});
onUnmounted(() => {
  cancelLayoutSync();
  window.removeEventListener('resize', refreshScrollParent);
  bindScrollEl(null);
});

watch(
  () => props.tracks.length,
  () => void nextTick(refreshScrollParent),
);
watch(playingIndex, () => void nextTick(updatePlayingInView));

function playAt(i: number) {
  playList(props.tracks, i);
}

async function openMenu(e: MouseEvent, i: number, forceSheet = false) {
  if (!localPl.loaded) {
    try {
      await refreshLocalPlaylists();
    } catch {
      /* ignore */
    }
  }
  menu.index = i;
  menu.sub = null;
  if (forceSheet || narrow.value) {
    menu.sheet = true;
    menu.show = true;
    return;
  }
  menu.sheet = false;
  openMenuAt(e);
}

function copyName() {
  const t = menuTrack.value;
  if (t) void navigator.clipboard.writeText(`${t.title} - ${t.artists.join('/')}`);
}

async function onLike(t: Track, e: Event) {
  e.stopPropagation();
  if (t.ncmId == null || !session.profile) return;
  try {
    await toggleLike(t.ncmId);
  } catch (err) {
    void dialog.alert(String(err));
  }
}

async function addTo(plId: string) {
  const t = menuTrack.value;
  if (!t || busy.value) return;
  busy.value = true;
  try {
    await addTrackToLocal(plId, t);
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    busy.value = false;
    closeMenu();
  }
}

async function removeFrom(plId: string, useIndex: boolean) {
  const t = menuTrack.value;
  if (!t || busy.value) return;
  busy.value = true;
  try {
    await removeTrackFromLocal(plId, t.id, useIndex ? menu.index : undefined);
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    busy.value = false;
    closeMenu();
  }
}

function move(i: number, dir: -1 | 1) {
  const to = i + dir;
  if (to < 0 || to >= props.tracks.length) return;
  emit('reorder', { from: i, to });
}
</script>

<template>
  <div ref="rootEl" class="list">
    <Teleport v-if="scrollEl" :to="scrollEl">
      <div
        class="locate-slot"
        :style="{ '--locate-scroll-padding': scrollPaddingBottom + 'px' }"
      >
        <Transition name="locate-in">
          <button
            v-if="showLocate"
            key="locate"
            type="button"
            class="locate lg-glass"
            title="定位到当前播放"
            aria-label="定位到当前播放"
            @click="locatePlaying"
          >
            <Icon name="locate" :size="18" />
          </button>
        </Transition>
      </div>
    </Teleport>

    <div v-if="tracks.length" class="virt" :style="{ height: totalSize + 'px' }">
      <div
        v-for="vRow in virtualRows"
        :key="String(vRow.key)"
        class="row"
        :class="{ playing: playingId === tracks[vRow.index]?.id, 'has-ord': showReorder }"
        :data-index="vRow.index"
        :style="{
          position: 'absolute',
          top: 0,
          left: 0,
          width: '100%',
          height: vRow.size + 'px',
          transform: `translateY(${vRow.start - scrollMargin}px)`,
        }"
        @click="PLAY_ON_SINGLE_CLICK && playAt(vRow.index)"
        @dblclick="playAt(vRow.index)"
        @contextmenu.prevent="openMenu($event, vRow.index)"
      >
        <button class="no" type="button" title="从这首开始播放" @click.stop="playAt(vRow.index)">
          <span class="n">{{ vRow.index + 1 }}</span>
          <span class="p"><Icon name="play" :size="12" /></span>
        </button>

        <CoverThumb
          :src="tracks[vRow.index]?.cover"
          size="120y120"
          @click="playAt(vRow.index)"
        />

        <div class="main">
          <div class="title">{{ tracks[vRow.index].title }}</div>
          <div class="sub">
            <span class="artist-text">{{ tracks[vRow.index].artists.join(' / ') || '未知歌手' }}</span>
            <span class="mobile-src">· {{ tracks[vRow.index].source === 'local' ? '本地' : '网易云' }}</span>
          </div>
        </div>

        <div class="album">{{ tracks[vRow.index].album }}</div>

        <div class="src-col">
          <SourceBadge :source="tracks[vRow.index].source" variant="icon" />
        </div>

        <div class="row-right-btns">
          <button
            v-if="tracks[vRow.index].source === 'netease'"
            type="button"
            class="heart"
            :class="{ on: isLiked(tracks[vRow.index].ncmId), hide: !session.profile }"
            :title="isLiked(tracks[vRow.index].ncmId) ? '取消喜欢' : '喜欢'"
            :aria-label="isLiked(tracks[vRow.index].ncmId) ? '取消喜欢' : '喜欢'"
            @click="onLike(tracks[vRow.index], $event)"
          >
            <Icon :name="isLiked(tracks[vRow.index].ncmId) ? 'heart-solid' : 'heart'" :size="15" />
          </button>
          <span v-else class="heart spacer"></span>

          <button
            type="button"
            class="more-btn"
            title="更多操作"
            aria-label="更多操作"
            @click.stop="openMenu($event, vRow.index, narrow)"
          >
            <Icon name="more" :size="16" />
          </button>
        </div>

        <div class="dur">{{ fmtTime(tracks[vRow.index].durationMs / 1000) }}</div>

        <div v-if="showReorder" class="ord">
          <button
            type="button"
            :disabled="vRow.index === 0"
            title="上移"
            aria-label="上移"
            @click.stop="move(vRow.index, -1)"
          >
            <Icon name="chevron-up" :size="12" />
          </button>
          <button
            type="button"
            :disabled="vRow.index === tracks.length - 1"
            title="下移"
            aria-label="下移"
            @click.stop="move(vRow.index, 1)"
          >
            <Icon name="chevron-down" :size="12" />
          </button>
        </div>
      </div>
    </div>
    <div v-else class="empty">暂无歌曲</div>

    <!-- Desktop Context Menu / Mobile Liquid Glass Action Sheet -->
    <Teleport to="body">
      <Transition name="sm-pop">
        <div
          v-if="menu.show && menu.sheet"
          class="sheet-backdrop"
          @click="closeMenu"
          @pointerdown.self="closeMenu"
        >
          <div
            ref="menuEl"
            class="touch-sheet lg-glass lg-glass--strong"
            role="dialog"
            aria-label="歌曲操作"
            @click.stop
            @pointerdown.stop
          >
            <div v-if="menuTrack" class="sheet-head">
              <div class="sheet-title">{{ menuTrack.title }}</div>
              <div class="sheet-sub">
                {{ menuTrack.artists.join(' / ') || '未知歌手' }} · {{ menuTrack.source === 'local' ? '本地音乐' : '网易云音乐' }}
              </div>
            </div>
            <template v-if="!menu.sub">
              <button type="button" class="sheet-item" @click="playAt(menu.index); closeMenu()">从这首开始播放</button>
              <button type="button" class="sheet-item" @click="enqueue(tracks[menu.index]); closeMenu()">添加到播放队列末尾</button>
              <button
                v-if="queueEditable"
                type="button"
                class="sheet-item sheet-danger"
                @click="emit('remove', menu.index); closeMenu()"
              >从播放队列删除</button>
              <button
                v-if="menuTrack?.source === 'netease' && session.profile"
                type="button"
                class="sheet-item"
                @click="onLike(menuTrack!, $event); closeMenu()"
              >
                {{ isLiked(menuTrack?.ncmId) ? '取消喜欢' : '喜欢' }}
              </button>
              <button type="button" class="sheet-item" @click="menu.sub = 'add'">添加到播放列表 ▸</button>
              <button type="button" class="sheet-item" @click="menu.sub = 'remove'">从播放列表删除 ▸</button>
              <button
                v-if="localPlaylistId"
                type="button"
                class="sheet-item sheet-danger"
                @click="removeFrom(localPlaylistId, true)"
              >从当前播放列表删除</button>
              <button type="button" class="sheet-item" @click="copyName(); closeMenu()">复制歌名</button>
            </template>
            <template v-else-if="menu.sub === 'add'">
              <button type="button" class="sheet-item sheet-muted" @click="menu.sub = null">◂ 返回</button>
              <div v-if="!localPl.lists.length" class="sheet-empty">还没有播放列表，请先在「队列」里新建</div>
              <button v-for="p in localPl.lists" :key="p.id" type="button" class="sheet-item" @click="addTo(p.id)">
                {{ p.name }}
              </button>
            </template>
            <template v-else>
              <button type="button" class="sheet-item sheet-muted" @click="menu.sub = null">◂ 返回</button>
              <div v-if="!localPl.lists.length" class="sheet-empty">还没有播放列表</div>
              <button v-for="p in localPl.lists" :key="p.id" type="button" class="sheet-item" @click="removeFrom(p.id, false)">
                {{ p.name }}
              </button>
            </template>
            <button type="button" class="sheet-item sheet-cancel" @click="closeMenu">取消</button>
          </div>
        </div>
      </Transition>

      <Transition name="sm-pop">
        <div
          v-if="menu.show && !menu.sheet"
          ref="menuEl"
          class="sm-ctx menu"
          :style="{ left: menu.x + 'px', top: menu.y + 'px' }"
          @click.stop
          @pointerdown.stop
        >
          <template v-if="!menu.sub">
            <div @click="playAt(menu.index); closeMenu()">从这首开始播放</div>
            <div @click="enqueue(tracks[menu.index]); closeMenu()">添加到播放队列末尾</div>
            <div v-if="queueEditable" @click="emit('remove', menu.index); closeMenu()">从播放队列删除</div>
            <div
              v-if="menuTrack?.source === 'netease' && session.profile"
              @click="onLike(menuTrack!, $event); closeMenu()"
            >
              {{ isLiked(menuTrack?.ncmId) ? '取消喜欢' : '喜欢' }}
            </div>
            <div class="has-sub" @click="menu.sub = 'add'">添加到播放列表 ▸</div>
            <div class="has-sub" @click="menu.sub = 'remove'">从播放列表删除 ▸</div>
            <div v-if="localPlaylistId" @click="removeFrom(localPlaylistId, true)">从当前播放列表删除</div>
            <div @click="copyName(); closeMenu()">复制歌名</div>
          </template>
          <template v-else-if="menu.sub === 'add'">
            <div class="back" @click="menu.sub = null">◂ 返回</div>
            <div v-if="!localPl.lists.length" class="muted-item">还没有播放列表，请先在「播放列表」里新建</div>
            <div v-for="p in localPl.lists" :key="p.id" @click="addTo(p.id)">{{ p.name }}</div>
          </template>
          <template v-else>
            <div class="back" @click="menu.sub = null">◂ 返回</div>
            <div v-if="!localPl.lists.length" class="muted-item">还没有播放列表</div>
            <div v-for="p in localPl.lists" :key="p.id" @click="removeFrom(p.id, false)">
              {{ p.name }}
            </div>
          </template>
        </div>
      </Transition>
    </Teleport>
  </div>
</template>

<style scoped>
.list {
  width: 100%;
  min-width: 0;
  position: relative;
}
.locate-slot {
  --locate-size: 42px;
  --locate-inset: 16px;
  position: sticky;
  bottom: 0;
  height: 0;
  overflow-anchor: none;
  z-index: 6;
  pointer-events: none;
}
.locate {
  pointer-events: auto;
  position: absolute;
  right: var(--locate-inset);
  bottom: calc(var(--locate-inset) + 72px - var(--locate-scroll-padding));
  width: var(--locate-size);
  height: var(--locate-size);
  min-width: var(--locate-size);
  min-height: var(--locate-size);
  padding: 0;
  border-radius: 50%;
  color: var(--text);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  line-height: 0;
}
.locate:active {
  transform: scale(0.94);
}
.locate-in-enter-active,
.locate-in-leave-active {
  transition: opacity var(--dur) var(--ease-swift), transform var(--dur) var(--ease-swift);
}
.locate-in-enter-from,
.locate-in-leave-to {
  opacity: 0;
  transform: scale(0.92);
}

.virt {
  width: 100%;
  position: relative;
  contain: layout style;
}

/* Content Layer Track Row: 0 backdrop-filter, 0 per-row will-change, strict containment */
.row {
  display: grid;
  grid-template-columns: 34px 42px minmax(0, 1fr) minmax(0, 22%) 28px 68px 48px;
  gap: 10px;
  align-items: center;
  padding: 0 10px;
  border-radius: 10px;
  user-select: none;
  min-width: 0;
  box-sizing: border-box;
  contain: layout paint style;
  transition: background-color var(--dur-fast) var(--ease-swift);
}
.row.has-ord {
  grid-template-columns: 34px 42px minmax(0, 1fr) minmax(0, 18%) 28px 68px 48px 24px;
}

@media (hover: hover) and (pointer: fine) {
  .row:hover {
    background: var(--hover);
  }
}
/* 正在播放行：克制中性灰底，不使用强调色铺底 */
.row.playing {
  background: var(--selected);
}
.row.playing::before {
  content: '';
  position: absolute;
  left: 3px;
  top: 14px;
  bottom: 14px;
  width: 3px;
  border-radius: 999px;
  background: var(--accent);
  pointer-events: none;
}
.row.playing .title {
  color: var(--text);
  font-weight: 600;
}

.no {
  background: none;
  border: 0;
  box-shadow: none;
  color: var(--muted);
  cursor: pointer;
  width: 30px;
  min-width: 30px;
  height: 30px;
  min-height: 30px;
  padding: 0;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 8px;
  line-height: 0;
  font-variant-numeric: tabular-nums;
  font-size: 12.5px;
}
.no .p {
  display: none;
  color: var(--accent);
}
@media (hover: hover) and (pointer: fine) {
  .row:hover .no .n { display: none; }
  .row:hover .no .p { display: inline-flex; }
}

.main {
  min-width: 0;
  overflow: hidden;
}
.title {
  font-size: 14.5px;
  font-weight: 500;
  letter-spacing: -0.01em;
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
}
.sub {
  margin-top: 2px;
  font-size: 12px;
  color: var(--text-secondary);
  display: flex;
  align-items: center;
  gap: 5px;
  min-width: 0;
}
.artist-text {
  min-width: 0;
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
}
.mobile-src {
  display: none;
  flex-shrink: 0;
  font-size: 11px;
  color: var(--muted);
}

.album {
  min-width: 0;
  font-size: 13px;
  color: var(--text-secondary);
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
}

.src-col {
  display: grid;
  place-items: center;
}

.row-right-btns {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 2px;
}

.heart,
.more-btn {
  background: none;
  border: 0;
  box-shadow: none;
  color: var(--muted);
  cursor: pointer;
  padding: 0;
  line-height: 0;
  border-radius: 50%;
  width: 32px;
  min-width: 32px;
  height: 32px;
  min-height: 32px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
}
.heart { opacity: 0; }
.more-btn { opacity: 0; }
@media (hover: hover) and (pointer: fine) {
  .row:hover .heart,
  .row:hover .more-btn { opacity: 1; }
  .heart:hover,
  .more-btn:hover { background: var(--hover); color: var(--text); }
}
.heart.on { opacity: 1; color: var(--accent); }
.heart.hide,
.heart.spacer { visibility: hidden; pointer-events: none; }

.dur {
  text-align: right;
  font-variant-numeric: tabular-nums;
  font-size: 12px;
  color: var(--muted);
}

.ord {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 0;
  width: 100%;
  line-height: 0;
}
.ord button {
  background: none;
  border: 0;
  box-shadow: none;
  color: var(--text-secondary);
  cursor: pointer;
  padding: 0;
  margin: 0;
  line-height: 0;
  width: 22px;
  height: 16px;
  min-width: 0;
  min-height: 0;
  max-height: 16px;
  flex: 0 0 16px;
  box-sizing: border-box;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 6px;
  opacity: 0.8;
  transform: none;
}
.ord button:disabled {
  opacity: 0.28;
  cursor: default;
}

.empty {
  color: var(--muted);
  padding: var(--empty-pad);
  text-align: center;
  font-size: 14px;
}

.menu {
  min-width: 200px;
  max-height: 70vh;
  overflow: auto;
}
.menu .back { color: var(--muted); font-size: 13px; }
.menu .muted-item { color: var(--muted); cursor: default; font-size: 13px; }

/* Touch Action Sheet */
.sheet-backdrop {
  position: fixed;
  inset: 0;
  z-index: 9500;
  background: rgba(0, 0, 0, 0.32);
  display: flex;
  align-items: flex-end;
  justify-content: center;
  padding: 12px 12px calc(14px + env(safe-area-inset-bottom, 0px));
}
.touch-sheet {
  width: 100%;
  max-width: 400px;
  max-height: 75dvh;
  overflow-y: auto;
  border-radius: 20px;
  padding: 10px 8px 8px;
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.sheet-head {
  padding: 4px 10px 10px;
  border-bottom: 0.5px solid var(--border-subtle);
  margin-bottom: 4px;
}
.sheet-title {
  font-size: 14.5px;
  font-weight: 600;
  color: var(--text);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.sheet-sub {
  font-size: 12px;
  color: var(--text-secondary);
  margin-top: 2px;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.sheet-item {
  width: 100%;
  min-height: 42px;
  height: 42px;
  padding: 0 10px;
  border-radius: 10px;
  background: transparent;
  box-shadow: none;
  justify-content: flex-start;
  font-size: 14px;
  font-weight: 450;
  color: var(--text);
}
.sheet-item:active { background: var(--lg-lens-fill); }
.sheet-danger { color: var(--btn-danger-fg); }
.sheet-muted { color: var(--muted); }
.sheet-cancel {
  justify-content: center;
  margin-top: 4px;
  border-top: 0.5px solid var(--border);
  border-radius: 12px;
  color: var(--text-secondary);
}
.sheet-empty {
  padding: 14px 12px;
  font-size: 13px;
  color: var(--muted);
}

/* Narrow Desktop (<= 960px): Hide album column so 800px window & split panes NEVER crush titles */
@media (max-width: 960px) and (min-width: 701px) {
  .row {
    grid-template-columns: 30px 42px minmax(0, 1fr) 26px 68px 46px;
  }
  .row.has-ord {
    grid-template-columns: 30px 42px minmax(0, 1fr) 26px 68px 46px 24px;
  }
  .album {
    display: none;
  }
}

/* Mobile (<= 700px): Full-bleed edge-to-edge rows + touch-friendly actions */
@media (max-width: 700px) {
  .locate-slot {
    --locate-size: 44px;
    --locate-inset: 12px;
  }
  .locate {
    bottom: calc(134px + env(safe-area-inset-bottom, 0px) - var(--locate-scroll-padding));
  }
  .row {
    grid-template-columns: 46px minmax(0, 1fr) auto;
    gap: 12px;
    padding: 0 2px 0 4px;
    border-radius: 0;
  }
  .row::after {
    content: '';
    position: absolute;
    left: 62px;
    right: 6px;
    bottom: 0;
    height: 0.5px;
    background: var(--border);
    pointer-events: none;
  }
  .row.playing {
    background: var(--selected);
    border-radius: 10px;
  }
  .row.has-ord {
    grid-template-columns: 46px minmax(0, 1fr) auto 26px;
  }
  .row .no,
  .row .album,
  .row .dur,
  .row .src-col {
    display: none;
  }
  .mobile-src {
    display: inline;
  }
  :deep(.cover-thumb) {
    width: 46px;
    height: 46px;
    border-radius: 9px;
  }
  .title {
    font-size: 15.5px;
  }
  .heart,
  .more-btn {
    width: 40px;
    min-width: 40px;
    height: 44px;
    min-height: 44px;
    opacity: 1;
  }
  .heart.spacer {
    display: none;
  }
}
</style>
