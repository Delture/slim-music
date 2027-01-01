#version 460 core

#include <flutter/runtime_effect.glsl>

// SlimMusic v3 Apple Liquid Glass 物理光学着色器
// 融合 liquidglass.onemorethink.dev 与 glisse.kelvinzhang.ca 光学核心：
//   1. 精确圆角/胶囊 SDF 与连续解析外法线；
//   2. 逻辑尺度归一化 + 复合凸面 Bezel 剖面（1/4 圆锐利外弧 + 宽平滑穹顶）
//      与中心凸透镜轻微放大（zoom=1.038）；
//   3. 主体单次 9-tap 各向同性轻柔焦 + 边缘 7-tap Glisse 光谱直接锐利采样
//      （彻底去除 7×5 二次模糊，最坏每像素 ≤16 tap，零二次雾化）；
//   4. 去洗白色彩管线：保留通透对比度与鲜活色度（~1.42–1.52 自适应防裁切），
//      极轻 #fff / #282828 玻璃本体染色，不压扁浅灰 #F5F5F7、不压黑暗底亮部；
//   5. 3D 玻璃立体雕塑：顶左冷白锐利 2.1–2.4px 切边高光弧 + 柔宽内 glow、
//      底右暖焦散回光 + 底右内暗折线/contact shadow、3D 曲面 Fresnel、指针追光；
//   6. Flutter 3.50.1 Impeller GLES 兼容：不执行无条件 uv.y 翻转（#71，
//      Flutter 3.50.1 已在 GLES 顶点着色器 epilogue 注入 Y 翻转，离屏 FBO 纹理同 Metal/Vulkan）。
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
uniform float uFrost;        // [13] 柔焦扩散半径（逻辑像素）
uniform float uBend;         // [14] 折射强度倍率（默认 ~1.0）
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

// 9-tap 各向同性双环轻量高斯柔焦（去块感、保清晰度）
// 内环 4 点 r1=0.50R（45° 轴），外环 4 点 r2=1.05R（旋转 45° 交叉补齐），等效 2σ ≈ 0.96R
vec3 sampleSoft9(vec2 pos, float radius) {
  if (uMode > 1.5 || radius <= 0.25) {
    return fetchBackdrop(pos);
  }
  float r1 = radius * 0.50;
  float r2 = radius * 1.05;
  float r2d = r2 * 0.7071;

  vec3 sum = fetchBackdrop(pos) * 0.24;
  // 内环 4 点（正交）
  sum += fetchBackdrop(pos + vec2( r1, 0.0)) * 0.11;
  sum += fetchBackdrop(pos + vec2(-r1, 0.0)) * 0.11;
  sum += fetchBackdrop(pos + vec2(0.0,  r1)) * 0.11;
  sum += fetchBackdrop(pos + vec2(0.0, -r1)) * 0.11;
  // 外环 4 点（45° 对角）
  sum += fetchBackdrop(pos + vec2( r2d,  r2d)) * 0.08;
  sum += fetchBackdrop(pos + vec2(-r2d,  r2d)) * 0.08;
  sum += fetchBackdrop(pos + vec2( r2d, -r2d)) * 0.08;
  sum += fetchBackdrop(pos + vec2(-r2d, -r2d)) * 0.08;
  return sum;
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
  // 逻辑尺度归一化（短边基准），使 38px 胶囊、60px 播放条与 324px 面板保持连贯光学比例
  float scaleRef = clamp(minHalfLogical, 18.0, 42.0);

  float radius = clamp(uRadius, 1.0, minHalf);
  // 边缘凸透镜斜面宽度（逻辑像素归一，兼容 Impeller 物理 px 与 Skia 逻辑 px）
  float bevelLogicalRaw = uBevel > 0.1 * px ? (uBevel / px) : clamp(shortSideLogical * 0.30, 8.0, 22.0);
  float bevelLogical = clamp(bevelLogicalRaw, 4.0, minHalfLogical * 0.68);
  float bevelDepth = bevelLogical * px;
  float interact = clamp(uInteract, 0.0, 1.0);

  vec2 from = fragPos - center;
  float edge = roundedBoxSdf(from, halfSize, radius);

  // desyncGuard: 若 Impeller 落在嵌套 SaveLayer 子 pass 导致坐标失配（#71），
  // 优雅退化为无过曝彩虹边的平静半透磨砂，避免整块死白/错位硬切。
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

  // 中心凸透镜轻微放大（让整块玻璃都具备曲面镜感）+ 边缘强折射吸入
  float zoom = 1.038 + interact * 0.028;
  float bendReach = bevelDepth * 1.08 * max(uBend, 0.25) * (1.0 + interact * 0.22);
  float pull = bendReach * bendProfile;
  vec2 refractedPos = center + from / zoom - outN * pull;

  // 轻柔焦与 7-tap Glisse 光谱直接锐利色散（零二次 5-tap 模糊）
  float softRadius = clamp(uFrost * px * 0.46, 0.0, 4.4 * px);
  float dispAmt = clamp(uDispersion * 0.74, 0.0, 0.48) * (1.0 + interact * 0.15);
  vec2 spread = outN * (pull * dispAmt);
  float spreadLen = length(spread);

  vec3 glassRgb;
  if (uMode > 1.5) {
    glassRgb = uSurfaceRgb.rgb;
  } else {
    vec3 softRgb = sampleSoft9(refractedPos, softRadius);
    if (spreadLen > 0.20 * px) {
      // 沿折射方向 7-tap 直接锐利采样：R 偏外（少拉）、G 居中、B 偏内（多拉），能量归一
      vec3 sA = fetchBackdrop(refractedPos + spread);
      vec3 sB = fetchBackdrop(refractedPos + spread * 0.6667);
      vec3 sC = fetchBackdrop(refractedPos + spread * 0.3333);
      vec3 sD = fetchBackdrop(refractedPos);
      vec3 sE = fetchBackdrop(refractedPos - spread * 0.3333);
      vec3 sF = fetchBackdrop(refractedPos - spread * 0.6667);
      vec3 sG = fetchBackdrop(refractedPos - spread);

      float r = sA.r * 0.55 + sB.r * 0.30 + sC.r * 0.15;
      float g = (sB.g * 0.25 + sC.g * 0.75 + sD.g + sE.g * 0.75 + sF.g * 0.25) / 3.0;
      float b = sE.b * 0.15 + sF.b * 0.30 + sG.b * 0.55;
      vec3 dispRgb = vec3(r, g, b);

      // 从中心柔焦平滑对焦到边缘锐利色散，避免层级接缝
      float edgeFocus = max(
        smoothstep(0.18 * px, 1.15 * px, spreadLen),
        0.72 * smoothstep(0.03, 0.36, bendProfile)
      );
      glassRgb = mix(softRgb, dispRgb, edgeFocus);
    } else {
      glassRgb = softRgb;
    }
  }

  // 1. 通透鲜活度提纯（对齐 Glisse saturate(1.5) / onemorethink 1.4~1.6，自适应防刺眼裁切）
  float rawLuma = luminance(glassRgb);
  float rawMax = max(glassRgb.r, max(glassRgb.g, glassRgb.b));
  float rawMin = min(glassRgb.r, min(glassRgb.g, glassRgb.b));
  float rawChroma = rawMax - rawMin;

  float satBase = mix(1.42, 1.52, uDark);
  float satChromaGuard = 1.0 - 0.10 * smoothstep(0.55, 0.85, rawChroma);
  float satLumaGuard = 1.0 - 0.35 * smoothstep(0.86, 0.99, rawLuma);
  float sat = mix(1.0, satBase * satChromaGuard, satLumaGuard);
  vec3 vivid = clamp(mix(vec3(rawLuma), glassRgb, sat), 0.0, 1.0);

  // 深色模式对极亮白底做温和滚降（保留 ~88% 透光，不再压死到 0.52）
  if (uDark > 0.01) {
    float lumaV = luminance(vivid);
    float brightRoll = smoothstep(0.74, 0.99, lumaV);
    vivid = mix(vivid, vivid * vec3(0.84, 0.84, 0.86), uDark * brightRoll * 0.50);
  }

  // 2. 克制玻璃本体染色（浅 #fff / 深 #282828 色系，高透光率而非洗白实心盖层）
  vec3 glassTint = mix(vec3(0.985, 0.992, 1.000), vec3(0.157, 0.157, 0.165), uDark);
  float panelFactor = smoothstep(4.8, 8.5, uFrost);
  float bodyTintAmt = mix(0.075, 0.115, uDark) + panelFactor * mix(0.050, 0.075, uDark);
  vec3 body = mix(vivid, glassTint, clamp(bodyTintAmt, 0.0, 0.22));

  // 3. 顶部天空微sheen + 底部暖回光（浅灰底压住不过曝成纯白）
  float vNorm = clamp(from.y / max(halfSize.y, 1.0), -1.0, 1.0);
  float flatBright = smoothstep(0.90, 0.985, rawLuma) *
                     (1.0 - smoothstep(0.025, 0.10, rawChroma)) * (1.0 - uDark);
  float topSheen = (1.0 - smoothstep(-1.0, 0.25, vNorm)) *
                   mix(0.036, 0.044, uDark) * mix(1.0, 0.22, flatBright);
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
