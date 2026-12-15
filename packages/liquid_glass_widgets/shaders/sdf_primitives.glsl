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

// Rounded isosceles popover arrow primitive (type == 4.0).
// `p` is relative to the inner tip-arc center (distance `tipRadius` inward
// from the outer tip). `q = vec2(triHalfWidth, triHeight)` defines the inner
// isosceles triangle growing along +localY into the popover body; offsetting
// outward by `tipRadius` places the rounded tip exactly `tipRadius` past (0,0)
// while the base corners stay buried inside the body squircle.
// `dir` encodes cardinal orientation: 0=up, 1=down, 2=left, 3=right.
vec3 sdfPopoverArrowGrad(vec2 p, vec2 q, float tipRadius, float dir) {
    vec2 local;
    float signPerp;
    if (dir < 0.5) {
        // up (-y): localY increases downward into body
        local = vec2(abs(p.x), p.y);
        signPerp = p.x < 0.0 ? -1.0 : 1.0;
    } else if (dir < 1.5) {
        // down (+y): localY increases upward into body
        local = vec2(abs(p.x), -p.y);
        signPerp = p.x < 0.0 ? -1.0 : 1.0;
    } else if (dir < 2.5) {
        // left (-x): localY increases rightward into body
        local = vec2(abs(p.y), p.x);
        signPerp = p.y < 0.0 ? -1.0 : 1.0;
    } else {
        // right (+x): localY increases leftward into body
        local = vec2(abs(p.y), -p.x);
        signPerp = p.y < 0.0 ? -1.0 : 1.0;
    }

    vec2 qs = max(q, vec2(1e-4));
    float flankLen = length(qs);
    // Outward unit normal of the +x flank (qx, qy) -> (qy, -qx) / flankLen.
    vec2 flankN = vec2(qs.y, -qs.x) / max(flankLen, 1e-4);
    float proj = dot(local, qs) / max(flankLen, 1e-4);

    float dWedge;
    vec2 gWedge;
    if (proj <= 0.0) {
        // Above the tip-arc centre: exact circular distance to (0, 0).
        float dist = length(local);
        dWedge = dist - tipRadius;
        gWedge = dist > 1e-5 ? (local / dist) : vec2(0.0, -1.0);
    } else {
        // Exact signed distance to the symmetry-mirrored flank half-plane.
        dWedge = dot(local, flankN) - tipRadius;
        gWedge = flankN;
    }

    // Smoothly cap the buried base at local.y == qs.y (smax with kCap = 0.35 * qs.y)
    // so the arrow stays strictly inside the body without a sharp flank/base
    // normal jump inside the glass bevel (eliminates interior root creases while
    // keeping exterior contour accuracy within 0.002 pt).
    float dBot = local.y - qs.y;
    float kCap = max(0.35 * qs.y, 1e-4);
    float hCap = max(kCap - abs(dWedge - dBot), 0.0) / kCap;
    float d = max(dWedge, dBot) + 0.25 * kCap * hCap * hCap;

    float wCap = clamp(0.5 + 0.5 * (dWedge - dBot) / kCap, 0.0, 1.0);
    vec2 gLocal = vec2(wCap * gWedge.x, wCap * gWedge.y + (1.0 - wCap));
    float gMag = length(gLocal);
    if (gMag > 1e-5) {
        gLocal /= gMag;
    } else {
        gLocal = flankN;
    }

    vec2 g;
    if (dir < 0.5) {
        g = vec2(signPerp * gLocal.x, gLocal.y);
    } else if (dir < 1.5) {
        g = vec2(signPerp * gLocal.x, -gLocal.y);
    } else if (dir < 2.5) {
        g = vec2(gLocal.y, signPerp * gLocal.x);
    } else {
        g = vec2(-gLocal.y, signPerp * gLocal.x);
    }
    return vec3(d, g);
}

float sdfPopoverArrow(vec2 p, vec2 q, float tipRadius, float dir) {
    return sdfPopoverArrowGrad(p, q, tipRadius, dir).x;
}

// Branchless smooth-union.
// When k=0: e=0, result = min(d1,d2) — identical to the branching form.
float smoothUnion(float d1, float d2, float k) {
    float e = max(k - abs(d1 - d2), 0.0);
    return min(d1, d2) - e * e * 0.25 / max(k, 1e-5);
}

// ── Shape distance + unit outward normal helpers ──────────────────────────────
// Returns vec3(signedDistance, normal.x, normal.y) for O(N) 2-nearest
// normal-weighted metaball smooth-union (CoreAnimation CASDFLayer law:
// k_eff = k * 0.5 * (1 - dot(n1, n2))). Facing edges (dot = -1) merge at
// full strength k; aligned parallel edges (dot = +1) keep zero bulge.

vec2 _safeSign(vec2 p) {
    return vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
}

vec3 sdfRRectGrad(in vec2 p, in vec2 b, in float r) {
    float shortest = min(b.x, b.y);
    r = min(r, shortest);
    vec2 q = abs(p) - b + r;
    vec2 m = max(q, 0.0);
    float mLen = length(m);
    float d = min(max(q.x, q.y), 0.0) + mLen - r;
    vec2 gLocal = (mLen > 1e-4)
        ? (m / mLen)
        : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    return vec3(d, _safeSign(p) * gLocal);
}

vec3 sdfRRectAsymGrad(in vec2 p, in vec2 b, in float rTop, in float rBottom) {
    if (rTop == rBottom) return sdfRRectGrad(p, b, rTop);
    vec3 gT = sdfRRectGrad(p, b, rTop);
    vec3 gB = sdfRRectGrad(p, b, rBottom);
    float t = smoothstep(-2.0, 2.0, p.y);
    vec2 g = mix(gT.yz, gB.yz, t);
    float gLen = length(g);
    return vec3(mix(gT.x, gB.x, t), gLen > 1e-4 ? g / gLen : gT.yz);
}

vec3 sdfSquircleGrad(in vec2 p, in vec2 b, in float r) {
    float boxShort = min(b.x, b.y);
    r = min(r, boxShort);
    float zone = min(r * 1.528, boxShort);
    float base = 1.0 - 0.29289322 * (r / max(zone, 1e-4));
    float n = -1.0 / log2(clamp(base, 0.5, 0.9999));
    vec2 q = abs(p) - b + zone;
    vec2 m = max(q, 0.0);
    float M = max(m.x, m.y);
    float corner = 0.0;
    vec2 gLocal;
    if (M > 1e-4) {
        vec2 mNorm = m / M;
        float mx = fastPow(mNorm.x, n);
        float my = fastPow(mNorm.y, n);
        corner = M * fastPow(mx + my, 1.0 / n);
        vec2 dg = vec2(
            mNorm.x > 1e-4 ? fastPow(mNorm.x, n - 1.0) : 0.0,
            mNorm.y > 1e-4 ? fastPow(mNorm.y, n - 1.0) : 0.0);
        float dgLen = length(dg);
        gLocal = dgLen > 1e-4 ? (dg / dgLen) : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    } else {
        gLocal = q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
    }
    float d = min(max(q.x, q.y), 0.0) + corner - zone;
    return vec3(d, _safeSign(p) * gLocal);
}

vec3 sdfSquircleAsymGrad(in vec2 p, in vec2 b, in float rTop, in float rBottom) {
    if (rTop == rBottom) return sdfSquircleGrad(p, b, rTop);
    vec3 gT = sdfSquircleGrad(p, b, rTop);
    vec3 gB = sdfSquircleGrad(p, b, rBottom);
    float t = smoothstep(-2.0, 2.0, p.y);
    vec2 g = mix(gT.yz, gB.yz, t);
    float gLen = length(g);
    return vec3(mix(gT.x, gB.x, t), gLen > 1e-4 ? g / gLen : gT.yz);
}

vec3 sdfEllipseGrad(vec2 p, vec2 r) {
    r = max(r, 1e-4);
    vec2 invR   = 1.0 / r;
    vec2 invR2  = invR * invR;
    vec2 pInvR  = p * invR;
    float k1    = length(pInvR);
    vec2 pInvR2 = p * invR2;
    float k2    = length(pInvR2);
    float d = (k1 * (k1 - 1.0)) / max(k2, 1e-4);
    vec2 g = k2 > 1e-4 ? (pInvR2 / k2) : vec2(0.0, 1.0);
    return vec3(d, g);
}

// CoreAnimation CASDFElementLayer refraction normal for a single native
// frosted platter: evaluates the outward normal on a rounder 5/3 * r box so
// refraction turns smoothly before straight edges meet corners, and blends
// 50% ellipse gradient (gradientOvalization = 0.5) on large platters
// (shortestSide >= 66 pt, ramped smoothly across 64..72 pt).
vec2 nativePlatterNormal(
    vec2 p,
    vec2 center,
    vec2 size,
    float rTop,
    float rBottom,
    float dpr
) {
    vec2 pLocal = p - center;
    vec2 b = max(size * 0.5, vec2(1e-4));
    float boxShort = min(b.x, b.y);
    float rTopG = min(rTop * (5.0 / 3.0), boxShort);
    float rBotG = min(rBottom * (5.0 / 3.0), boxShort);
    vec2 roundN = sdfRRectAsymGrad(pLocal, b, rTopG, rBotG).yz;
    float shortSidePt = (2.0 * boxShort) / max(dpr, 1.0);
    float ovalWeight = 0.5 * smoothstep(64.0, 72.0, shortSidePt);
    if (ovalWeight > 1e-4) {
        vec2 ellipseN = sdfEllipseGrad(pLocal, b).yz;
        vec2 blended = mix(roundN, ellipseN, ovalWeight);
        float bLen = length(blended);
        return bLen > 1e-4 ? (blended / bLen) : roundN;
    }
    return roundN;
}

// ── Per-type dispatch ─────────────────────────────────────────────────────────

// rTop / rBottom collapse to a single radius for symmetric shapes (caller
// writes rBottom == rTop), so this dispatch is back-compat: routing through
// `sdfRRectAsym` with equal radii is bit-identical to `sdfRRect`.
float getShapeSDF(float type, vec2 p, vec2 center, vec2 size, float rTop, float rBottom) {
    if      (type == 1.0) return sdfSquircleAsym(p - center, size / 2.0, rTop, rBottom);
    else if (type == 2.0) return sdfEllipse  (p - center, size / 2.0);
    else if (type == 3.0) return sdfRRectAsym(p - center, size / 2.0, rTop, rBottom);
    else if (type == 4.0) return sdfPopoverArrow(p - center, size, rTop, rBottom);
    return 0.0;
}

vec3 getShapeSDFGrad(float type, vec2 p, vec2 center, vec2 size, float rTop, float rBottom) {
    if      (type == 1.0) return sdfSquircleAsymGrad(p - center, size / 2.0, rTop, rBottom);
    else if (type == 2.0) return sdfEllipseGrad     (p - center, size / 2.0);
    else if (type == 3.0) return sdfRRectAsymGrad   (p - center, size / 2.0, rTop, rBottom);
    else if (type == 4.0) return sdfPopoverArrowGrad(p - center, size, rTop, rBottom);
    return vec3(1e9, 0.0, 1.0);
}

#endif // LGR_SDF_PRIMITIVES_GLSL_
