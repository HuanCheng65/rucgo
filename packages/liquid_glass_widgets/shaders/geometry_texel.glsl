// SPDX-License-Identifier: MIT
//
// One texel of the geometry matte (2026): the body of
// liquid_glass_geometry_blended.frag's main(), shared with the render shader,
// which evaluates single-shape glass in place while its shape animates
// instead of rasterizing a new matte every frame (see
// LiquidGlassRenderObject.analyticGeometry). Both shaders run this same code,
// so the texels match.
//
// The includer defines GEOMETRY_SDF(p), the scene SDF at p in the geometry
// pass's pixel space, and includes sdf_primitives.glsl and
// displacement_encoding.glsl first.

#ifndef LGR_GEOMETRY_TEXEL_GLSL_
#define LGR_GEOMETRY_TEXEL_GLSL_

// fragCoord: the geometry pass's pixel space. thickness: uOpticalProps.z of
// the geometry pass. nativeEdge: uNativeEdge. unitGradBound: a single
// symmetric non-ellipse, non-arrow shape. multiShape: numShapes > 1.
// useNativePlatterGrad: single native frosted squircle/roundrect platter.
vec4 geometryTexel(
    vec2 fragCoord,
    float uThickness,
    float uDpr,
    float uNativeEdge,
    bool unitGradBound,
    bool multiShape,
    bool useNativePlatterGrad,
    vec2 shapeCenter,
    vec2 shapeSize,
    float rTop,
    float rBottom
) {
    vec4 texel;
    float sd = GEOMETRY_SDF(fragCoord);

    float smoothing = 1.5 * max(1.0, uDpr);
    float edgePad = 0.0;
    if (uNativeEdge > 1.5) {
        // Clear interactive lens (e.g. ios27Indicator): keep a ~1.25 logical-pixel
        // AA ramp so the curved shoulders survive jelly Transform scaling without
        // stair-stepping, while still expanding by 1 physical pixel at 3x for the
        // native hairline outline.
        smoothing = max(1.5, 1.25 * uDpr);
        edgePad = max(1.0, uDpr / 3.0);
    } else if (uNativeEdge > 0.5) {
        // Frosted native platter: ends in a crisp anti-aliased edge while
        // keeping enough ramp width to avoid diagonal/shoulder stair-stepping.
        smoothing = max(1.5, 0.85 * uDpr);
        edgePad = max(1.0, uDpr / 3.0);
    }

    // For single symmetric non-ellipse shapes (sdfSquircle / sdfRRect), |∇sd| <= 1
    // everywhere, so sd / gradMag <= sd for sd < 0. Skip the 4 finite-difference
    // SDF evaluations in the deep flat interior (where normal.xy == 0 and
    // rimDist == uThickness) and far exterior (> 2 px outside AA rim).
    if (unitGradBound && uThickness > 0.0 && sd < -(uThickness + edgePad + smoothing)) {
        texel = encodeGeometryData(vec2(0.0), uThickness, uThickness, 1.0);
    } else if (unitGradBound && sd > (smoothing + edgePad + 2.0)) {
        texel = encodeGeometryData(vec2(0.0), 0.0, uThickness, 0.0);
    } else {
    // Compute the SDF gradient for surface normal generation.
    //
    // The tap spacing acts as a spatial low-pass filter. To ensure the normal
    // is smoothed identically on all devices regardless of pixel density, the
    // physical tap distance must scale with DPR. Since the baseline tuning was
    // done on a 3x Retina display with a 1.0px tap, the universal tap step
    // is (uDpr / 3.0).
    float stepDist = uDpr / 3.0;
    float sdPX = GEOMETRY_SDF(fragCoord + vec2(stepDist, 0.0));
    float sdMX = GEOMETRY_SDF(fragCoord - vec2(stepDist, 0.0));
    float sdPY = GEOMETRY_SDF(fragCoord + vec2(0.0, stepDist));
    float sdMY = GEOMETRY_SDF(fragCoord - vec2(0.0, stepDist));

    // Span is 2.0 * stepDist, so divide by it for the unit gradient.
    float dx = (sdPX - sdMX) / (2.0 * stepDist);
    float dy = (sdPY - sdMY) / (2.0 * stepDist);

    float gradMag = sqrt(dx * dx + dy * dy);
    // Normalize the SDF using the gradient magnitude. In multi-shape metaball
    // saddle regions gradMag -> 0, so clamp the divisor below 0.85 to prevent
    // distance spikes and preserve seam-free unnormalized saddle refraction.
    float safeGrad = multiShape ? max(gradMag, 0.85) : gradMag;
    float sdN = (safeGrad > 0.1) ? sd / safeGrad : sd;
    sdN -= edgePad;

    vec2 gradUnit = (gradMag > 1e-4) ? vec2(dx, dy) / gradMag : vec2(0.0);
    // For single native frosted platters (uNativeEdge == 1, squircle or
    // roundrect), preserve exact silhouette distance sdN while computing the
    // surface normal direction from CoreAnimation's rounder 5/3 * r box + 0.5
    // gradientOvalization above 64..72 pt. Classic, custom, clear lenses
    // (uNativeEdge == 2), and multi-shape metaball necks keep exact gradUnit.
    vec2 surfaceDir = useNativePlatterGrad
        ? nativePlatterNormal(
              fragCoord,
              shapeCenter,
              shapeSize,
              rTop,
              rBottom,
              uDpr)
        : gradUnit;
    float foregroundAlpha = smoothstep(smoothing * 0.5, -smoothing * 0.5, sdN);
    if (foregroundAlpha < 0.01) {
        // Store the continuous outward normal in RG even when alpha == 0 so
        // hardware bilinear filtering (FilterQuality.medium) across the outer
        // edge never blends valid normals with RG=(0,0) (which decodes to (-1,-1)).
        texel = encodeGeometryData(surfaceDir, 0.0, uThickness, 0.0);
    } else if (uThickness <= 0.0) {
        texel = encodeGeometryData(surfaceDir, 0.0, 1.0, 0.0);
    } else {
        float n_cos = max(uThickness + sdN, 0.0) / uThickness;
        float n_sin = sqrt(max(0.0, 1.0 - n_cos * n_cos));

        // True surface normal from the SDF gradient — this is what we store.
        // In blend-group neck zones the displacement vector diverges from this
        // normal, which is why storing the normal (not displacement) fixes lighting.
        vec2 normalXY = useNativePlatterGrad
            ? (surfaceDir * n_cos)
            : vec2(dx * n_cos, dy * n_cos);
        vec3 normal = normalize(vec3(normalXY, n_sin));

        // Fragments just outside the silhouette (0 <= sdN < smoothing * 0.5)
        // still carry the outer half of the smoothstep's AA coverage. The dome
        // meets the ground plane there — rimDist is 0 and the surface normal is
        // horizontal along the gradient (the n_sin == 0 limit of the same
        // profile), so the texel stays continuous with the rim while alpha
        // ramps to 0. Clearing alpha at the SDF edge instead truncates the band
        // at its midpoint — a hard ~0.5 → 0 step that stair-steps the rounded
        // silhouette, most visibly when the matte is resampled under the
        // indicator's drag/stretch transform.
        if (sdN >= 0.0) {
            vec2 edgeNormal = length(normal.xy) > 1e-4 ? normal.xy : surfaceDir;
            texel =
                encodeGeometryData(edgeNormal, 0.0, uThickness, foregroundAlpha);
        } else {
            float rimDist = clamp(-sdN, 0.0, uThickness);

            // Encode normal.xy + linear rimDist progression + alpha.
            // The render pass recomputes displacement = refract(incident, normal, 1/n)
            // and circular-arc height from linear rimDist/uThickness with zero 8-bit
            // sqrt() quantization stepping near the rim.
            texel = encodeGeometryData(normal.xy, rimDist, uThickness, foregroundAlpha);
        }
    }
    } // end unitGradBound early-out
    return texel;
}

#endif // LGR_GEOMETRY_TEXEL_GLSL_
