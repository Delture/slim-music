import { readdirSync, readFileSync, statSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const ROOT = resolve(import.meta.dirname, '../..');
const read = (rel: string) => readFileSync(resolve(ROOT, rel), 'utf8');

function walkVue(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) out.push(...walkVue(full));
    else if (name.endsWith('.vue')) out.push(full);
  }
  return out;
}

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

  it('TLA+ PlaybackCurrent 反例: mediaSession play/pause 必须带播放态守卫且不得裸绑定 togglePlay', () => {
    const player = read('src/lib/player.ts');
    for (const src of [player, read('src/lib/mediaSession.ts')]) {
      expect(src).not.toMatch(/setActionHandler\(\s*['"]pause['"]\s*,\s*togglePlay\s*\)/);
      expect(src).not.toMatch(/setActionHandler\(\s*['"]play['"]\s*,\s*togglePlay\s*\)/);
      expect(src).not.toMatch(/\b(?:play|pause)\s*:\s*(?:\(\s*\)\s*=>\s*)?togglePlay\b/);
    }

    const initBlock = player.match(/initMediaSession\(\s*\{([\s\S]*?)\}\s*\)/)?.[1] ?? '';
    expect(initBlock).not.toBe('');
    const playCallback = initBlock.match(/\bplay\s*:\s*\(\s*\)\s*=>\s*\{([\s\S]*?)\}/)?.[1] ?? '';
    const pauseCallback = initBlock.match(/\bpause\s*:\s*\(\s*\)\s*=>\s*\{([\s\S]*?)\}/)?.[1] ?? '';
    expect(playCallback).toMatch(/if\s*\(\s*!player\.playing\s*\)\s*(?:\{\s*)?togglePlay\s*\(\s*\)/);
    expect(pauseCallback).toMatch(/if\s*\(\s*player\.playing\s*\)\s*(?:\{\s*)?togglePlay\s*\(\s*\)/);
    expect(pauseCallback).not.toContain('!player.playing');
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

  it('v0.12.14 回归: Vue scoped 样式不可通过子组件根节点类名透传误命中', () => {
    // 已知有意通过父级样式定制的子组件根类名白名单
    const ALLOWED = new Set(['TrackList->CoverThumb:.cover-thumb']);
    const files = walkVue(resolve(ROOT, 'src'));
    const info = new Map<
      string,
      { rel: string; rootClasses: Set<string>; scopedClasses: Set<string>; src: string }
    >();

    for (const f of files) {
      const src = readFileSync(f, 'utf8');
      const name = basename(f, '.vue');
      const tpl = src.match(/<template>([\s\S]*?)<\/template>/)?.[1] ?? '';
      const firstTag = tpl.match(/<[a-zA-Z][^>]*>/)?.[0] ?? '';
      const rootClasses = new Set<string>();
      const staticCls = firstTag.match(/(?<![:\w-])class="([^"]+)"/)?.[1] ?? '';
      for (const c of staticCls.split(/\s+/).filter(Boolean)) rootClasses.add(c);
      const dynCls = firstTag.match(/:class="([^"]+)"/)?.[1] ?? '';
      for (const m of dynCls.matchAll(/['"]([a-zA-Z_][a-zA-Z0-9_-]*)['"]/g)) rootClasses.add(m[1]);
      // 若 :class 直接引用 prop 标识符（如 variant），展开其联合字面量类型
      const propsBlock = src.match(/defineProps<\{([\s\S]*?)\}>/)?.[1] ?? '';
      for (const m of propsBlock.matchAll(/(\w+)\??:\s*([^;\n]+)/g)) {
        const [, propName, propType] = m;
        if (new RegExp(`\\b${propName}\\b`).test(dynCls)) {
          for (const lit of propType.matchAll(/['"]([a-zA-Z_][a-zA-Z0-9_-]*)['"]/g)) {
            rootClasses.add(lit[1]);
          }
        }
      }

      const scopedClasses = new Set<string>();
      for (const sm of src.matchAll(/<style[^>]*\bscoped\b[^>]*>([\s\S]*?)<\/style>/g)) {
        const css = sm[1]
          .replace(/\/\*[\s\S]*?\*\//g, '')
          .replace(/:deep\([^)]*\)/g, '');
        // 仅提取选择器部分（去掉声明块 {...}），避免小数点或 url 误判
        const selectors = css.replace(/\{[^{}]*\}/g, ' ');
        for (const cm of selectors.matchAll(/\.([a-zA-Z_][a-zA-Z0-9_-]*)/g)) {
          scopedClasses.add(cm[1]);
        }
      }
      info.set(name, { rel: f.slice(ROOT.length + 1), rootClasses, scopedClasses, src });
    }

    const collisions: string[] = [];
    for (const [parent, p] of info) {
      for (const [child, c] of info) {
        if (parent === child) continue;
        if (!new RegExp(`<${child}[\\s/>]`).test(p.src)) continue;
        for (const cls of c.rootClasses) {
          if (p.scopedClasses.has(cls)) {
            const key = `${parent}->${child}:.${cls}`;
            if (!ALLOWED.has(key)) collisions.push(key);
          }
        }
      }
    }
    expect(collisions).toEqual([]);
  });

  it('Liquid Glass 与 60fps 性能门禁: 禁止列表行模糊/逐行 will-change、全屏 blur(64px)、SeekBar 写 style.left 及播放条标题行塞来源药丸', () => {
    const trackList = read('src/components/TrackList.vue');
    expect(trackList).not.toMatch(/\.row\s*\{[^}]*will-change:/);
    expect(trackList).not.toMatch(/\.row\s*\{[^}]*backdrop-filter:/);
    expect(trackList).not.toMatch(/\.row\s*\{[^}]*content-visibility:\s*auto/);

    const nowPlaying = read('src/views/NowPlayingView.vue');
    expect(nowPlaying).not.toContain('blur(64px)');
    expect(nowPlaying).not.toMatch(/\.np\s*\{[^}]*will-change:/);

    const seekBar = read('src/components/SeekBar.vue')
      .replace(/\/\*[\s\S]*?\*\//g, '')
      .replace(/\/\/[^\n]*/g, '');
    expect(seekBar).not.toContain('style.left');

    const playerBar = read('src/components/PlayerBar.vue');
    expect(playerBar).toContain('variant="corner"');
    expect(playerBar).not.toMatch(/<div[^>]*class="dp-title"[^>]*>[\s\S]*?<SourceBadge/);

    const styleCss = read('src/style.css');
    expect(styleCss).toContain('--bg-window: #1f1f1f');
    expect(styleCss).toContain('prefers-reduced-transparency');

    // 防止 Vue scoped `<style>` 中的 `:global(...) .child` 被编译器裁掉后代选择器导致全局样式污染（如 v0.13.0 `.app.sidebar-collapsed { left: 74px }` 事故）
    for (const f of walkVue(resolve(ROOT, 'src'))) {
      const src = readFileSync(f, 'utf8');
      for (const sm of src.matchAll(/<style[^>]*\bscoped\b[^>]*>([\s\S]*?)<\/style>/g)) {
        const css = sm[1].replace(/\/\*[\s\S]*?\*\//g, '');
        expect(css, `禁止在 scoped 样式中使用 :global(...) 后代选择器: ${f}`).not.toMatch(/:global\(/);
      }
    }
  });
});
