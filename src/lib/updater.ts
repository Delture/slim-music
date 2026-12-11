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

/** 严格弱序 SemVer 比较：兼容 v/V 前缀、缺省段补 0，预发布版本小于同号正式版。 */
export function cmpVersion(a: string, b: string): number {
  const parse = (raw: string) => {
    const clean = String(raw ?? '').trim().replace(/^[vV]/, '').split('+')[0];
    const dash = clean.indexOf('-');
    const coreStr = dash >= 0 ? clean.slice(0, dash) : clean;
    const pre = dash >= 0 ? clean.slice(dash + 1) : '';
    const segs = coreStr.split('.');
    const core = [0, 1, 2].map((i) => {
      const n = Number.parseInt(segs[i] ?? '0', 10);
      return Number.isFinite(n) && n >= 0 ? n : 0;
    });
    return { core, pre };
  };
  const x = parse(a);
  const y = parse(b);
  for (let i = 0; i < 3; i++) {
    if (x.core[i] !== y.core[i]) return x.core[i] - y.core[i];
  }
  if (x.pre === y.pre) return 0;
  if (!x.pre) return 1;
  if (!y.pre) return -1;
  const xp = x.pre.split('.');
  const yp = y.pre.split('.');
  const len = Math.max(xp.length, yp.length);
  for (let i = 0; i < len; i++) {
    const aPart = xp[i];
    const bPart = yp[i];
    if (aPart === bPart) continue;
    if (aPart === undefined) return -1;
    if (bPart === undefined) return 1;
    const aNum = /^\d+$/.test(aPart);
    const bNum = /^\d+$/.test(bPart);
    if (aNum && bNum) return Number(aPart) - Number(bPart);
    if (aNum !== bNum) return aNum ? -1 : 1;
    return aPart < bPart ? -1 : 1;
  }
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
      updater.available = !!apkUrl && cmpVersion(updater.latest, updater.current) > 0;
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
      let idlePolls = 0;
      for (;;) {
        await new Promise((r) => setTimeout(r, 300));
        const s = await nativeCall<{ state: string; received: number; total: number; error: string }>('downloadStatus');
        updater.progress = s.total > 0 ? s.received / s.total : -1;
        if (s.state === 'error') throw new Error(s.error || '下载失败');
        if (s.state === 'done') break;
        if (s.state === 'downloading') {
          idlePolls = 0;
        } else if (++idlePolls > 20) {
          throw new Error(`下载状态异常: ${s.state || 'unknown'}`);
        }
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
