<script setup lang="ts">
// 移动端 Liquid Glass 底部悬浮导航坞（参照 Glisse / Liquid Glass UI / FlClash）：
// - 静止态：纯单色克制玻璃胶囊（无常驻彩色边、无光标高光）
// - 滑动/切换态：物理弹簧 + 加速度果冻形变（createLensJelly）+ 抬升放大 + 瞬态光学色散
//   （Chromium 内核在抬升态启用真实 Snell 折射 RGB 分离 SVG 滤镜，落位即卸载归零）
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { current, player, togglePlay } from '../lib/player';
import { coverSrc } from '../lib/format';
import { openNowPlaying } from '../lib/session';
import { dockCollapsed } from '../lib/uiState';
import { glassMode } from '../lib/glass';
import {
  createLensJelly,
  createOpticalLensFilter,
  stepDampedSpring,
  type OpticalLensFilter,
  type SpringState,
} from '../lib/liquidOptics';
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

const dragging = ref(false);
const lifted = ref(false);
const hoverIdx = ref(-1);
const lensFilterUrl = ref<string>('');
const activeRefractUrl = computed(() =>
  lifted.value && lensFilterUrl.value && glassMode.value !== 'solid' ? lensFilterUrl.value : '',
);

let pointerId: number | null = null;
let currentDragIdx = 0;
let skipNextClickUntil = 0;

// Real UIKit-traced spring + acceleration jelly state
const posSpring: SpringState = { x: 0, v: 0 };
const liftSpring: SpringState = { x: 0, v: 0 };
const jelly = createLensJelly();
let goalX = 0;
let raised = false;
let raisedElapsed = 0;
let lowering = false;
let raf = 0;
let lastFrameAt = 0;
let opticalFilter: OpticalLensFilter | null = null;

function slotMetrics() {
  const pill = tabPillEl.value;
  if (!pill) return { innerW: 260, slotW: 65, h: 48 };
  const r = pill.getBoundingClientRect();
  const innerW = Math.max(1, r.width - 8);
  return { innerW, slotW: innerW / 4, h: Math.max(40, r.height - 8) };
}

function centerForIdx(idx: number): number {
  const { slotW } = slotMetrics();
  return Math.max(0, idx) * slotW;
}

function paintLens(x: number, liftVal: number, sx: number, sy: number) {
  const lens = tabLensEl.value;
  if (!lens) return;
  if (activeTabIdx.value < 0 && !dragging.value && liftVal < 0.01) {
    lens.style.opacity = '0';
    return;
  }
  const scaleX = (1 + 0.14 * liftVal) * sx;
  const scaleY = (1 + 0.2 * liftVal) * sy;
  const liftY = -2 * liftVal;
  lens.style.opacity = '1';
  lens.style.setProperty('--lift', liftVal.toFixed(3));
  lens.style.transform = `translate3d(${x.toFixed(2)}px, ${liftY.toFixed(2)}px, 0) scale(${scaleX.toFixed(4)}, ${scaleY.toFixed(4)})`;
}

function syncLoop() {
  if (raf) return;
  lastFrameAt = performance.now();
  const step = (now: number) => {
    raf = 0;
    const dt = Math.min(0.05, Math.max(0.001, (now - lastFrameAt) / 1000));
    lastFrameAt = now;

    const prevX = posSpring.x;
    const posMoving = stepDampedSpring(
      posSpring,
      goalX,
      dragging.value ? 0.16 : 0.36,
      0.85,
      dt,
    );
    const velPx = (posSpring.x - prevX) / dt;

    if (raised) raisedElapsed += dt;
    // TAB_BAR.hang (0.22s): keep lens lifted through quick tap & until near landing slot
    if (lowering && raisedElapsed >= 0.22 && Math.abs(posSpring.x - goalX) < 8) {
      raised = false;
      lowering = false;
    }

    const liftMoving = stepDampedSpring(
      liftSpring,
      raised ? 1 : 0,
      raised ? 0.22 : 0.32,
      1,
      dt,
    );

    const j = raised || liftSpring.x > 0.02 ? jelly.step(velPx, dt) : { sx: 1, sy: 1, moving: false };
    const isLiftedNow = liftSpring.x > 0.06;
    if (lifted.value !== isLiftedNow) lifted.value = isLiftedNow;

    paintLens(posSpring.x, Math.max(0, Math.min(1, liftSpring.x)), j.sx, j.sy);

    if (posMoving || liftMoving || j.moving || dragging.value || raised || lowering) {
      raf = requestAnimationFrame(step);
    } else {
      jelly.reset();
      lifted.value = false;
      paintLens(goalX, 0, 1, 1);
    }
  };
  raf = requestAnimationFrame(step);
}

function snapRest() {
  const idx = activeTabIdx.value;
  if (idx < 0) {
    if (tabLensEl.value) tabLensEl.value.style.opacity = '0';
    return;
  }
  const { slotW, h } = slotMetrics();
  opticalFilter?.update(slotW * 1.16, h * 1.2);
  goalX = centerForIdx(idx);
  posSpring.x = goalX;
  posSpring.v = 0;
  liftSpring.x = 0;
  liftSpring.v = 0;
  jelly.reset();
  lifted.value = false;
  paintLens(goalX, 0, 1, 1);
}

function updateDragTarget(clientX: number) {
  const pill = tabPillEl.value;
  if (!pill) return;
  const r = pill.getBoundingClientRect();
  const { innerW, slotW } = slotMetrics();
  let offset = clientX - r.left - 4 - slotW / 2;
  const maxOffset = innerW - slotW;
  if (offset < 0) offset *= 0.22;
  else if (offset > maxOffset) offset = maxOffset + (offset - maxOffset) * 0.22;
  goalX = offset;
  currentDragIdx = Math.max(0, Math.min(3, Math.round(offset / slotW)));
  hoverIdx.value = currentDragIdx;
  syncLoop();
}

function onTabPointerDown(e: PointerEvent) {
  const pill = tabPillEl.value;
  if (!pill) return;
  const { slotW, h } = slotMetrics();
  opticalFilter?.update(slotW * 1.16, h * 1.2);

  pointerId = e.pointerId;
  dragging.value = true;
  raised = true;
  lowering = false;
  raisedElapsed = 0;
  try {
    pill.setPointerCapture(e.pointerId);
  } catch {
    /* ignore */
  }
  updateDragTarget(e.clientX);
}

function onTabPointerMove(e: PointerEvent) {
  if (!dragging.value || e.pointerId !== pointerId) return;
  updateDragTarget(e.clientX);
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

  if (e.type === 'pointercancel') {
    goalX = centerForIdx(activeTabIdx.value);
    raised = false;
    lowering = false;
    syncLoop();
    return;
  }

  skipNextClickUntil = performance.now() + 350;
  const target = TABS[currentDragIdx];
  goalX = centerForIdx(currentDragIdx);
  lowering = true;
  if (target) emit('navigate', target.key);
  syncLoop();
}

function onTabClick(key: string) {
  if (performance.now() < skipNextClickUntil) return;
  const idx = TABS.findIndex((item) => item.key === key);
  if (idx >= 0) {
    const { slotW, h } = slotMetrics();
    opticalFilter?.update(slotW * 1.16, h * 1.2);
    goalX = centerForIdx(idx);
    raised = true;
    lowering = true;
    raisedElapsed = 0;
    syncLoop();
  }
  emit('navigate', key);
}

function expandDock() {
  dockCollapsed.value = false;
}

function openNp() {
  if (t.value) openNowPlaying();
}

watch(activeTabIdx, (idx) => {
  if (dragging.value || raised || lowering) return;
  if (idx >= 0) {
    goalX = centerForIdx(idx);
    syncLoop();
  } else if (tabLensEl.value) {
    tabLensEl.value.style.opacity = '0';
  }
});

onMounted(() => {
  opticalFilter = createOpticalLensFilter(12);
  if (opticalFilter) lensFilterUrl.value = `url(#${opticalFilter.id})`;
  snapRest();
  window.addEventListener('resize', snapRest);
});

onUnmounted(() => {
  if (raf) cancelAnimationFrame(raf);
  window.removeEventListener('resize', snapRest);
  opticalFilter?.destroy();
  opticalFilter = null;
});
</script>

<template>
  <div class="sm-mobile-dock" :class="{ collapsed: dockCollapsed }">
    <!-- Expanded Row: 4-Tab Draggable Liquid Glass Pill + Detached Search Circle -->
    <div v-show="!dockCollapsed" class="md-row">
      <nav
        ref="tabPillEl"
        class="md-tab-pill"
        aria-label="主导航"
        @pointerdown="onTabPointerDown"
        @pointermove="onTabPointerMove"
        @pointerup="finishTabDrag"
        @pointercancel="finishTabDrag"
      >
        <!-- Glisse 同构：底板玻璃作为兄弟层，避免 .md-lens 抬升滤镜形成嵌套 backdrop-filter -->
        <div class="md-tab-pill-glass lg-glass" aria-hidden="true"></div>
        <div
          ref="tabLensEl"
          class="md-lens"
          :class="{ lifted, 'has-svg-refract': !!activeRefractUrl }"
          :style="activeRefractUrl ? { '--lens-refract': activeRefractUrl } : undefined"
        ></div>
        <button
          v-for="(tab, idx) in TABS"
          :key="tab.key"
          type="button"
          class="md-tab-btn"
          :class="{
            active: page === tab.key,
            'under-lens': lifted && (dragging ? hoverIdx === idx : activeTabIdx === idx),
          }"
          :aria-current="page === tab.key ? 'page' : undefined"
          @click="onTabClick(tab.key)"
        >
          <Icon :name="tab.icon" :size="19" />
          <span>{{ tab.label }}</span>
        </button>
      </nav>

      <button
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

  .md-tab-pill-glass {
    position: absolute;
    inset: 0;
    border-radius: inherit;
    pointer-events: none;
    z-index: 0;
  }

  /* Resting Pill: 100% pure monochrome, ZERO rainbow border, ZERO filter */
  .md-lens {
    position: absolute;
    top: 4px;
    left: 4px;
    width: calc((100% - 8px) / 4);
    height: 48px;
    border-radius: 999px;
    background: var(--lg-lens-fill);
    box-shadow: inset 0 0 0 0.5px var(--lg-edge);
    transform-origin: center center;
    pointer-events: none;
    z-index: 1;
    will-change: transform;
    transition: background 140ms ease, box-shadow 140ms ease;
  }

  /* Lifted / Sliding Optical Lens:
     - Clear crystal interior (resting tint fades out as lens lifts, like Glisse/iOS 26.1)
     - Real Snell RGB dispersion SVG filter on Chromium (WebView2/Android WebView)
     - Subtle opposing R/B bevel dispersion + top specular lip ONLY while lifted */
  .md-lens.lifted {
    background: rgba(255, 255, 255, 0.05);
    box-shadow:
      inset 0 1px 0.5px rgba(255, 255, 255, 0.42),
      inset 0 -0.5px 0.5px rgba(255, 255, 255, 0.16),
      inset 2px 0 3px -0.5px rgba(255, 92, 72, 0.62),
      inset -2px 0 3px -0.5px rgba(72, 200, 255, 0.62),
      0 8px 22px -6px rgba(0, 0, 0, 0.42);
  }

  .md-lens.lifted.has-svg-refract {
    backdrop-filter: var(--lens-refract);
    -webkit-backdrop-filter: var(--lens-refract);
  }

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
  /* Optical 14% magnification + subtle chromatic fringe ONLY while lens is lifted over this tab */
  .md-tab-btn.under-lens {
    color: var(--text);
    transform: scale(1.14);
  }
  .md-tab-btn.under-lens :deep(.icon) {
    color: var(--accent);
    filter: drop-shadow(-0.8px 0 0 rgba(255, 92, 72, 0.55)) drop-shadow(0.8px 0 0 rgba(72, 200, 255, 0.55));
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
