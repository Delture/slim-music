import { createApp } from 'vue';
import App from './App.vue';
import './style.css';
import { applyTheme } from './lib/theme';
import { initGlassMode } from './lib/glass';
import { isAndroid, isMobile } from './lib/native';

// 启动前先按系统偏好上色并确定 Liquid Glass 档位，避免首帧闪色
applyTheme({ accent: 'red', themeAppearance: 'system' });
initGlassMode();

// 方案 2：仅 Windows / Linux 桌面端异步加载 SIL OFL 开源 WOFF2 字体（Inter + Noto Sans SC 切片）
// macOS 使用系统原生 SF Pro + 苹方；Android 使用系统原生字体（且构建时剔除，0 字节包袱）
const isMac = typeof navigator !== 'undefined' && /Macintosh|Mac OS X/i.test(navigator.userAgent);
if (!isAndroid && !isMobile && !isMac) {
  void import('./lib/desktopFonts').then((m) => m.loadDesktopFonts()).catch(() => {});
}

createApp(App).mount('#app');
