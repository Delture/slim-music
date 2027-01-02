#version 460 core

#include <flutter/runtime_effect.glsl>

// SlimMusic Liquid Glass 1:1 物理光学着色器
// 严格复刻 glisse.kelvinzhang.ca (pt shader & In() rim) 与 liquidglass.onemorethink.dev (uBezel & uBezelShine)：
//   1. 精确圆角/胶囊 SDF 与 Glisse 平滑转角外法线（turn = min(max(radius, depth), minHalf)）；
//   2. Glisse / Apple 1/4 圆弧凸面 Bezel 折射剖面：
//      pull = bend * (1.0 - sqrt((2.0 - x) * x))，中心仅微凸放大，外缘平滑连续折射吸入；
//   3. 100% 零重影清晰通透采样：
//      - 中心/微柔态使用 Glisse 原版紧凑 3x3 (9-tap) 高斯核（步长严格 <= 1.15px，绝不产生离散文字鬼影）；
//      - 面板大模糊由引擎硬件分离高斯模糊预先提供（uMode 传入预模糊纹理或底层 BackdropFilter），着色器直采 1-tap；
//      - 外缘棱镜色散严格使用 Glisse / OneMoreThink 原版 7-tap 连续光谱卷积，仅在 spread >= 0.2px 边缘带启用；
//   4. 晶莹通透色彩管线（对齐 Glisse --lg-glass-clear / --lg-glass）：
//      gain 提亮 + saturation 鲜活度 + 极清透染色（含深色极亮背景自适应保护），彻底告别暗沉脏灰块；
//   5. Glisse / iOS 26 物理镜面刃口高光：
//      1.22px 锐利对角刃口（左上主光 + 右下回光，右上/左下自然熄灭）+ Glisse pt 柔和内壁光 +
//      0.5px 极细物理界定线 + 指针悬停追光，零脏黑内折线。
//
// 25-float Uniform 契约（Impeller / Skia 双后端统一）：
// - uMode < 0.5：Impeller ImageFilter.shader（uSize 由引擎覆写为背景纹理物理尺寸，
//   FlutterFragCoord() 与 uRect 为屏幕全局物理像素坐标）；
// - uMode >= 0.5：Skia Canvas.drawRRect + FragmentShader（uSize 为控件逻辑尺寸，
//   FlutterFragCoord() 为控件局部逻辑坐标，通过 uBackdropRect 映射到共享背景纹理）。

uniform vec2 uSize;          // [0, 1] Impeller: 背景纹理物理尺寸 | Skia: 控件逻辑尺寸
uniform vec4 uRect;          // [2..5] 控件边界 (left, top, width, height)
uniform vec4 uBackdropRect;  // [6..9] Skia 模式下控件在背景纹理中的逻辑位置与背景尺寸 (ox, oy, bw, bh)
uniform float uRadius;       // [10] 圆角半径（与 uRect 同单位）
uniform float uDark;         // [11] 1.0 深色 / 0.0 浅色
uniform float uBevel;        // [12] 边缘凸透镜折射带宽度（与 uRect 同单位）
uniform float uFrost;        // [13] 柔焦强度（pill ~0.8 / bar ~1.6 / panel >=8.0 表示背景已预高斯模糊）
uniform float uBend;         // [14] 折射强度倍率（对齐 Glisse bend/depth，~1.1–1.55）
uniform float uDispersion;   // [15] 棱镜色散强度（对齐 Glisse dispersion，0.0–1.0，内部 split = 0.2 * uDispersion）
uniform float uInteract;     // [16] 交互强度：0.0 静息 / ~0.45 悬停 / 1.0 按压
uniform vec2 uPointer;       // [17, 18] 归一化指针位置 (-1..1, -1..1)
uniform float uDpr;          // [19] 像素缩放比（Impeller: dpr | Skia: 1.0）
uniform float uMode;         // [20] 0.0 Impeller | 1.0 Skia Backdrop | 2.0 无纹理纯光学
uniform vec4 uSurfaceRgb;    // [21..24] 背景画布色 (r, g, b) + a: 显式染色透明度覆盖（<=0 使用默认层级配方）
uniform sampler2D uTexture;  // sampler 0: 背景画面纹理

out vec4 fragColor;

float roundedBoxSdf(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// Glisse pt 原版平滑转角外法线：turn = min(max(radius, depth), minHalf)，
// 保证矩形与胶囊在角点过渡带法线连续平滑，无对角折痕。
vec2 glisseOutwardNormal(vec2 from, vec2 halfSize, float turn) {
  vec2 sgn = vec2(from.x >= 0.0 ? 1.0 : -1.0, from.y >= 0.0 ? 1.0 : -1.0);
  vec2 rnd = abs(from) - halfSize + vec2(turn);
  if (rnd.x > 0.0 && rnd.y > 0.0) {
    float len = length(rnd);
    return len > 1e-4 ? sgn * (rnd / len) : normalize(sgn);
  }
  return rnd.x > rnd.y ? vec2(sgn.x, 0.0) : vec2(0.0, sgn.y);
}

vec2 toSampleUv(vec2 pos) {
  if (uMode < 0.5) {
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

// Glisse pt 原版 3x3 紧凑高斯采样（权重 4, 2, 1 / 16）：
// 步长严格控制在 <= 1.15 逻辑像素内，借助硬件双线性插值实现零重影微水润柔焦。
vec3 sampleMediaCompact(vec2 pos, float stepPx) {
  if (uMode > 1.5 || stepPx <= 0.15) {
    return fetchBackdrop(pos);
  }
  vec3 sum = fetchBackdrop(pos) * 4.0;
  sum += (fetchBackdrop(pos + vec2(stepPx, 0.0)) +
          fetchBackdrop(pos - vec2(stepPx, 0.0)) +
          fetchBackdrop(pos + vec2(0.0, stepPx)) +
          fetchBackdrop(pos - vec2(0.0, stepPx))) * 2.0;
  sum += fetchBackdrop(pos + vec2(stepPx, stepPx)) +
         fetchBackdrop(pos - vec2(stepPx, stepPx)) +
         fetchBackdrop(pos + vec2(stepPx, -stepPx)) +
         fetchBackdrop(pos + vec2(-stepPx, stepPx));
  return sum / 16.0;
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
  float shortSide = min(rectSize.x, rectSize.y);
  float px = max(uDpr, 0.5);
  float shortSideLogical = shortSide / px;

  float radius = clamp(uRadius, 1.0, minHalf);
  float interact = clamp(uInteract, 0.0, 1.0);

  // Glisse Mn.depth = 0.30, maxDepth = 36.0
  float depthLogical = uBevel > 0.1 * px
      ? (uBevel / px)
      : min(shortSideLogical * 0.30, 36.0);
  depthLogical = clamp(depthLogical, 6.0, min(minHalf / px, 36.0));
  float depth = depthLogical * px;

  vec2 from = fragPos - center;
  float edge = roundedBoxSdf(from, halfSize, radius);

  // Impeller 嵌套 SaveLayer 坐标失配保护
  bool impellerDesync = (uMode < 0.5) && (edge > 0.75 * px);
  float inside = impellerDesync ? depth * 0.65 : max(0.0, -edge);

  // 1. Glisse 原版平滑转角外法线与 1/4 圆弧凸面 Bezel 折射剖面
  float turn = min(max(radius, depth), minHalf);
  vec2 outN = glisseOutwardNormal(from, halfSize, turn);

  float x = clamp(inside / max(depth, 0.001), 0.0, 1.0);
  float arcProfile = 1.0 - sqrt(max(0.0, (2.0 - x) * x));

  // 面板（uFrost >= 6.0，已由引擎硬件高斯预模糊）略收敛中心放大，薄胶囊/播放栏保持微凸水滴感
  bool isPreBlurredPanel = uFrost >= 6.0;
  float zoom = (isPreBlurredPanel ? 1.015 : 1.038) + interact * 0.018;
  float bendDist = depth * max(uBend, 0.2) * (1.0 + interact * 0.16);
  float pull = bendDist * arcProfile;

  vec2 base = center + from / zoom - outN * pull;
  // Glisse 原版 split = 0.2 * dispersion
  float split = clamp(uDispersion, 0.0, 1.5) * 0.20 * (1.0 + interact * 0.10);
  vec2 spread = outN * (pull * split);

  // 2. 100% 零重影清晰通透采样 + Glisse 7-tap 连续光谱边缘色散
  // 当背景已由引擎预高斯模糊（panel）时 stepPx = 0，直接 1-tap；
  // 胶囊与播放栏用步长 <= 1.15px 的紧凑 3x3 高斯微润，彻底消除重影鬼影。
  float compactStep = isPreBlurredPanel
      ? 0.0
      : clamp(uFrost * 0.58, 0.0, 1.15) * px;

  vec3 shown;
  if (uMode > 1.5) {
    shown = uSurfaceRgb.rgb;
  } else if (dot(spread, spread) < 0.04 * px * px) {
    shown = sampleMediaCompact(base, compactStep);
  } else {
    // Glisse pt & OneMoreThink 原版 7-tap 连续光谱卷积：
    // R 权重偏向远端，B 偏向近端，G 居中，完美归一化且无条纹混叠。
    vec3 a = fetchBackdrop(base + spread);
    vec3 b = fetchBackdrop(base + spread * 0.6667);
    vec3 c = fetchBackdrop(base + spread * 0.3333);
    vec3 d = fetchBackdrop(base);
    vec3 e = fetchBackdrop(base - spread * 0.3333);
    vec3 f = fetchBackdrop(base - spread * 0.6667);
    vec3 g = fetchBackdrop(base - spread);
    shown = vec3(
      (a.r + b.r * 0.6667 + c.r * 0.3333) * 0.5,
      (b.g * 0.3333 + c.g * 0.6667 + d.g + e.g * 0.6667 + f.g * 0.3333) / 3.0,
      (e.b * 0.3333 + f.b * 0.6667 + g.b) * 0.5
    );
  }

  // 3. Glisse 原版色彩增益与鲜活度管线（清透提亮而非暗沉压黑）
  float gain = isPreBlurredPanel
      ? mix(1.01, 1.03, uDark)
      : mix(1.02, 1.08, uDark);
  shown = min(shown * gain, vec3(1.0));

  float luma = luminance(shown);
  float cMax = max(shown.r, max(shown.g, shown.b));
  float cMin = min(shown.r, min(shown.g, shown.b));
  float chroma = cMax - cMin;
  float satBase = isPreBlurredPanel ? 1.42 : mix(1.50, 1.58, uDark);
  // 高亮/高色度温和护栏，避免过饱和溢出
  float satGuard = (1.0 - 0.14 * smoothstep(0.55, 0.88, chroma)) *
                   (1.0 - 0.35 * smoothstep(0.85, 0.99, luma));
  float sat = mix(1.0, satBase, satGuard);
  shown = clamp(mix(vec3(luma), shown, sat), 0.0, 1.0);

  // 深色清晰玻璃下若极亮白底（如纯白封面）掠过，仅对极高亮度做克制滚降以保障白图标可读
  if (uDark > 0.5 && !isPreBlurredPanel) {
    float brightRoll = smoothstep(0.68, 0.98, luminance(shown));
    shown = mix(shown, shown * 0.72, brightRoll * 0.52);
  }

  // 4. Glisse 清透本体染色：
  //    - 浅色 clear/bar：#FFFFFF @ 0.20–0.24（轻盈通透白玻璃）
  //    - 深色 clear/bar：#FFFFFF @ 0.085–0.10（对齐 Glisse --lg-glass-clear: #ffffff1f，晶莹透亮！）
  //    - panel（队列大面板）：浅 #FFFFFF @ 0.52 / 深 #242428 @ 0.48（对齐 Glisse --lg-glass）
  vec3 tintColor;
  float tintAlpha;
  if (isPreBlurredPanel) {
    tintColor = mix(vec3(1.0, 1.0, 1.0), vec3(0.141, 0.141, 0.157), uDark);
    tintAlpha = mix(0.52, 0.48, uDark);
  } else {
    tintColor = vec3(1.0, 1.0, 1.0);
    float baseClear = mix(0.20, 0.09, uDark);
    tintAlpha = baseClear + interact * mix(0.05, 0.04, uDark);
  }
  if (uSurfaceRgb.a > 0.001) {
    tintAlpha = clamp(uSurfaceRgb.a, 0.0, 0.75);
  }
  vec3 body = mix(shown, tintColor, tintAlpha);

  // 极轻曲面顶部天光反射（保持水晶清透，不发灰）
  float vNorm = clamp(from.y / max(halfSize.y, 1.0), -1.0, 1.0);
  float topGlaze = (1.0 - smoothstep(-1.0, 0.15, vNorm)) * mix(0.025, 0.032, uDark);
  body = min(body + vec3(topGlaze), vec3(1.0));

  // 5. 悬停 / 按压指针追光（OneMoreThink uLight 风格）
  if (interact > 0.01) {
    vec2 normPos = from / max(halfSize, vec2(1.0));
    vec2 toPtr = normPos - uPointer;
    float aspect = rectSize.x / max(rectSize.y, 1.0);
    vec2 scaledDelta = vec2(toPtr.x * min(aspect, 4.0) * 0.36, toPtr.y);
    float ptrGlow = exp(-dot(scaledDelta, scaledDelta) * 2.4) * interact * mix(0.13, 0.11, uDark);
    body = mix(body, vec3(1.0), clamp(ptrGlow, 0.0, 0.26));
  }

  // 6. Glisse pt 双层柔和内壁光 + iOS 26 1.22px 物理刃口镜面高光 + 0.5px 细界定线
  if (!impellerDesync) {
    // 6a. Glisse pt 原版柔和内壁光（1.5px 细线 + 0.07*shortSide 极轻内晕，左上主光 + 右下回光）
    float key = clamp(dot(outN, vec2(-0.7071, -0.7071)), 0.0, 1.0);
    float fill = clamp(dot(outN, vec2(0.7071, 0.7071)), 0.0, 1.0);
    float lightLine = clamp(1.0 - inside / max(1.5 * px, 0.5), 0.0, 1.0);
    float glowWidth = max(1.5 * px, 0.07 * shortSide);
    float lightGlow = clamp(1.0 - inside / glowWidth, 0.0, 1.0);
    float rimIntensity = mix(0.28, 0.16, uDark) * (1.0 + interact * 0.32);
    float lit = rimIntensity *
        (0.28 + 0.72 * max(key, 0.60 * fill)) *
        max(lightLine * lightLine, 0.42 * lightGlow * lightGlow);
    body = body * (1.0 - lit) + vec3(lit);

    // 6b. Glisse In() / OneMoreThink uBezelShine 1:1 原版 iOS 26 1.22px 镜面刃口高光
    float toLight = abs(outN.x + outN.y);
    float rimThick = 1.22 * px * sqrt(max(1.0, toLight)) * (1.0 + interact * 0.16);
    float along = inside / max(rimThick, 0.5);
    if (along < 1.0) {
      float shineStrength = mix(0.72, 0.48, uDark) * (1.0 + interact * 0.25);
      float bezelSpec = shineStrength *
          pow(min(1.0, toLight), 1.5) *
          (1.0 - pow(along, 1.5));
      body = mix(body, vec3(1.0), clamp(bezelSpec, 0.0, 0.90));
    }

    // 6c. Glisse --lg-edge 极细物理全周定界线（浅色 #000@0.07 / 深色 #fff@0.08）
    float hairline = 1.0 - smoothstep(0.0, 0.85 * px, inside);
    vec3 edgeColor = mix(vec3(0.0), vec3(1.0), uDark);
    body = mix(body, edgeColor, hairline * mix(0.07, 0.08, uDark));
  }

  // 7. 形状抗锯齿边缘（Impeller 由 ClipRRect 裁切；Skia 像素级平滑边缘）
  float alpha = uMode < 0.5 ? 1.0 : clamp(0.5 - edge, 0.0, 1.0);
  fragColor = vec4(clamp(body, 0.0, 1.0) * alpha, alpha);
}
