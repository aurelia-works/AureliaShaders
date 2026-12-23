#version 330 compatibility

// Half-resolution filter pass: cleans the air pass (colortex7) and gathers
// bloom (colortex8) at a quarter of the pixels final.fsh would need.
//
// composite.fsh offsets its rays with a 4x4 ordered pattern, so the average of
// any 4x4 block, close or spread out, holds every offset exactly once: the pattern cancels instead
// of being smeared. Distance weights keep it from crossing an edge.

#include "/lib/options.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex7;
uniform float viewWidth;
uniform float viewHeight;
#include "/lib/post.glsl"

in vec2 texcoord;

#ifdef AURELIA_BLOOM
const bool colortex0MipmapEnabled = true;
#endif

/*
const int colortex8Format = R11F_G11F_B10F;
const bool colortex8Clear = false;
*/

/* RENDERTARGETS: 7,8 */
layout(location = 0) out vec4 aureliaAir;
layout(location = 1) out vec4 aureliaBloomLight;

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    aureliaAir = vec4(0.0, 1.0, 0.0, 1.0);
    aureliaBloomLight = vec4(0.0);
#ifdef AURELIA_SHAFTS
    #define AURELIA_AIR
#endif
#ifdef AURELIA_CONTACT_SHADE
    #define AURELIA_AIR
#endif
#ifdef AURELIA_AIR
    vec4 own = texelFetch(colortex7, pixel, 0);
    float centre = own.b;
    ivec2 limit = textureSize(colortex7, 0) - 1;
    float lit = 0.0;
    float litTotal = 0.0;
    float shade = 0.0;
    float shadeTotal = 0.0;
    for (int y = -2; y <= 1; ++y) {
        for (int x = -2; x <= 1; ++x) {
            // Flat inside a surface, however steeply it runs away from the
            // eye, so the sixteen offsets keep equal say; then a sharp drop.
#ifdef AURELIA_CONTACT_SHADE
            vec2 near = texelFetch(colortex7, clamp(pixel + ivec2(x, y), ivec2(0), limit), 0).gb;
            float nearWeight = 1.0 - smoothstep(0.06, 0.16, abs(near.y - centre) / max(centre, 1.0));
            shade += near.x * nearWeight;
            shadeTotal += nearWeight;
#endif
#ifdef AURELIA_SHAFTS
            // Three texels apart still meets each of the sixteen offsets once
            // (3 and 4 share no factor), over nine times the area: shafts are
            // soft, and glazing finer than the shadow map leaves wide ripples.
            vec2 wide = texelFetch(colortex7, clamp(pixel + ivec2(x, y) * 3 + 1, ivec2(0), limit), 0).rb;
            float wideWeight = 1.0 - smoothstep(0.10, 0.30, abs(wide.y - centre) / max(centre, 1.0));
            lit += wide.x * wideWeight;
            litTotal += wideWeight;
#endif
        }
    }
    lit = litTotal > 0.0 ? lit / litTotal : own.r;
    shade = shadeTotal > 0.0 ? shade / shadeTotal : 1.0;
    // Dust hangs in the beams, not between them: a ray that only grazes a few
    // gaps is held back, so shafts stand out instead of greying the hall. Rays
    // in full light count for little: open air already has its haze.
    float open = lit * lit;
    float shaft = own.a * 1.3 * lit * smoothstep(0.10, 0.55, lit) * (1.0 - 0.9 * open * open);
    aureliaAir = vec4(shaft, shade, centre, 1.0);
#endif
#ifdef AURELIA_BLOOM
    aureliaBloomLight = vec4(aureliaBloom(texcoord), 1.0);
#endif
}
