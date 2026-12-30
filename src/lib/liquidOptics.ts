// Authentic Liquid Glass Optical Engine (synthesized from Glisse & Liquid Glass UI):
// 1. Pixel-accurate SDF bevel specular rim + inner glass thickness sheen (works on ALL engines:
//    Chromium WebView2, Android WebView, macOS WKWebView, Linux WebKitGTK) — computed ONCE per size & cached.
// 2. Real Snell's-law rounded-capsule bevel refraction (`feDisplacementMap`) on Chromium engines
//    with neutral rgb(128,128,128) edge padding and optional subtle RGB prism dispersion.
// 3. UIKit-traced damped springs, acceleration-driven jelly deformation, and soft rubber-band clamp.

export interface SpringState {
  x: number;
  v: number;
}

export function stepDampedSpring(
  s: SpringState,
  target: number,
  response: number,
  damping: number,
  dt: number,
): boolean {
  const omega = (2 * Math.PI) / Math.max(0.02, response);
  const sub = Math.max(1, Math.ceil(dt / (1 / 240)));
  const h = dt / sub;
  for (let i = 0; i < sub; i++) {
    const a = omega * omega * (target - s.x) - 2 * damping * omega * s.v;
    s.v += a * h;
    s.x += s.v * h;
  }
  if (Math.abs(s.x - target) < 0.01 && Math.abs(s.v) < 0.15) {
    s.x = target;
    s.v = 0;
    return false;
  }
  return true;
}

/** Past [low, high], movement continues softly with rubber-band resistance. */
export function softRubberBand(x: number, low: number, high: number, tailScale = 0.55): number {
  const edge = Math.min(high, Math.max(low, x));
  if (x === edge) return x;
  const tail = Math.max(24, (high - low) / 3);
  return edge + tail * Math.tanh((tailScale * (x - edge)) / tail);
}

/**
 * Acceleration-driven jelly deformation (matches iOS 26.1 / Glisse TAB_GIVE):
 * Stretches along motion on acceleration, flattens slightly perpendicularly,
 * and rebounds smoothly on stop without cartoonish overshoot.
 */
export function createLensJelly() {
  const stiffness = 109;
  const damping = 8.24;
  const lag = 0.356;
  const gain = 9e-5;
  const most = 0.165;
  const flattens: readonly [number, number] = [1.2, 1.8];
  const stepMax = 1 / 240;

  let speed = 0;
  let trail = 0;
  let stretch = 0;
  let prevVel = 0;

  return {
    reset() {
      speed = 0;
      trail = 0;
      stretch = 0;
      prevVel = 0;
    },
    step(velocityPxPerSec: number, dt: number): { sx: number; sy: number; moving: boolean } {
      const steps = Math.max(1, Math.ceil(dt / stepMax));
      const h = dt / steps;
      const smooth = 1 - Math.exp(-h / lag);
      let acc = 0;
      for (let i = 1; i <= steps; i++) {
        const interp = prevVel + ((velocityPxPerSec - prevVel) * i) / steps;
        speed += (interp * gain - speed) * smooth;
        acc = stiffness * (speed - trail) - damping * stretch;
        stretch += acc * h;
        trail += stretch * h;
      }
      prevVel = velocityPxPerSec;
      const s = most * Math.tanh(stretch / most);
      const sx = 1 + s;
      const sy = Math.max(0.82, 1 - flattens[0] * s - flattens[1] * s * s);
      const moving =
        Math.abs(velocityPxPerSec) > 2 || Math.abs(stretch) > 6e-4 || Math.abs(acc) > 0.015;
      return { sx, sy, moving };
    },
  };
}

/**
 * Detect Chromium-based engines (WebView2 / Android WebView / Chrome / Edge)
 * that support GPU-accelerated SVG `backdrop-filter: url(#...)`.
 */
export function supportsBackdropSvgFilter(): boolean {
  if (typeof navigator === 'undefined' || typeof CSS === 'undefined') return false;
  const isChromium = /Chrome|Chromium|Edg\//i.test(navigator.userAgent);
  return isChromium && CSS.supports('backdrop-filter', 'blur(1px)');
}

let svgHost: SVGSVGElement | null = null;
let filterSeq = 0;

function ensureSvgHost(): SVGSVGElement | null {
  if (typeof document === 'undefined') return null;
  if (svgHost && svgHost.isConnected) return svgHost;
  const ns = 'http://www.w3.org/2000/svg';
  const el = document.createElementNS(ns, 'svg');
  el.setAttribute('aria-hidden', 'true');
  el.style.cssText =
    'position:fixed;width:0;height:0;overflow:hidden;pointer-events:none;visibility:hidden;';
  document.body.appendChild(el);
  svgHost = el;
  return el;
}

const MAX_CACHE = 48;
const rimCache = new Map<string, string>();
const dispCache = new Map<string, string>();

function lruSet<V>(map: Map<string, V>, key: string, val: V) {
  if (map.size >= MAX_CACHE) {
    const first = map.keys().next().value;
    if (first !== undefined) map.delete(first);
  }
  map.set(key, val);
}

/** Rounded rectangle SDF + outward normal at local point (px, py) centered at (0, 0). */
function capsuleSdf(
  px: number,
  py: number,
  hw: number,
  hh: number,
  r: number,
): { edge: number; nx: number; ny: number } {
  const bx = hw - r;
  const by = hh - r;
  const qx = Math.abs(px) - bx;
  const qy = Math.abs(py) - by;
  if (qx > 0 && qy > 0) {
    const len = Math.hypot(qx, qy) || 1;
    return {
      edge: len - r,
      nx: (Math.sign(px) * qx) / len,
      ny: (Math.sign(py) * qy) / len,
    };
  }
  if (qx > qy) {
    return { edge: qx - r, nx: Math.sign(px), ny: 0 };
  }
  return { edge: qy - r, nx: 0, ny: Math.sign(py) };
}

/**
 * Generates Glisse-calibrated opposing-corner specular rim + inner bevel thickness sheen PNG.
 * Combines:
 *   1. Sharp 1.5–2px Fresnel edge specular concentrated on opposing 45°/32° corners (`O`)
 *   2. Soft curved bevel body sheen wrapping inward along the glass thickness (`D`)
 *   3. Subtle overhead top-lip light catch so wide pills stay luminous across their top edge
 */
export function renderOpticalRim(
  w: number,
  h: number,
  radius: number,
  dark: boolean,
  intensity = 1,
): string | null {
  if (typeof document === 'undefined') return null;
  const dpr = Math.min(typeof window !== 'undefined' ? window.devicePixelRatio || 1 : 1, 2);
  const rw = Math.max(16, Math.round(w));
  const rh = Math.max(16, Math.round(h));
  const r = Math.min(Math.round(radius), Math.floor(Math.min(rw, rh) / 2));
  const key = `${rw}|${rh}|${r}|${dark ? 'd' : 'l'}|${dpr.toFixed(1)}|${intensity.toFixed(2)}`;
  const hit = rimCache.get(key);
  if (hit) return hit;

  const cw = Math.max(16, Math.round(rw * dpr));
  const ch = Math.max(16, Math.round(rh * dpr));
  const canvas = document.createElement('canvas');
  canvas.width = cw;
  canvas.height = ch;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  const img = ctx.createImageData(cw, ch);
  const data = img.data;
  const hw = rw / 2;
  const hh = rh / 2;
  // Tight crystal bevel so specular highlight stays crisp on the rim without whitening the interior
  const bevel = Math.min(10, Math.max(5, Math.min(rw, rh) * 0.16));
  const invBevel = 1 / bevel;

  const angle = (dark ? 45 : 32) * (Math.PI / 180);
  const ca = Math.cos(angle);
  const sa = Math.sin(angle);
  const spread = 0.5;
  const yCut = (1 - spread) * Math.SQRT2;
  const bSpan = spread * Math.SQRT2;
  const edgeWidth = dark ? 1.35 : 1.3;
  const edgePower = dark ? 1.3 : 1.2;
  const glowPower = dark ? 1.85 : 1.9;
  const edgeWeight = dark ? 0.5 : 0.76;
  const glowWeight = dark ? 0.08 : 0.18;
  const topLipWeight = dark ? 0.22 : 0.36;
  const bottomLipWeight = dark ? 0.09 : 0.14;
  const masterAlpha = (dark ? 0.68 : 0.9) * intensity;

  for (let py = 0; py < ch; py++) {
    const sy = ((py + 0.5) / ch) * rh - hh;
    const nyNorm = Math.max(-1, Math.min(1, sy / hh));
    for (let px = 0; px < cw; px++) {
      const sx = ((px + 0.5) / cw) * rw - hw;
      const { edge, ny } = capsuleSdf(sx, sy, hw, hh, r);
      if (edge >= 0) continue;

      const depth = -edge;
      const aa = Math.min(1, depth * dpr);
      const nxNorm = Math.max(-1, Math.min(1, sx / hw));
      const diag = Math.abs(nxNorm * ca + nyNorm * sa);

      // 1. Crisp 1.3px Fresnel specular hairline along the outer glass edge
      const rimFalloff = Math.max(0, 1 - depth / edgeWidth);
      const sharpEdge = edgeWeight * rimFalloff * Math.pow(diag, edgePower);

      // 2. Subtle tight bevel catch (zero milky inward haze)
      let bevelGlow = 0;
      if (depth < bevel) {
        const t = depth * invBevel;
        const bezelAmt = 1 - Math.sqrt(Math.max(0, (2 - t) * t));
        const gT = Math.max(0, Math.min(1, (diag - yCut) / bSpan));
        bevelGlow = glowWeight * Math.pow(gT, glowPower) * bezelAmt;
      }

      // 3. Continuous top/bottom crystal lip reflection (matches Apple Music dark glass bar)
      const lipFalloff = Math.max(0, 1 - depth / (edgeWidth * 1.1));
      const topCatch = ny < -0.2 ? topLipWeight * lipFalloff * Math.max(0, -ny) : 0;
      const bottomCatch = ny > 0.2 ? bottomLipWeight * lipFalloff * Math.max(0, ny) : 0;

      const k = Math.min(1, sharpEdge + bevelGlow + topCatch + bottomCatch);
      const a = Math.round(Math.min(1, k * masterAlpha) * aa * 255);
      if (a <= 0) continue;

      const idx = (py * cw + px) * 4;
      data[idx] = 255;
      data[idx + 1] = 255;
      data[idx + 2] = 255;
      data[idx + 3] = a;
    }
  }

  ctx.putImageData(img, 0, 0);
  const url = canvas.toDataURL('image/png');
  lruSet(rimCache, key, url);
  return url;
}

/**
 * Generates a real Snell's-law rounded-capsule bevel displacement map (R=dx, G=dy)
 * as a PNG data URL, computed ONCE per unique dimensions.
 * Center is neutral (128, 128) -> crisp legible glass interior; beveled rim pulls pixels
 * inward along the capsule normal for authentic live optical edge bending.
 */
function buildBezelDisplacementMap(w: number, h: number, radius: number, bevel: number): string | null {
  if (typeof document === 'undefined') return null;
  const cw = Math.max(16, Math.round(w));
  const ch = Math.max(16, Math.round(h));
  const r = Math.min(Math.round(radius), Math.floor(Math.min(cw, ch) / 2));
  const b = Math.max(4, Math.round(bevel));
  const key = `${cw}|${ch}|${r}|${b}`;
  const hit = dispCache.get(key);
  if (hit) return hit;

  const canvas = document.createElement('canvas');
  canvas.width = cw;
  canvas.height = ch;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  const img = ctx.createImageData(cw, ch);
  const data = img.data;
  const hw = cw / 2;
  const hh = ch / 2;
  const invBevel = 1 / b;

  for (let y = 0; y < ch; y++) {
    const py = y + 0.5 - hh;
    for (let x = 0; x < cw; x++) {
      const px = x + 0.5 - hw;
      const { edge, nx, ny } = capsuleSdf(px, py, hw, hh, r);
      const depth = -edge;
      let dx = 0;
      let dy = 0;
      if (depth > 0 && depth < b) {
        const t = depth * invBevel;
        // Quarter-circle Snell bezel refraction curve
        const pull = 1 - Math.sqrt(Math.max(0, (2 - t) * t));
        dx = -nx * pull;
        dy = -ny * pull;
      }
      const idx = (y * cw + x) * 4;
      data[idx] = Math.round(128 + dx * 127);
      data[idx + 1] = Math.round(128 + dy * 127);
      data[idx + 2] = 128;
      data[idx + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const url = canvas.toDataURL('image/png');
  lruSet(dispCache, key, url);
  return url;
}

export interface OpticalLensFilter {
  id: string;
  update(w: number, h: number, radius?: number): void;
  destroy(): void;
}

/**
 * Creates a GPU-cached SVG Snell bezel refraction filter (with optional RGB chromatic dispersion).
 * Uses `userSpaceOnUse` + neutral rgb(128,128,128) flood padding so edges never clip or darken,
 * and exact arithmetic channel addition (not screen blend) so translucent alphas stay true.
 */
export function createOpticalLensFilter(strength = 12, dispersion = 0.16): OpticalLensFilter | null {
  if (!supportsBackdropSvgFilter()) return null;
  const host = ensureSvgHost();
  if (!host) return null;

  const ns = 'http://www.w3.org/2000/svg';
  const id = `sm-lg-lens-${++filterSeq}`;
  const filter = document.createElementNS(ns, 'filter');
  filter.setAttribute('id', id);
  filter.setAttribute('filterUnits', 'userSpaceOnUse');
  filter.setAttribute('primitiveUnits', 'userSpaceOnUse');
  filter.setAttribute('x', '0');
  filter.setAttribute('y', '0');
  filter.setAttribute('color-interpolation-filters', 'sRGB');

  const neutral = document.createElementNS(ns, 'feFlood');
  neutral.setAttribute('flood-color', 'rgb(128, 128, 128)');
  neutral.setAttribute('result', 'neutral');

  const feImg = document.createElementNS(ns, 'feImage');
  feImg.setAttribute('x', '0');
  feImg.setAttribute('y', '0');
  feImg.setAttribute('result', 'dispRaw');
  feImg.setAttribute('preserveAspectRatio', 'none');

  const padded = document.createElementNS(ns, 'feComposite');
  padded.setAttribute('in', 'dispRaw');
  padded.setAttribute('in2', 'neutral');
  padded.setAttribute('operator', 'over');
  padded.setAttribute('result', 'dispMap');

  filter.append(neutral, feImg, padded);

  if (dispersion <= 0.005) {
    // Pure achromatic Snell refraction (zero rainbow at rest, ultra-fast single pass)
    const disp = document.createElementNS(ns, 'feDisplacementMap');
    disp.setAttribute('in', 'SourceGraphic');
    disp.setAttribute('in2', 'dispMap');
    disp.setAttribute('scale', String(strength));
    disp.setAttribute('xChannelSelector', 'R');
    disp.setAttribute('yChannelSelector', 'G');
    filter.append(disp);
  } else {
    // Subtle RGB prism dispersion along the curved bevel (used for lifted lens & vivid pills)
    const makeChannel = (
      name: string,
      scale: number,
      matrix: string,
    ): [SVGElement, SVGElement] => {
      const disp = document.createElementNS(ns, 'feDisplacementMap');
      disp.setAttribute('in', 'SourceGraphic');
      disp.setAttribute('in2', 'dispMap');
      disp.setAttribute('scale', String(scale));
      disp.setAttribute('xChannelSelector', 'R');
      disp.setAttribute('yChannelSelector', 'G');
      disp.setAttribute('result', `${name}Disp`);

      const mat = document.createElementNS(ns, 'feColorMatrix');
      mat.setAttribute('in', `${name}Disp`);
      mat.setAttribute('type', 'matrix');
      mat.setAttribute('values', matrix);
      mat.setAttribute('result', `${name}Ch`);
      return [disp, mat];
    };

    const [rDisp, rMat] = makeChannel(
      'r',
      strength * (1 + dispersion),
      '1 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 0.3334 0',
    );
    const [gDisp, gMat] = makeChannel(
      'g',
      strength,
      '0 0 0 0 0  0 1 0 0 0  0 0 0 0 0  0 0 0 0.3333 0',
    );
    const [bDisp, bMat] = makeChannel(
      'b',
      strength * (1 - dispersion),
      '0 0 0 0 0  0 0 0 0 0  0 0 1 0 0  0 0 0 0.3333 0',
    );

    const rg = document.createElementNS(ns, 'feComposite');
    rg.setAttribute('in', 'rCh');
    rg.setAttribute('in2', 'gCh');
    rg.setAttribute('operator', 'arithmetic');
    rg.setAttribute('k2', '1');
    rg.setAttribute('k3', '1');
    rg.setAttribute('result', 'rgCh');

    const rgb = document.createElementNS(ns, 'feComposite');
    rgb.setAttribute('in', 'rgCh');
    rgb.setAttribute('in2', 'bCh');
    rgb.setAttribute('operator', 'arithmetic');
    rgb.setAttribute('k2', '1');
    rgb.setAttribute('k3', '1');

    filter.append(rDisp, rMat, gDisp, gMat, bDisp, bMat, rg, rgb);
  }

  host.appendChild(filter);

  let lastW = 0;
  let lastH = 0;
  let lastR = -1;

  return {
    id,
    update(w: number, h: number, radius?: number) {
      const rw = Math.round(w);
      const rh = Math.round(h);
      const r = Math.round(radius ?? rh / 2);
      if (
        rw < 16 ||
        rh < 16 ||
        (Math.abs(rw - lastW) < 2 && Math.abs(rh - lastH) < 2 && Math.abs(r - lastR) < 2)
      ) {
        return;
      }
      lastW = rw;
      lastH = rh;
      lastR = r;
      const bevel = Math.min(20, Math.max(8, Math.round(Math.min(rw, rh) * 0.32)));
      const url = buildBezelDisplacementMap(rw, rh, r, bevel);
      if (url) {
        filter.setAttribute('width', String(rw));
        filter.setAttribute('height', String(rh));
        feImg.setAttribute('href', url);
        feImg.setAttribute('width', String(rw));
        feImg.setAttribute('height', String(rh));
      }
    },
    destroy() {
      filter.remove();
    },
  };
}

export interface OpticalGlassOptions {
  /** Snell bezel refraction strength in px (Chromium). Default: 11. */
  strength?: number;
  /** Subtle RGB dispersion on resting glass (0 = pure achromatic crystal). Default: 0. */
  dispersion?: number;
  /** Rim brightness multiplier. Default: 1. */
  rimIntensity?: number;
  /** Enable press-localized radial inner light (zero idle cursor glow). Default: true. */
  interactivePress?: boolean;
}

/**
 * Binds authentic Liquid Glass optics to any floating glass surface element:
 * - Paints Glisse-calibrated pixel-accurate specular rim (`--lg-rim`) on ALL browsers/WebViews
 * - Attaches live Snell bezel refraction (`--lg-filter: url(#...)`) on Chromium WebViews
 * - Reacts automatically to element resize, theme switch (dark/light), and glass mode toggle
 * - Optional press-only localized glass flash (strictly zero idle hover flashlight)
 */
export function bindOpticalGlass(
  el: HTMLElement | null,
  opts: OpticalGlassOptions = {},
): () => void {
  if (!el || typeof window === 'undefined') return () => {};

  const strength = opts.strength ?? 11;
  const dispersion = opts.dispersion ?? 0;
  const rimIntensity = opts.rimIntensity ?? 1;
  const interactivePress = opts.interactivePress ?? true;

  let filter: OpticalLensFilter | null = null;
  let lastKey = '';

  const readRadius = (w: number, h: number): number => {
    const raw = parseFloat(getComputedStyle(el).borderTopLeftRadius);
    if (!Number.isFinite(raw)) return Math.min(w, h) / 2;
    return Math.min(raw, Math.min(w, h) / 2);
  };

  const sync = () => {
    const solid = document.documentElement.dataset.glass === 'solid';
    if (solid) {
      if (el.dataset.hasRefract) delete el.dataset.hasRefract;
      if (el.dataset.rim) delete el.dataset.rim;
      el.style.removeProperty('--lg-rim');
      el.style.removeProperty('--lg-filter');
      lastKey = 'solid';
      return;
    }

    const rect = el.getBoundingClientRect();
    const w = Math.round(rect.width);
    const h = Math.round(rect.height);
    if (w < 16 || h < 16) return;

    const r = Math.round(readRadius(w, h));
    const dark = document.documentElement.dataset.theme === 'dark';
    const key = `${w}|${h}|${r}|${dark ? 'd' : 'l'}`;
    if (key === lastKey) return;
    lastKey = key;

    const rimUrl = renderOpticalRim(w, h, r, dark, rimIntensity);
    if (rimUrl) {
      el.style.setProperty('--lg-rim', `url("${rimUrl}")`);
      el.dataset.rim = 'true';
    }

    if (supportsBackdropSvgFilter() && strength > 0) {
      if (!filter) filter = createOpticalLensFilter(strength, dispersion);
      if (filter) {
        filter.update(w, h, r);
        el.style.setProperty('--lg-filter', `url(#${filter.id})`);
        el.dataset.hasRefract = 'true';
      }
    }
  };

  let ro: ResizeObserver | null = null;
  if (typeof ResizeObserver !== 'undefined') {
    ro = new ResizeObserver(() => sync());
    ro.observe(el);
  }

  let mo: MutationObserver | null = null;
  if (typeof MutationObserver !== 'undefined') {
    mo = new MutationObserver(() => sync());
    mo.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-glass'],
    });
  }

  const onPointerDown = (e: PointerEvent) => {
    if (!interactivePress || document.documentElement.dataset.glass === 'solid') return;
    const rect = el.getBoundingClientRect();
    el.style.setProperty('--lg-px', `${Math.round(e.clientX - rect.left)}px`);
    el.style.setProperty('--lg-py', `${Math.round(e.clientY - rect.top)}px`);
    el.dataset.pressed = '';
  };
  const clearPressed = () => {
    delete el.dataset.pressed;
  };

  if (interactivePress) {
    el.addEventListener('pointerdown', onPointerDown, { passive: true });
    window.addEventListener('pointerup', clearPressed, { passive: true });
    window.addEventListener('pointercancel', clearPressed, { passive: true });
  }

  // Initial sync after layout settles
  const rafId = requestAnimationFrame(sync);

  return () => {
    cancelAnimationFrame(rafId);
    ro?.disconnect();
    mo?.disconnect();
    if (interactivePress) {
      el.removeEventListener('pointerdown', onPointerDown);
      window.removeEventListener('pointerup', clearPressed);
      window.removeEventListener('pointercancel', clearPressed);
      delete el.dataset.pressed;
    }
    delete el.dataset.hasRefract;
    delete el.dataset.rim;
    el.style.removeProperty('--lg-rim');
    el.style.removeProperty('--lg-filter');
    filter?.destroy();
    filter = null;
  };
}
