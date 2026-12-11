<script setup lang="ts">
import { dialog } from '../lib/dialog';
import { computed, ref } from 'vue';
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
import SourceBadge from './SourceBadge.vue';
import Icon from './Icon.vue';
import SeekBar from './SeekBar.vue';
import { copyPlayLog } from '../lib/playLog';

const t = computed(() => current());
/** 封面加载失败的地址：显示占位图标而不是破图 */
const badCover = ref<string | null>(null);
const repeatLabel = computed(
  () => ({ off: '不循环', all: '列表循环', one: '单曲循环' })[player.repeat],
);
const volumePct = computed(() => Math.round(player.volume * 100));
const volumeIcon = computed(() => (player.volume <= 0.001 ? 'volume-mute' : 'volume'));
let lastNonZeroVol = 0.8;

function toggleMute() {
  if (player.volume > 0.001) {
    lastNonZeroVol = player.volume;
    setVolume(0);
  } else {
    setVolume(lastNonZeroVol > 0.01 ? lastNonZeroVol : 0.8);
  }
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
</script>

<template>
  <footer class="bar">
    <div class="now" title="打开播放页" @click="openNp">
      <img
        v-if="t?.cover && badCover !== t.cover"
        :src="coverSrc(t.cover, '80y80')"
        class="cover"
        loading="lazy"
        decoding="async"
        @error="badCover = t.cover"
      />
      <div v-else class="cover ph"><Icon name="music" :size="18" /></div>
      <div v-if="t" class="info">
        <div class="title">
          <span class="title-text">{{ t.title }}</span>
          <SourceBadge :source="t.source" />
        </div>
        <div class="sub">{{ t.artists.join(' / ') || '未知歌手' }}</div>
      </div>
      <div v-else class="info"><div class="sub">未在播放</div></div>
      <button
        v-if="t?.source === 'netease' && session.profile"
        class="heart"
        :class="{ on: isLiked(t.ncmId) }"
        :title="isLiked(t.ncmId) ? '取消喜欢' : '喜欢'"
        @click.stop="onLike"
      >
        <Icon :name="isLiked(t.ncmId) ? 'heart-solid' : 'heart'" :size="16" />
      </button>
    </div>

    <div class="center">
      <div class="ctrls">
        <button class="opt" :class="{ on: player.shuffle }" title="随机" @click="toggleShuffle">
          <Icon name="shuffle" :size="15" />
        </button>
        <button title="上一首" @click="prev"><Icon name="previous" :size="16" /></button>
        <button class="big" :title="player.playing ? '暂停' : '播放'" @click="togglePlay">
          <Icon
            :name="player.playing ? 'pause' : 'play'"
            :size="player.playing ? 20 : 22"
            :class="{ 'play-icon': !player.playing }"
          />
        </button>
        <button title="下一首" @click="next()"><Icon name="next" :size="16" /></button>
        <button
          class="opt"
          :class="{ on: player.repeat !== 'off' }"
          :title="repeatLabel"
          @click="cycleRepeat"
        >
          <Icon :name="player.repeat === 'one' ? 'repeat-1' : 'repeat'" :size="15" />
        </button>
      </div>
      <SeekBar class="bar-progress" mode="progress" variant="bar" />
      <div v-if="player.error" class="err" title="点击复制诊断日志" role="button" @click="onCopyErrorLog">{{ player.error }}</div>
    </div>

    <div class="vol">
      <button
        type="button"
        class="mute-btn"
        :title="player.volume <= 0.001 ? '取消静音' : '静音'"
        :aria-label="player.volume <= 0.001 ? '取消静音' : '静音'"
        @click="toggleMute"
      >
        <Icon :name="volumeIcon" :size="15" />
      </button>
      <SeekBar mode="volume" :show-times="false" />
      <span class="pct">{{ volumePct }}%</span>
      <span class="sub queue">{{
        player.queue.length ? `${player.pos + 1}/${player.queue.length}` : ''
      }}</span>
    </div>
  </footer>
</template>

<style scoped>
.bar {
  display: grid;
  grid-template-columns: 1fr 1.4fr 1fr;
  align-items: center;
  gap: var(--space-4);
  padding: var(--space-2) var(--space-5);
  min-height: 72px;
  /* App mounts <PlayerBar class="player" /> on THIS root. Scoped .bar rules
     beat global .player, so chrome must live here — otherwise the bar goes
     flat (transparent / no shadow) and the layout feels top-heavy. */
  background: var(--panel-bg);
  background-color: var(--panel-bg);
  -webkit-backdrop-filter: none;
  backdrop-filter: none;
  border: var(--panel-border);
  border-radius: var(--panel-radius);
  box-shadow: var(--panel-shadow);
  overflow: hidden;
  isolation: isolate;
  z-index: 20;
}
.now {
  display: flex;
  gap: 12px;
  align-items: center;
  min-width: 0;
  cursor: pointer;
  border-radius: var(--radius-md);
  padding: 4px 6px;
  transition: background var(--dur-fast) var(--ease-swift);
}
.now:hover {
  background: var(--fill-secondary);
}
.cover {
  width: 52px;
  height: 52px;
  border-radius: var(--radius);
  object-fit: cover;
  transition: transform var(--dur) var(--ease-swift);
  box-shadow: var(--shadow-cover);
  border: 0.5px solid rgba(0, 0, 0, 0.06);
}
.now:hover .cover {
  transform: scale(1.03);
}
.ph {
  display: grid;
  place-items: center;
  background: var(--fill-secondary);
  color: var(--muted);
  box-shadow: none;
}
.info {
  min-width: 0;
  flex: 1;
}
.title,
.sub {
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.title {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
  font-size: 15px;
  font-weight: 600;
  letter-spacing: -0.015em;
  opacity: 0.92;
}
.title-text {
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
  min-width: 0;
}
.sub {
  color: var(--text-secondary);
  font-size: 12px;
  margin-top: 2px;
  opacity: 0.85;
}
.heart {
  background: none;
  border: 0;
  color: var(--muted);
  cursor: pointer;
  line-height: 0;
  border-radius: var(--btn-radius);
  width: var(--icon-btn);
  min-width: var(--icon-btn);
  height: var(--icon-btn);
  min-height: var(--icon-btn);
  padding: 0;
  transition: color var(--dur-fast) var(--ease-swift), background var(--dur-fast) var(--ease-swift);
}
.heart:hover { background: var(--hover); color: var(--text); }
.heart.on { color: var(--accent); }
.center {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: var(--space-1);
}
.ctrls {
  display: flex;
  align-items: center;
  gap: var(--space-1);
}
.ctrls button {
  background: none;
  border: 0;
  color: inherit;
  cursor: pointer;
  opacity: 0.72;
  border-radius: var(--btn-radius);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  line-height: 0;
  width: var(--icon-btn);
  min-width: var(--icon-btn);
  height: var(--icon-btn);
  min-height: var(--icon-btn);
  padding: 0;
  transition: background var(--dur-fast) var(--ease-swift), opacity var(--dur-fast) var(--ease-swift), transform var(--dur-fast) var(--ease-swift), color var(--dur-fast) var(--ease-swift);
}
.ctrls button:hover {
  opacity: 1;
  background: var(--fill-secondary);
}
.ctrls button:active {
  transform: scale(0.9);
}
.ctrls button:active :deep(.icon) {
  animation: icon-pop var(--dur-fast) var(--ease-swift);
}
.ctrls button.on {
  opacity: 1;
  color: var(--accent);
}
.ctrls .big {
  opacity: 1;
  color: var(--text);
  background: transparent;
  border-radius: var(--btn-radius);
}
.ctrls .big :deep(svg),
.ctrls .big > * {
  display: block;
  color: inherit;
}
.ctrls .big .play-icon {
  transform: translateX(var(--play-optical-x));
}
.ctrls .big:hover {
  background: var(--fill-secondary);
  opacity: 1;
}
.err {
  color: #c62f2f;
  font-size: 12px;
  cursor: pointer;
  text-decoration: underline dotted;
  text-underline-offset: 2px;
}
.err:hover { opacity: 0.85; }
.vol {
  display: flex;
  gap: var(--space-2);
  align-items: center;
  justify-content: flex-end;
  color: var(--muted);
  min-width: 0;
}
.mute-btn {
  width: 28px;
  min-width: 28px;
  height: 28px;
  min-height: 28px;
  padding: 0;
  border: 0;
  border-radius: var(--radius);
  background: transparent;
  color: var(--muted);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  line-height: 0;
}
.mute-btn:hover {
  background: var(--fill-secondary);
  color: var(--text);
}
.pct {
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  min-width: 36px;
  text-align: right;
  color: var(--muted);
}
.queue {
  min-width: 40px;
  text-align: right;
  font-size: 12px;
}

/* 手机：底部迷你播放条 */
@media (max-width: 700px) {
  .bar {
    grid-template-columns: minmax(0, 1fr) auto;
    gap: 8px;
    padding: 8px 10px;
    min-height: 64px;
  }
  .vol,
  .center .bar-progress,
  .ctrls .opt,
  .err {
    display: none;
  }
  .cover { width: 44px; height: 44px; }
  .heart { padding: 10px; min-width: 44px; min-height: 44px; }
  .ctrls button,
  .ctrls .big { min-width: 44px; min-height: 44px; }
}
</style>
