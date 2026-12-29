<script setup lang="ts">
// 移动端 Liquid Glass 底部悬浮导航坞（参照 Glisse + Liquid Glass UI 实测光学与物理）：
// - 胶囊底板与圆形按钮：像素级 SDF 对角镜面高光边（--lg-rim）+ Chromium 实时 Snell 折射
// - 按压/拖动：整条胶囊轻度膨胀与越界弹性拉伸（barSwell / barPull）+ 触点柔和内光
// - 抬升镜片：透明液态晶状体（自带 --lens-rim 镜面边 + 真实 Snell RGB 色散折射 + 加速度果冻形变），落位归零
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { current, player, togglePlay } from '../lib/player';
import { coverSrc } from '../lib/format';
import { openNowPlaying } from '../lib/session';
import { dockCollapsed } from '../lib/uiState';
import { glassMode } from '../lib/glass';
import {
  bindOpticalGlass,
  createLensJelly,
  createOpticalLensFilter,
  renderOpticalRim,
  softRubberBand,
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
const tabPillGlassEl = ref<HTMLElement | null>(null);
const tabLensEl = ref<HTMLElement | null>(null);
const lensedClipEl = ref<HTMLElement | null>(null);
const lensedInnerEl = ref<HTMLElement | null>(null);
const searchCircleEl = ref<HTMLElement | null>(null);
const expandCircleEl = ref<HTMLElement | null>(null);
const inlineMiniEl = ref<HTMLElement | null>(null);
const collapsedSearchEl = ref<HTMLElement | null>(null);

const dragging = ref(false);
const lifted = ref(false);
const hoverIdx = ref(-1);
const lensFilterUrl = ref<string>('');
const lensRimUrl = ref<string>('');

const activeRefractUrl = computed(() =>
  lifted.value && lensFilterUrl.value && glassMode.value !== 'solid' ? lensFilterUrl.value : '',
);

let pointerId: number | null = null;
let currentDragIdx = 0;
let skipNextClickUntil = 0;

// UIKit / Liquid Glass UI traced spring physics
const posSpring: SpringState = { x: 0, v: 0 };
const liftSpring: SpringState = { x: 0, v: 0 };
const barSwellSpring: SpringState = { x: 0, v: 0 };
const barPullSpring: SpringState = { x: 0, v: 0 };
const jelly = createLensJelly();
let goalX = 0;
let goalBarPull = 0;
let raised = false;
let raisedElapsed = 0;
let lowering = false;
let raf = 0;
let lastFrameAt = 0;
let opticalFilter: OpticalLensFilter | null = null;
const cleanups: (() => void)[] = [];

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

function refreshLensOptics() {
  const { slotW, h } = slotMetrics();
  const lw = slotW * 1.16;
  const lh = h * 1.24;
  opticalFilter?.update(lw, lh, lh / 2);
  const dark = document.documentElement.dataset.theme === 'dark';
  const rim = renderOpticalRim(lw, lh, lh / 2, dark, dark ? 1.25 : 1.05);
  lensRimUrl.value = rim ? `url("${rim}")` : '';
}

function paintFrame(
  x: number,
  liftVal: number,
  sx: number,
  sy: number,
  swellVal: number,
  pullPx: number,
) {
  const pill = tabPillEl.value;
  if (pill) {
    const barScale = 1 + 0.022 * swellVal;
    const pullStretch = 1 + Math.min(0.035, Math.abs(pullPx) * 0.0022);
    if (Math.abs(swellVal) < 0.001 && Math.abs(pullPx) < 0.02) {
      pill.style.transform = '';
    } else {
      pill.style.transform = `translate3d(${pullPx.toFixed(2)}px, 0, 0) scale(${(barScale * pullStretch).toFixed(4)}, ${barScale.toFixed(4)})`;
    }
  }

  const lens = tabLensEl.value;
  const clipEl = lensedClipEl.value;
  const innerEl = lensedInnerEl.value;
  if (!lens) return;
  if (activeTabIdx.value < 0 && !dragging.value && liftVal < 0.01) {
    lens.style.opacity = '0';
    if (clipEl) {
      clipEl.style.opacity = '0';
      clipEl.style.visibility = 'hidden';
    }
    return;
  }
  const scaleX = (1 + 0.16 * liftVal) * sx;
  const scaleY = (1 + 0.24 * liftVal) * sy;
  const liftY = -1.5 * liftVal;
  lens.style.opacity = '1';
  lens.style.setProperty('--lift', liftVal.toFixed(3));
  lens.style.transform = `translate3d(${x.toFixed(2)}px, ${liftY.toFixed(2)}px, 0) scale(${scaleX.toFixed(4)}, ${scaleY.toFixed(4)})`;

  // Glisse-style dual-layer clip-path optical magnification:
  // Slices magnified accent-colored icons & labels strictly to the moving crystal lens pill.
  if (clipEl && innerEl) {
    if (liftVal <= 0.015) {
      clipEl.style.opacity = '0';
      clipEl.style.visibility = 'hidden';
    } else {
      const { innerW, slotW, h } = slotMetrics();
      const padX = 16;
      const padY = 14;
      const boxW = innerW + padX * 2;
      const boxH = h + padY * 2;
      const cx = x + slotW / 2;
      const boxCx = padX + cx;
      const boxCy = padY + h / 2 + liftY;
      const hw = (slotW * scaleX) / 2;
      const hh = (h * scaleY) / 2;
      const cLeft = Math.max(0, boxCx - hw);
      const cRight = Math.max(0, boxW - (boxCx + hw));
      const cTop = Math.max(0, boxCy - hh);
      const cBottom = Math.max(0, boxH - (boxCy + hh));

      clipEl.style.visibility = 'visible';
      clipEl.style.opacity = Math.min(1, liftVal * 2.6).toFixed(3);
      clipEl.style.clipPath = `inset(${cTop.toFixed(1)}px ${cRight.toFixed(1)}px ${cBottom.toFixed(1)}px ${cLeft.toFixed(1)}px round 999px)`;
      innerEl.style.transformOrigin = `${cx.toFixed(1)}px ${(h / 2).toFixed(1)}px`;
      innerEl.style.transform = `scale(${(1 + 0.16 * liftVal).toFixed(4)})`;
    }
  }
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
      raised ? 0.22 : 0.34,
      1,
      dt,
    );

    const swellTarget = dragging.value || raised ? 1 : 0;
    const swellMoving = stepDampedSpring(
      barSwellSpring,
      swellTarget,
      swellTarget ? 0.26 : 0.38,
      swellTarget ? 0.68 : 0.62,
      dt,
    );

    const pullMoving = stepDampedSpring(
      barPullSpring,
      dragging.value ? goalBarPull : 0,
      dragging.value ? 0.14 : 0.36,
      dragging.value ? 0.9 : 0.56,
      dt,
    );

    const j =
      raised || liftSpring.x > 0.02 ? jelly.step(velPx, dt) : { sx: 1, sy: 1, moving: false };
    const isLiftedNow = liftSpring.x > 0.06;
    if (lifted.value !== isLiftedNow) lifted.value = isLiftedNow;

    paintFrame(
      posSpring.x,
      Math.max(0, Math.min(1, liftSpring.x)),
      j.sx,
      j.sy,
      Math.max(-0.2, Math.min(1.2, barSwellSpring.x)),
      barPullSpring.x,
    );

    if (
      posMoving ||
      liftMoving ||
      swellMoving ||
      pullMoving ||
      j.moving ||
      dragging.value ||
      raised ||
      lowering
    ) {
      raf = requestAnimationFrame(step);
    } else {
      jelly.reset();
      lifted.value = false;
      paintFrame(goalX, 0, 1, 1, 0, 0);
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
  refreshLensOptics();
  goalX = centerForIdx(idx);
  goalBarPull = 0;
  posSpring.x = goalX;
  posSpring.v = 0;
  liftSpring.x = 0;
  liftSpring.v = 0;
  barSwellSpring.x = 0;
  barSwellSpring.v = 0;
  barPullSpring.x = 0;
  barPullSpring.v = 0;
  jelly.reset();
  lifted.value = false;
  paintFrame(goalX, 0, 1, 1, 0, 0);
}

function updateDragTarget(clientX: number) {
  const pill = tabPillEl.value;
  if (!pill) return;
  const r = pill.getBoundingClientRect();
  const { innerW, slotW } = slotMetrics();
  const rawOffset = clientX - r.left - 4 - slotW / 2;
  const maxOffset = innerW - slotW;

  // Rubber-band both lens & bar when dragged past either edge (matches GlassTabBar motion)
  const clamped = softRubberBand(rawOffset, 0, maxOffset, 0.35);
  goalX = clamped;
  if (rawOffset < 0) {
    goalBarPull = Math.max(-10, rawOffset * 0.14);
  } else if (rawOffset > maxOffset) {
    goalBarPull = Math.min(10, (rawOffset - maxOffset) * 0.14);
  } else {
    goalBarPull = 0;
  }

  // Track touch X for soft internal bar light while lifted
  const touchPct = Math.max(8, Math.min(92, ((clientX - r.left) / Math.max(1, r.width)) * 100));
  tabPillGlassEl.value?.style.setProperty('--touch-x', `${touchPct.toFixed(1)}%`);

  currentDragIdx = Math.max(0, Math.min(3, Math.round(rawOffset / slotW)));
  hoverIdx.value = currentDragIdx;
  syncLoop();
}

function onTabPointerDown(e: PointerEvent) {
  const pill = tabPillEl.value;
  if (!pill) return;
  refreshLensOptics();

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
  goalBarPull = 0;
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
    refreshLensOptics();
    goalX = centerForIdx(idx);
    const touchPct = ((idx + 0.5) / TABS.length) * 100;
    tabPillGlassEl.value?.style.setProperty('--touch-x', `${touchPct.toFixed(1)}%`);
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
  opticalFilter = createOpticalLensFilter(14, 0.22);
  if (opticalFilter) lensFilterUrl.value = `url(#${opticalFilter.id})`;

  cleanups.push(
    bindOpticalGlass(tabPillGlassEl.value, {
      strength: 12,
      dispersion: 0.04,
      rimIntensity: 1.05,
      interactivePress: false,
    }),
    bindOpticalGlass(searchCircleEl.value, {
      strength: 10,
      dispersion: 0.04,
      rimIntensity: 1.05,
      interactivePress: true,
    }),
    bindOpticalGlass(expandCircleEl.value, {
      strength: 10,
      dispersion: 0.04,
      rimIntensity: 1.05,
      interactivePress: true,
    }),
    bindOpticalGlass(inlineMiniEl.value, {
      strength: 11,
      dispersion: 0.04,
      rimIntensity: 1.05,
      interactivePress: true,
    }),
    bindOpticalGlass(collapsedSearchEl.value, {
      strength: 10,
      dispersion: 0.04,
      rimIntensity: 1.05,
      interactivePress: true,
    }),
  );

  snapRest();
  window.addEventListener('resize', snapRest);
});

onUnmounted(() => {
  if (raf) cancelAnimationFrame(raf);
  window.removeEventListener('resize', snapRest);
  for (const fn of cleanups) fn();
  cleanups.length = 0;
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
        :class="{ lifted }"
        aria-label="主导航"
        @pointerdown="onTabPointerDown"
        @pointermove="onTabPointerMove"
        @pointerup="finishTabDrag"
        @pointercancel="finishTabDrag"
      >
        <!-- 兄弟玻璃底板，避免 .md-lens 抬升折射滤镜形成嵌套 backdrop-filter -->
        <div
          ref="tabPillGlassEl"
          class="md-tab-pill-glass lg-glass"
          :class="{ lit: lifted || dragging }"
          aria-hidden="true"
        ></div>
        <div
          ref="tabLensEl"
          class="md-lens"
          :class="{ lifted, 'has-svg-refract': !!activeRefractUrl }"
          :style="{
            ...(activeRefractUrl ? { '--lens-refract': activeRefractUrl } : {}),
            ...(lensRimUrl ? { '--lens-rim': lensRimUrl } : {}),
          }"
        ></div>
        <button
          v-for="(tab, idx) in TABS"
          :key="tab.key"
          type="button"
          class="md-tab-btn"
          :class="{
            active: page === tab.key && !lifted,
            'is-lifted': lifted,
            'under-lens': lifted && (dragging ? hoverIdx === idx : activeTabIdx === idx),
          }"
          :aria-current="page === tab.key ? 'page' : undefined"
          @click="onTabClick(tab.key)"
        >
          <Icon :name="tab.icon" :size="19" />
          <span>{{ tab.label }}</span>
        </button>

        <!-- Glisse 双层光学放大镜裁切层：严格贴合抬升镜片范围局部切变放大图标与文字 -->
        <div ref="lensedClipEl" class="md-tabs-lensed-clip" aria-hidden="true">
          <div ref="lensedInnerEl" class="md-tabs-lensed-inner">
            <div v-for="tab in TABS" :key="tab.key" class="md-tab-face">
              <Icon :name="tab.icon" :size="19" />
              <span>{{ tab.label }}</span>
            </div>
          </div>
        </div>
      </nav>

      <button
        ref="searchCircleEl"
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
        ref="expandCircleEl"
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
          <div v-else class="md-mini-cover md-mini-ph"><Icon name="music" :size="14" /></div>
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
        ref="collapsedSearchEl"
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
    transform-origin: center center;
    will-change: transform;
  }

  .md-tab-pill-glass {
    position: absolute;
    inset: 0;
    border-radius: inherit;
    pointer-events: none;
    z-index: 0;
    overflow: hidden;
  }

  /* Glisse / Liquid Glass UI lifted bar touch-glow (visible ONLY while pressed/sliding) */
  .md-tab-pill-glass::after {
    background: radial-gradient(
      circle 220px at var(--touch-x, 50%) 50%,
      rgba(255, 255, 255, 0.12),
      rgba(255, 255, 255, 0.04) 55%,
      transparent 78%
    );
    opacity: 0;
    transition: opacity 180ms ease;
  }
  .md-tab-pill-glass.lit::after {
    opacity: 1;
    transition-duration: 100ms;
  }

  /* Resting Pill: crisp translucent monochrome lens, ZERO rainbow */
  .md-lens {
    position: absolute;
    top: 4px;
    left: 4px;
    width: calc((100% - 8px) / 4);
    height: 48px;
    border-radius: 999px;
    background: var(--lg-lens-fill);
    box-shadow:
      inset 0 1px 0 var(--btn-rim-top),
      inset 0 0 0 0.5px var(--btn-rim-edge);
    transform-origin: center center;
    pointer-events: none;
    z-index: 1;
    will-change: transform;
    transition: background 140ms ease, box-shadow 140ms ease;
  }

  .md-lens::before {
    content: '';
    position: absolute;
    inset: 0;
    border-radius: inherit;
    background: var(--lens-rim, none) 0 0 / 100% 100% no-repeat;
    opacity: 0;
    pointer-events: none;
    transition: opacity 140ms ease;
  }

  /* Lifted / Sliding Crystal Lens:
     - Clears interior into crystal glass, reveals pixel-accurate oe() specular bevel rim
     - Real Snell RGB dispersion SVG filter on Chromium (WebView2 / Android WebView)
     - Clean elevated shadow without artificial neon CSS border stripes */
  .md-lens.lifted {
    z-index: 3;
    background: var(--lg-lens-lifted-bg);
    box-shadow:
      0 0 0 0.5px var(--lg-outer-hairline),
      inset 0 1px 0.5px rgba(255, 255, 255, 0.52),
      var(--lg-lens-lifted-shadow);
  }
  .md-lens.lifted::before {
    opacity: 1;
    transition-duration: 100ms;
  }

  .md-lens.lifted.has-svg-refract {
    backdrop-filter: var(--lens-refract) brightness(1.08) saturate(1.8);
    -webkit-backdrop-filter: var(--lens-refract) brightness(1.08) saturate(1.8);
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
    box-shadow: none;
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
  .md-tab-btn.is-lifted {
    color: var(--text-secondary);
    opacity: 0.78;
    transition: opacity 90ms ease, color 120ms ease;
  }
  .md-tab-btn.under-lens {
    opacity: 0.08;
  }
  .md-tab-btn span {
    line-height: 1.1;
    white-space: nowrap;
  }

  /* Glisse 双层局部切变放大层 */
  .md-tabs-lensed-clip {
    position: absolute;
    inset: -10px -12px;
    z-index: 4;
    pointer-events: none;
    visibility: hidden;
    opacity: 0;
    will-change: clip-path, opacity;
  }
  .md-tabs-lensed-inner {
    position: absolute;
    top: 14px;
    bottom: 14px;
    left: 16px;
    right: 16px;
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    align-items: center;
    will-change: transform;
  }
  .md-tab-face {
    height: 48px;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 2px;
    color: var(--text);
    font-size: 10px;
    font-weight: 600;
  }
  .md-tab-face :deep(.icon) {
    color: var(--accent);
  }
  .md-tab-face span {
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
    /* Left inset 12px + 32px cover (r=7px) -> 6.7px radial clearance inside 48px pill (R=24px) */
    padding: 0 6px 0 12px;
    display: flex;
    align-items: center;
    gap: 9px;
    cursor: pointer;
    overflow: hidden;
  }

  .md-mini-cover-wrap {
    position: relative;
    width: 32px;
    height: 32px;
    flex-shrink: 0;
  }
  .md-mini-cover {
    width: 100%;
    height: 100%;
    border-radius: 7px;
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
    width: 13px;
    height: 13px;
  }

  .md-mini-info {
    flex: 1 1 0;
    min-width: 0;
  }
  .md-mini-title {
    font-size: 13px;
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
    box-shadow: none;
    color: var(--text);
    flex-shrink: 0;
  }
}
</style>
