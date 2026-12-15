// Copyright 2025, Tim Lehmann for whynotmake.it
// Copyright 2026, Sebastian Degenaar for pixel-innovations.com (liquid_glass_widgets)
//
// SPDX-License-Identifier: MIT
//
// Originally: Geometry precomputation shader using displacement-based encoding
// Modifications (2026):
//   - Migrated from displacement encoding to true surface normal encoding (V1).
//   - Switched precision from mediump to highp to fix ~1.5px banding on mobile.
//   - Added Windows/SkSL SPIR-V compatibility (literal-only indexing).
//   - Normal computed via dFdx/dFdy on the SDF field for accurate blend zones.
//   - MAX_SHAPES reduced from 64 to 16 to fit Impeller uniform buffer limits.
//   - Native iOS 27 edge (uNativeEdge) under a rim outline.
//
// Geometry precomputation shader for blended liquid glass shapes
// This shader pre-computes the surface normal and encodes it into a texture.
// Only needs to be re-run when shape geometry or layout changes.
//
// Texture layout (slots → displacement_encoding.glsl):
//   R: normal.x  [-1, 1] → [0, 1]
//   G: normal.y  [-1, 1] → [0, 1]
//   B: height    normalized to thickness
//   A: foreground alpha (SDF anti-aliasing)

#version 460 core
precision highp float; // mediump caused ~1.5px displacement banding on mobile (10-bit mantissa)

#include <flutter/runtime_effect.glsl>

// MAX_SHAPES must be defined before uShapeData so the array size is known.
// sdf.glsl uses an #ifndef guard so this definition takes precedence.
#define MAX_SHAPES 16

layout(location = 0) uniform vec2 uSize;
layout(location = 1) uniform vec4 uOpticalProps;
layout(location = 2) uniform vec2 uShapeSettings; // x = numShapes, y = dpr
layout(location = 3) uniform float uShapeData[MAX_SHAPES * 7];
// 1 with a rim outline or a frost (LiquidGlassSettings.rimShade or frost
// above 0): the native edge below. 0 leaves the geometry exactly as it was. Location 3 + MAX_SHAPES * 7,
// each element of uShapeData taking one.
layout(location = 115) uniform float uNativeEdge;

// sdf.glsl functions access uShapeData as a global (no array-by-value parameters,
// which are rejected by glslang on Windows/Vulkan SPIR-V compilation).
#include "sdf.glsl"
#include "displacement_encoding.glsl"

layout(location = 0) out vec4 fragColor;

#define GEOMETRY_SDF(p) sceneSDF((p), int(uShapeSettings.x), uOpticalProps.w)
#include "geometry_texel.glsl"

void main() {
    // Unpacked here rather than at global scope: global non-constant initialisers
    // (e.g. float x = uniform.y) are valid in desktop GLSL 4.6 but rejected by
    // SkSL / glslang on Windows.
    float uThickness = uOpticalProps.z;
    float uDpr = uShapeSettings.y;
    int numShapes = int(uShapeSettings.x);

    // A single symmetric non-ellipse, non-arrow shape (sdfSquircle / sdfRRect):
    // |∇sd| <= 1 everywhere, which lets geometryTexel() skip the gradient taps
    // away from the rim.
    bool unitGradBound = (numShapes == 1) && (uShapeData[0] != 2.0) &&
                         (uShapeData[0] != 4.0) &&
                         (uShapeData[5] == uShapeData[6]);
    bool useNativePlatterGrad = (numShapes == 1) &&
                                (uNativeEdge > 0.5 && uNativeEdge < 1.5) &&
                                (uShapeData[0] == 1.0 || uShapeData[0] == 3.0);
    fragColor = geometryTexel(
        FlutterFragCoord().xy,
        uThickness,
        uDpr,
        uNativeEdge,
        unitGradBound,
        numShapes > 1,
        useNativePlatterGrad,
        vec2(uShapeData[1], uShapeData[2]),
        vec2(uShapeData[3], uShapeData[4]),
        uShapeData[5],
        uShapeData[6]
    );
}
