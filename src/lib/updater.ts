// 应用内更新：桌面走 tauri-plugin-updater；Android 读 GitHub Releases 下载 APK 并调起安装器。
import { reactive } from 'vue';
import { getVersion } from '@tauri-apps/api/app';
import { isAndroid, nativeCall } from './native';

const REPO = 'Delture/slim-music';

export const updater = reactive({
  current: '',
  latest: '',
  available: false,
  checking: false,
  prompt: false,
  downloading: false,
  progress: 0, // 0..1，未知总长时为 -1
  error: '',
});

let desktopUpdate: import('@tauri-apps/plugin-updater').Update | null = null;
let apkUrl = '';
let checkStarted = false;

function cmp(a: string, b: string) {
  const p = (v: string) => v.replace(/^v/, '').split(/[.+-]/).slice(0, 3).map((x) => parseInt(x, 10) || 0);
  const x = p(a), y = p(b);
  for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] - y[i];
  return 0;
}

export async function checkUpdate(silent = false): Promise<boolean> {
  if (updater.checking || updater.downloading) return updater.available;
  // 启动后的静默检查不覆盖用户已主动发起过的检查结果或错误提示。
  if (silent && checkStarted) return updater.available;
  checkStarted = true;
  updater.checking = true;
  if (!silent) updater.error = '';
  try {
    updater.current ||= await getVersion();
    if (isAndroid) {
      // 经原生端拉取 Releases 静态 latest.json，避开 api.github.com 未认证限流（403）与 WebView CORS。
      const r = await nativeCall<{ version?: string; apkUrl?: string }>('checkLatestRelease', { repo: REPO });
      updater.latest = String(r?.version ?? '').replace(/^v/, '');
      apkUrl = r?.apkUrl ?? '';
      updater.available = !!apkUrl && cmp(updater.latest, updater.current) > 0;
    } else {
      const { check } = await import('@tauri-apps/plugin-updater');
      desktopUpdate = await check();
      updater.available = !!desktopUpdate;
      updater.latest = desktopUpdate?.version ?? updater.current;
    }
    updater.error = '';
    if (updater.available) updater.prompt = true;
  } catch (e) {
    if (!silent) updater.error = String(e);
  } finally {
    updater.checking = false;
  }
  return updater.available;
}

export function dismissUpdate() {
  updater.prompt = false;
}

export async function installUpdate() {
  if (!updater.available || updater.downloading) return;
  updater.downloading = true;
  updater.progress = 0;
  updater.error = '';
  try {
    if (isAndroid) {
      await nativeCall('downloadApk', { url: apkUrl });
      for (;;) {
        await new Promise((r) => setTimeout(r, 300));
        const s = await nativeCall<{ state: string; received: number; total: number; error: string }>('downloadStatus');
        updater.progress = s.total > 0 ? s.received / s.total : -1;
        if (s.state === 'error') throw new Error(s.error);
        if (s.state === 'done') break;
      }
      updater.progress = 1;
      await nativeCall('installApk');
    } else if (desktopUpdate) {
      let total = 0, got = 0;
      await desktopUpdate.downloadAndInstall((ev) => {
        if (ev.event === 'Started') total = ev.data.contentLength ?? 0;
        else if (ev.event === 'Progress') {
          got += ev.data.chunkLength;
          updater.progress = total > 0 ? got / total : -1;
        } else if (ev.event === 'Finished') updater.progress = 1;
      });
      const { relaunch } = await import('@tauri-apps/plugin-process');
      await relaunch();
    }
  } catch (e) {
    updater.error = String(e);
  } finally {
    updater.downloading = false;
  }
}
