<script setup lang="ts">
// 统一自定义滑条（播放进度 / 音量）：
// - 全程纯 GPU transform（scaleX + translate3d），消除 left 定位触发的布局重排
// - 拖动时滑块膨胀为空心液态色散镜片（零嵌套 backdrop-filter）
// - 当全屏播放页打开覆盖底栏时，自动暂停隐藏底栏 SeekBar 的 rAF
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { player, seek, setVolume } from '../lib/player';
import { session } from '../lib/session';
import { clampRatio } from '../lib/playbackCore';
import { fmtTime } from '../lib/format';

const props = withDefaults(
  defineProps<{
    mode?: 'progress' | 'volume';
    variant?: 'bar' | 'dock';
    showTimes?: boolean;
  }>(),
  { mode: 'progress', variant: 'bar', showTimes: true },
);

const isVol = computed(() => props.mode === 'volume');
const isDock = computed(() => props.variant === 'dock');
const trackEl = ref<HTMLElement | null>(null);
const fillEl = ref<HTMLElement | null>(null);
const thumbEl = ref<HTMLElement | null>(null);
const timeCurEl = ref<HTMLElement | null>(null);
const timeDurEl = ref<HTMLElement | null>(null);

const isScrubbing = ref(false);
let dragging = false;
let dragRatio = 0;
let raf = 0;
let trackW = 0;
let lastCurText = '';
let lastDurText = '';
let lastAriaVal = -1;
let lastAriaMax = -1;
let ro: ResizeObserver | null = null;

function ratioNow(): number {
  if (dragging) return dragRatio;
  if (isVol.value) return Math.min(1, Math.max(0, player.volume));
  const d = player.duration;
  return d > 0 && Number.isFinite(d) ? Math.min(1, Math.max(0, player.currentTime / d)) : 0;
}

function paint(r: number) {
  const clamped = Math.min(1, Math.max(0, r));
  if (fillEl.value) fillEl.value.style.transform = `scaleX(${clamped})`;
  if (thumbEl.value) {
    const w = trackW || trackEl.value?.clientWidth || 0;
    thumbEl.value.style.transform = `translate3d(${(clamped * w).toFixed(2)}px, -50%, 0)`;
  }
  const el = trackEl.value;
  if (isVol.value) {
    const pct = Math.round(clamped * 100);
    if (el && pct !== lastAriaVal) {
      el.setAttribute('aria-valuenow', String(pct));
      el.title = `音量 ${pct}%`;
      lastAriaVal = pct;
    }
    return;
  }
  const dur = player.duration || 0;
  const cur = dragging ? clamped * dur : player.currentTime;
  const curSec = Math.round(cur);
  const durSec = Math.round(dur);
  if (el) {
    if (curSec !== lastAriaVal) {
      el.setAttribute('aria-valuenow', String(curSec));
      lastAriaVal = curSec;
    }
    if (durSec !== lastAriaMax) {
      el.setAttribute('aria-valuemax', String(durSec));
      lastAriaMax = durSec;
    }
  }
  const curT = fmtTime(cur);
  const durT = fmtTime(dur);
  if (timeCurEl.value && curT !== lastCurText) {
    timeCurEl.value.textContent = curT;
    lastCurText = curT;
  }
  if (timeDurEl.value && durT !== lastDurText) {
    timeDurEl.value.textContent = durT;
    lastDurText = durT;
  }
}

function stopRaf() {
  if (raf) {
    cancelAnimationFrame(raf);
    raf = 0;
  }
}

function isHiddenBehindNowPlaying(): boolean {
  return !isVol.value && !isDock.value && session.nowPlaying;
}

function shouldAnimate(): boolean {
  if (isVol.value || isHiddenBehindNowPlaying()) return false;
  if (typeof document !== 'undefined' && document.hidden) return false;
  return player.playing || dragging;
}

function tick() {
  raf = 0;
  paint(ratioNow());
  if (shouldAnimate()) raf = requestAnimationFrame(tick);
}

function syncLoop() {
  if (!isHiddenBehindNowPlaying()) paint(ratioNow());
  if (shouldAnimate()) {
    if (!raf) raf = requestAnimationFrame(tick);
  } else {
    stopRaf();
  }
}

function ratioFromEvent(e: PointerEvent): number {
  const rect = trackEl.value?.getBoundingClientRect();
  if (rect) trackW = rect.width;
  return rect ? clampRatio(e.clientX, rect.left, rect.width) : ratioNow();
}

function onPointerDown(e: PointerEvent) {
  trackEl.value?.setPointerCapture(e.pointerId);
  dragging = true;
  isScrubbing.value = true;
  dragRatio = ratioFromEvent(e);
  paint(dragRatio);
  if (isVol.value) setVolume(dragRatio);
}
function onPointerMove(e: PointerEvent) {
  if (!dragging) return;
  dragRatio = ratioFromEvent(e);
  paint(dragRatio);
  if (isVol.value) setVolume(dragRatio);
}
function onPointerUp(e: PointerEvent) {
  if (!dragging) return;
  dragRatio = ratioFromEvent(e);
  if (isVol.value) setVolume(dragRatio);
  else seek(dragRatio * (player.duration || 0));
  dragging = false;
  isScrubbing.value = false;
  syncLoop();
}
function onKeyDown(e: KeyboardEvent) {
  const inc = e.key === 'ArrowRight' || e.key === 'ArrowUp';
  const dec = e.key === 'ArrowLeft' || e.key === 'ArrowDown';
  if (!inc && !dec) return;
  e.preventDefault();
  if (isVol.value) {
    const next = Math.min(1, Math.max(0, player.volume + (inc ? 0.05 : -0.05)));
    setVolume(next);
    paint(next);
    return;
  }
  const dur = player.duration || 0;
  if (dur > 0) {
    seek(Math.min(dur, Math.max(0, player.currentTime + (inc ? 5 : -5))));
    paint(ratioNow());
  }
}

if (props.mode === 'volume') {
  watch(() => player.volume, () => {
    if (!dragging) paint(player.volume);
  });
} else {
  watch(() => [player.playing, session.nowPlaying] as const, syncLoop);
  watch(
    () => [player.currentTime, player.duration] as const,
    () => {
      if (!dragging && !raf && !isHiddenBehindNowPlaying()) paint(ratioNow());
    },
  );
}

onMounted(() => {
  trackW = trackEl.value?.clientWidth ?? 0;
  if (typeof ResizeObserver !== 'undefined' && trackEl.value) {
    ro = new ResizeObserver((entries) => {
      const w = entries[0]?.contentRect.width;
      if (w != null && w > 0) {
        trackW = w;
        paint(ratioNow());
      }
    });
    ro.observe(trackEl.value);
  }
  syncLoop();
  if (!isVol.value) document.addEventListener('visibilitychange', syncLoop);
});
onUnmounted(() => {
  stopRaf();
  ro?.disconnect();
  ro = null;
  if (!isVol.value) document.removeEventListener('visibilitychange', syncLoop);
});
</script>

<template>
  <div :class="isVol ? 'sb-vol' : ['sb-progress', isDock ? 'sb-dock' : 'sb-bar']">
    <span v-if="!isVol && showTimes" ref="timeCurEl" class="time">0:00</span>
    <div
      ref="trackEl"
      :class="[isVol ? 'vol-seek' : 'seek', { scrubbing: isScrubbing }]"
      role="slider"
      :aria-label="isVol ? '音量' : '播放进度'"
      aria-valuenow="0"
      aria-valuemin="0"
      :aria-valuemax="isVol ? 100 : 0"
      tabindex="0"
      @keydown="onKeyDown"
      @pointerdown.prevent="onPointerDown"
      @pointermove="onPointerMove"
      @pointerup="onPointerUp"
      @pointercancel="onPointerUp"
    >
      <div class="seek-rail"></div>
      <div ref="fillEl" class="seek-fill"></div>
      <div ref="thumbEl" class="seek-thumb"><span class="seek-thumb-lens"></span></div>
    </div>
    <span v-if="!isVol && showTimes" ref="timeDurEl" class="time">0:00</span>
  </div>
</template>

<style scoped>
/* 根节点类名均带 sb- 前缀，避免 Vue scoped 样式透传误命中父组件 */
.sb-vol { display: inline-flex; align-items: center; flex-shrink: 0; }
.sb-progress { display: flex; gap: 8px; align-items: center; width: 100%; font-size: 11px; color: var(--muted); }
.sb-progress.sb-dock { font-size: 12px; gap: 10px; }
.time { font-variant-numeric: tabular-nums; font-feature-settings: 'tnum' 1; min-width: 34px; text-align: center; }
.sb-progress.sb-dock .time { color: var(--text-secondary); }

.seek, .vol-seek { position: relative; cursor: pointer; touch-action: none; }
.seek { flex: 1; height: 18px; }
.sb-progress.sb-dock .seek { height: 24px; }
.vol-seek { width: 72px; height: 16px; flex-shrink: 0; }

.seek-rail, .seek-fill {
  position: absolute;
  left: 0;
  right: 0;
  top: 50%;
  height: 3.5px;
  margin-top: -1.75px;
  border-radius: 999px;
  pointer-events: none;
}
.sb-progress.sb-dock :is(.seek-rail, .seek-fill) {
  height: 4.5px;
  margin-top: -2.25px;
}
.seek-rail { background: rgba(128, 128, 136, 0.28); }
.seek-fill {
  right: auto;
  width: 100%;
  background: var(--accent);
  transform: scaleX(0);
  transform-origin: left center;
}
.vol-seek .seek-fill { background: var(--text); opacity: 0.78; }

.seek-thumb {
  position: absolute;
  top: 50%;
  left: 0;
  width: 0;
  height: 0;
  pointer-events: none;
  transform: translate3d(0, -50%, 0);
}

.seek-thumb-lens {
  position: absolute;
  top: 50%;
  left: 50%;
  width: 14px;
  height: 10px;
  border-radius: 999px;
  background: var(--text);
  box-shadow: 0 1px 4px rgba(0, 0, 0, 0.45);
  transform: translate(-50%, -50%) scale(0.75);
  opacity: 0;
  transition:
    opacity 150ms ease,
    transform 200ms var(--ease-swift),
    background 160ms ease,
    box-shadow 160ms ease;
}

@media (hover: hover) and (pointer: fine) {
  :is(.seek, .vol-seek):hover .seek-thumb-lens {
    opacity: 1;
    transform: translate(-50%, -50%) scale(1);
  }
}

:is(.seek, .vol-seek):focus-visible .seek-thumb-lens,
.sb-progress.sb-dock .seek-thumb-lens {
  opacity: 1;
  transform: translate(-50%, -50%) scale(1);
}

/* 拖动时：液态玻璃空心膨胀 + 边缘彩虹色散（零嵌套 backdrop-filter） */
:is(.seek, .vol-seek).scrubbing .seek-thumb-lens {
  opacity: 1;
  transform: translate(-50%, -50%) scale(1.75, 1.55);
  background: radial-gradient(
    ellipse 75% 70% at 50% 42%,
    rgba(255, 255, 255, 0.06) 0%,
    rgba(255, 255, 255, 0.3) 100%
  );
  box-shadow:
    inset 1.8px 0 2.5px rgba(255, 112, 86, 0.88),
    inset -1.8px 0 2.5px rgba(82, 212, 255, 0.88),
    inset 0 1px 0.5px rgba(255, 255, 255, 0.92),
    0 4px 12px rgba(0, 0, 0, 0.5);
}

@media (max-width: 700px) {
  .seek, .sb-progress.sb-dock .seek { height: 28px; }
  .seek-thumb-lens { width: 16px; height: 12px; opacity: 1; transform: translate(-50%, -50%) scale(1); }
}
</style>
