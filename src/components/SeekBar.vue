<script setup lang="ts">
// 统一自定义滑条（播放进度 / 音量）：scaleX GPU 合成、无原生 range 抖动；
// 仅在播放或拖动且页面可见时驱动 rAF，暂停/隐藏时 0 帧空闲唤醒；
// aria-valuenow 走命令式更新，避免 timeupdate 触发父视图整树重渲染。
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { player, seek, setVolume } from '../lib/player';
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

let dragging = false;
let dragRatio = 0;
let raf = 0;
let lastCurText = '';
let lastDurText = '';
let lastAriaVal = -1;
let lastAriaMax = -1;

function ratioNow(): number {
  if (dragging) return dragRatio;
  if (isVol.value) return Math.min(1, Math.max(0, player.volume));
  const d = player.duration;
  return d > 0 && Number.isFinite(d) ? Math.min(1, Math.max(0, player.currentTime / d)) : 0;
}

function paint(r: number) {
  const clamped = Math.min(1, Math.max(0, r));
  if (fillEl.value) fillEl.value.style.transform = `scaleX(${clamped})`;
  if (thumbEl.value) thumbEl.value.style.left = `${clamped * 100}%`;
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
    if (curSec !== lastAriaVal) { el.setAttribute('aria-valuenow', String(curSec)); lastAriaVal = curSec; }
    if (durSec !== lastAriaMax) { el.setAttribute('aria-valuemax', String(durSec)); lastAriaMax = durSec; }
  }
  const curT = fmtTime(cur);
  const durT = fmtTime(dur);
  if (timeCurEl.value && curT !== lastCurText) { timeCurEl.value.textContent = curT; lastCurText = curT; }
  if (timeDurEl.value && durT !== lastDurText) { timeDurEl.value.textContent = durT; lastDurText = durT; }
}

function stopRaf() {
  if (raf) { cancelAnimationFrame(raf); raf = 0; }
}
function shouldAnimate(): boolean {
  return !isVol.value && !(typeof document !== 'undefined' && document.hidden) && (player.playing || dragging);
}
function tick() {
  raf = 0;
  paint(ratioNow());
  if (shouldAnimate()) raf = requestAnimationFrame(tick);
}
function syncLoop() {
  paint(ratioNow());
  if (shouldAnimate()) { if (!raf) raf = requestAnimationFrame(tick); }
  else stopRaf();
}
function ratioFromEvent(e: PointerEvent): number {
  const rect = trackEl.value?.getBoundingClientRect();
  return rect ? clampRatio(e.clientX, rect.left, rect.width) : ratioNow();
}

function onPointerDown(e: PointerEvent) {
  trackEl.value?.setPointerCapture(e.pointerId);
  dragging = true;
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
  watch(() => player.volume, () => { if (!dragging) paint(player.volume); });
} else {
  watch(() => player.playing, syncLoop);
  watch(() => [player.currentTime, player.duration] as const, () => { if (!dragging && !raf) paint(ratioNow()); });
}

onMounted(() => {
  syncLoop();
  if (!isVol.value) document.addEventListener('visibilitychange', syncLoop);
});
onUnmounted(() => {
  stopRaf();
  if (!isVol.value) document.removeEventListener('visibilitychange', syncLoop);
});
</script>

<template>
  <div :class="isVol ? 'sb-vol' : ['sb-progress', isDock ? 'sb-dock' : 'sb-bar']">
    <span v-if="!isVol && showTimes" ref="timeCurEl" class="time">0:00</span>
    <div
      ref="trackEl"
      :class="isVol ? 'vol-seek' : 'seek'"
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
      <div ref="thumbEl" class="seek-thumb"></div>
    </div>
    <span v-if="!isVol && showTimes" ref="timeDurEl" class="time">0:00</span>
  </div>
</template>

<style scoped>
/* 根节点类名均带 sb- 前缀，避免 Vue scoped 样式透传误命中父组件 .bar / .dock */
.sb-vol { display: inline-flex; align-items: center; flex-shrink: 0; }
.sb-progress { display: flex; gap: var(--space-3); align-items: center; width: 100%; font-size: 11px; color: var(--muted); }
.sb-progress.sb-dock { font-size: 12px; }
.time { font-variant-numeric: tabular-nums; font-feature-settings: 'tnum' 1; min-width: 36px; text-align: center; opacity: 0.7; }
.sb-progress.sb-dock .time { color: var(--text-secondary); opacity: 1; }
.seek, .vol-seek { position: relative; cursor: pointer; touch-action: none; transition: none; }
.seek { flex: 1; height: 18px; }
.sb-progress.sb-dock .seek { height: 22px; }
.vol-seek { width: 90px; height: 16px; flex-shrink: 0; }
.seek-rail, .seek-fill {
  position: absolute; left: 0; right: 0; top: 50%; height: 3px; margin-top: -1.5px; border-radius: 2px;
  transition: height var(--dur-fast) var(--ease-swift), margin-top var(--dur-fast) var(--ease-swift);
  pointer-events: none;
}
:is(.seek, .vol-seek):is(:hover, :active) :is(.seek-rail, .seek-fill),
.sb-progress.sb-dock :is(.seek-rail, .seek-fill) { height: 4px; margin-top: -2px; }
.seek-rail { background: var(--border-strong); opacity: 0.55; }
.sb-progress.sb-dock .seek-rail { background: color-mix(in srgb, var(--text) 22%, transparent); opacity: 1; }
.seek-fill { right: auto; width: 100%; background: var(--accent); transform: scaleX(0); transform-origin: left center; will-change: transform; }
.vol-seek .seek-fill { background: var(--text); opacity: 0.55; }
.seek-thumb {
  position: absolute; top: 50%; left: 0%; width: 12px; height: 12px; margin: -6px 0 0 -6px; border-radius: 50%;
  background: var(--accent); box-shadow: 0 0 0 2px var(--surface-player-solid);
  transition: opacity var(--dur-fast) var(--ease-swift), transform var(--dur-fast) var(--ease-swift);
  transform: scale(0.65); pointer-events: none; will-change: left, transform, opacity; opacity: 0;
}
.vol-seek .seek-thumb { background: var(--text); }
:is(.seek, .vol-seek):is(:hover, :active, :focus-visible) .seek-thumb { opacity: 1; transform: scale(1); }
.sb-progress.sb-dock .seek-thumb { width: 14px; height: 14px; margin: -7px 0 0 -7px; box-shadow: 0 0 0 2px var(--surface-1); opacity: 1; transform: scale(1); }
.sb-progress.sb-dock .seek:is(:hover, :active, :focus-visible) .seek-thumb { transform: scale(1.16); }
@media (max-width: 700px) {
  .seek, .sb-progress.sb-dock .seek { height: 28px; }
  .seek-thumb { width: 16px; height: 16px; margin: -8px 0 0 -8px; opacity: 1; }
}
</style>
