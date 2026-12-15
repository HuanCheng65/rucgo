// Copyright 2025, Tim Lehmann for whynotmake.it
// Copyright 2026, Sebastian Degenaar for pixel-innovations.com (liquid_glass_widgets)
//
// SPDX-License-Identifier: MIT
//
// Originally: SDF primitives (sdfRRect, sdfRect, sdfSquircle) and smoothUnion;
//             MAX_SHAPES=64, dynamic array indexing, for-loop scene composition.
// Modifications (2026):
//   - Added sdfEllipse(), sdfPolygon(), and sdfStar() primitives.
//   - Rewrote scene composition to fully unrolled sdf0()…sdf15() helpers with
//     literal-only indexing for Windows/SkSL SPIR-V compatibility.
//   - Replaced for-loop sceneSDF with symmetric bidirectional blend (fwd+bwd).
//   - Reduced MAX_SHAPES from 64 to 16 to fit Impeller's uniform buffer limit.
//   - Extended shape slot from 6 to 7 floats (added shape-type discriminant).
//
// SDF primitives and scene composition for liquid glass geometry shaders.
//
// ── Windows / SkSL compatibility ─────────────────────────────────────────────
// SkSL (Skia's shader language, used on Windows) compiles GLSL to SPIR-V via
// glslang.  glslang enforces the GLSL ES 1.0 rule that array indices MUST be
// constant-integral-expressions.  Computing `index * 6 + offset` at runtime
// and using the result to index uShapeData[] fails with:
//   error: index expression must be constant
//
// Fix: every uShapeData[] access uses a literal integer index only.
// getShapeSDFFromArray() is gone; sdf0()…sdf15() helpers expand each
// shape slot with hardcoded literal offsets so glslang sees only constants.
// All backends keep constant uniform-array indices, including the Vulkan and
// OpenGL ES loop.
//
// ── Backward pass correctness ─────────────────────────────────────────────────
// The symmetric bidirectional blend is a left-fold in both directions:
//   fwd(n) = leftFold(smoothUnion, [s0, s1, …, s_{n-1}], k)
//   bwd(n) = leftFold(smoothUnion, [s_{n-1}, s_{n-2}, …, s0], k)
// result  = mix(fwd, bwd, 0.5)
//
// The backward pass for each n is computed with named intermediate variables
// rather than deeply-nested call expressions, so the GLSL parser never sees
// expression depth > 3 regardless of n.  This avoids the "exceeded max parse
// depth" error that the user-attempted loop-expansion triggered.
//
// ── Shape slots ──────────────────────────────────────────────────────────────
// Each shape occupies 7 consecutive floats in uShapeData[]:
//   [base+0] type             1=squircle/superellipse  2=ellipse  3=roundrect  4=popoverArrow
//   [base+1] center.x         (inner tip-arc center X for type=4)
//   [base+2] center.y         (inner tip-arc center Y for type=4)
//   [base+3] size.x           (embedded triangle half-width for type=4)
//   [base+4] size.y           (embedded triangle height for type=4)
//   [base+5] cornerRadius     (top corners; tip rounding radius for type=4)
//   [base+6] bottomCornerRadius (bottom corners; cardinal direction 0=up,1=down,2=left,3=right for type=4)

#include "gles_compat.glsl"

#ifndef MAX_SHAPES
#define MAX_SHAPES 16
#endif

#include "sdf_primitives.glsl"

// ── Constant-index shape accessors ───────────────────────────────────────────
// Macro reads uShapeData[] with *literal* offsets only — satisfies the GLSL ES
// / SkSL / glslang requirement that array indices be constant expressions.
// uShapeData[] is declared by the including shader before #include "sdf.glsl".
//
// Stride: 7 floats per shape (was 6). Slot +6 is the bottom corner radius;
// see the layout comment near the top of this file.

#define SHAPE_FIELDS(BASE) \
    vec2(uShapeData[BASE+1], uShapeData[BASE+2]), \
    vec2(uShapeData[BASE+3], uShapeData[BASE+4]), \
    uShapeData[BASE+5], uShapeData[BASE+6]

#define SDF_SHAPE_N(BASE) getShapeSDF(uShapeData[BASE], p, SHAPE_FIELDS(BASE))
#define SDF_GRAD_N(BASE) getShapeSDFGrad(uShapeData[BASE], p, SHAPE_FIELDS(BASE))

#if defined(VULKAN) || defined(LGR_OPENGLES_CAP_SHAPES)
// Cap shape evaluation at 8 on OpenGL ES / ANGLE even if VULKAN is ever
// defined alongside LGR_OPENGLES_CAP_SHAPES.
#ifdef LGR_OPENGLES_CAP_SHAPES
#define LGR_SDF_LOOP_MAX 8
#else
#define LGR_SDF_LOOP_MAX MAX_SHAPES
#endif

struct SdfShape {
    float type;
    vec2 center;
    vec2 size;
    float rTop;
    float rBottom;
};

// Select only the parameters here. Inlining the full distance and gradient
// calculation for every slot exceeds some mobile Vulkan / OpenGL ES drivers'
// link budget or stalls online shader compilation.
#define SHAPE_AT(BASE) SdfShape(uShapeData[BASE], SHAPE_FIELDS(BASE))
SdfShape shapeAt(int index) {
    if (index == 0) return SHAPE_AT(0);
    if (index == 1) return SHAPE_AT(7);
    if (index == 2) return SHAPE_AT(14);
    if (index == 3) return SHAPE_AT(21);
    if (index == 4) return SHAPE_AT(28);
    if (index == 5) return SHAPE_AT(35);
    if (index == 6) return SHAPE_AT(42);
#ifdef LGR_OPENGLES_CAP_SHAPES
    return SHAPE_AT(49);
#else
    if (index == 7) return SHAPE_AT(49);
    if (index == 8) return SHAPE_AT(56);
    if (index == 9) return SHAPE_AT(63);
    if (index == 10) return SHAPE_AT(70);
    if (index == 11) return SHAPE_AT(77);
    if (index == 12) return SHAPE_AT(84);
    if (index == 13) return SHAPE_AT(91);
    if (index == 14) return SHAPE_AT(98);
    return SHAPE_AT(105);
#endif
}
#endif

float sdf0(vec2 p)  { return SDF_SHAPE_N(0);   }

vec3 sdfGrad0(vec2 p)  { return SDF_GRAD_N(0);   }
#if !defined(VULKAN) && !defined(LGR_OPENGLES_CAP_SHAPES)
vec3 sdfGrad1(vec2 p)  { return SDF_GRAD_N(7);   }
vec3 sdfGrad2(vec2 p)  { return SDF_GRAD_N(14);  }
vec3 sdfGrad3(vec2 p)  { return SDF_GRAD_N(21);  }
vec3 sdfGrad4(vec2 p)  { return SDF_GRAD_N(28);  }
vec3 sdfGrad5(vec2 p)  { return SDF_GRAD_N(35);  }
vec3 sdfGrad6(vec2 p)  { return SDF_GRAD_N(42);  }
vec3 sdfGrad7(vec2 p)  { return SDF_GRAD_N(49);  }
vec3 sdfGrad8(vec2 p)  { return SDF_GRAD_N(56);  }
vec3 sdfGrad9(vec2 p)  { return SDF_GRAD_N(63);  }
vec3 sdfGrad10(vec2 p) { return SDF_GRAD_N(70);  }
vec3 sdfGrad11(vec2 p) { return SDF_GRAD_N(77);  }
vec3 sdfGrad12(vec2 p) { return SDF_GRAD_N(84);  }
vec3 sdfGrad13(vec2 p) { return SDF_GRAD_N(91);  }
vec3 sdfGrad14(vec2 p) { return SDF_GRAD_N(98);  }
vec3 sdfGrad15(vec2 p) { return SDF_GRAD_N(105); }
#endif

// ── sceneSDF — O(N) 2-nearest normal-weighted union ──────────
//
// Tracks the two closest shapes (near1, near2) with their analytical unit
// outward normals in a single literal-indexed O(N) pass (16 shapes on
// Metal/Vulkan, 8 on OpenGL ES / ANGLE) and blends them via CoreAnimation's
// normal-weighted smooth union:
//   k_eff = k * clamp(0.5 * (1.0 - dot(near1.yz, near2.yz)), 0.0, 1.0)
//
// Properties:
//   • Order-independent (perfectly symmetric regardless of shape order).
//   • O(N) cost and compact AST (no O(N^2) pair loops, no dynamic indexing).
//   • Facing edges (dot = -1) merge at full strength k; aligned parallel
//     edges (dot = +1) keep k_eff = 0 with zero edge bulging.

#define TRACK_NEAR2(S) \
    if ((S).x < near1.x) { near2 = near1; near1 = (S); } \
    else if ((S).x < near2.x) { near2 = (S); }

float sceneSDF(vec2 p, int n, float k) {
    if (n <= 0) return 1e9;
    if (n == 1) return sdf0(p);

    vec3 near1 = sdfGrad0(p);
    vec3 near2 = vec3(1e9, 0.0, 1.0);

#if defined(VULKAN) || defined(LGR_OPENGLES_CAP_SHAPES)
    for (int i = 1; i < LGR_SDF_LOOP_MAX; ++i) {
        if (i >= n) break;
        SdfShape shape = shapeAt(i);
        vec3 candidate = getShapeSDFGrad(shape.type, p, shape.center,
                                         shape.size, shape.rTop, shape.rBottom);
        TRACK_NEAR2(candidate);
    }
#else
    vec3 s1 = sdfGrad1(p);
    TRACK_NEAR2(s1);
    if (n > 2)  { vec3 s2  = sdfGrad2(p);  TRACK_NEAR2(s2);  }
    if (n > 3)  { vec3 s3  = sdfGrad3(p);  TRACK_NEAR2(s3);  }
    if (n > 4)  { vec3 s4  = sdfGrad4(p);  TRACK_NEAR2(s4);  }
    if (n > 5)  { vec3 s5  = sdfGrad5(p);  TRACK_NEAR2(s5);  }
    if (n > 6)  { vec3 s6  = sdfGrad6(p);  TRACK_NEAR2(s6);  }
    if (n > 7)  { vec3 s7  = sdfGrad7(p);  TRACK_NEAR2(s7);  }
    if (n > 8)  { vec3 s8  = sdfGrad8(p);  TRACK_NEAR2(s8);  }
    if (n > 9)  { vec3 s9  = sdfGrad9(p);  TRACK_NEAR2(s9);  }
    if (n > 10) { vec3 s10 = sdfGrad10(p); TRACK_NEAR2(s10); }
    if (n > 11) { vec3 s11 = sdfGrad11(p); TRACK_NEAR2(s11); }
    if (n > 12) { vec3 s12 = sdfGrad12(p); TRACK_NEAR2(s12); }
    if (n > 13) { vec3 s13 = sdfGrad13(p); TRACK_NEAR2(s13); }
    if (n > 14) { vec3 s14 = sdfGrad14(p); TRACK_NEAR2(s14); }
    if (n > 15) { vec3 s15 = sdfGrad15(p); TRACK_NEAR2(s15); }
#endif

    if (k <= 0.0) return near1.x;
    float normalWeight = clamp(0.5 * (1.0 - dot(near1.yz, near2.yz)), 0.0, 1.0);
    // Smoothly revert to isotropic k when shapes overlap deeply so interior
    // medial-axis normal flips never introduce creases in finite-difference normals.
    float exteriorGate = smoothstep(-k, 0.0, max(near1.x, near2.x));
    float effectiveWeight = mix(1.0, normalWeight, exteriorGate);
    return smoothUnion(near1.x, near2.x, k * effectiveWeight);
}
