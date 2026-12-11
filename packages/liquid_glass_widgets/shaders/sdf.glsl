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
// sceneSDF is fully unrolled — no for-loops, no dynamic indexing.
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
//   [base+0] type             1=squircle/superellipse  2=ellipse  3=roundrect
//   [base+1] center.x
//   [base+2] center.y
//   [base+3] size.x
//   [base+4] size.y
//   [base+5] cornerRadius     (top corners; or symmetric)
//   [base+6] bottomCornerRadius (bottom corners; equals [base+5] for symmetric)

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

#define SDF_SHAPE_N(BASE) \
    getShapeSDF(uShapeData[BASE], p, \
                vec2(uShapeData[BASE+1], uShapeData[BASE+2]), \
                vec2(uShapeData[BASE+3], uShapeData[BASE+4]), \
                uShapeData[BASE+5], \
                uShapeData[BASE+6])

float sdf0(vec2 p)  { return SDF_SHAPE_N(0);   }
float sdf1(vec2 p)  { return SDF_SHAPE_N(7);   }
float sdf2(vec2 p)  { return SDF_SHAPE_N(14);  }
float sdf3(vec2 p)  { return SDF_SHAPE_N(21);  }
float sdf4(vec2 p)  { return SDF_SHAPE_N(28);  }
float sdf5(vec2 p)  { return SDF_SHAPE_N(35);  }
float sdf6(vec2 p)  { return SDF_SHAPE_N(42);  }
float sdf7(vec2 p)  { return SDF_SHAPE_N(49);  }
#ifndef LGR_OPENGLES_CAP_SHAPES
float sdf8(vec2 p)  { return SDF_SHAPE_N(56);  }
float sdf9(vec2 p)  { return SDF_SHAPE_N(63);  }
float sdf10(vec2 p) { return SDF_SHAPE_N(70);  }
float sdf11(vec2 p) { return SDF_SHAPE_N(77);  }
float sdf12(vec2 p) { return SDF_SHAPE_N(84);  }
float sdf13(vec2 p) { return SDF_SHAPE_N(91);  }
float sdf14(vec2 p) { return SDF_SHAPE_N(98);  }
float sdf15(vec2 p) { return SDF_SHAPE_N(105); }
#endif

// ── sceneSDF — fully unrolled, no loops, no dynamic indices ──────────────────
//
// MAINTAINER GUIDE — READ BEFORE EDITING
// ────────────────────────────────────────
// This function is intentionally written in a fully-unrolled style.
// This is NOT a code-quality issue; it is the correct cross-platform
// approach for GLSL that must compile on both Impeller/Metal AND
// SkSL/glslang (Windows), where dynamic array indices are illegal.
//
// HOW IT WORKS
//   Symmetric bidirectional smooth-union, averaged 50/50:
//     fwd(n) = leftFold(smoothUnion, [s0,  s1, …, s_{n-1}], k)  (L→R)
//     bwd(n) = leftFold(smoothUnion, [s_{n-1}, …, s1,  s0], k)  (R→L)
//     result = mix(fwd, bwd, 0.5)
//   This cancels the blend-influence asymmetry in multi-shape groups.
//   For n=2 smoothUnion is commutative so fwd==bwd (no visual change vs n=1).
//
// WHAT IS SAFE TO CHANGE — single touch points that propagate everywhere:
//   • Shape type logic        → edit getShapeSDF()     above
//   • Blend formula           → edit smoothUnion()     above
//   • Shape data layout       → edit SDF_SHAPE_N macro above (and sdf0…sdf15)
//
// WHAT REQUIRES UNROLL UPDATE — mechanical but must be consistent:
//   • Increasing MAX_SHAPES   → add sdfN() below, add one more n==N block
//     with the same bNa/bNb/… intermediate-variable pattern shown for n=16.
//   • Changing the fwd/bwd averaging strategy → update all 16 n-blocks;
//     they all follow the same pattern so find-replace is reliable.
//
// WHY NOT #ifdef IMPELLER_TARGET_METAL + dynamic fallback?
//   That would require maintaining two separate algorithm copies that must
//   be kept in sync — a higher maintenance burden than the unrolled form.
//   The literal-index version is equally or more efficient on Metal too,
//   since the compiler can constant-fold and prefetch known offsets.

float sceneSDF(vec2 p, int n, float k) {
    if (n <= 0) return 1e9;

    // ── n = 1 ────────────────────────────────────────────────────────────────
    float s0 = sdf0(p);
    if (n == 1) return s0;

    // ── n = 2 ────────────────────────────────────────────────────────────────
    float s1  = sdf1(p);
    float fwd = smoothUnion(s0, s1, k);
    // smoothUnion is commutative for n=2, so fwd == bwd exactly.
    if (n == 2) return fwd;

    // ── n = 3 ────────────────────────────────────────────────────────────────
    float s2  = sdf2(p);
    fwd = smoothUnion(fwd, s2, k);
    if (n == 3) {
        if (k <= 0.0) return fwd;
        float bwd = smoothUnion(smoothUnion(s2, s1, k), s0, k);
        return mix(fwd, bwd, 0.5);
    }

    // ── n = 4 ────────────────────────────────────────────────────────────────
    float s3  = sdf3(p);
    fwd = smoothUnion(fwd, s3, k);
    if (n == 4) {
        if (k <= 0.0) return fwd;
        float bwd = smoothUnion(smoothUnion(smoothUnion(s3, s2, k), s1, k), s0, k);
        return mix(fwd, bwd, 0.5);
    }

    // ── n = 5 ────────────────────────────────────────────────────────────────
    float s4  = sdf4(p);
    fwd = smoothUnion(fwd, s4, k);
    if (n == 5) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s4, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 6 ────────────────────────────────────────────────────────────────
    float s5  = sdf5(p);
    fwd = smoothUnion(fwd, s5, k);
    if (n == 6) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s5, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 7 ────────────────────────────────────────────────────────────────
    float s6  = sdf6(p);
    fwd = smoothUnion(fwd, s6, k);
    if (n == 7) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s6, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 8 ────────────────────────────────────────────────────────────────
    float s7  = sdf7(p);
    fwd = smoothUnion(fwd, s7, k);
#ifdef LGR_OPENGLES_CAP_SHAPES
    // On OpenGL ES / ANGLE (Windows and Android GLES), clamp evaluation to 8
    // shapes maximum to avoid AST node explosion in runtime JIT compilers
    // (e.g. Intel Arc ANGLE / PowerVR GE8320).
    if (k <= 0.0) return fwd;
    float b8 = smoothUnion(s7, s6, k);
    b8 = smoothUnion(b8, s5, k);
    b8 = smoothUnion(b8, s4, k);
    b8 = smoothUnion(b8, s3, k);
    b8 = smoothUnion(b8, s2, k);
    b8 = smoothUnion(b8, s1, k);
    b8 = smoothUnion(b8, s0, k);
    return mix(fwd, b8, 0.5);
#else
    if (n == 8) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s7, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 9 ────────────────────────────────────────────────────────────────
    float s8  = sdf8(p);
    fwd = smoothUnion(fwd, s8, k);
    if (n == 9) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s8, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 10 ───────────────────────────────────────────────────────────────
    float s9  = sdf9(p);
    fwd = smoothUnion(fwd, s9, k);
    if (n == 10) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s9, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 11 ───────────────────────────────────────────────────────────────
    float s10 = sdf10(p);
    fwd = smoothUnion(fwd, s10, k);
    if (n == 11) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s10, s9, k);
        b = smoothUnion(b, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 12 ───────────────────────────────────────────────────────────────
    float s11 = sdf11(p);
    fwd = smoothUnion(fwd, s11, k);
    if (n == 12) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s11, s10, k);
        b = smoothUnion(b, s9, k);
        b = smoothUnion(b, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 13 ───────────────────────────────────────────────────────────────
    float s12 = sdf12(p);
    fwd = smoothUnion(fwd, s12, k);
    if (n == 13) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s12, s11, k);
        b = smoothUnion(b, s10, k);
        b = smoothUnion(b, s9, k);
        b = smoothUnion(b, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 14 ───────────────────────────────────────────────────────────────
    float s13 = sdf13(p);
    fwd = smoothUnion(fwd, s13, k);
    if (n == 14) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s13, s12, k);
        b = smoothUnion(b, s11, k);
        b = smoothUnion(b, s10, k);
        b = smoothUnion(b, s9, k);
        b = smoothUnion(b, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 15 ───────────────────────────────────────────────────────────────
    float s14 = sdf14(p);
    fwd = smoothUnion(fwd, s14, k);
    if (n == 15) {
        if (k <= 0.0) return fwd;
        float b = smoothUnion(s14, s13, k);
        b = smoothUnion(b, s12, k);
        b = smoothUnion(b, s11, k);
        b = smoothUnion(b, s10, k);
        b = smoothUnion(b, s9, k);
        b = smoothUnion(b, s8, k);
        b = smoothUnion(b, s7, k);
        b = smoothUnion(b, s6, k);
        b = smoothUnion(b, s5, k);
        b = smoothUnion(b, s4, k);
        b = smoothUnion(b, s3, k);
        b = smoothUnion(b, s2, k);
        b = smoothUnion(b, s1, k);
        b = smoothUnion(b, s0, k);
        return mix(fwd, b, 0.5);
    }

    // ── n = 16 (MAX_SHAPES) ───────────────────────────────────────────────────
    float s15 = sdf15(p);
    fwd = smoothUnion(fwd, s15, k);
    if (k <= 0.0) return fwd;
    float b = smoothUnion(s15, s14, k);
    b = smoothUnion(b, s13, k);
    b = smoothUnion(b, s12, k);
    b = smoothUnion(b, s11, k);
    b = smoothUnion(b, s10, k);
    b = smoothUnion(b, s9, k);
    b = smoothUnion(b, s8, k);
    b = smoothUnion(b, s7, k);
    b = smoothUnion(b, s6, k);
    b = smoothUnion(b, s5, k);
    b = smoothUnion(b, s4, k);
    b = smoothUnion(b, s3, k);
    b = smoothUnion(b, s2, k);
    b = smoothUnion(b, s1, k);
    b = smoothUnion(b, s0, k);
    return mix(fwd, b, 0.5);
#endif
}
