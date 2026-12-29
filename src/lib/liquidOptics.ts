// Authentic Liquid Glass Optical Engine (inspired by Glisse & Liquid Glass UI):
// 1. UIKit-traced acceleration-driven jelly spring (stretches on acceleration, rebounds on settle)
// 2. Real Snell's-law bezel SVG displacement + RGB chromatic dispersion filter (Chromium WebView2/Android WebView)
//    Generated ONCE per lens size offscreen, applied ONLY while lifted/sliding (0 idle GPU cost, 0 rainbow at rest).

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

/**
 * Generate a real Snell's-law rounded-capsule bevel displacement map (R=dx, G=dy)
 * as a PNG data URL, computed ONCE per lens dimensions.
 * Center is neutral (128,128) -> crisp glass interior; beveled rim pulls pixels inward
 * along the capsule normal, creating real optical edge bending & chromatic dispersion.
 */
function buildBezelDisplacementMap(w: number, h: number, radius: number, bevel: number): string | null {
  if (typeof document === 'undefined') return null;
  const cw = Math.max(16, Math.round(w));
  const ch = Math.max(16, Math.round(h));
  const canvas = document.createElement('canvas');
  canvas.width = cw;
  canvas.height = ch;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  const img = ctx.createImageData(cw, ch);
  const data = img.data;
  const hw = cw / 2;
  const hh = ch / 2;
  const r = Math.min(radius, hw, hh);
  const bx = hw - r;
  const by = hh - r;
  const invBevel = 1 / Math.max(1, bevel);

  for (let y = 0; y < ch; y++) {
    const py = y + 0.5 - hh;
    const ay = Math.abs(py);
    const qy = ay - by;
    for (let x = 0; x < cw; x++) {
      const px = x + 0.5 - hw;
      const ax = Math.abs(px);
      const qx = ax - bx;

      let dist: number;
      let nx = 0;
      let ny = 0;

      if (qx > 0 && qy > 0) {
        const len = Math.hypot(qx, qy) || 1;
        dist = len - r;
        nx = (Math.sign(px) * qx) / len;
        ny = (Math.sign(py) * qy) / len;
      } else if (qx > qy) {
        dist = qx - r;
        nx = Math.sign(px);
      } else {
        dist = qy - r;
        ny = Math.sign(py);
      }

      // Inside capsule: depth from outer rim [0..bevel]
      const depth = -dist;
      let dx = 0;
      let dy = 0;
      if (depth > 0 && depth < bevel) {
        const t = depth * invBevel; // 0 at outer rim -> 1 at inner end of bevel
        // Quarter-circle Snell bezel profile: 1 - sqrt((2 - t) * t)
        const pull = 1 - Math.sqrt(Math.max(0, (2 - t) * t));
        // Push sample inward along negative outward normal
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
  return canvas.toDataURL('image/png');
}

export interface OpticalLensFilter {
  id: string;
  update(w: number, h: number): void;
  destroy(): void;
}

/**
 * Creates a GPU-cached SVG refraction + chromatic dispersion filter for a moving pill lens.
 * Red bends 18% further than green, blue bends 18% less -> true optical prism dispersion
 * ONLY around the beveled rim of the lifted lens!
 */
export function createOpticalLensFilter(strength = 14): OpticalLensFilter | null {
  if (!supportsBackdropSvgFilter()) return null;
  const host = ensureSvgHost();
  if (!host) return null;

  const ns = 'http://www.w3.org/2000/svg';
  const id = `sm-lg-lens-${++filterSeq}`;
  const filter = document.createElementNS(ns, 'filter');
  filter.setAttribute('id', id);
  filter.setAttribute('x', '0%');
  filter.setAttribute('y', '0%');
  filter.setAttribute('width', '100%');
  filter.setAttribute('height', '100%');
  filter.setAttribute('color-interpolation-filters', 'sRGB');

  const feImg = document.createElementNS(ns, 'feImage');
  feImg.setAttribute('result', 'dispMap');
  feImg.setAttribute('preserveAspectRatio', 'none');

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

  const [rDisp, rMat] = makeChannel('r', strength * 1.18, '1 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0');
  const [gDisp, gMat] = makeChannel('g', strength, '0 0 0 0 0  0 1 0 0 0  0 0 0 0 0  0 0 0 1 0');
  const [bDisp, bMat] = makeChannel('b', strength * 0.82, '0 0 0 0 0  0 0 0 0 0  0 0 1 0 0  0 0 0 1 0');

  const rg = document.createElementNS(ns, 'feBlend');
  rg.setAttribute('in', 'rCh');
  rg.setAttribute('in2', 'gCh');
  rg.setAttribute('mode', 'screen');
  rg.setAttribute('result', 'rgCh');

  const rgb = document.createElementNS(ns, 'feBlend');
  rgb.setAttribute('in', 'rgCh');
  rgb.setAttribute('in2', 'bCh');
  rgb.setAttribute('mode', 'screen');

  filter.append(feImg, rDisp, rMat, gDisp, gMat, bDisp, bMat, rg, rgb);
  host.appendChild(filter);

  let lastW = 0;
  let lastH = 0;

  return {
    id,
    update(w: number, h: number) {
      const rw = Math.round(w);
      const rh = Math.round(h);
      if (rw < 16 || rh < 16 || (Math.abs(rw - lastW) < 2 && Math.abs(rh - lastH) < 2)) return;
      lastW = rw;
      lastH = rh;
      const bevel = Math.min(18, Math.round(Math.min(rw, rh) * 0.34));
      const url = buildBezelDisplacementMap(rw, rh, rh / 2, bevel);
      if (url) {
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
