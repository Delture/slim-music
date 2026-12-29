<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, type Component } from 'vue';
import { closeNowPlaying, initSession, session } from './lib/session';
import { dialogState } from './lib/dialog';
import { togglePlay } from './lib/player';
import { bindTrayBridge } from './lib/tray';
import { coverSrc } from './lib/format';
import { bindGlassGlint } from './lib/glass';
import { handleContentScroll, mobileScrolled, resetScrollChrome, sidebarCollapsed } from './lib/uiState';
import PlayerBar from './components/PlayerBar.vue';
import MobileDock from './components/MobileDock.vue';
import Icon from './components/Icon.vue';
import DailyView from './views/DailyView.vue';
import SearchView from './views/SearchView.vue';
import PlaylistsView from './views/PlaylistsView.vue';
import LocalPlaylistsView from './views/LocalPlaylistsView.vue';
import LocalView from './views/LocalView.vue';
import SettingsView from './views/SettingsView.vue';
import NowPlayingView from './views/NowPlayingView.vue';
import UpdatePrompt from './components/UpdatePrompt.vue';
import AppDialog from './components/AppDialog.vue';
import { checkUpdate } from './lib/updater';

const pages: { key: string; label: string; icon: string; view: Component; inSidebar?: boolean }[] = [
  { key: 'daily', label: '每日推荐', icon: 'calendar', view: DailyView, inSidebar: true },
  { key: 'search', label: '搜索', icon: 'search', view: SearchView, inSidebar: true },
  { key: 'playlists', label: '我的歌单', icon: 'list', view: PlaylistsView, inSidebar: true },
  { key: 'localPlaylists', label: '播放列表', icon: 'music', view: LocalPlaylistsView, inSidebar: true },
  { key: 'local', label: '本地音乐', icon: 'folder', view: LocalView, inSidebar: true },
  { key: 'settings', label: '设置', icon: 'settings', view: SettingsView, inSidebar: false },
];

const sidebarPages = pages.filter((p) => p.inSidebar);
const page = ref('daily');
const prevPage = ref('daily');
const ready = ref(false);
const desktopNavEl = ref<HTMLElement | null>(null);
const navLensLifted = ref(false);
let navLiftTimer = 0;
let unbindNavGlint: (() => void) | null = null;

const activeSidebarIdx = computed(() => sidebarPages.findIndex((p) => p.key === page.value));
const navLensStyle = computed(() => {
  const idx = activeSidebarIdx.value;
  if (idx < 0) return { opacity: '0' };
  const y = idx * 40; // 38px item + 2px gap
  const scale = navLensLifted.value ? ' scale(1.03, 1.09)' : '';
  return {
    opacity: '1',
    transform: `translate3d(0, ${y}px, 0)${scale}`,
  };
});

const activeMeta = computed(() => pages.find((p) => p.key === page.value) ?? pages[0]);
const activeView = computed(() => activeMeta.value.view);
/** Cache key: page only. Do NOT fold profile id in — that remounts mid-transition and flashes. */
const viewKey = computed(() => page.value);

const isSplit = computed(
  () => page.value === 'playlists' || page.value === 'localPlaylists' || page.value === 'local',
);

const avatarInitial = computed(() => {
  const nick = session.profile?.nickname?.trim();
  return nick ? nick.slice(0, 1).toUpperCase() : 'S';
});

function go(key: string) {
  if (page.value === key) {
    closeNowPlaying();
    return;
  }
  if (key === 'settings' && page.value !== 'settings') {
    prevPage.value = page.value;
  }
  if (sidebarPages.some((p) => p.key === key)) {
    navLensLifted.value = true;
    window.clearTimeout(navLiftTimer);
    navLiftTimer = window.setTimeout(() => {
      navLensLifted.value = false;
    }, 260);
  }
  page.value = key;
  resetScrollChrome();
  closeNowPlaying();
}

function exitSettings() {
  go(prevPage.value === 'settings' ? 'daily' : prevPage.value);
}

function isEditableTarget(el: EventTarget | null): boolean {
  if (!(el instanceof HTMLElement)) return false;
  if (el.isContentEditable) return true;
  const tag = el.tagName;
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || tag === 'BUTTON';
}

function onGlobalKey(e: KeyboardEvent) {
  if (e.isComposing || dialogState.open) return;

  if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey) {
    const k = e.key.toLowerCase();
    if (k === 'b') {
      e.preventDefault();
      sidebarCollapsed.value = !sidebarCollapsed.value;
      return;
    }
    if (k === 'f') {
      e.preventDefault();
      go('search');
      return;
    }
    if (k === ',') {
      e.preventDefault();
      go('settings');
      return;
    }
  }

  if (e.code !== 'Space' || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
  if (isEditableTarget(e.target)) return;
  e.preventDefault();
  togglePlay();
}

onMounted(async () => {
  window.addEventListener('keydown', onGlobalKey);
  unbindNavGlint = bindGlassGlint(desktopNavEl.value);
  await Promise.all([
    initSession().catch(console.error),
    bindTrayBridge().catch(console.error),
  ]);
  ready.value = true;
  setTimeout(() => checkUpdate(true), 3000);
});

onUnmounted(() => {
  window.removeEventListener('keydown', onGlobalKey);
  window.clearTimeout(navLiftTimer);
  unbindNavGlint?.();
});
</script>

<template>
  <div
    class="app"
    :class="{
      'np-open': session.nowPlaying,
      'split-main': isSplit,
      'sidebar-collapsed': sidebarCollapsed,
    }"
  >
    <!-- Desktop: Floating Crystal Liquid Glass Sidebar -->
    <aside
      ref="desktopNavEl"
      class="desktop-nav lg-glass lg-glass--sidebar"
      :class="{ collapsed: sidebarCollapsed }"
      aria-label="主导航"
    >
      <div class="desktop-nav-top">
        <button
          type="button"
          class="desktop-nav-collapse"
          :title="sidebarCollapsed ? '展开侧栏 (Ctrl/⌘+B)' : '收起侧栏 (Ctrl/⌘+B)'"
          :aria-label="sidebarCollapsed ? '展开侧栏' : '收起侧栏'"
          @click="sidebarCollapsed = !sidebarCollapsed"
        >
          <Icon name="sidebar" :size="16" />
        </button>
      </div>

      <nav class="desktop-nav-list">
        <div
          class="desktop-nav-lens"
          :class="{ lifted: navLensLifted }"
          :style="navLensStyle"
          aria-hidden="true"
        ></div>
        <button
          v-for="p in sidebarPages"
          :key="p.key"
          type="button"
          class="nav-item"
          :class="{ on: page === p.key }"
          :title="sidebarCollapsed ? p.label : undefined"
          @click="go(p.key)"
        >
          <Icon :name="p.icon" :size="17" />
          <span class="nav-label">{{ p.label }}</span>
        </button>
      </nav>

      <!-- Desktop Bottom-Left Avatar -> Direct entry to Settings View -->
      <button
        type="button"
        class="nav-user-btn"
        :class="{ on: page === 'settings' }"
        title="进入设置"
        aria-label="进入设置"
        @click="go('settings')"
      >
        <img
          v-if="session.profile?.avatar"
          :src="coverSrc(session.profile.avatar, '80y80')"
          class="nav-avatar"
          alt=""
        />
        <span v-else class="nav-avatar" aria-hidden="true">{{ avatarInitial }}</span>
        <div class="nav-user-meta">
          <div class="nav-user-name">{{ session.profile ? session.profile.nickname : '未登录' }}</div>
          <div class="nav-user-sub">偏好与设置</div>
        </div>
      </button>
    </aside>

    <!-- Mobile: Clean Top Header Bar with Top-Right Avatar -> Direct entry to Settings -->
    <header class="mobile-topbar" :class="{ scrolled: mobileScrolled }">
      <div class="mobile-topbar-left">
        <button
          v-if="page === 'settings'"
          type="button"
          class="mobile-back-pill"
          @click="exitSettings"
        >
          <Icon name="chevron-left" :size="15" />
          <span>返回</span>
        </button>
        <span class="mobile-topbar-title">{{ activeMeta.label }}</span>
      </div>

      <button
        type="button"
        class="mobile-avatar-btn"
        :class="{ on: page === 'settings' }"
        aria-label="进入设置"
        title="进入设置"
        @click="page === 'settings' ? exitSettings() : go('settings')"
      >
        <img
          v-if="session.profile?.avatar"
          :src="coverSrc(session.profile.avatar, '80y80')"
          class="nav-avatar"
          alt=""
        />
        <span v-else class="nav-avatar" aria-hidden="true">{{ avatarInitial }}</span>
      </button>
    </header>

    <!-- Full-Bleed Edge-to-Edge Content Stage (Zero nested panel boxes) -->
    <div class="main-col" @scroll.capture="handleContentScroll">
      <main class="content">
        <Transition v-if="ready" name="page-swap" mode="out-in">
          <KeepAlive>
            <component :is="activeView" :key="viewKey" />
          </KeepAlive>
        </Transition>
      </main>
    </div>

    <PlayerBar class="player" />
    <MobileDock class="mobile-dock-mount" :page="page" @navigate="go" />
    <UpdatePrompt />
    <AppDialog />

    <Transition name="np">
      <NowPlayingView v-if="session.nowPlaying" />
    </Transition>
  </div>
</template>

<style>
.page-swap-enter-active {
  transition:
    opacity var(--dur) var(--ease-enter),
    transform var(--dur) var(--ease-enter);
}
.page-swap-leave-active {
  transition:
    opacity 120ms var(--ease-out),
    transform 120ms var(--ease-out);
}
.page-swap-enter-from {
  opacity: 0;
  transform: translateY(6px);
}
.page-swap-leave-to {
  opacity: 0;
  transform: translateY(-4px);
}

.np-enter-active {
  animation: sm-slide-up var(--dur-slow) var(--ease-enter);
}
.np-leave-active {
  animation: sm-slide-up var(--dur) var(--ease-out) reverse;
}
</style>
