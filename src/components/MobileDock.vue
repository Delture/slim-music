<script setup lang="ts">
// 移动端 iOS 26 风格 Liquid Glass 底部悬浮导航坞：
// - 展开态：4 项胶囊 Tab（支持按住 1:1 横向拖动，液态镜片膨胀缩放 + 速度拉伸 + 彩虹色散 + 图标放大）+ 独立圆形搜索钮
// - 下滚折叠态：[当前 Tab 圆钮] + [行内迷你播放胶囊] + [搜索圆钮]，上滚或点左侧圆钮平滑还原
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { current, player, togglePlay } from '../lib/player';
import { coverSrc } from '../lib/format';
import { openNowPlaying } from '../lib/session';
import { dockCollapsed } from '../lib/uiState';
import { bindGlassGlint } from '../lib/glass';
import SourceBadge from './SourceBadge.vue';
import Icon from './Icon.vue';

const props = defineProps<{
  page: string;
}>();

const emit = defineEmits<{
  navigate: [key: string];
}>();

const TABS = [
  { key: 'daily', label: '推荐', icon: 'calendar' },
  { key: 'playlists', label: '歌单', icon: 'list' },
  { key: 'localPlaylists', label: '队列', icon: 'music' },
  { key: 'local', label: '本地', icon: 'folder' },
] as const;

const t = computed(() => current());
const badCover = ref<string | null>(null);
const activeTabIdx = computed(() => TABS.findIndex((item) => item.key === props.page));
const currentIcon = computed(() => {
  const found = TABS.find((item) => item.key === props.page);
  if (found) return found.icon;
  if (props.page === 'search') return 'search';
  if (props.page === 'settings') return 'settings';
  return 'list';
});

const tabPillEl = ref<HTMLElement | null>(null);
const tabLensEl = ref<HTMLElement | null>(null);
const searchBtnEl = ref<HTMLElement | null>(null);
const inlineMiniEl = ref<HTMLElement | null>(null);

const dragging = ref(false);
const tapLifted = ref(false);
const hoverIdx = ref(-1);

let pointerId: number | null = null;
let lastX = 0;
let lastT = 0;
let vx = 0;
let currentDragIdx = 0;
let skipNextClickUntil = 0;
let tapLiftTimer = 0;
let cleanups: (() => void)[] = [];

const isLifted = computed(() => dragging.value || tapLifted.value);

function triggerTapLift(targetIdx: number) {
  const lens = tabLensEl.value;
  if (!lens || targetIdx < 0) return;
  tapLifted.value = true;
  window.clearTimeout(tapLiftTimer);
  // FlClash / iOS 26 style: tap lifts & swells the lens with brief chromatic dispersion while sliding, then settles to pure monochrome
  lens.style.opacity = '1';
  lens.style.setProperty('--lens-angle', `${targetIdx * 60 + 90}deg`);
  lens.style.transform = `translate3d(${targetIdx * 100}%, -2px, 0) scale(1.16, 1.2)`;
  tapLiftTimer = window.setTimeout(() => {
    tapLifted.value = false;
    if (!dragging.value) applyRestingLens();
  }, 260);
}

function applyRestingLens() {
  const lens = tabLensEl.value;
  if (!lens) return;
  const idx = activeTabIdx.value;
  if (idx < 0) {
    lens.style.opacity = '0';
    return;
  }
  lens.style.opacity = '1';
  lens.style.transform = `translate3d(${idx * 100}%, 0, 0) scale(1, 1)`;
}

function updateDrag(clientX: number) {
  const pill = tabPillEl.value;
  const lens = tabLensEl.value;
  if (!pill || !lens) return;
  const r = pill.getBoundingClientRect();
  const innerW = Math.max(1, r.width - 8);
  const slotW = innerW / 4;
  const now = performance.now();
  const dt = Math.max(8, now - lastT);
  const rawVx = (clientX - lastX) / dt;
  vx = vx * 0.6 + rawVx * 0.4;
  lastX = clientX;
  lastT = now;

  let centerOffset = clientX - r.left - 4 - slotW / 2;
  const maxOffset = innerW - slotW;
  if (centerOffset < 0) centerOffset *= 0.25;
  else if (centerOffset > maxOffset) centerOffset = maxOffset + (centerOffset - maxOffset) * 0.25;

  const speed = Math.min(1.6, Math.abs(vx));
  const sx = 1.15 + speed * 0.14;
  const sy = 1.22 - speed * 0.05;
  const skewX = Math.max(-5, Math.min(5, -vx * 3.2));
  const prismAngle = Math.round(90 + (centerOffset / Math.max(1, maxOffset)) * 180 + vx * 45);

  lens.style.setProperty('--lens-angle', `${prismAngle}deg`);
  lens.style.opacity = '1';
  lens.style.transform = `translate3d(${centerOffset.toFixed(1)}px, -2px, 0) scale(${sx.toFixed(3)}, ${sy.toFixed(3)}) skewX(${skewX.toFixed(2)}deg)`;

  currentDragIdx = Math.max(0, Math.min(3, Math.round(centerOffset / slotW)));
  hoverIdx.value = currentDragIdx;
}

function onTabPointerDown(e: PointerEvent) {
  const pill = tabPillEl.value;
  if (!pill) return;
  pointerId = e.pointerId;
  dragging.value = true;
  lastX = e.clientX;
  lastT = performance.now();
  vx = 0;
  try {
    pill.setPointerCapture(e.pointerId);
  } catch {
    /* ignore */
  }
  updateDrag(e.clientX);
}

function onTabPointerMove(e: PointerEvent) {
  if (!dragging.value || e.pointerId !== pointerId) return;
  updateDrag(e.clientX);
}

function finishTabDrag(e: PointerEvent) {
  if (!dragging.value || e.pointerId !== pointerId) return;
  dragging.value = false;
  hoverIdx.value = -1;
  try {
    tabPillEl.value?.releasePointerCapture(e.pointerId);
  } catch {
    /* ignore */
  }
  pointerId = null;
  if (e.type !== 'pointercancel') {
    skipNextClickUntil = performance.now() + 350;
    const target = TABS[currentDragIdx];
    if (target) {
      emit('navigate', target.key);
      triggerTapLift(currentDragIdx);
      return;
    }
  }
  requestAnimationFrame(applyRestingLens);
}

function onTabClick(key: string) {
  if (performance.now() < skipNextClickUntil) return;
  const idx = TABS.findIndex((item) => item.key === key);
  emit('navigate', key);
  if (idx >= 0) triggerTapLift(idx);
}

function expandDock() {
  dockCollapsed.value = false;
}

function openNp() {
  if (t.value) openNowPlaying();
}

watch(activeTabIdx, () => {
  if (!dragging.value && !tapLifted.value) applyRestingLens();
});

onMounted(() => {
  applyRestingLens();
  cleanups = [
    bindGlassGlint(tabPillEl.value),
    bindGlassGlint(searchBtnEl.value),
    bindGlassGlint(inlineMiniEl.value),
  ];
});

onUnmounted(() => {
  window.clearTimeout(tapLiftTimer);
  cleanups.forEach((fn) => fn());
  cleanups = [];
});
</script>

<template>
  <div class="sm-mobile-dock" :class="{ collapsed: dockCollapsed }">
    <!-- Expanded Row: 4-Tab Draggable Liquid Glass Pill + Detached Search Circle -->
    <div v-show="!dockCollapsed" class="md-row">
      <nav
        ref="tabPillEl"
        class="md-tab-pill lg-glass"
        aria-label="主导航"
        @pointerdown="onTabPointerDown"
        @pointermove="onTabPointerMove"
        @pointerup="finishTabDrag"
        @pointercancel="finishTabDrag"
      >
        <div ref="tabLensEl" class="md-lens" :class="{ dragging, lifted: isLifted }"></div>
        <button
          v-for="(tab, idx) in TABS"
          :key="tab.key"
          type="button"
          class="md-tab-btn"
          :class="{
            active: page === tab.key,
            'under-lens': (dragging && hoverIdx === idx) || (tapLifted && activeTabIdx === idx),
          }"
          :aria-current="page === tab.key ? 'page' : undefined"
          @click="onTabClick(tab.key)"
        >
          <Icon :name="tab.icon" :size="19" />
          <span>{{ tab.label }}</span>
        </button>
      </nav>

      <button
        ref="searchBtnEl"
        type="button"
        class="md-circle lg-glass"
        :class="{ active: page === 'search' }"
        aria-label="搜索"
        title="搜索"
        @click="emit('navigate', 'search')"
      >
        <Icon name="search" :size="20" />
      </button>
    </div>

    <!-- Scroll-Collapsed Row: [Current Tab Circle] [Inline Mini Player] [Search Circle] -->
    <div v-show="dockCollapsed" class="md-row md-row-collapsed">
      <button
        type="button"
        class="md-circle md-circle-sm lg-glass"
        aria-label="展开底部导航"
        title="展开底部导航"
        @click="expandDock"
      >
        <Icon :name="currentIcon" :size="19" />
      </button>

      <div
        ref="inlineMiniEl"
        class="md-inline-mini lg-glass"
        role="region"
        aria-label="正在播放"
        @click="openNp"
      >
        <div class="md-mini-cover-wrap">
          <img
            v-if="t?.cover && badCover !== t.cover"
            :src="coverSrc(t.cover, '120y120')"
            class="md-mini-cover"
            loading="lazy"
            decoding="async"
            alt=""
            @error="badCover = t.cover"
          />
          <div v-else class="md-mini-cover md-mini-ph"><Icon name="music" :size="15" /></div>
          <SourceBadge v-if="t" :source="t.source" variant="corner" />
        </div>
        <div class="md-mini-info">
          <div class="md-mini-title">{{ t ? t.title : '未在播放' }}</div>
          <div v-if="t" class="md-mini-sub">{{ t.artists.join(' / ') || '未知歌手' }}</div>
        </div>
        <button
          type="button"
          class="md-mini-play"
          :aria-label="player.playing ? '暂停' : '播放'"
          @click.stop="togglePlay"
        >
          <Icon
            :name="player.playing ? 'pause' : 'play'"
            :size="18"
            :class="{ 'play-icon': !player.playing }"
          />
        </button>
      </div>

      <button
        type="button"
        class="md-circle md-circle-sm lg-glass"
        :class="{ active: page === 'search' }"
        aria-label="搜索"
        title="搜索"
        @click="emit('navigate', 'search')"
      >
        <Icon name="search" :size="19" />
      </button>
    </div>
  </div>
</template>

<style scoped>
.sm-mobile-dock {
  display: none;
}

@media (max-width: 700px) {
  .sm-mobile-dock {
    display: block;
    position: fixed;
    left: calc(12px + env(safe-area-inset-left, 0px));
    right: calc(12px + env(safe-area-inset-right, 0px));
    bottom: calc(10px + env(safe-area-inset-bottom, 0px));
    z-index: 32;
    pointer-events: none;
  }

  .md-row {
    display: flex;
    align-items: center;
    gap: 8px;
    height: 56px;
    pointer-events: none;
  }

  .md-row-collapsed {
    height: 48px;
    animation: sm-fade-in 240ms var(--ease-swift);
  }

  .md-tab-pill {
    pointer-events: auto;
    position: relative;
    flex: 1 1 0;
    min-width: 0;
    height: 56px;
    border-radius: 999px;
    padding: 4px;
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    align-items: center;
    touch-action: none;
    user-select: none;
    overflow: visible;
  }

  /* Living Liquid Crystal Lens — PURE MONOCHROME at rest; swells & shows R/B dispersion ONLY while lifted/sliding! */
  .md-lens {
    position: absolute;
    top: 4px;
    left: 4px;
    width: calc((100% - 8px) / 4);
    height: 48px;
    border-radius: 999px;
    background: var(--lg-lens-fill);
    box-shadow: inset 0 0.5px 0 var(--lg-spec-lo);
    transform-origin: center center;
    transition:
      transform 340ms var(--ease-settle),
      background 180ms ease,
      box-shadow 200ms ease,
      opacity 180ms ease;
    pointer-events: none;
    z-index: 1;
    will-change: transform;
  }

  /* Spectral chromatic rim — opacity 0 at rest, lights up ONLY during lift/slide */
  .md-lens::before {
    content: '';
    position: absolute;
    inset: -1px;
    border-radius: inherit;
    padding: 1.5px;
    background: conic-gradient(
      from var(--lens-angle, 90deg) at 50% 50%,
      rgba(255, 255, 255, 0.78) 0deg,
      rgba(255, 102, 76, 0.88) 46deg,
      rgba(255, 224, 112, 0.45) 90deg,
      rgba(76, 214, 255, 0.88) 182deg,
      rgba(156, 128, 255, 0.72) 238deg,
      rgba(255, 255, 255, 0.78) 360deg
    );
    -webkit-mask: linear-gradient(#fff 0 0) content-box, linear-gradient(#fff 0 0);
    -webkit-mask-composite: xor;
    mask: linear-gradient(#fff 0 0) content-box, linear-gradient(#fff 0 0);
    mask-composite: exclude;
    opacity: 0;
    transition: opacity 180ms ease;
  }

  .md-lens::after {
    content: '';
    position: absolute;
    inset: 2px 10px 55% 10px;
    border-radius: 999px;
    background: linear-gradient(180deg, rgba(255, 255, 255, 0.36), transparent);
    opacity: 0;
    transition: opacity 180ms ease;
  }

  .md-lens.lifted {
    background: radial-gradient(
      ellipse 78% 68% at 50% 45%,
      rgba(255, 255, 255, 0.02) 0%,
      rgba(255, 255, 255, 0.11) 70%,
      rgba(255, 255, 255, 0.22) 100%
    );
    box-shadow:
      inset 2.6px 0.8px 4.2px -0.5px rgba(255, 102, 76, 0.8),
      inset -2.6px -0.8px 4.2px -0.5px rgba(76, 214, 255, 0.8),
      inset 0 1.4px 1px rgba(255, 255, 255, 0.85),
      inset 0 -1.2px 1px rgba(164, 136, 255, 0.45),
      -2px 0 8px -2px rgba(255, 102, 76, 0.36),
      2px 0 8px -2px rgba(76, 214, 255, 0.36),
      0 10px 26px -4px rgba(0, 0, 0, 0.56);
  }
  .md-lens.dragging {
    transition: background 120ms ease, box-shadow 120ms ease;
  }
  .md-lens.lifted::before { opacity: 1; }
  .md-lens.lifted::after { opacity: 0.9; }

  .md-tab-btn {
    position: relative;
    z-index: 2;
    height: 48px;
    min-height: 48px;
    padding: 0;
    border: 0;
    border-radius: 999px;
    background: transparent;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 2px;
    color: var(--text-secondary);
    font-size: 10px;
    font-weight: 500;
    transition: color 160ms ease, transform 200ms var(--ease-swift);
  }
  .md-tab-btn.active {
    color: var(--text);
  }
  .md-tab-btn.active :deep(.icon) {
    color: var(--accent);
  }
  .md-tab-btn.under-lens {
    color: var(--text);
    transform: scale(1.14);
  }
  .md-tab-btn.under-lens :deep(.icon) {
    color: var(--accent);
    filter: drop-shadow(-0.8px 0 0 rgba(255, 112, 86, 0.55)) drop-shadow(0.8px 0 0 rgba(82, 212, 255, 0.55));
  }
  .md-tab-btn span {
    line-height: 1.1;
    white-space: nowrap;
  }

  .md-circle {
    pointer-events: auto;
    width: 56px;
    min-width: 56px;
    height: 56px;
    min-height: 56px;
    padding: 0;
    border-radius: 50%;
    flex-shrink: 0;
    display: grid;
    place-items: center;
    color: var(--text);
  }
  .md-circle.active {
    color: var(--accent);
  }
  .md-circle-sm {
    width: 48px;
    min-width: 48px;
    height: 48px;
    min-height: 48px;
  }

  .md-inline-mini {
    pointer-events: auto;
    flex: 1 1 0;
    min-width: 0;
    height: 48px;
    border-radius: 999px;
    padding: 5px 6px 5px 7px;
    display: flex;
    align-items: center;
    gap: 9px;
    cursor: pointer;
    overflow: hidden;
  }

  .md-mini-cover-wrap {
    position: relative;
    width: 34px;
    height: 34px;
    flex-shrink: 0;
  }
  .md-mini-cover {
    width: 100%;
    height: 100%;
    border-radius: 8px;
    object-fit: cover;
    display: block;
    border: 0.5px solid var(--border-strong);
  }
  .md-mini-ph {
    display: grid;
    place-items: center;
    background: var(--fill-secondary);
    color: var(--muted);
  }
  .md-mini-cover-wrap :deep(.sm-src-corner) {
    width: 14px;
    height: 14px;
  }

  .md-mini-info {
    flex: 1 1 0;
    min-width: 0;
  }
  .md-mini-title {
    font-size: 13.5px;
    font-weight: 600;
    color: var(--text);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .md-mini-sub {
    font-size: 11px;
    color: var(--text-secondary);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .md-mini-play {
    width: 38px;
    min-width: 38px;
    height: 40px;
    min-height: 40px;
    padding: 0;
    border: 0;
    border-radius: 50%;
    background: transparent;
    color: var(--text);
    flex-shrink: 0;
  }
}
</style>
