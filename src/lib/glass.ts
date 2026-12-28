// Liquid Glass 材质档位管理 + 指针光学焦散交互（零空闲开销、零嵌套模糊）
import { ref } from 'vue';

export type GlassMode = 'auto' | 'frosted' | 'solid';

const STORAGE_KEY = 'slimmusic.glassMode';

export const glassMode = ref<GlassMode>('auto');

function readStoredMode(): GlassMode {
  try {
    const v = localStorage.getItem(STORAGE_KEY);
    if (v === 'frosted' || v === 'solid' || v === 'auto') return v;
  } catch {
    /* ignore */
  }
  return 'auto';
}

function supportsBackdropBlur(): boolean {
  if (typeof CSS === 'undefined' || typeof CSS.supports !== 'function') return false;
  return (
    CSS.supports('backdrop-filter', 'blur(1px)') ||
    CSS.supports('-webkit-backdrop-filter', 'blur(1px)')
  );
}

function prefersReducedTransparency(): boolean {
  if (typeof window === 'undefined' || !window.matchMedia) return false;
  return (
    window.matchMedia('(prefers-reduced-transparency: reduce)').matches ||
    window.matchMedia('(prefers-contrast: more)').matches
  );
}

export function applyGlassMode(mode: GlassMode = glassMode.value) {
  glassMode.value = mode;
  try {
    localStorage.setItem(STORAGE_KEY, mode);
  } catch {
    /* ignore */
  }
  if (typeof document === 'undefined') return;
  const effective: 'frosted' | 'solid' =
    mode === 'solid' || !supportsBackdropBlur() || (mode === 'auto' && prefersReducedTransparency())
      ? 'solid'
      : 'frosted';
  document.documentElement.dataset.glass = effective;
}

export function initGlassMode() {
  glassMode.value = readStoredMode();
  applyGlassMode(glassMode.value);
  if (typeof window !== 'undefined' && window.matchMedia) {
    const sync = () => {
      if (glassMode.value === 'auto') applyGlassMode('auto');
    };
    window.matchMedia('(prefers-reduced-transparency: reduce)').addEventListener?.('change', sync);
    window.matchMedia('(prefers-contrast: more)').addEventListener?.('change', sync);
  }
}

/**
 * 为悬浮 Liquid Glass 控件绑定轻量光学焦散追踪（rAF 合帧、离开即停、仅更新 CSS 变量）
 */
export function bindGlassGlint(el: HTMLElement | null): () => void {
  if (!el || typeof window === 'undefined') return () => {};
  let raf = 0;
  let lastX = 24;
  let lastY = 15;
  let lastAngle = 130;

  const commit = () => {
    raf = 0;
    el.style.setProperty('--gx', `${lastX.toFixed(1)}%`);
    el.style.setProperty('--gy', `${lastY.toFixed(1)}%`);
    el.style.setProperty('--rim-angle', `${lastAngle}deg`);
    el.style.setProperty('--glint-op', '0.88');
  };

  const onMove = (e: PointerEvent) => {
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height) return;
    lastX = ((e.clientX - r.left) / r.width) * 100;
    lastY = ((e.clientY - r.top) / r.height) * 100;
    lastAngle = Math.round(90 + (lastX - 50) * 1.45);
    if (!raf) raf = requestAnimationFrame(commit);
  };

  const onLeave = () => {
    if (raf) {
      cancelAnimationFrame(raf);
      raf = 0;
    }
    el.style.setProperty('--glint-op', '0.45');
  };

  el.addEventListener('pointermove', onMove, { passive: true });
  el.addEventListener('pointerleave', onLeave, { passive: true });

  return () => {
    if (raf) cancelAnimationFrame(raf);
    el.removeEventListener('pointermove', onMove);
    el.removeEventListener('pointerleave', onLeave);
  };
}
