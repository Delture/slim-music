import { isTauri } from '@tauri-apps/api/core';
import { isAndroid, nativeCall } from './native';

export type ThemeAppearance = 'system' | 'light' | 'dark';
export type AccentId = 'red' | 'terracotta';

export const ACCENT_COLORS: Record<AccentId, string> = {
  red: '#ec4141',
  terracotta: '#d97757',
};

export const ACCENT_LABELS: Record<AccentId, string> = {
  red: '网易云红',
  terracotta: '陶土橙',
};

export const THEME_LABELS: Record<ThemeAppearance, string> = {
  system: '跟随系统',
  light: '浅色',
  dark: '深色',
};

let media: MediaQueryList | null = null;
let mediaHandler: ((e: MediaQueryListEvent) => void) | null = null;
let systemBarUpdate = Promise.resolve();
let appliedSystemBarTheme: string | undefined;

function resolvedTheme(appearance: ThemeAppearance): 'light' | 'dark' {
  if (appearance === 'light' || appearance === 'dark') return appearance;
  if (typeof window !== 'undefined' && window.matchMedia) {
    return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }
  return 'light';
}

function applyResolvedTheme(appearance: ThemeAppearance) {
  const root = document.documentElement;
  root.dataset.theme = resolvedTheme(appearance);
  if (isAndroid && isTauri()) {
    // 原生调用串行执行，每次读取最新外观，避免快速切换后系统栏颜色落后。
    systemBarUpdate = systemBarUpdate
      .then(async () => {
        const theme = root.dataset.theme;
        if (theme === appliedSystemBarTheme) return;
        const background = getComputedStyle(root).getPropertyValue('--bg-window').trim();
        await nativeCall('setSystemBarTheme', { background, light: theme === 'light' });
        appliedSystemBarTheme = theme;
      })
      .catch((e) => console.warn('同步 Android 系统栏主题失败', e));
  }
}

function bindSystemListener(appearance: ThemeAppearance) {
  if (typeof window === 'undefined' || !window.matchMedia) return;
  if (media && mediaHandler) {
    media.removeEventListener('change', mediaHandler);
    media = null;
    mediaHandler = null;
  }
  if (appearance !== 'system') return;
  media = window.matchMedia('(prefers-color-scheme: dark)');
  mediaHandler = () => applyResolvedTheme('system');
  media.addEventListener('change', mediaHandler);
}

/** 根据设置应用到 documentElement；可在 settings 加载前用默认值调用。 */
export function applyTheme(opts: {
  themeAppearance?: ThemeAppearance | string | null;
  accent?: AccentId | string | null;
}) {
  const appearance = normalizeAppearance(opts.themeAppearance);
  const accent = normalizeAccent(opts.accent);
  const root = document.documentElement;
  root.dataset.themeAppearance = appearance;
  applyResolvedTheme(appearance);
  root.dataset.accent = accent;
  root.style.setProperty('--accent', ACCENT_COLORS[accent]);
  bindSystemListener(appearance);
}

export function normalizeAppearance(v: unknown): ThemeAppearance {
  return v === 'light' || v === 'dark' || v === 'system' ? v : 'system';
}

export function normalizeAccent(v: unknown): AccentId {
  return v === 'terracotta' || v === 'red' ? v : 'red';
}
