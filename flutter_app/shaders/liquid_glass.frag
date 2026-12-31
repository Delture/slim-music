#version 460 core

#include <flutter/runtime_effect.glsl>

// Flutter Impeller ImageFilter.shader 契约：
// 1. 首个 uniform 必须为 vec2（引擎自动填入输入纹理物理尺寸）
// 2. 至少存在一个 sampler2D（引擎自动绑定 BackdropFilter 背景画面）
uniform vec2 uSize;
uniform vec4 uRect;      // 控件物理像素边界 (left, top, width, height)
uniform float uRadius;   // 物理像素圆角半径
uniform float uDark;     // 1.0 深色 / 0.0 浅色
uniform float uBevel;    // 物理像素边缘凸面折射带厚度
uniform float uInteract; // 0.0 静息 / ~0.45 悬停 / 1.0 按压
uniform sampler2D uTexture;

out vec4 fragColor;

// 圆角胶囊/矩形有符号距离函数（SDF）
float roundedBoxSdf(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// 解析平滑数值法线（从几何中心指向外轮廓）
vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float radius, float eps) {
  float dx = roundedBoxSdf(p + vec2(eps, 0.0), halfSize, radius) -
             roundedBoxSdf(p - vec2(eps, 0.0), halfSize, radius);
  float dy = roundedBoxSdf(p + vec2(0.0, eps), halfSize, radius) -
             roundedBoxSdf(p - vec2(0.0, eps), halfSize, radius);
  vec2 grad = vec2(dx, dy);
  float len = length(grad);
  return len > 1e-4 ? grad / len : vec2(0.0, -1.0);
}

vec2 safeUv(vec2 px, vec2 texSize) {
  vec2 inv = 1.0 / max(texSize, vec2(1.0));
  return clamp(px * inv, vec2(0.001), vec2(0.999));
}

// 双环 9 点平滑柔焦采样：中心清透锐利，边缘柔和无锯齿
vec3 sampleSoft9(vec2 px, vec2 texSize, float spread) {
  vec2 d1 = vec2(spread * 0.62, spread * 0.62);
  float d2 = spread * 1.18;
  vec3 c = texture(uTexture, safeUv(px, texSize)).rgb * 0.28;
  c += texture(uTexture, safeUv(px + vec2(d1.x, d1.y), texSize)).rgb * 0.11;
  c += texture(uTexture, safeUv(px + vec2(-d1.x, d1.y), texSize)).rgb * 0.11;
  c += texture(uTexture, safeUv(px + vec2(d1.x, -d1.y), texSize)).rgb * 0.11;
  c += texture(uTexture, safeUv(px + vec2(-d1.x, -d1.y), texSize)).rgb * 0.11;
  c += texture(uTexture, safeUv(px + vec2(d2, 0.0), texSize)).rgb * 0.07;
  c += texture(uTexture, safeUv(px + vec2(-d2, 0.0), texSize)).rgb * 0.07;
  c += texture(uTexture, safeUv(px + vec2(0.0, d2), texSize)).rgb * 0.07;
  c += texture(uTexture, safeUv(px + vec2(0.0, -d2), texSize)).rgb * 0.07;
  return c;
}

// 轻量 5 点柔化单通道采样，用于边缘色散通道抗锯齿
vec3 sampleSoft5(vec2 px, vec2 texSize, float spread) {
  vec3 c = texture(uTexture, safeUv(px, texSize)).rgb * 0.44;
  c += texture(uTexture, safeUv(px + vec2(spread, spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(-spread, spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(spread, -spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(-spread, -spread), texSize)).rgb * 0.14;
  return c;
}

// 适度提升玻璃背后色彩鲜活度，呈现 Apple 原生液态玻璃的透亮感而非灰雾感
vec3 adjustVibrancy(vec3 rgb, float boost) {
  float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
  return clamp(mix(vec3(luma), rgb, 1.0 + boost), 0.0, 1.0);
}

// 按 Snell 定律计算通过凸透镜边缘后的物理像素偏移
vec2 snellOffset(vec3 normal3d, float ior, float thickness) {
  vec3 refr = refract(vec3(0.0, 0.0, -1.0), normal3d, 1.0 / ior);
  return refr.xy / max(-refr.z, 0.28) * thickness;
}

void main() {
  vec2 fragPx = FlutterFragCoord().xy;
  vec2 texSize = max(uSize, vec2(1.0));

  vec2 rectPos = uRect.xy;
  vec2 rectSize = max(uRect.zw, vec2(2.0));
  vec2 halfSize = rectSize * 0.5;
  float minHalf = min(halfSize.x, halfSize.y);
  float radius = clamp(uRadius, 1.0, minHalf);
  float bevel = clamp(uBevel, 6.0, minHalf);
  float pxScale = clamp(bevel / 14.0, 1.0, 4.0);
  float interact = clamp(uInteract, 0.0, 1.0);

  vec2 local = fragPx - (rectPos + halfSize);
  float dist = roundedBoxSdf(local, halfSize, radius);
  float inside = max(0.0, -dist);

  // 3D 凸面玻璃高度场：中心平坦（s=0），边缘 bevel 带按四次曲面平滑弯折（s->1）
  float s = clamp(1.0 - inside / bevel, 0.0, 1.0);
  float edgeCurvature = pow(s, 1.75);
  vec2 normal2d = roundedBoxNormal(local, halfSize, radius, 0.75 * pxScale);

  // 构造 3D 凸透镜表面法线
  float sinTheta = clamp(edgeCurvature * (0.84 + interact * 0.05), 0.0, 0.89);
  float cosTheta = sqrt(max(0.02, 1.0 - sinTheta * sinTheta));
  vec3 normal3d = vec3(normal2d * sinTheta, cosTheta);

  // 物理 Snell 折射 + 真实色散（仅在曲率边缘带自然分裂 R/G/B，中心色散严格为 0）
  float lensThickness = bevel * (0.98 + interact * 0.14);
  vec2 offsetG = snellOffset(normal3d, 1.52, lensThickness);
  float softSpread = mix(1.55, 2.95, edgeCurvature) * pxScale;

  vec3 glassRgb;
  if (edgeCurvature > 0.04) {
    // 不同波长在玻璃中的折射率差异：红光折射较弱、蓝光折射更强
    vec2 offsetR = snellOffset(normal3d, 1.44, lensThickness);
    vec2 offsetB = snellOffset(normal3d, 1.62, lensThickness);
    // 沿边缘法线追加极克制的棱镜色散增强（与 Snell 折射同向：红光少偏折、蓝光多偏折）
    vec2 extraDisp = normal2d * (edgeCurvature * 1.45 * pxScale);
    vec3 gSample = sampleSoft9(fragPx + offsetG, texSize, softSpread);
    float rChan = sampleSoft5(fragPx + offsetR + extraDisp, texSize, softSpread * 0.72).r;
    float bChan = sampleSoft5(fragPx + offsetB - extraDisp, texSize, softSpread * 0.72).b;
    float dispWeight = smoothstep(0.04, 0.45, edgeCurvature) * 0.82;
    glassRgb = mix(gSample, vec3(rChan, gSample.g, bChan), dispWeight);
  } else {
    glassRgb = sampleSoft9(fragPx + offsetG, texSize, softSpread);
  }

  // 提升玻璃背后透光质感（轻微鲜活度与环境提亮）
  glassRgb = adjustVibrancy(glassRgb, mix(0.10, 0.16, uDark));

  // 高通透玻璃染色：大幅降低深灰雾感，同时根据底层明暗自适应保障图标/文字对比度
  float bgLuma = dot(glassRgb, vec3(0.2126, 0.7152, 0.0722));
  vec3 tintColor = mix(vec3(0.985, 0.988, 0.996), vec3(0.095, 0.098, 0.112), uDark);
  float baseAlpha = mix(0.39, 0.27, uDark);
  float adaptiveGuard = uDark > 0.5
      ? smoothstep(0.55, 0.95, bgLuma) * 0.11
      : smoothstep(0.35, 0.05, bgLuma) * 0.08;
  float edgeThickness = edgeCurvature * mix(0.07, 0.06, uDark);
  float tintAlpha = clamp(baseAlpha + adaptiveGuard + edgeThickness, 0.18, 0.58);
  vec3 tinted = mix(glassRgb, tintColor, tintAlpha);

  // 表面微弱环境天光渐变（顶部略亮、底部微收，增强立体体量）
  float verticalNorm = clamp(local.y / max(halfSize.y, 1.0), -1.0, 1.0);
  float topSheen = smoothstep(0.2, -1.0, verticalNorm) * mix(0.05, 0.032, uDark);
  tinted += vec3(topSheen + interact * mix(0.035, 0.045, uDark));

  // 精细 Fresnel 镜面高光环边（主光左上 + 次级右下反光 + 连续切边反光）
  float rimSharp = smoothstep(2.4 * pxScale, 0.0, inside);
  float rimSoft = smoothstep(6.0 * pxScale, 0.0, inside);
  float fresnel = pow(1.0 - cosTheta, 2.4);

  vec2 lightPrimary = normalize(vec2(-0.58, -0.81));
  vec2 lightSecondary = normalize(vec2(0.58, 0.81));
  float specA = pow(max(dot(normal2d, lightPrimary), 0.0), 2.8);
  float specB = pow(max(dot(normal2d, lightSecondary), 0.0), 3.4);
  float topLip = pow(max(-normal2d.y, 0.0), 1.6) * smoothstep(2.0 * pxScale, 0.0, inside);

  float specBase = mix(0.56, 0.34, uDark) * (1.0 + interact * 0.38);
  float rimEnergy = rimSharp * (0.20 + specA * 0.92 + specB * 0.44) +
                    topLip * 0.28 +
                    rimSoft * fresnel * 0.22;
  vec3 specular = vec3(1.0) * rimEnergy * specBase;

  // 极克制的内缘暗影层次，界定凸面弧度而非压黑整个框
  float innerShade = smoothstep(bevel * 0.52, bevel * 0.08, inside) *
                     (1.0 - rimSharp) *
                     mix(0.02, 0.055, uDark);

  vec3 finalRgb = clamp(tinted + specular - vec3(innerShade), 0.0, 1.0);
  fragColor = vec4(finalRgb, 1.0);
}
