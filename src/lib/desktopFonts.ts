// 仅 Windows / Linux 桌面端按需异步加载开源 WOFF2 字体（SIL OFL 1.1）：
// - Inter Variable (Latin, ~48KB WOFF2)
// - Noto Sans SC Variable (按 Google Fonts unicode-range 切片按需解码，不一次性加载大 TTF)
// macOS 使用系统原生 SF Pro + PingFang SC；Android 构建时通过 Vite alias 整包剔除（0 字节）。
import interLatinUrl from '@fontsource-variable/inter/files/inter-latin-wght-normal.woff2?url';
import '@fontsource-variable/noto-sans-sc/wght.css';

let loaded = false;

export function loadDesktopFonts(): void {
  if (loaded || typeof document === 'undefined') return;
  loaded = true;
  if (typeof FontFace !== 'undefined') {
    const face = new FontFace('Inter Variable', `url(${interLatinUrl}) format('woff2')`, {
      weight: '100 900',
      style: 'normal',
      display: 'swap',
      unicodeRange:
        'U+0000-00FF, U+0131, U+0152-0153, U+02BB-02BC, U+02C6, U+02DA, U+02DC, U+0304, U+0308, U+0329, U+2000-206F, U+20AC, U+2122, U+2191, U+2193, U+2212, U+2215, U+FEFF, U+FFFD',
    });
    void face.load().then((f) => {
      document.fonts.add(f);
    }).catch(() => {});
  }
  document.documentElement.dataset.desktopFont = 'ofl';
}
