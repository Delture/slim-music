#version 460 core

#include <flutter/runtime_effect.glsl>

// SlimMusic v4 Wave 3 Apple Liquid Glass 物理光学着色器
// 融合 liquidglass.onemorethink.dev 与 glisse.kelvinzhang.ca 光学核心：
//   1. 精确圆角/胶囊 SDF 与连续解析外法线；
//   2. 逻辑尺度归一化 + 复合凸面 Bezel 剖面（1/4 圆弧 + 平滑穹顶），
//      薄条/胶囊斜面宽度自动限制在短边 ≤24% 以内，避免斜面吞没内腔；
//      中心凸透镜微放大（zoom=1.032）、按压微增强；
//   3. 内腔 13-tap 零质心黄金角 Vogel 圆盘柔焦（均匀无网格鬼影，半径随 uFrost
//      扩展至逻辑 28px 上限）+ 外缘 18-tap 同阶柔焦光谱采样（3 通道各 1 中心 + 5 散点
//      沿折射向直接 R/G/B 偏移，严格限定在外缘切边 x<0.62；最坏每像素 18 tap ≤20，
//      无色散二次模糊、无点采样混叠、无内腔彩虹纹）；
//   4. 通透色彩管线：自适应鲜活度（1.62–1.72，高色度/高亮自动保护）+ 温和深色白底
//      滚降 + 随 uFrost 平滑分层的磨砂本体染色（浅 #fff 26%–56% / 深 #282828 32%–63%），
//      兼顾真实 App 列表文字可读性与通透玻璃感，不洗白浅灰 #F5F5F7；
//   5. 3D 玻璃立体雕塑：顶左冷白锐利 2.1–2.4px 切边高光弧 + 柔宽内 glow、
//      底右暖焦散回光 + 底右内暗折线/contact shadow、3D 曲面 Fresnel、指针追光；
//   6. Flutter 3.50.1 Impeller GLES 兼容：不执行无条件 Y 轴翻转（#71，
//      Flutter 3.50.1 已在 GLES 顶点 epilogue 注入 Y 翻转，离屏 FBO 纹理同 Metal/Vulkan）。
//
// 双后端兼容契约：
// - uMode < 0.5：Impeller ImageFilter.shader（uSize 由引擎自动覆写为背景纹理物理尺寸，
//   FlutterFragCoord() 与 uRect 为屏幕全局物理像素坐标）；
// - uMode >= 0.5：Skia Canvas.drawRRect + FragmentShader（uSize 为控件逻辑尺寸，
//   FlutterFragCoord() 为控件局部逻辑坐标，通过 uBackdropRect 映射到捕获背景纹理）。

uniform vec2 uSize;          // [0, 1] Impeller: 背景纹理物理尺寸 | Skia: 控件逻辑尺寸
uniform vec4 uRect;          // [2..5] 控件边界 (left, top, width, height)
uniform vec4 uBackdropRect;  // [6..9] Skia 模式下控件在背景纹理中的逻辑位置与背景尺寸 (ox, oy, bw, bh)
uniform float uRadius;       // [10] 圆角半径（与 uRect 同单位）
uniform float uDark;         // [11] 1.0 深色 / 0.0 浅色
uniform float uBevel;        // [12] 边缘凸透镜折射带宽度（与 uRect 同单位）
uniform float uFrost;        // [13] 柔焦扩散强度（建议 pill 4.5–6 / bar 6.5–8 / panel 14–16.5）
uniform float uBend;         // [14] 折射强度倍率（默认 ~0.8–0.9）
uniform float uDispersion;   // [15] 棱镜色散强度（0.0 ~ 1.0）
uniform float uInteract;     // [16] 交互强度：0.0 静息 / ~0.45 悬停 / 1.0 按压
uniform vec2 uPointer;       // [17, 18] 归一化指针位置 (-1..1, -1..1)
uniform float uDpr;          // [19] 像素缩放比（Impeller: dpr | Skia: 1.0）
uniform float uMode;         // [20] 0.0 Impeller ImageFilter | 1.0 Skia Backdrop Texture | 2.0 Skia 无背景纹理纯光学模式
uniform vec4 uSurfaceRgb;    // [21..24] 背景基础画布色 (r, g, b, tintOverrideAlpha)
uniform sampler2D uTexture;  // sampler 0: 背景画面纹理

out vec4 fragColor;

// 圆角矩形 / 胶囊有符号距离函数（内部 < 0，边界 = 0）
float roundedBoxSdf(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// 精确解析外法线（沿圆角弧面平滑转向）
vec2 roundedBoxOutwardNormal(vec2 p, vec2 halfSize, float radius) {
  vec2 sgn = vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
  vec2 roundPos = abs(p) - halfSize + vec2(radius);
  if (roundPos.x > 0.0 && roundPos.y > 0.0) {
    float len = length(roundPos);
    return len > 1e-4 ? sgn * (roundPos / len) : normalize(sgn);
  }
  return roundPos.x > roundPos.y ? vec2(sgn.x, 0.0) : vec2(0.0, sgn.y);
}

// 将控件坐标系下的采样点转换为 uTexture 的安全 UV
vec2 toSampleUv(vec2 pos) {
  if (uMode < 0.5) {
    // Flutter 3.50.1 Impeller（Vulkan/Metal/GLES）背景纹理均已 top-down 对齐，
    // 不应再无条件翻转 Y 轴（否则 Android GLES 双重翻转）。
    vec2 inv = 1.0 / max(uSize, vec2(1.0));
    return clamp(pos * inv, vec2(0.0005), vec2(0.9995));
  }
  vec2 uv = (uBackdropRect.xy + pos) / max(uBackdropRect.zw, vec2(1.0));
  return clamp(uv, vec2(0.0005), vec2(0.9995));
}

vec3 fetchBackdrop(vec2 pos) {
  if (uMode > 1.5) {
    return uSurfaceRgb.rgb;
  }
  return texture(uTexture, toSampleUv(pos)).rgb;
}

// 13-tap 零质心黄金角 Vogel 圆盘柔焦（无网格/辐条鬼影，σ_eff ≈ 0.457R）
// 中心 0.16 + 12 个零质心 Vogel 采样点各 0.07，总权重 1.0；
// uFrost 映射：R_logical = clamp(uFrost * 1.75, 0.0, 28.0)
// => pill(5–6) σ≈4.0–4.8px、bar(7–8) σ≈5.6–6.4px、panel(14–16) σ≈11.2–12.8px
vec3 sampleSoft13(vec2 pos, float R) {
  if (uMode > 1.5 || R <= 0.25) {
    return fetchBackdrop(pos);
  }
  vec3 sum = fetchBackdrop(pos) * 0.16;
  sum += fetchBackdrop(pos + R * vec2( 0.17227, -0.03891)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2(-0.29255,  0.19991)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.00805, -0.49360)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.29674,  0.38969)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2(-0.63487, -0.14557)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.53937, -0.40227)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2(-0.22292,  0.67184)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2(-0.39623, -0.74050)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.75870,  0.24980)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2(-0.85430,  0.30058)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.36462, -0.88614)) * 0.07;
  sum += fetchBackdrop(pos + R * vec2( 0.26113,  0.89517)) * 0.07;
  return sum;
}

// 18-tap 外缘柔焦+锐利色散采样：R/G/B 各自以 refractedPos (+spread/0/-spread) 为中心，
// 叠加 1 中心 + 5 等角零质心五边形采样（半径 0.71387R，与 Vogel-13 同阶 E[r²]=0.4179 / σ=0.457R），
// 保持清晰 R-B 光谱分离的同时消除 1px 点采样混叠与内外腔模糊跳变。
vec3 sampleDispBlur18(vec2 pos, vec2 spread, float R) {
  vec2 pR = pos + spread;
  vec2 pG = pos;
  vec2 pB = pos - spread;
  float r = fetchBackdrop(pR).r * 0.180
    + fetchBackdrop(pR + R * vec2( 0.68198,  0.21096)).r * 0.164
    + fetchBackdrop(pR + R * vec2( 0.01011,  0.71380)).r * 0.164
    + fetchBackdrop(pR + R * vec2(-0.67574,  0.23019)).r * 0.164
    + fetchBackdrop(pR + R * vec2(-0.42774, -0.57153)).r * 0.164
    + fetchBackdrop(pR + R * vec2( 0.41138, -0.58341)).r * 0.164;
  float g = fetchBackdrop(pG).g * 0.180
    + fetchBackdrop(pG + R * vec2( 0.68198,  0.21096)).g * 0.164
    + fetchBackdrop(pG + R * vec2( 0.01011,  0.71380)).g * 0.164
    + fetchBackdrop(pG + R * vec2(-0.67574,  0.23019)).g * 0.164
    + fetchBackdrop(pG + R * vec2(-0.42774, -0.57153)).g * 0.164
    + fetchBackdrop(pG + R * vec2( 0.41138, -0.58341)).g * 0.164;
  float b = fetchBackdrop(pB).b * 0.180
    + fetchBackdrop(pB + R * vec2( 0.68198,  0.21096)).b * 0.164
    + fetchBackdrop(pB + R * vec2( 0.01011,  0.71380)).b * 0.164
    + fetchBackdrop(pB + R * vec2(-0.67574,  0.23019)).b * 0.164
    + fetchBackdrop(pB + R * vec2(-0.42774, -0.57153)).b * 0.164
    + fetchBackdrop(pB + R * vec2( 0.41138, -0.58341)).b * 0.164;
  return vec3(r, g, b);
}

float luminance(vec3 c) {
  return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

void main() {
  vec2 fragPos = FlutterFragCoord().xy;
  vec2 rectPos = uMode < 0.5 ? uRect.xy : vec2(0.0);
  vec2 rectSize = uMode < 0.5 ? max(uRect.zw, vec2(2.0)) : max(uSize, vec2(2.0));
  vec2 halfSize = rectSize * 0.5;
  vec2 center = rectPos + halfSize;
  float minHalf = min(halfSize.x, halfSize.y);
  float px = max(uDpr, 0.5);

  float minHalfLogical = minHalf / px;
  float shortSideLogical = min(rectSize.x, rectSize.y) / px;

  float radius = clamp(uRadius, 1.0, minHalf);
  // 薄条/胶囊斜面宽度收敛到短边 ≤24%，面板保留显式宽斜面
  float bevelLogicalRaw = uBevel > 0.1 * px
    ? (uBevel / px)
    : clamp(shortSideLogical * 0.28, 8.0, 22.0);
  float bevelLogical = clamp(
    bevelLogicalRaw,
    4.0,
    min(minHalfLogical * 0.62, shortSideLogical * 0.24)
  );
  float bevelDepth = bevelLogical * px;
  float interact = clamp(uInteract, 0.0, 1.0);

  vec2 from = fragPos - center;
  float edge = roundedBoxSdf(from, halfSize, radius);

  // desyncGuard: 若 Impeller 落在嵌套 SaveLayer 子 pass 导致坐标失配（#71），
  // 优雅退化为平静半透磨砂，避免整块死白/错位彩虹硬切。
  bool impellerDesync = (uMode < 0.5) && (edge > 0.75 * px);
  float inside = impellerDesync ? bevelDepth * 0.55 : max(0.0, -edge);
  float insideLogical = inside / px;

  // 平滑解析外法线
  vec2 outN = roundedBoxOutwardNormal(from, halfSize, max(radius, bevelDepth * 0.5));

  // 归一化凸面 Bezel 剖面：融合 1/4 圆弧锐利外缘 + 宽平滑穹顶曲率
  // x=0 外缘最大折射，x=1 斜面内界平滑归零
  float x = clamp(inside / max(bevelDepth, 0.001), 0.0, 1.0);
  float arcProfile = 1.0 - sqrt(max(0.0, (2.0 - x) * x));
  float domeProfile = pow(1.0 - x, 1.45);
  float bendProfile = mix(arcProfile, domeProfile, 0.42);

  // 中心凸透镜轻放大 + 收敛后的边缘折射吸入
  float zoom = 1.032 + interact * 0.022;
  float bendReach = bevelDepth * 0.95 * max(uBend, 0.25) * (1.0 + interact * 0.16);
  float pull = bendReach * bendProfile;
  vec2 refractedPos = center + from / zoom - outN * pull;

  // 内腔 13-tap Vogel 柔焦（大半径真霜化）+ 外缘 18-tap 柔焦色散（仅外缘 x<0.62）
  float softRadius = clamp(uFrost * 1.75 * px, 0.0, 28.0 * px);
  float dispAmt = clamp(uDispersion * 0.62, 0.0, 0.36) * (1.0 + interact * 0.12);
  vec2 spread = outN * (pull * dispAmt);
  float spreadLen = length(spread);

  vec3 glassRgb;
  if (uMode > 1.5) {
    glassRgb = uSurfaceRgb.rgb;
  } else {
    // 色散严格集中在外缘切边（x<0.62，内腔 x>=0.62 零色散）；
    // 仅在真正存在可见稀疏且未触内腔时启用 18-tap 柔焦色散，其余走 13-tap Vogel 柔焦
    float edgeFocus = (1.0 - smoothstep(0.28, 0.62, x)) *
                      smoothstep(0.04, 0.22, bendProfile);
    bool useDisp = (uFrost > 0.1) && (softRadius > 0.25) &&
                   (spreadLen > 0.18 * px) && (edgeFocus > 0.01);
    if (useDisp) {
      glassRgb = sampleDispBlur18(refractedPos, spread, softRadius);
    } else {
      glassRgb = sampleSoft13(refractedPos, softRadius);
    }
  }

  // 1. 通透鲜活度提纯（补偿磨砂 veil 下的彩度，自适应保护高色度/高亮）
  float rawLuma = luminance(glassRgb);
  float rawMax = max(glassRgb.r, max(glassRgb.g, glassRgb.b));
  float rawMin = min(glassRgb.r, min(glassRgb.g, glassRgb.b));
  float rawChroma = rawMax - rawMin;

  float satBase = mix(1.62, 1.72, uDark);
  float satChromaGuard = 1.0 - 0.14 * smoothstep(0.50, 0.84, rawChroma);
  float satLumaGuard = 1.0 - 0.38 * smoothstep(0.86, 0.99, rawLuma);
  float sat = mix(1.0, satBase * satChromaGuard, satLumaGuard);
  vec3 vivid = clamp(mix(vec3(rawLuma), glassRgb, sat), 0.0, 1.0);

  // 深色模式对极亮白底做温和滚降（保持可读与质感，不压死）
  if (uDark > 0.01) {
    float lumaV = luminance(vivid);
    float brightRoll = smoothstep(0.74, 0.99, lumaV);
    vivid = mix(vivid, vivid * vec3(0.84, 0.84, 0.86), uDark * brightRoll * 0.50);
  }

  // 2. 随 uFrost 平滑分层的玻璃本体染色（浅 #fff 26%–56% / 深 #282828 32%–63%）
  // pill(4.5–6): 浅 ~0.39–0.41 / 深 ~0.46–0.48
  // bar(6.5–8.0): 浅 ~0.42–0.44 / 深 ~0.49–0.51
  // panel(14–16.5): 浅 ~0.53–0.56 / 深 ~0.60–0.63
  float frostAmt = pow(clamp(uFrost / 16.0, 0.0, 1.0), 0.68);
  float bodyTintAmt = mix(
    mix(0.26, 0.56, frostAmt),
    mix(0.32, 0.63, frostAmt),
    uDark
  );
  vec3 glassTint = mix(vec3(0.985, 0.992, 1.000), vec3(0.157, 0.157, 0.165), uDark);
  vec3 body = mix(vivid, glassTint, clamp(bodyTintAmt, 0.0, 0.70));

  // 3. 顶部天空微 sheen + 底部暖回光（浅灰底抑制过曝成纯白）
  float vNorm = clamp(from.y / max(halfSize.y, 1.0), -1.0, 1.0);
  float flatBright = smoothstep(0.90, 0.985, rawLuma) *
                     (1.0 - smoothstep(0.025, 0.10, rawChroma)) * (1.0 - uDark);
  float topSheen = (1.0 - smoothstep(-1.0, 0.25, vNorm)) *
                   mix(0.026, 0.036, uDark) * mix(1.0, 0.18, flatBright);
  float bottomBounce = smoothstep(0.25, 1.0, vNorm) * mix(0.010, 0.015, uDark);
  body += vec3(topSheen) + vec3(bottomBounce) * vec3(1.0, 0.95, 0.88);

  // 4. 交互指针追光
  vec2 normPos = from / max(halfSize, vec2(1.0));
  vec2 toPtr = normPos - uPointer;
  float aspect = rectSize.x / max(rectSize.y, 1.0);
  vec2 scaledDelta = vec2(toPtr.x * min(aspect, 4.0) * 0.35, toPtr.y);
  float ptrGlow = exp(-dot(scaledDelta, scaledDelta) * 2.2) * interact * mix(0.10, 0.095, uDark);
  body = mix(body, vec3(0.96, 0.985, 1.0), clamp(ptrGlow, 0.0, 0.35));

  // 5. 3D 边缘立体雕塑（方向光 + Fresnel + 内斜面暗带/底右内暗折线 + 顶左切边高光 + 底右暖焦散）
  vec2 ptrDir = length(uPointer) > 0.05 ? normalize(uPointer) : vec2(-0.7071, -0.7071);
  vec2 keyDir = normalize(mix(vec2(-0.7071, -0.7071), ptrDir, interact * 0.35));
  vec2 fillDir = -keyDir;

  float keyDot = max(dot(outN, keyDir), 0.0);
  float fillDot = max(dot(outN, fillDir), 0.0);
  float flankDot = abs(dot(outN, vec2(-keyDir.y, keyDir.x)));
  float diagFacing = abs(dot(outN, vec2(0.7071, 0.7071)));

  // 3D 曲面法线 Fresnel（斜面越陡越掠射）
  float tilt = clamp(sqrt(clamp(bendProfile, 0.0, 1.0)) * 1.15, 0.0, 1.0);
  float fresnel = pow(clamp(tilt, 0.0, 1.0), 2.6);

  // 5a. 内斜面暗带 + 底右内暗折线（保色相乘法压暗，赋予浅灰/深灰底强立体玻璃厚度）
  float innerRise = smoothstep(0.35, 1.35, insideLogical);
  float bevelReach = clamp(bevelLogical * 0.70, 5.8, 10.5);
  float flankShade = innerRise * (1.0 - smoothstep(1.0, bevelReach, insideLogical));
  float shadeDir = 0.10 + 0.65 * pow(fillDot, 1.15) + 0.42 * pow(flankDot, 1.50);
  float bevelDark = flankShade * shadeDir * mix(0.13, 0.20, uDark);

  float foldEnd = clamp(bevelLogical * 0.28, 4.2, 6.8);
  float foldBand = smoothstep(0.20, 0.90, insideLogical) * (1.0 - smoothstep(1.05, foldEnd, insideLogical));
  float foldDir = pow(fillDot, 1.10) * 0.90 + pow(flankDot, 1.55) * 0.42;
  float foldAmt = foldBand * foldDir * mix(0.22, 0.30, uDark);

  float edgeShadeTotal = clamp(bevelDark + foldAmt, 0.0, 0.44);
  body *= (1.0 - edgeShadeTotal);

  // 5b. 顶左柔宽内导光 glow + 底右暖焦散内晕
  float glowReach = clamp(bevelLogical * 0.56, 5.0, 10.0) * (1.0 + 0.16 * interact);
  float innerGlowBand = smoothstep(0.6, 1.8, insideLogical) * (1.0 - smoothstep(1.8, glowReach, insideLogical));
  float keyInner = innerGlowBand * pow(keyDot, 1.10) * mix(0.22, 0.28, uDark);
  float fillCaustic = innerGlowBand * pow(fillDot, 1.60) * mix(0.055, 0.100, uDark);
  body = mix(body, vec3(0.97, 0.99, 1.00), clamp(keyInner, 0.0, 0.40));
  body = mix(body, vec3(1.00, 0.92, 0.80), clamp(fillCaustic, 0.0, 0.36));

  // 5c. 外缘接触暗线（浅色：底右与侧翼冷炭勾边；深色：极细冷白界定线）
  float contactBand = 1.0 - smoothstep(0.0, 0.95, insideLogical);
  float contactDir = max(fillDot, flankDot * 0.72);
  float lightContact = contactBand * (1.0 - uDark) * mix(0.08, 0.30, contactDir) * (1.0 - 0.90 * clamp(keyDot, 0.0, 1.0));
  body = mix(body, vec3(0.09, 0.10, 0.14), clamp(lightContact, 0.0, 0.36));
  float darkHairline = contactBand * uDark * (0.04 + 0.14 * contactDir + 0.08 * keyDot);
  body = mix(body, vec3(0.88, 0.92, 0.97), clamp(darkHairline, 0.0, 0.24));

  // 5d. 顶左 2.1–2.4px 锐利物理切边高光弧 + 底右暖焦散回光 + 侧翼轻弧
  float rimW = mix(2.15, 2.35, uDark) *
               (0.88 + 0.24 * clamp(diagFacing * 0.7071, 0.0, 1.0)) *
               (1.0 + 0.20 * interact);
  float rimSharp = impellerDesync ? 0.0 : pow(clamp(1.0 - insideLogical / max(rimW, 0.5), 0.0, 1.0), 1.35);

  float keyArc = (pow(keyDot, 0.88) + 0.15 * pow(keyDot, 2.40)) * (1.0 + 0.20 * interact);
  float fillArc = pow(fillDot, 1.45) * mix(0.56, 0.62, uDark);
  float flankArc = pow(flankDot, 2.15) * mix(0.14, 0.17, uDark);

  float keyRimAmt = keyArc * (rimSharp * mix(0.96, 0.88, uDark) + fresnel * 0.20);
  float fillRimAmt = fillArc * (rimSharp * 0.60 + fresnel * 0.14);
  float flankRimAmt = flankArc * (rimSharp * 0.50 + fresnel * 0.08);

  body = mix(body, vec3(1.00, 1.00, 1.00), clamp(keyRimAmt, 0.0, 0.95));
  body = mix(body, vec3(1.00, 0.94, 0.84), clamp(fillRimAmt, 0.0, 0.80));
  body = mix(body, vec3(0.94, 0.97, 1.00), clamp(flankRimAmt, 0.0, 0.52));

  // 6. 形状抗锯齿边缘（Skia 路径像素级平滑边缘；Impeller 由 ClipRRect 裁切）
  float alpha = uMode < 0.5 ? 1.0 : clamp(0.5 - edge, 0.0, 1.0);
  fragColor = vec4(clamp(body, 0.0, 1.0) * alpha, alpha);
}
