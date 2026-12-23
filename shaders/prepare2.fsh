#version 330 compatibility

// Half-size cloud pass (lib/clouds3d.glsl): the volumetric cumulus for every
// view ray, before the world is drawn. It runs after prepare1.fsh because the
// clouds are lit by the finished sky LUT.
//
//   colortex9.rgb  light the cloud sends toward the eye
//   colortex9.a    share of the sky behind that shows through
//
// Each 4x4 block starts its rays at sixteen different depths; deferred.fsh
// reads with a filter exactly one block wide, so the sixteen cancel and no
// grain, noise or history is left. Four depths were too few: seen low over the
// horizon, distant clouds split into stacked horizontal slices. Iris skips the pass when AURELIA_CLOUD_VOLUME is off.

#include "/lib/options.glsl"
#include "/lib/color.glsl"
#include "/lib/look.glsl"
#define AURELIA_SKY_LUT_READ
#include "/lib/atmosphere.glsl"
uniform float viewWidth;
uniform float viewHeight;
#include "/lib/clouds3d.glsl"

uniform mat4 gbufferProjectionInverse;
uniform int isEyeInWater;
uniform bool hasCeiling;
uniform bool hasSkylight;

/*
const int colortex9Format = RGBA16F;
const bool colortex9Clear = false;
*/

/* RENDERTARGETS: 9 */
layout(location = 0) out vec4 aureliaCumulus;

void main() {
    aureliaCumulus = vec4(0.0, 0.0, 0.0, 1.0);
    if (hasCeiling || !hasSkylight || isEyeInWater != 0) return;
    vec2 ndc = gl_FragCoord.xy * 4.0 / vec2(viewWidth, viewHeight) - 1.0;
    vec4 ray = gbufferProjectionInverse * vec4(ndc, 1.0, 1.0);
    vec3 direction = normalize(mat3(gbufferModelViewInverse) * (ray.xyz / ray.w));
    ivec2 cell = ivec2(gl_FragCoord.xy) & 3;
    ivec2 fine = cell & 1;
    ivec2 wide = cell >> 1;
    int order = 4 * (fine.x * 2 + (fine.x ^ fine.y)) + wide.x * 2 + (wide.x ^ wide.y);
    float dither = (float(order) + 0.5) / 16.0;
    aureliaCumulus = aureliaMarchCumulus(direction, aureliaSunDirection(), aureliaMoonDirection(),
                                         rainStrength, AURELIA_CLOUD_STEPS, dither);
}
