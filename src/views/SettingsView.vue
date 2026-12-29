<script setup lang="ts">
import { dialog } from '../lib/dialog';
import { isAndroid, openExternal, saveImage } from '../lib/native';
import { computed, onActivated, onDeactivated, onMounted, onUnmounted, ref } from 'vue';
import { open } from '@tauri-apps/plugin-dialog';
import { api } from '../lib/api';
import { logoutSession, refreshProfile, saveSettings, session, setAppearance } from '../lib/session';
import { coverSrc } from '../lib/format';
import { clearLyricMemory } from '../lib/lyrics';
import { clearPlaylistTrackMemory } from '../lib/playlistCache';
import { clearPlayLogAll, copyPlayLog } from '../lib/playLog';
import { checkUpdate, updater } from '../lib/updater';
import { getVersion } from '@tauri-apps/api/app';
import { QUALITY_LABELS, type AccentId, type CacheStats, type Quality, type ThemeAppearance } from '../lib/types';
import { ACCENT_COLORS, ACCENT_LABELS, THEME_LABELS } from '../lib/theme';
import { applyGlassMode, glassMode, type GlassMode } from '../lib/glass';
import SmSelect from '../components/SmSelect.vue';
import Icon from '../components/Icon.vue';

const GLASS_LABELS: Record<GlassMode, string> = {
  auto: '自动',
  frosted: 'Liquid Glass',
  solid: '纯色降级',
};
const glassModes: GlassMode[] = ['auto', 'frosted', 'solid'];

const CACHE_PRESETS = [
  { mb: 512, label: '512 MB' },
  { mb: 1024, label: '1 GB' },
  { mb: 2048, label: '2 GB' },
  { mb: 5120, label: '5 GB' },
  { mb: 10240, label: '10 GB' },
] as const;

const qrSvg = ref('');
const qrUrl = ref('');
const qrMsg = ref('');
let timer: number | undefined;
let qrChecking = false;

function stopPoll() {
  if (timer) clearInterval(timer);
  timer = undefined;
  qrChecking = false;
}

async function startLogin() {
  stopPoll();
  const { key, svg } = await api.loginQrKey();
  qrSvg.value = svg;
  qrSaved.value = false;
  qrUrl.value = `https://music.163.com/login?codekey=${key}`;
  qrMsg.value = '请用网易云音乐 App 扫码';
  timer = window.setInterval(async () => {
    if (qrChecking) return;
    qrChecking = true;
    try {
      const code = await api.loginQrCheck(key).catch(() => -1);
      if (code === 802) qrMsg.value = '已扫码，请在手机上确认';
      else if (code === 800) {
        qrMsg.value = '二维码已过期，请重新获取';
        stopPoll();
      } else if (code === 803) {
        stopPoll();
        qrSvg.value = '';
        qrMsg.value = '登录成功';
        await refreshProfile();
      }
    } finally {
      qrChecking = false;
    }
  }, 2000);
}
onDeactivated(stopPoll);
onUnmounted(stopPoll);

async function logout() {
  stopPoll();
  await logoutSession();
}

async function addFolder() {
  const dir = await open({ directory: true, multiple: false });
  if (typeof dir === 'string' && !session.settings.localFolders.includes(dir)) {
    session.settings.localFolders.push(dir);
    await saveSettings();
  }
}
async function removeFolder(i: number) {
  session.settings.localFolders.splice(i, 1);
  await saveSettings();
}

function folderName(p: string): string {
  const trimmed = p.replace(/[\\/]+$/, '');
  const parts = trimmed.split(/[\\/]/).filter(Boolean);
  return parts[parts.length - 1] || p;
}

const qualities = Object.keys(QUALITY_LABELS) as Quality[];

function onQualityChange() {
  void saveSettings();
}

function toggleCacheEnabled() {
  session.settings.cacheEnabled = !session.settings.cacheEnabled;
  void saveSettings();
}

function setCacheMaxMb(mb: number) {
  if (session.settings.audioCacheMaxMb === mb) return;
  session.settings.audioCacheMaxMb = mb;
  void saveSettings().then(() => refreshStats());
}

const isCustomCacheLimit = computed(
  () => !CACHE_PRESETS.some((p) => p.mb === session.settings.audioCacheMaxMb),
);

const accents = Object.keys(ACCENT_LABELS) as AccentId[];
const themes = Object.keys(THEME_LABELS) as ThemeAppearance[];
const stats = ref<CacheStats | null>(null);
const cacheBusy = ref(false);

function fmtBytes(n: number) {
  if (n < 1024) return n + ' B';
  if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
  if (n < 1024 * 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' MB';
  return (n / 1024 / 1024 / 1024).toFixed(2) + ' GB';
}

const cacheSummary = computed(() => {
  if (!stats.value) return '缓存歌单列表与已播放音轨';
  const files = stats.value.audioFiles ? ` · ${stats.value.audioFiles} 个音频` : '';
  return `已用 ${fmtBytes(stats.value.totalBytes)}${files}`;
});

async function refreshStats() {
  try {
    stats.value = await api.cacheStats();
  } catch {
    stats.value = null;
  }
}

async function clearCache() {
  if (!(await dialog.confirm('清空缓存', '歌单、歌词与音频缓存', { danger: true, confirmText: '清空' }))) return;
  cacheBusy.value = true;
  try {
    stats.value = await api.cacheClear();
    clearLyricMemory();
    clearPlaylistTrackMemory();
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    cacheBusy.value = false;
  }
}

// KeepAlive 下 onActivated 在首次挂载也会触发，无需在 onMounted 重复拉取
onActivated(() => void refreshStats());

const logBusy = ref(false);
async function onCopyPlayLog() {
  logBusy.value = true;
  try {
    const ok = await copyPlayLog();
    void dialog.info(ok ? '播放诊断日志已复制到剪贴板' : '暂无日志可复制');
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    logBusy.value = false;
  }
}
async function onClearPlayLog() {
  if (!(await dialog.confirm('清空播放日志', '内存与本地 play-log.txt', { confirmText: '清空' }))) return;
  logBusy.value = true;
  try {
    await clearPlayLogAll();
    void dialog.info('已清空');
  } catch (e) {
    void dialog.alert(String(e));
  } finally {
    logBusy.value = false;
  }
}

onMounted(async () => {
  updater.current ||= await getVersion().catch(() => '');
});
const checked = ref(false);
async function manualCheck() {
  checked.value = false;
  await checkUpdate();
  checked.value = !updater.error;
}

const qrSaved = ref(false);

async function openInNcm() {
  if (!qrUrl.value) return;
  const deep = `orpheus://open?url=${encodeURIComponent(qrUrl.value)}`;
  if (!(await openExternal(deep).catch(() => false))) await openExternal(qrUrl.value).catch(() => false);
}

async function saveQr() {
  const svg = qrSvg.value;
  if (!svg) return;
  const img = new Image();
  img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
  await img.decode();
  const size = 720;
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = size;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, size, size);
  ctx.drawImage(img, 0, 0, size, size);
  await saveImage(canvas.toDataURL('image/png'), `slimmusic-login-${Date.now()}.png`);
  qrSaved.value = true;
}
</script>

<template>
  <section class="settings">
    <header class="head"><h2 class="head-title">设置</h2></header>

    <!-- 1. 账号与播放 -->
    <div class="sg-section">
      <div class="sg-heading">账号与播放</div>
      <div class="sg-group">
        <div class="sg-row">
          <div v-if="session.profile" class="sg-lead">
            <img v-if="session.profile.avatar" :src="coverSrc(session.profile.avatar)" class="avatar" alt="" />
            <div class="sg-meta">
              <div class="sg-title">{{ session.profile.nickname }}</div>
              <div class="sg-sub">网易云音乐已登录</div>
            </div>
          </div>
          <div v-else class="sg-meta">
            <div class="sg-title">网易云账号</div>
            <div class="sg-sub">扫码登录以同步歌单与每日推荐</div>
          </div>
          <div class="sg-ctrl">
            <button v-if="session.profile" type="button" @click="logout">退出登录</button>
            <button v-else type="button" class="primary" @click="startLogin">扫码登录</button>
          </div>
        </div>

        <div v-if="!session.profile && (qrSvg || qrMsg)" class="sg-row sg-qr-row">
          <div class="sg-qr-box">
            <div v-if="qrSvg" class="qr" v-html="qrSvg"></div>
            <p v-if="qrMsg" class="sg-sub">{{ qrMsg }}</p>
            <div v-if="qrSvg && isAndroid" class="sg-ctrl">
              <button type="button" @click="openInNcm">在网易云中打开</button>
              <button type="button" @click="saveQr">{{ qrSaved ? '已保存到相册' : '保存二维码' }}</button>
            </div>
          </div>
        </div>

        <div class="sg-row">
          <div class="sg-meta">
            <div class="sg-title">在线音质</div>
            <div class="sg-sub">网易云音乐默认播放音质</div>
          </div>
          <div class="sg-ctrl">
            <SmSelect
              v-model="session.settings.quality"
              :options="qualities"
              :labels="QUALITY_LABELS"
              @change="onQualityChange"
            />
          </div>
        </div>
      </div>
    </div>

    <!-- 2. 外观 -->
    <div class="sg-section">
      <div class="sg-heading">外观</div>
      <div class="sg-group">
        <div class="sg-row sg-row-wrap">
          <div class="sg-meta">
            <div class="sg-title">主题</div>
          </div>
          <div class="sg-ctrl">
            <div class="seg" role="group" aria-label="主题">
              <button
                v-for="t in themes"
                :key="t"
                type="button"
                :class="{ on: session.settings.themeAppearance === t }"
                @click="setAppearance({ themeAppearance: t })"
              >
                {{ THEME_LABELS[t] }}
              </button>
            </div>
          </div>
        </div>

        <div class="sg-row sg-row-wrap">
          <div class="sg-meta">
            <div class="sg-title">强调色</div>
          </div>
          <div class="sg-ctrl">
            <div class="seg" role="group" aria-label="强调色">
              <button
                v-for="a in accents"
                :key="a"
                type="button"
                :class="{ on: session.settings.accent === a }"
                @click="setAppearance({ accent: a })"
              >
                <span class="swatch" :style="{ background: ACCENT_COLORS[a] }" />
                {{ ACCENT_LABELS[a] }}
              </button>
            </div>
          </div>
        </div>

        <div class="sg-row sg-row-wrap">
          <div class="sg-meta">
            <div class="sg-title">材质</div>
          </div>
          <div class="sg-ctrl">
            <div class="seg" role="group" aria-label="玻璃材质">
              <button
                v-for="g in glassModes"
                :key="g"
                type="button"
                :class="{ on: glassMode === g }"
                @click="applyGlassMode(g)"
              >
                {{ GLASS_LABELS[g] }}
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>

    <!-- 3. 曲库与缓存 -->
    <div class="sg-section">
      <div class="sg-heading">曲库与缓存</div>
      <div class="sg-group">
        <template v-if="!isAndroid">
          <div class="sg-row">
            <div class="sg-meta">
              <div class="sg-title">本地音乐文件夹</div>
              <div class="sg-sub">
                {{ session.settings.localFolders.length ? `已添加 ${session.settings.localFolders.length} 个文件夹` : '尚未添加本地扫描目录' }}
              </div>
            </div>
            <div class="sg-ctrl">
              <button type="button" @click="addFolder">添加文件夹</button>
            </div>
          </div>

          <div v-for="(f, i) in session.settings.localFolders" :key="f" class="sg-row sg-folder-row">
            <div class="sg-lead">
              <span class="sg-folder-icon" aria-hidden="true"><Icon name="folder" :size="16" /></span>
              <div class="sg-meta">
                <div class="sg-title">{{ folderName(f) }}</div>
                <div class="sg-sub sg-path" :title="f">{{ f }}</div>
              </div>
            </div>
            <div class="sg-ctrl">
              <button type="button" class="btn-ghost sg-remove" @click="removeFolder(i)">移除</button>
            </div>
          </div>
        </template>

        <div class="sg-row">
          <div class="sg-meta">
            <div class="sg-title">歌单与音频缓存</div>
            <div class="sg-sub">{{ cacheSummary }}</div>
          </div>
          <div class="sg-ctrl">
            <button
              type="button"
              role="switch"
              class="sm-switch"
              :class="{ on: session.settings.cacheEnabled }"
              :aria-checked="session.settings.cacheEnabled"
              aria-label="启用歌单与音频缓存"
              @click="toggleCacheEnabled"
            />
          </div>
        </div>

        <div class="sg-row sg-row-wrap">
          <div class="sg-meta">
            <div class="sg-title">音频缓存上限</div>
            <div v-if="isCustomCacheLimit" class="sg-sub">当前 {{ session.settings.audioCacheMaxMb }} MB</div>
          </div>
          <div class="sg-ctrl">
            <div class="seg" role="group" aria-label="音频缓存上限">
              <button
                v-for="p in CACHE_PRESETS"
                :key="p.mb"
                type="button"
                :class="{ on: session.settings.audioCacheMaxMb === p.mb }"
                @click="setCacheMaxMb(p.mb)"
              >
                {{ p.label }}
              </button>
            </div>
          </div>
        </div>

        <div class="sg-row">
          <div class="sg-meta">
            <div class="sg-title">缓存管理</div>
          </div>
          <div class="sg-ctrl">
            <button type="button" :disabled="cacheBusy" @click="refreshStats">刷新用量</button>
            <button type="button" :disabled="cacheBusy" @click="clearCache">清空缓存</button>
          </div>
        </div>
      </div>
    </div>

    <!-- 4. 系统与关于 -->
    <div class="sg-section">
      <div class="sg-heading">系统与关于</div>
      <div class="sg-group">
        <div class="sg-row">
          <div class="sg-meta">
            <div class="sg-title">播放诊断日志</div>
          </div>
          <div class="sg-ctrl">
            <button type="button" :disabled="logBusy" @click="onCopyPlayLog">复制日志</button>
            <button type="button" :disabled="logBusy" @click="onClearPlayLog">清空日志</button>
          </div>
        </div>

        <div class="sg-row">
          <div class="sg-meta">
            <div class="sg-title">关于 SlimMusic</div>
            <div class="sg-sub">
              v{{ updater.current }}
              <template v-if="checked && !updater.checking && !updater.error && !updater.available"> · 已是最新</template>
              <template v-else-if="updater.error && !updater.prompt"> · {{ updater.error }}</template>
            </div>
          </div>
          <div class="sg-ctrl">
            <button type="button" :disabled="updater.checking || updater.downloading" @click="manualCheck">
              {{ updater.checking ? '检查中…' : '检查更新' }}
            </button>
          </div>
        </div>
      </div>
    </div>
  </section>
</template>

<style scoped>
.settings {
  max-width: 720px;
}

.sg-section {
  margin-top: 22px;
}
.sg-section:first-of-type {
  margin-top: 8px;
}

.sg-heading {
  font-size: 12.5px;
  font-weight: 600;
  color: var(--muted);
  padding: 0 12px 8px;
  letter-spacing: 0.01em;
}

.sg-group {
  background: var(--settings-group-bg);
  border-radius: 14px;
  overflow: hidden;
}

.sg-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  min-height: 52px;
  padding: 10px 16px;
  position: relative;
}

.sg-row + .sg-row::before {
  content: '';
  position: absolute;
  top: 0;
  left: 16px;
  right: 16px;
  height: 0.5px;
  background: var(--border-subtle);
  pointer-events: none;
}

.sg-row-wrap {
  flex-wrap: wrap;
}

.sg-lead {
  display: flex;
  align-items: center;
  gap: 12px;
  min-width: 0;
  flex: 1;
}

.sg-meta {
  min-width: 0;
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 2px;
}

.sg-title {
  font-size: 14px;
  font-weight: 500;
  line-height: 1.35;
  color: var(--text);
}

.sg-sub {
  font-size: 12px;
  line-height: 1.35;
  color: var(--muted);
  margin: 0;
}

.sg-path {
  font-family: var(--font-ui);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.sg-folder-row {
  min-height: 48px;
  padding-top: 8px;
  padding-bottom: 8px;
}

.sg-folder-icon {
  width: 30px;
  height: 30px;
  border-radius: 8px;
  background: var(--hover);
  color: var(--text-secondary);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
}

.sg-remove {
  color: var(--text-secondary);
  padding: 0 12px;
}
@media (hover: hover) and (pointer: fine) {
  .sg-remove:hover {
    color: var(--btn-danger-fg);
    background: var(--btn-danger-bg);
  }
}

.sg-ctrl {
  display: inline-flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  flex-shrink: 0;
}

.avatar {
  width: 36px;
  height: 36px;
  border-radius: 50%;
  object-fit: cover;
  flex-shrink: 0;
  border: 0.5px solid var(--border);
}

.sg-qr-row {
  justify-content: flex-start;
  padding-top: 14px;
  padding-bottom: 14px;
}

.sg-qr-box {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 10px;
}

.qr {
  width: 196px;
  height: 196px;
  padding: 12px;
  box-sizing: border-box;
  background: #fff;
  border-radius: var(--radius-lg);
  display: flex;
  align-items: center;
  justify-content: center;
  overflow: hidden;
  line-height: 0;
  box-shadow: var(--shadow-sm);
  animation: sm-scale-in var(--dur) var(--ease-enter);
}

.qr :deep(svg) {
  display: block;
  width: 100%;
  height: 100%;
  max-width: 100%;
  max-height: 100%;
}

.seg button {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  overflow: hidden;
  line-height: 1;
}

.seg button .swatch {
  width: 11px;
  height: 11px;
  flex-shrink: 0;
  box-shadow: inset 0 0 0 1px var(--border-strong);
}

@media (max-width: 700px) {
  .sg-row {
    padding: 12px 14px;
    gap: 12px;
  }
  .sg-row + .sg-row::before {
    left: 14px;
    right: 14px;
  }
  .sg-row-wrap .sg-ctrl {
    width: 100%;
  }
  .sg-row-wrap .seg {
    width: 100%;
  }
  .sg-row-wrap .seg button {
    flex: 1;
    padding: 0 6px;
  }
}
</style>
