// Copyright 2026, Rebar Ahmad. Licensed under the package's MIT License.
// Copyright 2026, Sebastian Degenaar for pixel-innovations.com (liquid_glass_widgets)
//
// SPDX-License-Identifier: MIT
//
// Separable 2-pass progressive Gaussian blur: kHalf = 12 (25 taps/pass,
// stride <= 0.25σ, -49% fetches vs original 49 taps) with IIR recurrence.
// Note: Impeller binds BackdropFilterLayer's runtime-effect sampler as
// Nearest-Neighbor, so stride must stay <= 0.25σ to avoid grid aliasing on
// dense CJK text at sigma = 14dp.

#include <flutter/runtime_effect.glsl>
#include "gles_compat.glsl"

uniform vec2 uSize;          // 0,1  bound-texture size, device px (engine)
uniform float uMaxSigma;     // 2    sigma at the strong edge, device px
uniform float uFalloff;      // 3    gradient gamma
uniform float uDirection;    // 4    strong edge: 0 top,1 bottom,2 left,3 right
uniform float uAxis;         // 5    blur axis: 0 = X (horizontal), 1 = Y (vertical)
uniform vec2 uRegionOriginPx;// 6,7  region top-left, device px
uniform vec2 uRegionSizePx;  // 8,9  region size, device px
uniform sampler2D uTexture;  //      input (backdrop for pass 1, pass-1 out for pass 2)

out vec4 fragColor;

const int kHalf = 12;

void main() {
  vec2 rn = clamp(
      (FlutterFragCoord().xy - uRegionOriginPx) / max(uRegionSizePx, vec2(1.0)), 0.0, 1.0);
  float g;
  if (uDirection < 0.5)      g = rn.y;        // strong TOP
  else if (uDirection < 1.5) g = 1.0 - rn.y;  // strong BOTTOM
  else if (uDirection < 2.5) g = rn.x;        // strong LEFT
  else                       g = 1.0 - rn.x;  // strong RIGHT
  float sigma = uMaxSigma * pow(1.0 - g, uFalloff);

  vec2 uv = FlutterFragCoord().xy / uSize;
#ifdef LGR_GLES_FLIP_SAMPLE_Y
  uv.y = 1.0 - uv.y;
#endif

  vec4 centerTap = texture(uTexture, uv);

  if (sigma < 0.5) {
    fragColor = centerTap;
  } else {
    vec2 axis = (uAxis < 0.5) ? vec2(1.0 / uSize.x, 0.0) : vec2(0.0, 1.0 / uSize.y);
    float stride = max(1.0, 3.0 * sigma / float(kHalf));

    float inv2s2 = 1.0 / (2.0 * sigma * sigma);
    float g1 = exp(-stride * stride * inv2s2);
    float g2 = g1 * g1;

    vec4 acc = centerTap;
    float wsum = 1.0;
    float w = 1.0;
    for (int i = 1; i <= kHalf; i++) {
      float d = float(i) * stride;
      if (d > 3.0 * sigma) break;
      w *= g1;
      g1 *= g2;
      vec2 off = axis * d;
      vec2 sp = uv + off;
      vec2 sm = uv - off;
      float ip = step(0.0, sp.x) * step(sp.x, 1.0) * step(0.0, sp.y) * step(sp.y, 1.0);
      float im = step(0.0, sm.x) * step(sm.x, 1.0) * step(0.0, sm.y) * step(sm.y, 1.0);
      acc += texture(uTexture, clamp(sp, 0.0, 1.0)) * (w * ip);
      acc += texture(uTexture, clamp(sm, 0.0, 1.0)) * (w * im);
      wsum += w * ip + w * im;
    }

    fragColor = acc / wsum;
  }
}
