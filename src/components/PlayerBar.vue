<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { dialog } from '../lib/dialog';
import {
  current,
  cycleRepeat,
  next,
  player,
  prev,
  setVolume,
  togglePlay,
  toggleShuffle,
} from '../lib/player';
import { coverSrc } from '../lib/format';
import { isLiked, openNowPlaying, session, toggleLike } from '../lib/session';
import { copyPlayLog } from '../lib/playLog';
import { dockCollapsed } from '../lib/uiState';
import { bindOpticalGlass } from '../lib/liquidOptics';
import SourceBadge from './SourceBadge.vue';
import Icon from './Icon.vue';
import SeekBar from './SeekBar.vue';

const t = computed(() => current());
const badCover = ref<string | null>(null);
const repeatLabel = computed(
  () => ({ off: '不循环', all: '列表循环', one: '单曲循环' })[player.repeat],
);
const volumeIcon = computed(() => (player.volume <= 0.001 ? 'volume-mute' : 'volume'));
const volPopoverOpen = ref(false);
const volBtnEl = ref<HTMLElement | null>(null);
const capsuleEl = ref<HTMLElement | null>(null);
const volPopPos = ref({ right: 16, bottom: 82 });
let lastNonZeroVol = 0.8;

const mobileProgressEl = ref<HTMLElement | null>(null);
let mobileRaf = 0;
let unbindGlass: (() => void) | null = null;

function toggleMute() {
  if (player.volume > 0.001) {
    lastNonZeroVol = player.volume;
    setVolume(0);
  } else {
    setVolume(lastNonZeroVol > 0.01 ? lastNonZeroVol : 0.8);
  }
}

function onVolumeClick() {
  if (window.innerWidth <= 960) {
    if (!volPopoverOpen.value && volBtnEl.value) {
      const r = volBtnEl.value.getBoundingClientRect();
      volPopPos.value = {
        right: Math.max(12, Math.round(window.innerWidth - r.right)),
        bottom: Math.round(window.innerHeight - r.top + 12),
      };
    }
    volPopoverOpen.value = !volPopoverOpen.value;
    return;
  }
  toggleMute();
}

function closeVolPopover() {
  volPopoverOpen.value = false;
}

function openNp() {
  if (t.value) openNowPlaying();
}

async function onLike() {
  const id = t.value?.ncmId;
  if (id == null || !session.profile) return;
  try {
    await toggleLike(id);
  } catch (err) {
    void dialog.alert(String(err));
  }
}

async function onCopyErrorLog() {
  const ok = await copyPlayLog();
  void dialog.info(ok ? '已复制播放诊断日志，可发给开发者' : '暂无日志');
}

function paintMobileHairline() {
  const el = mobileProgressEl.value;
  if (!el) return;
  const d = player.duration;
  const r = d > 0 && Number.isFinite(d) ? Math.min(1, Math.max(0, player.currentTime / d)) : 0;
  el.style.transform = `scaleX(${r})`;
}

function syncMobileProgressLoop() {
  paintMobileHairline();
  const active =
    player.playing &&
    !session.nowPlaying &&
    !dockCollapsed.value &&
    !(typeof document !== 'undefined' && document.hidden) &&
    window.innerWidth <= 700;
  if (active) {
    if (!mobileRaf) {
      const step = () => {
        mobileRaf = 0;
        paintMobileHairline();
        if (player.playing && !session.nowPlaying && !dockCollapsed.value && !document.hidden) {
          mobileRaf = requestAnimationFrame(step);
        }
      };
      mobileRaf = requestAnimationFrame(step);
    }
  } else if (mobileRaf) {
    cancelAnimationFrame(mobileRaf);
    mobileRaf = 0;
  }
}

watch(() => [player.playing, session.nowPlaying, dockCollapsed.value] as const, syncMobileProgressLoop);
watch(() => [player.currentTime, player.duration] as const, () => {
  if (!mobileRaf) paintMobileHairline();
});

onMounted(() => {
  unbindGlass = bindOpticalGlass(capsuleEl.value, {
    strength: 12,
    dispersion: 0.04,
    rimIntensity: 1.05,
    interactivePress: true,
  });
  window.addEventListener('pointerdown', closeVolPopover);
  document.addEventListener('visibilitychange', syncMobileProgressLoop);
  syncMobileProgressLoop();
});

onUnmounted(() => {
  unbindGlass?.();
  unbindGlass = null;
  if (mobileRaf) cancelAnimationFrame(mobileRaf);
  window.removeEventListener('pointerdown', closeVolPopover);
  document.removeEventListener('visibilitychange', syncMobileProgressLoop);
});
</script>

<template>
  <footer
    class="sm-player-wrap"
    :class="{ 'is-collapsed': dockCollapsed }"
  >
    <div
      ref="capsuleEl"
      class="sm-player-capsule lg-glass"
      role="region"
      aria-label="播放控制"
    >
      <!-- Left: Concentric Cover with corner source mark + Unobstructed Title/Artist -->
      <div class="dp-now" title="打开播放页" @click="openNp">
        <div class="dp-cover-wrap">
          <img
            v-if="t?.cover && badCover !== t.cover"
            :src="coverSrc(t.cover, '120y120')"
            class="dp-cover"
            loading="lazy"
            decoding="async"
            alt=""
            @error="badCover = t.cover"
          />
          <div v-else class="dp-cover dp-cover-ph"><Icon name="music" :size="16" /></div>
          <SourceBadge v-if="t" :source="t.source" variant="corner" />
        </div>
        <div v-if="t" class="dp-info">
          <div class="dp-title" :title="t.title">{{ t.title }}</div>
          <div class="dp-sub" :title="t.artists.join(' / ') || '未知歌手'">
            {{ t.artists.join(' / ') || '未知歌手' }}
          </div>
        </div>
        <div v-else class="dp-info">
          <div class="dp-title dp-idle">未在播放</div>
        </div>
      </div>

      <!-- Center: Dead-center Transport + Compact Integrated Scrubber (Desktop) / Play + Next (Mobile) -->
      <div class="dp-center">
        <div class="dp-ctrls">
          <button
            type="button"
            class="dp-btn dp-opt"
            :class="{ on: player.shuffle }"
            title="随机播放"
            aria-label="随机播放"
            @click.stop="toggleShuffle"
          >
            <Icon name="shuffle" :size="14" />
          </button>
          <button
            type="button"
            class="dp-btn dp-prev"
            title="上一首"
            aria-label="上一首"
            @click.stop="prev"
          >
            <Icon name="previous" :size="15" />
          </button>
          <button
            type="button"
            class="dp-btn dp-play"
            :title="player.playing ? '暂停' : '播放'"
            :aria-label="player.playing ? '暂停' : '播放'"
            @click.stop="togglePlay"
          >
            <Icon
              :name="player.playing ? 'pause' : 'play'"
              :size="player.playing ? 18 : 20"
              :class="{ 'play-icon': !player.playing }"
            />
          </button>
          <button
            type="button"
            class="dp-btn dp-next"
            title="下一首"
            aria-label="下一首"
            @click.stop="next()"
          >
            <Icon name="next" :size="15" />
          </button>
          <button
            type="button"
            class="dp-btn dp-opt"
            :class="{ on: player.repeat !== 'off' }"
            :title="repeatLabel"
            :aria-label="repeatLabel"
            @click.stop="cycleRepeat"
          >
            <Icon :name="player.repeat === 'one' ? 'repeat-1' : 'repeat'" :size="14" />
          </button>
        </div>

        <SeekBar class="dp-bar-progress" mode="progress" variant="bar" />
      </div>

      <!-- Right (Desktop): Like + Volume + Queue -->
      <div class="dp-right" @pointerdown.stop>
        <button
          v-if="t?.source === 'netease' && session.profile"
          type="button"
          class="dp-btn dp-heart"
          :class="{ on: isLiked(t.ncmId) }"
          :title="isLiked(t.ncmId) ? '取消喜欢' : '喜欢'"
          :aria-label="isLiked(t.ncmId) ? '取消喜欢' : '喜欢'"
          @click.stop="onLike"
        >
          <Icon :name="isLiked(t.ncmId) ? 'heart-solid' : 'heart'" :size="15" />
        </button>

        <div class="dp-vol">
          <button
            ref="volBtnEl"
            type="button"
            class="dp-btn dp-mute"
            :title="player.volume <= 0.001 ? '取消静音' : '静音'"
            :aria-label="player.volume <= 0.001 ? '取消静音' : '静音'"
            @click.stop="onVolumeClick"
          >
            <Icon :name="volumeIcon" :size="15" />
          </button>
          <SeekBar class="dp-vol-inline" mode="volume" :show-times="false" />
        </div>

        <span v-if="player.queue.length" class="dp-queue">
          {{ player.pos + 1 }}/{{ player.queue.length }}
        </span>

        <!-- Narrow Desktop (<= 960px) Floating Glass Volume Popover -->
        <Teleport to="body">
          <Transition name="sm-pop">
            <div
              v-if="volPopoverOpen"
              class="dp-vol-pop lg-glass lg-glass--strong"
              :style="{ right: volPopPos.right + 'px', bottom: volPopPos.bottom + 'px' }"
              @pointerdown.stop
            >
              <button
                type="button"
                class="dp-btn"
                :title="player.volume <= 0.001 ? '取消静音' : '静音'"
                @click.stop="toggleMute"
              >
                <Icon :name="volumeIcon" :size="15" />
              </button>
              <SeekBar mode="volume" :show-times="false" />
            </div>
          </Transition>
        </Teleport>
      </div>

      <!-- Mobile 2px GPU Hairline Progress Track -->
      <div class="dp-mobile-progress" aria-hidden="true">
        <div ref="mobileProgressEl" class="dp-mobile-progress-fill"></div>
      </div>
    </div>

    <div
      v-if="player.error"
      class="dp-err-pill lg-glass lg-glass--strong"
      title="点击复制诊断日志"
      role="button"
      @click.stop="onCopyErrorLog"
    >
      {{ player.error }}
    </div>
  </footer>
</template>

<style scoped>
/* Desktop: Sleek 56px Full-Pill Liquid Glass Floating Bar centered in main stage */
.sm-player-wrap {
  position: fixed;
  left: var(--sidebar-offset, 212px);
  right: 0;
  bottom: 14px;
  z-index: 30;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 6px;
  padding: 0 18px;
  pointer-events: none;
  transition: left 260ms var(--ease-swift);
}

.sm-player-capsule {
  pointer-events: auto;
  position: relative;
  width: min(820px, 100%);
  height: 56px;
  min-height: 56px;
  border-radius: var(--radius-pill);
  /* Left inset 14px + 36px cover (r=8px) -> 8.34px uniform radial clearance inside 56px pill (R=28px) */
  padding: 6px 18px 6px 14px;
  display: grid;
  grid-template-columns: minmax(0, 1fr) minmax(248px, 340px) minmax(0, 1fr);
  column-gap: 14px;
  align-items: center;
  overflow: hidden;
}

.dp-now {
  display: flex;
  align-items: center;
  gap: 10px;
  min-width: 0;
  cursor: pointer;
  border-radius: var(--radius-pill);
  padding: 0;
}

.dp-cover-wrap {
  position: relative;
  width: 36px;
  height: 36px;
  flex-shrink: 0;
}

.dp-cover {
  width: 100%;
  height: 100%;
  border-radius: 8px;
  object-fit: cover;
  display: block;
  border: 0.5px solid var(--border-strong);
  box-shadow: 0 2px 6px rgba(0, 0, 0, 0.22);
}

.dp-cover-ph {
  display: grid;
  place-items: center;
  background: var(--fill-secondary);
  color: var(--muted);
}

.dp-info {
  flex: 1 1 0;
  min-width: 0;
}

.dp-title {
  font-size: 13.5px;
  font-weight: 600;
  letter-spacing: -0.015em;
  line-height: 1.25;
  color: var(--text);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.dp-idle {
  color: var(--muted);
  font-weight: 500;
}

.dp-sub {
  font-size: 11.5px;
  line-height: 1.25;
  color: var(--text-secondary);
  margin-top: 1px;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.dp-center {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 1px;
  min-width: 0;
  width: 100%;
}

.dp-ctrls {
  display: flex;
  align-items: center;
  gap: 4px;
}

.dp-btn {
  width: 28px;
  min-width: 28px;
  height: 28px;
  min-height: 28px;
  padding: 0;
  border: 0;
  border-radius: 50%;
  background: transparent;
  box-shadow: none;
  color: var(--text-secondary);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  line-height: 0;
  transition:
    background var(--dur-fast) var(--ease-swift),
    color var(--dur-fast) var(--ease-swift),
    transform var(--dur-fast) var(--ease-swift);
}

@media (hover: hover) and (pointer: fine) {
  .dp-btn:hover {
    background: var(--lg-lens-fill);
    color: var(--text);
  }
}

.dp-btn:active {
  transform: scale(0.9);
}

.dp-btn.on {
  color: var(--accent);
}

/* 播放/暂停键无背景填充色，仅保留清晰图标与悬停轻反馈 */
.dp-play {
  width: 32px;
  min-width: 32px;
  height: 28px;
  min-height: 28px;
  background: transparent;
  color: var(--text);
}
@media (hover: hover) and (pointer: fine) {
  .dp-play:hover {
    background: var(--lg-lens-fill);
    color: var(--text);
  }
}

.dp-bar-progress {
  width: 100%;
}

.dp-bar-progress :deep(.time:first-child) {
  text-align: left;
  min-width: 28px;
}

.dp-bar-progress :deep(.time:last-child) {
  text-align: right;
  min-width: 28px;
}

.dp-err-pill {
  pointer-events: auto;
  max-width: min(560px, 100%);
  padding: 4px 12px;
  border-radius: var(--radius-pill);
  color: var(--btn-danger-fg);
  font-size: 11px;
  cursor: pointer;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.dp-right {
  justify-self: end;
  position: relative;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
  flex-shrink: 0;
}

.dp-vol {
  display: flex;
  align-items: center;
  gap: 4px;
}

.dp-queue {
  font-size: 11px;
  color: var(--muted);
  font-variant-numeric: tabular-nums;
  min-width: 32px;
  text-align: right;
  white-space: nowrap;
  flex-shrink: 0;
}

.dp-vol-pop {
  position: fixed;
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 14px 6px 8px;
  border-radius: 999px;
  z-index: 9100;
}

.dp-mobile-progress {
  display: none;
}

/* Narrow desktop (701px–960px): fold inline volume bar into popover so title & controls NEVER clip */
@media (max-width: 960px) and (min-width: 701px) {
  .sm-player-capsule {
    grid-template-columns: minmax(0, 1fr) minmax(204px, 270px) minmax(0, 1fr);
    column-gap: 10px;
    padding: 6px 14px 6px 14px;
  }
  .dp-now {
    gap: 8px;
  }
  .dp-vol-inline,
  .dp-queue {
    display: none;
  }
}

/* Mobile (<= 700px): Sleek 50px Floating Liquid Glass Mini Player Pill above 4-Tab Pill */
@media (max-width: 700px) {
  .sm-player-wrap {
    left: calc(12px + env(safe-area-inset-left, 0px)) !important;
    right: calc(12px + env(safe-area-inset-right, 0px));
    bottom: calc(74px + env(safe-area-inset-bottom, 0px));
    padding: 0;
    transition:
      transform 320ms var(--ease-swift),
      opacity 220ms ease;
  }

  .sm-player-wrap.is-collapsed {
    opacity: 0;
    transform: translateY(20px) scale(0.93);
    pointer-events: none;
  }
  .sm-player-wrap.is-collapsed .sm-player-capsule {
    pointer-events: none;
  }

  .sm-player-capsule {
    width: 100%;
    height: 50px;
    min-height: 50px;
    border-radius: var(--radius-pill);
    /* Left inset 14px + 34px cover (r=8px) -> 7.51px radial clearance inside 50px pill (R=25px) */
    padding: 0 8px 0 14px;
    display: flex;
    align-items: center;
    gap: 10px;
    overflow: hidden;
  }

  .dp-now {
    flex: 1 1 0;
    min-width: 0;
    border-radius: var(--radius-pill);
    padding: 0;
    gap: 10px;
  }

  .dp-cover-wrap {
    width: 34px;
    height: 34px;
  }

  .dp-center {
    flex-direction: row;
    flex-shrink: 0;
    width: auto;
  }

  .dp-ctrls {
    gap: 2px;
  }

  .dp-opt,
  .dp-prev,
  .dp-bar-progress,
  .dp-right {
    display: none;
  }

  .dp-play,
  .dp-next {
    width: 38px;
    min-width: 38px;
    height: 42px;
    min-height: 42px;
    background: transparent;
    color: var(--text);
  }

  .dp-mobile-progress {
    display: block;
    position: absolute;
    left: 26px;
    right: 26px;
    bottom: 0;
    height: 2px;
    border-radius: 999px;
    background: rgba(128, 128, 136, 0.22);
    overflow: hidden;
    pointer-events: none;
  }

  .dp-mobile-progress-fill {
    width: 100%;
    height: 100%;
    background: var(--accent);
    transform-origin: left center;
    transform: scaleX(0);
  }
}
</style>
