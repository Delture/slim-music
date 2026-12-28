// 跨组件轻量 UI 协调状态（移动端滚动折叠浮岛、侧栏折叠等，不落盘、不污染播放核心）
import { ref } from 'vue';

export const dockCollapsed = ref(false);
export const sidebarCollapsed = ref(false);
export const mobileScrolled = ref(false);

let lastScrollTop = 0;
let lastTarget: EventTarget | null = null;

function isMobileViewport(): boolean {
  if (typeof window === 'undefined' || !window.matchMedia) return false;
  return window.matchMedia('(max-width: 700px)').matches;
}

export function resetScrollChrome() {
  dockCollapsed.value = false;
  mobileScrolled.value = false;
  lastScrollTop = 0;
  lastTarget = null;
}

/** 捕获任意内容区纵向滚动，仅在移动端断点驱动 iOS 26 风格底部浮岛折叠/展开 */
export function handleContentScroll(e: Event) {
  const target = e.target;
  if (!(target instanceof HTMLElement)) return;
  if (
    !target.classList.contains('content') &&
    !target.classList.contains('tracks-scroll') &&
    !target.classList.contains('side-scroll') &&
    !target.classList.contains('side')
  ) {
    return;
  }
  if (!isMobileViewport()) {
    if (dockCollapsed.value) dockCollapsed.value = false;
    if (mobileScrolled.value) mobileScrolled.value = false;
    return;
  }

  const st = target.scrollTop;
  if (target !== lastTarget) {
    lastTarget = target;
    lastScrollTop = st;
  }
  mobileScrolled.value = st > 12;

  const delta = st - lastScrollTop;
  if (st > 56 && delta > 6) {
    dockCollapsed.value = true;
  } else if (st < 24 || delta < -14) {
    dockCollapsed.value = false;
  }
  lastScrollTop = st;
}
