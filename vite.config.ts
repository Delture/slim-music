import { defineConfig } from 'vite';
import vue from '@vitejs/plugin-vue';

const env = (globalThis as { process?: { env?: Record<string, string | undefined> } }).process?.env;
const isAndroidBuild = env?.TAURI_ENV_PLATFORM === 'android';

function resolveLocalFile(rel: string): string {
  const raw = decodeURIComponent(new URL(rel, import.meta.url).pathname);
  // Windows file URL pathname starts with "/C:/..." — strip leading slash for Rollup/Vite alias
  return raw.replace(/^\/([A-Za-z]:)/, '$1');
}

export default defineConfig({
  plugins: [vue()],
  resolve: {
    alias: isAndroidBuild
      ? {
          './lib/desktopFonts': resolveLocalFile('./src/lib/desktopFonts.noop.ts'),
        }
      : {},
  },
  clearScreen: false,
  server: { port: 1420, strictPort: true },
  build: { target: 'es2021' },
});
