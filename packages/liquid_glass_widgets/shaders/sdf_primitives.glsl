// SPDX-License-Identifier: MIT
//
// SDF primitives and the per-type dispatch, split out of sdf.glsl (2026) so
// the render shader can evaluate a single shape with the exact formulas the
// geometry pass uses (see geometry_texel.glsl). No uniforms are referenced.

#ifndef LGR_SDF_PRIMITIVES_GLSL_
#define LGR_SDF_PRIMITIVES_GLSL_

// ── SDF primitives ────────────────────────────────────────────────────────────

float sdfRRect(in vec2 p, in vec2 b, in float r) {
    float shortest = min(b.x, b.y);
    r = min(r, shortest);
    vec2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// Asymmetric rounded-rect SDF: independent top/bottom corner radii.
//
// Computes two `sdfRRect` evaluations (one with rTop applied to all corners,
// one with rBottom) and `mix`es them along p.y with a smooth `smoothstep`
// across the horizontal centerline. This keeps the SDF — and therefore its
// gradient — continuous across the centerline, which matters for the
// geometry-blended pipeline that derives surface normals from dFdx/dFdy of
// the SDF: a per-quadrant `r = p.y < 0 ? rTop : rBottom` lookup would emit
// garbage normals along the centerline. 2-pixel half-width matches the
// typical anti-aliasing band on Skia/Impeller.
//
// Outside the corner regions both inner SDFs agree (the radius doesn't enter
// the distance formula along the straight edges), so the blend is a no-op
// there and only the corner regions actually differ. When rTop == rBottom,
// dT == dB and `mix` returns either value unchanged — symmetric shapes are
// bit-exact identical to a plain `sdfRRect(p, b, r)` call.
float sdfRRectAsym(in vec2 p, in vec2 b, in float rTop, in float rBottom) {
    if (rTop == rBottom) return sdfRRect(p, b, rTop);
    float dT = sdfRRect(p, b, rTop);
    float dB = sdfRRect(p, b, rBottom);
    float t = smoothstep(-2.0, 2.0, p.y);
    return mix(dT, dB, t);
}

float sdfRect(vec2 p, vec2 b) {
    vec2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

// ── Analytic Squircle SDF (Ln-Norm) ─────────────────────────────────────────
// Matches Flutter's native RoundedSuperellipseBorder (ClipRSuperellipse).
// Uses a pure Lamé curve (|x|^n + |y|^n = 1) instead of a piecewise seam.
// This completely eliminates the 45-degree seam blending artifacts.

float fastPow(float x, float n) { 
    return exp2(n * log2(max(x, 1e-4))); 
}

float squircleShape(vec2 p, vec2 b, float zone, float n) {
    vec2 q = abs(p) - b + zone;
    vec2 m = max(q, 0.0);
    float M = max(m.x, m.y);
    float corner = 0.0;
    if (M > 1e-4) {
        vec2 mNorm = m / M;
        corner = M * fastPow(fastPow(mNorm.x, n) + fastPow(mNorm.y, n), 1.0 / n);
    }
    return min(max(q.x, q.y), 0.0) + corner - zone;
}

// sdfSquircle: analytic squircle SDF with graceful degradation.
//
// CRITICAL: n (the Lamé exponent) is derived from the CLAMPED zone, not the
// raw r*1.528 zone. This ensures the SDF's lighting and gradient match
// Flutter's RoundedSuperellipseBorder path exactly:
//
//   Normal squircle  → zone = r*1.528 (unclamped) → n ≈ 3.26
//   Partial clamp    → zone < r*1.528              → n smoothly decreases
//   Full pill clamp  → zone = r (r ≥ half-height)  → n = 2.0 (pure circle)
//
// Without this, the shader draws a squarish SDF (n≈3.26) inside a clip that
// Flutter already forced to a circle (n=2), causing the lighting/glow to
// appear misaligned from the visual edge on pill-shaped squircles.
float sdfSquircle(in vec2 p, in vec2 b, in float r) {
    float boxShort = min(b.x, b.y);
    r    = min(r, boxShort);
    float zone = min(r * 1.528, boxShort);
    float base = 1.0 - 0.29289322 * (r / max(zone, 1e-4));
    float n    = -1.0 / log2(clamp(base, 0.5, 0.9999));
    return squircleShape(p, b, zone, n);
}

float sdfSquircleAsym(in vec2 p, in vec2 b, in float rTop, in float rBottom) {
    // Most shapes round all four corners alike, and then both halves below
    // are the same squircle: evaluate it once.
    if (rTop == rBottom) {
        return sdfSquircle(p, b, rTop);
    }
    float boxShort = min(b.x, b.y);
    rTop    = min(rTop,    boxShort);
    rBottom = min(rBottom, boxShort);

    float zoneT = min(rTop    * 1.528, boxShort);
    float baseT = 1.0 - 0.29289322 * (rTop    / max(zoneT, 1e-4));
    float nT    = -1.0 / log2(clamp(baseT, 0.5, 0.9999));
    float dT    = squircleShape(p, b, zoneT, nT);

    float zoneB = min(rBottom * 1.528, boxShort);
    float baseB = 1.0 - 0.29289322 * (rBottom / max(zoneB, 1e-4));
    float nB    = -1.0 / log2(clamp(baseB, 0.5, 0.9999));
    float dB    = squircleShape(p, b, zoneB, nB);

    float t = smoothstep(-2.0, 2.0, p.y);
    return mix(dT, dB, t);
}

float sdfEllipse(vec2 p, vec2 r) {
    r = max(r, 1e-4);
    vec2 invR   = 1.0 / r;
    vec2 invR2  = invR * invR;
    vec2 pInvR  = p * invR;
    float k1    = length(pInvR);
    vec2  pInvR2 = p * invR2;
    float k2    = length(pInvR2);
    return (k1 * (k1 - 1.0)) / max(k2, 1e-4);
}

// Branchless smooth-union.
// When k=0: e=0, result = min(d1,d2) — identical to the branching form.
float smoothUnion(float d1, float d2, float k) {
    float e = max(k - abs(d1 - d2), 0.0);
    return min(d1, d2) - e * e * 0.25 / max(k, 1e-5);
}

// ── Per-type dispatch ─────────────────────────────────────────────────────────

// rTop / rBottom collapse to a single radius for symmetric shapes (caller
// writes rBottom == rTop), so this dispatch is back-compat: routing through
// `sdfRRectAsym` with equal radii is bit-identical to `sdfRRect`.
float getShapeSDF(float type, vec2 p, vec2 center, vec2 size, float rTop, float rBottom) {
    if      (type == 1.0) return sdfSquircleAsym(p - center, size / 2.0, rTop, rBottom);
    else if (type == 2.0) return sdfEllipse  (p - center, size / 2.0);
    else if (type == 3.0) return sdfRRectAsym(p - center, size / 2.0, rTop, rBottom);
    return 0.0;
}

#endif // LGR_SDF_PRIMITIVES_GLSL_
