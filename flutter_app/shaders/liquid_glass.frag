#version 460 core

#include <flutter/runtime_effect.glsl>

// Flutter Impeller ImageFilter.shader 契约：
// 1. 首个 uniform 必须为 vec2（引擎自动填入输入纹理尺寸）
// 2. 至少存在一个 sampler2D（引擎自动绑定 BackdropFilter 背景画面）
uniform vec2 uSize;
uniform vec4 uRect;    // 控件物理像素边界 (left, top, width, height)
uniform float uRadius; // 物理像素圆角半径
uniform float uDark;   // 1.0 深色 / 0.0 浅色
uniform float uBevel;  // 物理像素边缘折射带厚度
uniform sampler2D uTexture;

out vec4 fragColor;

// 圆角矩形有符号距离函数（SDF）
float roundedBoxSdf(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// 数值法线（从中心指向外边界）
vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float radius) {
  const float eps = 0.75;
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

// 轻量 5 点清透柔化采样，保证中心清透不浑浊
vec3 sampleSoft(vec2 px, vec2 texSize, float spread) {
  vec3 c = texture(uTexture, safeUv(px, texSize)).rgb * 0.44;
  c += texture(uTexture, safeUv(px + vec2(spread, spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(-spread, spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(spread, -spread), texSize)).rgb * 0.14;
  c += texture(uTexture, safeUv(px + vec2(-spread, -spread), texSize)).rgb * 0.14;
  return c;
}

void main() {
  vec2 fragPx = FlutterFragCoord().xy;
  vec2 texSize = max(uSize, vec2(1.0));

  vec2 rectPos = uRect.xy;
  vec2 rectSize = max(uRect.zw, vec2(2.0));
  vec2 halfSize = rectSize * 0.5;
  float radius = clamp(uRadius, 1.0, min(halfSize.x, halfSize.y));
  float bevel = clamp(uBevel, 4.0, min(halfSize.x, halfSize.y));

  vec2 local = fragPx - (rectPos + halfSize);
  float dist = roundedBoxSdf(local, halfSize, radius);
  float inside = max(0.0, -dist);

  // 边缘曲率权重：中心为 0（完全清透），靠近边缘按 Snell 凸面递增
  float t = clamp(1.0 - inside / bevel, 0.0, 1.0);
  float curve = pow(t, 2.25);

  vec2 normal = roundedBoxNormal(local, halfSize, radius);
  float refractMag = curve * bevel * 0.46;
  vec2 refractedPx = fragPx - normal * refractMag;

  // 极克制的边缘光学色散（仅在边缘 1px 内微弱体现玻璃厚度，无彩虹溢出）
  float dispOffset = curve * 0.85;
  float softSpread = mix(1.35, 2.8, curve);
  vec3 centerRgb = sampleSoft(refractedPx, texSize, softSpread);
  float rChan = texture(uTexture, safeUv(refractedPx - normal * dispOffset, texSize)).r;
  float bChan = texture(uTexture, safeUv(refractedPx + normal * dispOffset, texSize)).b;
  vec3 glassRgb = mix(centerRgb, vec3(rChan, centerRgb.g, bChan), 0.35 * curve);

  // 明暗表面克制染色：中心清透，边缘略厚
  vec3 tintColor = mix(vec3(0.985, 0.985, 0.992), vec3(0.115, 0.115, 0.122), uDark);
  float baseAlpha = mix(0.62, 0.54, uDark);
  float edgeThickness = curve * mix(0.12, 0.14, uDark);
  vec3 tinted = mix(glassRgb, tintColor, clamp(baseAlpha + edgeThickness, 0.0, 0.88));

  // 对角 Fresnel 镜面高光与顶部微亮边线（无静态彩虹、无常驻光标聚光灯）
  float rimBand = smoothstep(3.2, 0.0, inside);
  vec2 lightDirA = normalize(vec2(-0.62, -0.78));
  vec2 lightDirB = normalize(vec2(0.62, 0.78));
  float specA = pow(max(dot(normal, lightDirA), 0.0), 3.0);
  float specB = pow(max(dot(normal, lightDirB), 0.0), 3.6);
  float topLip = max(-normal.y, 0.0) * smoothstep(2.4, 0.0, inside);

  float specStrength = mix(0.42, 0.24, uDark);
  vec3 specular = vec3(1.0) * (rimBand * (specA * 0.85 + specB * 0.42) + topLip * 0.22) * specStrength;

  // 深色下边缘内侧压一条极细暗影增强立体分层
  float innerShade = smoothstep(bevel * 0.55, 0.0, inside) * (1.0 - rimBand) * mix(0.03, 0.08, uDark);
  vec3 finalRgb = clamp(tinted + specular - vec3(innerShade), 0.0, 1.0);

  fragColor = vec4(finalRgb, 1.0);
}
