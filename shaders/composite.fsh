#version 330 compatibility

// Half-resolution air pass: sunlight and moonlight caught in the air of
// shadowed places (AURELIA_SHAFTS) and soft contact shade where surfaces meet
// (AURELIA_CONTACT_SHADE). Both are smooth, so a quarter of the pixels is
// enough; final.fsh brings them back to full size along depth edges
// (lib/air.glsl). Iris skips the pass when both options are off.
//
//   colortex7.r  share of the view ray that stands in light
//   colortex7.a  share of that light the air turns toward the eye
//   colortex7.g  contact shade, 1 = open
//   colortex7.b  view distance the texel stands for, for the upsample

#include "/lib/options.glsl"
#define AURELIA_FRAME_FRAGMENT
#include "/lib/color.glsl"
#include "/lib/look.glsl"
#include "/lib/materials.glsl"
#include "/lib/ssr.glsl"
#define AURELIA_AIR_TRACE
#include "/lib/air.glsl"

uniform sampler2D colortex1;
uniform sampler2D depthtex0;
#ifdef AURELIA_CONTACT_SHADE
uniform sampler2D depthtex1; // the same without glass and water
#endif
uniform mat4 gbufferModelView;

/*
const int colortex7Format = RGBA16F;
const bool colortex7Clear = false;
*/

/* RENDERTARGETS: 7 */
layout(location = 0) out vec4 aureliaAir;

void main() {
    // The top-left pixel of this texel's 2x2 block, read exactly: an averaged
    // depth would belong to neither side of an edge.
    ivec2 pixel = ivec2(gl_FragCoord.xy) * 2;
    vec2 uv = (vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    vec3 viewPosition = aureliaViewPosition(uv, depth);
    // A 4x4 ordered dither, the same every frame so nothing crawls;
    // composite2.fsh averages exactly one period of it.
    ivec2 cell = ivec2(gl_FragCoord.xy) & 3;
    const float order[16] = float[16](0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0);
    float dither = (order[cell.y * 4 + cell.x] + 0.5) / 16.0;

    vec2 shaft = vec2(0.0);
#ifdef AURELIA_SHAFTS
    shaft = aureliaTraceShaft(mat3(gbufferModelViewInverse) * viewPosition, dither);
#endif
    float shade = 1.0;
#ifdef AURELIA_CONTACT_SHADE
    vec4 surface = texelFetch(colortex1, pixel, 0);
    vec2 packedNormal = surface.rg;
    // Open sky (alpha 1), the hand and surfaces without a normal stay unshaded.
    // So does anything behind glass or water: the normal stored there belongs
    // to the wall behind, not to the pane whose depth this is.
    if (depth < 1.0 && depth > 0.56 && packedNormal.x + packedNormal.y > 0.0 && surface.a < 0.999
        && texelFetch(depthtex1, pixel, 0).r <= depth) {
        vec3 viewNormal = mat3(gbufferModelView) * aureliaOctDecode(packedNormal);
        shade = aureliaContactShade(depthtex1, uv, viewPosition, viewNormal, dither);
    }
#endif
    aureliaAir = vec4(shaft.x, shade, length(viewPosition), shaft.y);
}
