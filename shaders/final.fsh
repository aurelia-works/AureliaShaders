#version 330 compatibility

#include "/lib/options.glsl"
#include "/lib/color.glsl"
#include "/lib/look.glsl"
#include "/lib/tonemap.glsl"
#define AURELIA_SKY_LUT_READ
#include "/lib/atmosphere.glsl"
#define AURELIA_EXPOSURE_READ
#include "/lib/exposure.glsl"
#include "/lib/debug.glsl"

uniform sampler2D colortex0;
uniform float aureliaSmoothedFrameTime;
uniform float aureliaAdaptiveQuality;
uniform float aureliaAdaptiveShadowFilterSamples;

uniform sampler2D depthtex0;
// Nether: no sky geometry is drawn, so open space kept the black colortex0
// clear (seen in game). Read only inside the hasCeiling branch below
// (hasCeiling is declared by lib/exposure.glsl), so the Overworld pays no fetch.

uniform mat4 gbufferProjectionInverse;
#ifdef AURELIA_DISTANT_RAIN
#include "/lib/distant_rain.glsl"
#endif

#ifdef AURELIA_SHADOWS
// shadowtex0 is hardware-compared (lib/shadows.glsl), so the raw-depth debug
// view reads shadowtex1, which holds the same casters (shadowTranslucent is
// off) without compare mode.
uniform sampler2D shadowtex1;
#endif

uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

#include "/lib/sun_effects.glsl"
#include "/lib/post.glsl"
#ifdef AURELIA_EDGE_AA
    #include "/lib/edge_aa.glsl"
#endif
// The half-resolution air pass has something to say.
#ifdef AURELIA_SHAFTS
    #define AURELIA_AIR
#endif
#ifdef AURELIA_CONTACT_SHADE
    #define AURELIA_AIR
#endif
#ifdef AURELIA_AIR
uniform vec3 shadowLightPosition;
uniform int isEyeInWater;
#include "/lib/air.glsl"
#ifdef AURELIA_SHAFTS
uniform sampler2D colortex1; // G-buffer: sky light (lib/materials.glsl)
#endif

// Contact shade darkens the scene, then the light in the air in front of it
// is added, coloured by whichever body the shadow map follows. Both arrive
// with this pixel's distance so they stop at the edges of things.
vec3 aureliaApplyAir(vec3 color) {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    vec4 view = gbufferProjectionInverse * vec4(vec3(texcoord, depth) * 2.0 - 1.0, 1.0);
    vec2 air = aureliaReadAir(pixel, length(view.xyz / view.w));
#ifdef AURELIA_CONTACT_SHADE
    // Submerged, the water in front would be darkened along with the corner.
    if (isEyeInWater == 0) color *= air.g;
#endif
#ifdef AURELIA_SHAFTS
    // Under water or lava the fog already is the light in between.
    if (!hasCeiling && hasSkylight && isEyeInWater == 0) {
        vec3 body = normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
        vec3 sun = aureliaSunDirection();
        // The same hand-over at the horizon as the shadows (lib/lighting.glsl).
        vec3 light = dot(body, sun) > 0.5 ? aureliaSunLight() * smoothstep(0.0, 0.05, sun.y)
                                          : aureliaMoonLight() * smoothstep(0.0, 0.06, -sun.y);
        // A low sun throws the shadow of a whole hill over the view, and the
        // evening haze is already there: at full strength the two together
        // turned every shaded slope into brown fog. In front of surfaces the
        // sky barely reaches, inside a hall, there is no haze to add to.
        float skyLevel = floor(texelFetch(colortex1, pixel, 0).a * 255.0 / 16.0 + 0.01) / 15.0;
        float low = depth < 1.0 ? mix(0.55, 0.12, smoothstep(0.35, 0.80, skyLevel)) : 0.12;
        float high = mix(low, 1.0, smoothstep(0.12, 0.50, abs(sun.y)));
        color += light * (air.r * AURELIA_SHAFT_STRENGTH * high);
    }
#endif
    return color;
}
#endif


#ifdef AURELIA_PURKINJE
// Night vision. Below roughly moonlight levels the cones give way to the
// rods, which see one channel peaking in blue-green: colour drains out and
// what is left reads cool. Keyed to the absolute (pre-exposure) luminance,
// so a moonlit field shifts while a lamp-lit street beside it keeps its
// colour.
vec3 aureliaPurkinje(vec3 color) {
    float photopic = dot(color, vec3(0.2126, 0.7152, 0.0722));
    float rod = dot(color, vec3(0.05, 0.60, 0.45));
    float scotopic = 1.0 - smoothstep(-9.5, -4.5, log2(max(photopic, 1e-7)));
    return mix(color, rod * vec3(0.56, 0.78, 1.12), scotopic * 0.65);
}
#endif

#ifdef AURELIA_EDGE_AA
// The farthest depth of this pixel's four neighbours; 1 = open sky beside it.
float aureliaFarthestNeighbour() {
    ivec2 p = ivec2(gl_FragCoord.xy);
    ivec2 limit = textureSize(depthtex0, 0) - 1;
    return max(max(texelFetch(depthtex0, max(p - ivec2(1, 0), ivec2(0)), 0).r, texelFetch(depthtex0, min(p + ivec2(1, 0), limit), 0).r),
               max(texelFetch(depthtex0, max(p - ivec2(0, 1), ivec2(0)), 0).r, texelFetch(depthtex0, min(p + ivec2(0, 1), limit), 0).r));
}
#endif

// One linear floating-point scene target preserves values above 1.0 until the
// ACES-like tone mapper. Iris reads these directives from the comment; keeping
// them out of the GLSL source keeps desktop validators portable.
// Iris reads this from the preprocessed fragment sources (lib/options.glsl).
const float sunPathRotation = AURELIA_SUN_PATH_ROTATION;

/*
const int colortex0Format = RGBA16F;
const bool colortex0Clear = true;
const vec4 colortex0ClearColor = vec4(0.0, 0.0, 0.0, 1.0);
*/
#ifdef AURELIA_BLOOM
uniform sampler2D colortex8; // half-resolution bloom (composite2.fsh)
#endif

/* RENDERTARGETS: 0 */
layout(location = 0) out vec4 aureliaSceneColor;

void main() {
    vec4 scene = texture(colortex0, texcoord);
    vec3 color = scene.rgb;

#if AURELIA_DEBUG_VIEW == 0
    color = scene.rgb;
#ifdef AURELIA_EDGE_AA
    // Open Nether air is still the black clear here and gets its fog colour
    // below; blending toward it drew a dark rim around the terrain.
    if (!hasCeiling || aureliaFarthestNeighbour() < 1.0) color = aureliaSmoothEdges(color, texcoord, aureliaExposure());
#endif
    if (hasCeiling && texture(depthtex0, texcoord).r >= 1.0) color = aureliaFogColorLinear() * AURELIA_NETHER_FOG_SCALE;
    #ifdef AURELIA_DISTANT_RAIN
        // The curtain composites into the LINEAR scene before grading, so
        // distant rain goes through the same tonemap/sRGB as everything else.
        color += aureliaDistantRain(texcoord);
    #endif
    // aureliaGrade returns display-encoded sRGB (contrast needs a perceptual
    // pivot), so it replaces the encode below instead of feeding it.
    // Image effects in the linear scene, before grading: sharpening first
    // (on the scene as rendered), then light spread by the air and the lens.
#ifdef AURELIA_SHARPEN
    color = aureliaSharpen(color, ivec2(gl_FragCoord.xy));
#endif
#ifdef AURELIA_AIR
    color = aureliaApplyAir(color);
#endif
#ifdef AURELIA_BLOOM
    // Mixed in, not added: bright areas spread their light into the dark
    // around them while the total stays the same.
    color = mix(color, texture(colortex8, texcoord).rgb, 0.10 * AURELIA_BLOOM_STRENGTH);
#endif
#ifdef AURELIA_GOD_RAYS
    color = aureliaApplyGodRays(color, texcoord,
        fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))));
#endif
#ifdef AURELIA_LENS_FLARE
    color = aureliaApplyLensFlare(color, texcoord);
#endif
#ifdef AURELIA_PURKINJE
    color = aureliaPurkinje(color);
#endif
    color = aureliaGrade(color * aureliaExposure());
    // 1-ALU-class interleaved-gradient-noise dither, +-0.5 LSB, hides 8-bit
    // banding in the smooth sky/fog gradients that the steep curve stretches.
    color += (fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))) - 0.5)
             * (1.0 / 255.0);
#elif AURELIA_DEBUG_VIEW == 2
    color = aureliaDebugAdaptive(aureliaSmoothedFrameTime, aureliaAdaptiveQuality);
#elif AURELIA_DEBUG_VIEW == 3
    color = scene.rgb;
#elif AURELIA_DEBUG_VIEW == 5
    // The forward passes write a scalar factor into scene.rgb. Collapse any
    // non-receiver pixels to the same scalar and bypass all filmic grading.
    color = vec3(clamp(dot(scene.rgb, vec3(1.0 / 3.0)), 0.0, 1.0));
#elif AURELIA_DEBUG_VIEW == 4
    #ifdef AURELIA_SHADOWS
        color = vec3(texture(shadowtex1, texcoord).r);
    #else
        color = vec3(0.0);
    #endif
#elif AURELIA_DEBUG_VIEW == 6
    color = aureliaDebugShadowBudget(aureliaAdaptiveShadowFilterSamples);
#endif

#if AURELIA_DEBUG_VIEW != 0
    // Debug views bypass grading (and dither) but still get the display transfer.
    color = aureliaLinearToSrgb(color);
#endif
    // Alpha of the screen is meaningless; write an explicit 1.0 instead of
    // leaking the scene buffer's alpha.
    aureliaSceneColor = vec4(color, 1.0);
}
