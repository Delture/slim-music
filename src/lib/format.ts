import { convertFileSrc } from '@tauri-apps/api/core';
export function fmtTime(sec: number): string {
  if (!Number.isFinite(sec) || sec < 0) sec = 0;
  else if (sec > 359_999_999) sec = 359_999_999;
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${s.toString().padStart(2, '0')}`;
}

/**
 * 网易云封面/头像：每日推荐等接口常给 http://，Tauri 正式包 webview 是 https 源会拦混合内容。
 * 已缓存的 Track.cover 也可能仍是 http，渲染前统一升 https。
 */
export function coverSrc(url: string | null | undefined, size?: string): string {
  if (!url) return '';
  let u = url.trim();
  // Android MediaStore 专辑图 / data URI：原样使用
  if (/^(content|data|blob):/i.test(u)) return u;
  // 本地封面缓存文件（桌面）：小尺寸用 _s.jpg 缩略图，走 asset 协议
  if (!/^(https?:)?\/\//i.test(u)) {
    const px = size ? parseInt(size, 10) : 0;
    const p = px > 0 && px <= 200 ? u.replace(/\.jpg$/i, '_s.jpg') : u;
    return convertFileSrc(p);
  }
  if (u.startsWith('//')) u = `https:${u}`;
  else if (/^http:\/\//i.test(u)) u = `https://${u.slice(7)}`;
  if (size) {
    const base = u.split('?')[0];
    u = `${base}?param=${size}`;
  }
  return u;
}
