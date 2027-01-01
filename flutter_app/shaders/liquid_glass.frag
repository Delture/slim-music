#version 460 core

#include <flutter/runtime_effect.glsl>

// SlimMusic v2 Apple Liquid Glass 物理光学着色器
// 融合 Apple iOS 26 / macOS 26 `.glassEffect()` 物理光学模型
//（参考 glisse.kelvinzhang.ca 与 liquidglass.onemorethink.dev）：
//   1. 精确圆角/胶囊 SDF 与连续外法线；
//   2. 四分之一圆弧凸透镜 Bezel 折射剖面：pull = bend * (1 - sqrt((2 - x) * x))；
//   3. 7-tap 连续光谱加权色散（能量守恒、零断层、零故障风鬼影）；
//   4. 13-tap 黄金角高斯柔焦（自然通透、无颗粒噪点）；
//   5. Apple 真实亮度曲线（lift + luma * (gain - curve * luma)）与鲜活度提纯；
//   6. 左上主光 + 右下回光双向衰减 1.3px Specular Rim + 7px 柔光内晕 + 指针追光。
//
// 双后端兼容契约：
// - uMode < 0.5：Impeller ImageFilter.shader（uSize 由引擎自动填入输入纹理物理尺寸，
//   FlutterFragCoord() 为屏幕物理像素坐标）；
// - uMode >= 0.5：Skia Canvas.drawRRect + FragmentShader（uSize 为控件逻辑尺寸，
//   FlutterFragCoord() 为控件局部逻辑坐标，通过 uBackdropRect 映射到捕获的背景纹理）。

uniform vec2 uSize;          // [0, 1] Impeller: 纹理物理尺寸 | Skia: 控件逻辑尺寸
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

// 精确解析外法线（沿圆角弧面平滑转向，与 glisse_optics.ts `out_` 等价）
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
    vec2 inv = 1.0 / max(uSize, vec2(1.0));
    vec2 uv = clamp(pos * inv, vec2(0.0005), vec2(0.9995));
#ifdef IMPELLER_TARGET_OPENGLES
    // Flutter Impeller OpenGL(ES) 后端纹理 V 轴方向相反，需翻转以避免镜像/失配。
    uv.y = 1.0 - uv.y;
#endif
    return uv;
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

// 5-tap 轻量高斯采样（用于 7-tap 光谱色散内部，消除高频闪烁与阶梯感）
vec3 sampleSoft5(vec2 pos, float spread) {
  if (uMode > 1.5 || spread <= 0.15) {
    return fetchBackdrop(pos);
  }
  vec2 d = vec2(spread * 0.7071);
  vec3 c = fetchBackdrop(pos) * 0.36;
  c += fetchBackdrop(pos + vec2( d.x,  d.y)) * 0.16;
  c += fetchBackdrop(pos + vec2(-d.x,  d.y)) * 0.16;
  c += fetchBackdrop(pos + vec2( d.x, -d.y)) * 0.16;
  c += fetchBackdrop(pos + vec2(-d.x, -d.y)) * 0.16;
  return c;
}

// 13-tap 双环高斯圆盘柔焦（中心清晰通透，大半径柔焦丝滑无块状伪影）
vec3 sampleGaussian13(vec2 pos, float radius) {
  if (uMode > 1.5 || radius <= 0.25) {
    return fetchBackdrop(pos);
  }
  float r1 = radius * 0.52;
  float r2 = radius * 1.05;
  float r1d = r1 * 0.7071;
  float r2c = r2 * 0.9239;
  float r2s = r2 * 0.3827;

  vec3 sum = fetchBackdrop(pos) * 0.20;
  // 内环 4 点（45° 对角）
  sum += fetchBackdrop(pos + vec2( r1d,  r1d)) * 0.105;
  sum += fetchBackdrop(pos + vec2(-r1d,  r1d)) * 0.105;
  sum += fetchBackdrop(pos + vec2( r1d, -r1d)) * 0.105;
  sum += fetchBackdrop(pos + vec2(-r1d, -r1d)) * 0.105;
  // 外环 8 点（22.5° 旋转八边形，彻底消除横竖网格感）
  sum += fetchBackdrop(pos + vec2( r2c,  r2s)) * 0.0475;
  sum += fetchBackdrop(pos + vec2(-r2c,  r2s)) * 0.0475;
  sum += fetchBackdrop(pos + vec2( r2c, -r2s)) * 0.0475;
  sum += fetchBackdrop(pos + vec2(-r2c, -r2s)) * 0.0475;
  sum += fetchBackdrop(pos + vec2( r2s,  r2c)) * 0.0475;
  sum += fetchBackdrop(pos + vec2(-r2s,  r2c)) * 0.0475;
  sum += fetchBackdrop(pos + vec2( r2s, -r2c)) * 0.0475;
  sum += fetchBackdrop(pos + vec2(-r2s, -r2c)) * 0.0475;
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

  float radius = clamp(uRadius, 1.0, minHalf);
  float bevelDepth = clamp(uBevel, 4.0 * px, minHalf * 0.68);
  float interact = clamp(uInteract, 0.0, 1.0);

  vec2 from = fragPos - center;
  float edge = roundedBoxSdf(from, halfSize, radius);

  // desyncGuard: Impeller ImageFilter 模式下若 uRect 因布局/键盘跳变暂时滞后，
  // 导致采样点落到 SDF 外侧（edge > 0.75px），把有效内部深度钳制到 bevel 内并抑制
  // 边缘高光与接触暗线，退化为平静半透磨砂而非整块过曝纯白。
  bool impellerDesync = (uMode < 0.5) && (edge > 0.75 * px);
  float inside = impellerDesync ? bevelDepth * 0.55 : max(0.0, -edge);
  float insideLogical = inside / px;

  // 平滑外法线（转角圆润过渡）
  vec2 outN = roundedBoxOutwardNormal(from, halfSize, max(radius, bevelDepth * 0.5));

  // Apple 原生四分之一圆弧凸透镜剖面（glisse_optics.ts）：
  // 边缘 x=0 折射最大，向内至 bevelDepth 处 x=1 平滑归零
  float x = clamp(inside / max(bevelDepth, 0.001), 0.0, 1.0);
  float arcProfile = 1.0 - sqrt(max(0.0, (2.0 - x) * x));

  // 轻微中心透镜放大（按压时柔和膨起）+ 边缘强折射吸入
  float zoom = 1.016 + interact * 0.022;
  float bendReach = bevelDepth * (0.95 + interact * 0.16) * max(uBend, 0.0);
  float pull = bendReach * arcProfile;
  vec2 refractedPos = center + from / zoom - outN * pull;

  // 柔焦与 7-tap 连续光谱色散（仅在折射曲率带显现，中心严格零色散）
  float frostPx = max(uFrost, 0.0) * px;
  vec2 spread = outN * (pull * clamp(uDispersion, 0.0, 0.85));
  float spreadLen = length(spread);

  vec3 glassRgb;
  if (spreadLen > 0.35 * px && uMode < 1.5) {
    // 边缘处适度柔化色散样本，避免锐利文字出现色彩条纹
    float dispBlur = max(frostPx * 0.62, spreadLen * 0.28);
    vec3 sA = sampleSoft5(refractedPos + spread, dispBlur);
    vec3 sB = sampleSoft5(refractedPos + spread * 0.6667, dispBlur);
    vec3 sC = sampleSoft5(refractedPos + spread * 0.3333, dispBlur);
    vec3 sD = sampleSoft5(refractedPos, dispBlur);
    vec3 sE = sampleSoft5(refractedPos - spread * 0.3333, dispBlur);
    vec3 sF = sampleSoft5(refractedPos - spread * 0.6667, dispBlur);
    vec3 sG = sampleSoft5(refractedPos - spread, dispBlur);

    float r = (sA.r + sB.r * 0.6667 + sC.r * 0.3333) * 0.5;
    float g = (sB.g * 0.3333 + sC.g * 0.6667 + sD.g + sE.g * 0.6667 + sF.g * 0.3333) / 3.0;
    float b = (sE.b * 0.3333 + sF.b * 0.6667 + sG.b) * 0.5;
    glassRgb = vec3(r, g, b);
  } else {
    glassRgb = sampleGaussian13(refractedPos, frostPx);
  }

  // 1. 鲜活度提纯（Apple Liquid Glass 标志性的通透色彩饱和增益，告别灰雾感）
  float rawLuma = luminance(glassRgb);
  float rawMax = max(glassRgb.r, max(glassRgb.g, glassRgb.b));
  float rawMin = min(glassRgb.r, min(glassRgb.g, glassRgb.b));
  float rawChroma = rawMax - rawMin;
  float satBoost = mix(1.20, 1.48, uDark);
  vec3 vivid = clamp(mix(vec3(rawLuma), glassRgb, satBoost), 0.0, 1.0);

  // 平坦高亮画布（如浅色搜索空态 #F5F5F7）抑制系数：对齐 liquidglass.onemorethink.dev 亮底压光策略
  float flatBright = smoothstep(0.88, 0.97, rawLuma) *
                     (1.0 - smoothstep(0.03, 0.10, rawChroma)) *
                     (1.0 - uDark);

  // 2. Apple 真实亮度映射曲线（参考 liquidglass.onemorethink.dev FROSTED/HYBRID 与 glisse.kelvinzhang.ca）
  // 深色玻璃：在暗画布上保持晶莹轻盈灰透感，遇亮色专辑封面自动压稳对比度；
  // 浅色玻璃：冷晶通透质感，留出高光余量，在浅色空白画布上绝不过曝成纯白块。
  float lift = mix(0.37, 0.082, uDark);
  float gain = mix(0.68, 0.72, uDark);
  float curve = mix(0.06, 0.28, uDark);
  float targetLuma = clamp(lift + rawLuma * (gain - curve * rawLuma), 0.0, 1.0);

  vec3 baseGlassTone = mix(vec3(0.968, 0.974, 0.988), vec3(0.20, 0.205, 0.225), uDark);
  // 对极暗背景采用受控提亮混合，避免放大传感器/量化噪声；对中亮背景按目标亮度缩放保持色彩纯度
  float colorPreserve = smoothstep(0.03, 0.22, rawLuma);
  vec3 lumaMapped = vivid * (targetLuma / max(rawLuma, 0.06));
  vec3 neutralMapped = mix(vivid, baseGlassTone, mix(0.32, 0.30, uDark)) +
                       vec3(mix(lift * 0.08, lift * 0.36, uDark));
  vec3 body = clamp(mix(neutralMapped, lumaMapped, colorPreserve * 0.78), 0.0, 1.0);

  // 冷晶玻璃本体环境色调（保留 80%+ 真实透射，浅色偏冷晶白而非死白）
  vec3 subtleTint = mix(vec3(0.955, 0.962, 0.975), vec3(0.145, 0.148, 0.165), uDark);
  float tintMix = mix(0.14, 0.20, uDark) + arcProfile * mix(0.045, 0.035, uDark);
  body = mix(body, subtleTint, tintMix);

  // 3. 顶部柔和天光体量渐变 + 平坦亮底克制压光（打造立体凸面质感而不发灰发白）
  float vNorm = clamp(from.y / max(halfSize.y, 1.0), -1.0, 1.0);
  float topAmbient = (1.0 - smoothstep(-1.0, 0.15, vNorm)) * mix(0.036, 0.042, uDark);
  float bottomBounce = smoothstep(0.35, 1.0, vNorm) * mix(0.010, 0.018, uDark);
  body += vec3(topAmbient + bottomBounce);
  body = max(body - vec3(flatBright * 0.030), vec3(0.0));

  // 边缘折射带内侧斜面暗角过渡（对齐 glisse --lg-field-shade 与 onemorethink innerBand）
  float bevelBand = (1.0 - smoothstep(bevelDepth * 0.12, bevelDepth * 0.85, inside)) *
                    smoothstep(0.0, 3.0 * px, inside);
  float bevelShade = bevelBand * mix(0.055, 0.045, uDark);
  body = max(body - vec3(bevelShade), vec3(0.0));

  // 4. 交互指针追光（悬停/按压时玻璃表面与高光朝指针方向柔亮）
  vec2 normPos = from / max(halfSize, vec2(1.0));
  vec2 toPtr = normPos - uPointer;
  float aspect = rectSize.x / max(rectSize.y, 1.0);
  vec2 scaledDelta = vec2(toPtr.x * min(aspect, 4.0) * 0.35, toPtr.y);
  float ptrGlow = exp(-dot(scaledDelta, scaledDelta) * 2.4) * interact * mix(0.08, 0.075, uDark);
  body += vec3(ptrGlow);

  // 5. Apple iOS 26.1 / macOS 26 双向衰减 Specular Rim 高光环边（glisse_refraction.ts）
  // 主光源左上 (-0.7071, -0.7071) + 次级回光右下 (+0.7071, +0.7071)，
  // 右上角与左下角自然熄灭过渡，彻底告别死白均匀硬描边！
  vec2 ptrDir = length(uPointer) > 0.05 ? normalize(uPointer) : vec2(-0.7071, -0.7071);
  vec2 keyDir = normalize(mix(vec2(-0.7071, -0.7071), ptrDir, interact * 0.38));
  float keyDot = max(0.0, dot(outN, keyDir));
  float fillDot = max(0.0, dot(outN, -keyDir));
  float diagFacing = abs(outN.x + outN.y); // 左上/右下角达 √2，右上/左下角为 0

  // 双向光强分布：左上主光 100%，右下回光 56%，非受光象限柔滑收敛
  float directional = pow(keyDot, 1.35) + 0.56 * pow(fillDot, 1.55);

  // 浅色玻璃外缘冷炭接触暗线（对齐 glisse --lg-edge:#00000014 与 onemorethink hairline，
  // 在浅色画布上清晰勾勒玻璃边界；受光顶角自动减弱以让位白色镜面高光）
  // 注意：insideLogical 已除以 px 换算为逻辑像素，线宽常量直接按逻辑 px 给值，不可再乘 px。
  float contactLine = impellerDesync
      ? 0.0
      : (1.0 - smoothstep(0.0, 0.95, insideLogical)) *
        (1.0 - uDark) *
        (0.14 + flatBright * 0.055) *
        (1.0 - 0.78 * clamp(directional, 0.0, 1.0));
  body = mix(body, vec3(0.14, 0.15, 0.18), clamp(contactLine, 0.0, 0.32));

  // 锐利 1.3px 物理切边高光线（受光转角略宽至 ~1.55px）
  float rimWidth = 1.32 * sqrt(max(1.0, diagFacing));
  float rimT = clamp(insideLogical / rimWidth, 0.0, 1.0);
  float sharpRim = impellerDesync ? 0.0 : pow(1.0 - rimT, 1.55);

  // 7px 柔和内焦散光晕（沿边缘指数衰减，营造真实厚玻璃导光感）
  float softGlow = impellerDesync
      ? 0.0
      : mix(0.21, 0.26, uDark) *
        exp(-insideLogical / 2.3) *
        clamp(1.0 - insideLogical / 7.5, 0.0, 1.0);

  float rimShine = mix(0.60, 0.48, uDark) * (1.0 + interact * 0.35);
  float specularEnergy = rimShine * directional * max(sharpRim, softGlow);

  // 顶部与底部极柔和连续微光（让宽长胶囊的水平边缘也有玻璃导光质感）
  float horizontalLip = pow(abs(outN.y), 2.4) *
                        (sharpRim * 0.18 + softGlow * 0.14) *
                        mix(0.42, 0.36, uDark);

  // 0.85dp 极纤细全周微界定线（深色保白线、浅色克制以免盖过接触暗线；逻辑像素不随 DPR 放大）
  float hairline = impellerDesync
      ? 0.0
      : (1.0 - smoothstep(0.0, 0.85, insideLogical)) * mix(0.05, 0.12, uDark);

  float totalRim = clamp(specularEnergy + horizontalLip + hairline, 0.0, 0.92);
  // 用 screen-like 融合叠入白光，高光通透自然不过曝
  vec3 finalRgb = body + (vec3(1.0) - body) * totalRim;

  // 6. 形状抗锯齿边缘（Skia 路径下保持像素级平滑边缘，Impeller 由 ClipRRect 裁切同样干净）
  float alpha = uMode < 0.5 ? 1.0 : clamp(0.5 - edge, 0.0, 1.0);
  fragColor = vec4(clamp(finalRgb, 0.0, 1.0) * alpha, alpha);
}
