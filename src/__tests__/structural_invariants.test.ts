import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const ROOT = resolve(import.meta.dirname, '../..');
const read = (rel: string) => readFileSync(resolve(ROOT, rel), 'utf8');

describe('历史平台 / CSS / 打包结构不变量回归测试', () => {
  it('f1427e6: TrackFilter 在纵列容器中不可 flex 拉伸占满高度', () => {
    const src = read('src/components/TrackFilter.vue').replace(/\/\*[\s\S]*?\*\//g, '');
    expect(src).toMatch(/\.tf\s*\{[^}]*flex:\s*0\s+0\s+/);
  });

  it('4ab5057: 播放页沉浸式标题栏样式不可写在 scoped 里导致无法命中 html.sm-np-overlay', () => {
    const src = read('src/views/NowPlayingView.vue');
    // 确认存在非 scoped 的 <style> 块包含 html.sm-np-overlay
    const nonScopedBlocks = [...src.matchAll(/<style(?![^>]*scoped)[^>]*>([\s\S]*?)<\/style>/g)].map(
      (m) => m[1],
    );
    expect(nonScopedBlocks.some((b) => b.includes('html.sm-np-overlay'))).toBe(true);
  });

  it('53f2769: SmSelect 下拉弹层使用 Teleport 避免被父级滚动容器裁切', () => {
    const src = read('src/components/SmSelect.vue');
    expect(src).toContain('<Teleport to="body">');
  });

  it('222612c: appMenu 右键菜单点击空白关闭并支持跨组件互斥', () => {
    const src = read('src/lib/appMenu.ts');
    expect(src).toContain('pointerdown');
    expect(src).toContain('contextmenu');
    expect(src).toContain('Escape');
  });

  it('3b79131 / 3edf2ea: TrackList 调整顺序按钮设置 min-height: 0 避免撑开行高或被裁切', () => {
    const src = read('src/components/TrackList.vue').replace(/\/\*[\s\S]*?\*\//g, '');
    expect(src).toMatch(/\.ord\s+button\s*\{[^}]*min-height:\s*0/);
  });

  it('3b45eff: TrackList 定位按钮通过 Teleport 渲染并支持 scrollMargin', () => {
    const src = read('src/components/TrackList.vue');
    expect(src).toContain('<Teleport');
    expect(src).toContain('scrollMargin');
  });

  it('4c62b5d: Windows 单实例插件排在首位且桌面窗口隐藏默认菜单栏', () => {
    const src = read('src-tauri/src/lib.rs');
    const singleIdx = src.indexOf('tauri_plugin_single_instance');
    const dialogIdx = src.indexOf('tauri_plugin_dialog');
    expect(singleIdx).toBeGreaterThan(-1);
    expect(singleIdx).toBeLessThan(dialogIdx);
    expect(src).toContain('remove_menu');
  });

  it('d969e11 / a466094: macOS Dock 点击触发 RunEvent::Reopen 恢复主窗口', () => {
    const src = read('src-tauri/src/lib.rs');
    expect(src).toContain('RunEvent::Reopen');
  });

  it('828bc22: Android 检查更新拉取静态 latest.json 绕开 api.github.com 限流', () => {
    const kt = read(
      'src-tauri/gen/android/app/src/main/java/dev/slimmusic/app/SlimNativePlugin.kt',
    );
    expect(kt).toContain('/releases/latest/download/latest.json');
    expect(kt).not.toContain('api.github.com/repos');
  });

  it('e5bad60 / dacf8fa: Android 本地曲库查询与封面生成解耦，且译文后缀与 Rust 一致', () => {
    const kt = read(
      'src-tauri/gen/android/app/src/main/java/dev/slimmusic/app/SlimNativePlugin.kt',
    );
    const rs = read('src-tauri/src/local.rs');
    expect(kt).toContain('albumCovers');
    // 核对 TRANS_MIDS 关键后缀在两端均存在
    for (const suf of ['.trans', '.tlyric', '.zh', '.翻译', '_trans', '_zh']) {
      expect(rs).toContain(`"${suf}"`);
      expect(kt).toContain(`"${suf}"`);
    }
  });

  it('16f6c92: 侧栏导航切换时关闭全屏 NowPlaying 叠层', () => {
    const app = read('src/App.vue');
    expect(app).toContain('closeNowPlaying');
  });

  it('TLA+ PlaybackCurrent 反例: mediaSession pause 不应绑定 togglePlay 导致暂停态误开播', () => {
    const player = read('src/lib/player.ts');
    expect(player).not.toMatch(/setActionHandler\(\s*['"]pause['"]\s*,\s*togglePlay\s*\)/);
    expect(player).not.toMatch(/setActionHandler\(\s*['"]play['"]\s*,\s*togglePlay\s*\)/);
  });

  it('TLA+ SessionLikeAndLogout 反例: logout 必须清空 likedIds 与歌单内存缓存', () => {
    const settings = read('src/views/SettingsView.vue');
    const logoutBlock = settings.match(/async function logout\(\)\s*\{[\s\S]*?\}/)?.[0] ?? '';
    expect(logoutBlock).toMatch(/logoutSession|clearPlaylistTrackMemory/);
  });

  it('安全不变量: 音频下载日志禁止打印带签名的 reqwest URL', () => {
    const cache = read('src-tauri/src/cache.rs');
    const lib = read('src-tauri/src/lib.rs');
    // download_audio 内所有 reqwest 错误必须调用 without_url()
    expect(cache).toContain('e.without_url()');
    expect(cache).not.toMatch(/\.send\(\)[\s\S]{0,80}\.map_err\(\|e\| e\.to_string\(\)\)/);
    expect(lib).not.toMatch(/eprintln!\([^\n]*\{u(rl)?\}/);
  });
});
