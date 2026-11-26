// Maximum blur radius. Must be a compile-time constant to satisfy SkSL loop constraints.
#define MAX_RADIUS 64
#define MAX_RADIUS_F 64.0

// Minimum sigma below which blur is negligible and skipped.
#define MIN_SIGMA 1.0e-2

// Minimum weight used to avoid division by zero during normalization.
#define MIN_WEIGHT 1.0e-5

out vec4 frag_color;

uniform vec2 u_size;
uniform sampler2D u_texture;

// Gradient map where Red channel controls [0-1] blur strength factor at given pixel.
// Where: 0 — no blur, 1 — full blur.
uniform sampler2D u_blur_texture;

// Blur sigma.
uniform float u_blur_sigma;

// An already normalized (0,1) or (1,0) direction vector.
uniform vec2 u_blur_direction;

// --- Screen position correction ---
uniform vec2 u_area_origin;
uniform vec2 u_area_size;

// --- Transformation ---
uniform vec2 u_transform_scale;
uniform vec2 u_transform_offset;
uniform float u_transform_rotation;
uniform vec2 u_transform_origin;
uniform float u_transform_inversion;

// --- Color adjustment ---
uniform float u_brightness;
uniform float u_contrast;
uniform float u_exposure;
uniform float u_saturation;
uniform float u_vibrance;
uniform float u_color_adjustment_blur_strength;
uniform float u_color_adjustment_non_blur_strength;

vec2 transformUv(vec2 uv) {
  // Move to origin
  uv -= u_transform_origin;

  // Undo translation
  uv -= u_transform_offset;

  // Undo rotation
  float c = cos(-u_transform_rotation);
  float s = sin(-u_transform_rotation);

  uv = mat2(
    c, -s,
    s, c
  ) * uv;

  // Undo scale
  uv /= sign(u_transform_scale) * max(abs(u_transform_scale), vec2(0.0001));

  // Restore origin
  uv += u_transform_origin;

  return uv;
}

vec3 applyPositiveContrastCurve(vec3 x, float k) {
  vec3 s = 1.0 / (1.0 + exp(-k * (x - 0.5)));

  float lo = 1.0 / (1.0 + exp( k * 0.5));
  float hi = 1.0 / (1.0 + exp(-k * 0.5));

  return (s - vec3(lo)) / (hi - lo);
}

vec3 applyNegativeContrastCurve(vec3 x, float p) {
  // Add 0.01 to cut the lower and upper histogram slightly to prevent artifacts.
  vec3 lower = 0.5 * pow(2.0 * (x + 0.01), vec3(p));
  vec3 upper = 1.0 - 0.5 * pow(2.0 * (1.01 - x), vec3(p));

  return mix(lower, upper, step(vec3(0.5), x));
}

vec3 applySaturation(vec3 color, float saturation) {
  float luminance = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
  return mix(vec3(luminance), color, saturation);
}

vec3 applyVibrance(vec3 color, float vibrance) {
  float luminance = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));

  float maxChannel = max(color.r, max(color.g, color.b));
  float minChannel = min(color.r, min(color.g, color.b));

  float saturation = maxChannel > 1e-5
        ? (maxChannel - minChannel) / maxChannel
        : 0.0;

  float coef = vibrance * (1.0 - saturation);

  return mix(vec3(luminance), color, 1.0 + coef);
}

vec4 applyColorAdjustments(vec4 color, float blurFactor) {
  vec4 original = color;
  float alpha = color.a;

  // Undo premultiplied alpha
  if (alpha > 1e-5) {
    color.rgb /= alpha;
  }

  // 1. Exposure
  if (u_exposure != 0.0) {
    color.rgb *= exp2(u_exposure);
  }

  // 2. Brightness
  if (u_brightness != 0.0) {
    color.rgb += u_brightness * vec3(1.0);
  }

  // 3. Contrast
  if (u_contrast > 1.0) {
    color.rgb = applyPositiveContrastCurve(color.rgb, u_contrast);
  }
  if (u_contrast < 1.0) {
    color.rgb = applyNegativeContrastCurve(clamp(color.rgb, 0.0, 1.0), u_contrast);
  }

  // 4. Saturation
  if (u_saturation != 1.0) {
    color.rgb = applySaturation(color.rgb, u_saturation);
  }

  // 5. Vibrance
  if (u_vibrance != 0.0) {
    color.rgb = applyVibrance(color.rgb, u_vibrance);
  }

  // Premultiply alpha back
  if (alpha > 1e-5) {
    color.rgb *= alpha;
  }

  float nonBlurAreaFactor = (1.0 - blurFactor) * u_color_adjustment_non_blur_strength;
  float blurAreaFactor = blurFactor * u_color_adjustment_blur_strength;
  float adjustmentBlend = clamp(nonBlurAreaFactor + blurAreaFactor, 0.0, 1.0);

  return mix(original, color, adjustmentBlend);
}

#ifdef INSPIRE_PAIRED_BACKDROP_SAMPLES
bool isInside(vec2 uv, vec2 low, vec2 high) {
  return all(greaterThanEqual(uv, low)) && all(lessThanEqual(uv, high));
}

void accumulatePair(
  vec2 uv, vec2 texelStep, vec2 low, vec2 high,
  float x, float firstWeight, float secondWeight,
  inout vec4 totalColor, inout float totalWeight
) {
  vec2 first = uv + texelStep * x;
  vec2 second = uv + texelStep * (x + 1.0);
  float firstIncluded = isInside(first, low, high) ? firstWeight : 0.0;
  float secondIncluded = isInside(second, low, high) ? secondWeight : 0.0;
  float combinedWeight = firstIncluded + secondIncluded;
  if (combinedWeight <= 0.0) return;

  // The bilinear sampler returns the weighted mix at this position.
  // Outside taps contribute zero, so a pair crossing an edge becomes one tap.
  vec2 samplePoint = mix(first, second, secondIncluded / combinedWeight);
  totalColor += texture(u_texture, clamp(samplePoint, low, high)) * combinedWeight;
  totalWeight += combinedWeight;
}
#endif

#ifdef INSPIRE_SCALED_BACKDROP
uniform float u_resolution_scale;
uniform vec2 u_scaled_view_size;
uniform float u_composite;

bool nearSize(vec2 size, vec2 expected) {
  return all(lessThanEqual(abs(size - expected), vec2(2.0)));
}

// Impeller's matrix resampling can retain leading space on translated layers.
// Validate the extent before using that space to locate the actual backdrop.
// Intermediate snapshots can add a symmetric one-texel sampling border.
bool resolveScaledArea(out vec2 origin) {
  vec2 expected = ceil(u_scaled_view_size);
  vec2 excess = u_size - expected;
  if (u_composite > 0.5) {
    if (!nearSize(u_size, expected)) return false;
    origin = u_area_origin + clamp(excess * 0.5, vec2(0.0), vec2(1.0));
    return true;
  }

  vec2 leadingSpace = u_area_origin *
      ((1.0 - u_resolution_scale) / u_resolution_scale);
  if (!nearSize(u_size, expected) &&
      !nearSize(u_size, expected + leadingSpace)) return false;
  origin = u_area_origin + max(excess, vec2(0.0));
  return true;
}
#endif

void main() {
  vec2 xy = FlutterFragCoord().xy;
  vec2 uv = xy / u_size;
  vec2 texel = 1.0 / u_size;

  vec2 areaOrigin = u_area_origin;
#ifdef INSPIRE_SCALED_BACKDROP
  if (!resolveScaledArea(areaOrigin) ||
      !isInside(xy, areaOrigin, areaOrigin + u_area_size)) {
    frag_color = vec4(0.0);
    return;
  }
#endif
  vec2 areaTopLeftUV = areaOrigin / u_size;
  vec2 areaBottomRightUV = (areaOrigin + u_area_size) / u_size;

#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  // 1. Flip the sampling UV
  uv.y = 1.0 - uv.y;

  // 2. Flip and SWAP the bounds.
  // In GL, the 'Top' of the screen is Y=1.0, and 'Bottom' is Y=0.0.
  float tempTop = 1.0 - areaBottomRightUV.y;
  float tempBottom = 1.0 - areaTopLeftUV.y;

  areaTopLeftUV.y = tempTop;
  areaBottomRightUV.y = tempBottom;
#endif

  vec2 areaUV = (uv - areaTopLeftUV) / (areaBottomRightUV - areaTopLeftUV);
  areaUV = clamp(areaUV, vec2(0.0), vec2(1.0));

#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  areaUV.y = 1.0 - areaUV.y;
#endif

  areaUV = transformUv(areaUV);

  vec4 bg = texture(u_texture, uv);
  float blurFactor = texture(u_blur_texture, areaUV).r;
  blurFactor = mix(
    blurFactor,
    1.0 - blurFactor,
    u_transform_inversion
  );
  blurFactor = clamp(blurFactor, 0.0, 1.0);

  float sigma = u_blur_sigma * blurFactor;

  if (sigma < MIN_SIGMA) {
#ifdef INSPIRE_SCALED_BACKDROP
    if (u_composite > 0.5) {
      frag_color = vec4(0.0);
      return;
    }
#endif

    if (
      u_color_adjustment_non_blur_strength > 0.0 ||
      u_color_adjustment_blur_strength > 0.0
    ) {
      frag_color = applyColorAdjustments(bg, 0.0);
    } else {
      frag_color = bg;
    }
    return;
  }

  float invTwoSigma2 = 1.0 / (2.0 * sigma * sigma);

  // Blur radius is approximated as 3 * sigma (~99% of Gaussian contribution).
  float radius = ceil(3.0 * sigma);
  float radiusClamped = min(radius, MAX_RADIUS_F);

  vec2 texelStep = texel * u_blur_direction;

#ifdef INSPIRE_PAIRED_BACKDROP_SAMPLES
  float totalWeight = 1.0;
  vec4 totalColor = bg;

  for (int i = 1; i <= MAX_RADIUS; i += 2) {
    float x = float(i);
    if (x > radiusClamped) break;

    float firstWeight = exp(-(x * x) * invTwoSigma2);
    if (firstWeight == 0.0) break;
    float next = x + 1.0;
    float secondWeight = next <= radiusClamped ? exp(-(next * next) * invTwoSigma2) : 0.0;

    accumulatePair(uv, texelStep, areaTopLeftUV, areaBottomRightUV,
                   x, firstWeight, secondWeight, totalColor, totalWeight);
    accumulatePair(uv, -texelStep, areaTopLeftUV, areaBottomRightUV,
                   x, firstWeight, secondWeight, totalColor, totalWeight);
  }
#else
  float totalWeight = 0.0;
  vec4 totalColor = vec4(0.0);

  for (int i = 0; i <= MAX_RADIUS; i++) {
    float x = float(i);
    if (x > radiusClamped) break;

    float weight = exp(-(x * x) * invTwoSigma2);

    if (i == 0) {
      totalColor += bg * weight;
      totalWeight += weight;
    } else {
      vec2 offset = texelStep * x;

      vec2 uvRaw1 = uv + offset;
      vec2 uvRaw2 = uv - offset;

      // Check if inside bounds
      float mask1 =
          step(areaTopLeftUV.x, uvRaw1.x) * step(uvRaw1.x, areaBottomRightUV.x) *
          step(areaTopLeftUV.y, uvRaw1.y) * step(uvRaw1.y, areaBottomRightUV.y);

      float mask2 =
          step(areaTopLeftUV.x, uvRaw2.x) * step(uvRaw2.x, areaBottomRightUV.x) *
          step(areaTopLeftUV.y, uvRaw2.y) * step(uvRaw2.y, areaBottomRightUV.y);

      // Clamp only for safe sampling
      vec2 uv1 = clamp(uvRaw1, areaTopLeftUV, areaBottomRightUV);
      vec2 uv2 = clamp(uvRaw2, areaTopLeftUV, areaBottomRightUV);

      vec4 c1 = texture(u_texture, uv1);
      vec4 c2 = texture(u_texture, uv2);

      float w1 = weight * mask1;
      float w2 = weight * mask2;

      totalColor += c1 * w1 + c2 * w2;
      totalWeight += w1 + w2;
    }
  }
#endif

  frag_color = totalColor / max(totalWeight, MIN_WEIGHT);

  if (
    u_color_adjustment_non_blur_strength > 0.0 ||
    u_color_adjustment_blur_strength > 0.0
  ) {
    frag_color = applyColorAdjustments(frag_color, blurFactor);
  }

#ifdef INSPIRE_SCALED_BACKDROP
  if (u_composite > 0.5) {
    frag_color *= smoothstep(0.0, 1.8 * u_resolution_scale, sigma);
  }
#endif
}
