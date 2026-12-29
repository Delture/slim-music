// Liquid Glass 材质档位管理（无光标高光、支持系统减少透明度/高对比度自动降级）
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
