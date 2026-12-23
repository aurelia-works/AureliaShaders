// The half-resolution air pass (composite.fsh) and its upsample (final.fsh).
//
// AURELIA_AIR_TRACE selects the tracing half. Everything is fixed in screen
// space and free of history: the picture depends on this frame alone.

#ifdef AURELIA_AIR_TRACE

uniform vec3 shadowLightPosition;

#ifdef AURELIA_SHAFTS
#ifdef AURELIA_SHADOWS
#include "/lib/shadow_distort.glsl"
uniform sampler2DShadow shadowtex0;
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
const bool shadowHardwareFiltering0 = true;

// How much of the light the air scatters per block. Clear outdoor haze is the
// fog's job (lib/sky.glsl); this is the dust and breath of a station hall.
const float AURELIA_SHAFT_DENSITY = 0.0045;

// What the light in the air between the camera and `playerPosition` is made of:
// x, how much of the ray stands in light; y, how much of that light the air
// turns toward the eye. composite2.fsh averages x over neighbouring rays first
// and joins them afterwards, so noise is never sharpened.
//
// Each step also moves sideways, up to AURELIA_SHAFT_SPREAD blocks, along a
// spiral that differs between the sixteen rays of a dither block. Glazing bars
// and leaves are thinner than the gap between steps: hit or missed at random
// they came out as blotches, spread out they average to their true shade.
const float AURELIA_SHAFT_SPREAD = 2.0;
vec2 aureliaTraceShaft(vec3 playerPosition, float dither) {
    float distanceToCamera = length(playerPosition);
    vec3 direction = playerPosition / max(distanceToCamera, 1e-4);
    float reach = min(distanceToCamera, float(AURELIA_SHADOW_DISTANCE) * 0.92);
    vec3 light = normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);

    // The shadow view is affine, so the ray is a straight line in it; only the
    // radial distortion has to be applied per sample.
    vec2 scale = vec2(shadowProjection[0][0], shadowProjection[1][1]);
    vec3 origin = shadowModelView[3].xyz;
    vec3 stride = mat3(shadowModelView) * (direction * reach);
    float lit = 0.0;
    for (int i = 0; i < AURELIA_SHAFT_STEPS; ++i) {
        vec3 p = origin + stride * ((float(i) + dither) / float(AURELIA_SHAFT_STEPS));
        float turn = 2.39996 * (float(i) * 16.0 + dither * 16.0);
        p.xy += AURELIA_SHAFT_SPREAD * sqrt(fract((float(i) + 0.5) * 0.61803 + dither)) * vec2(cos(turn), sin(turn));
        vec2 ndc = p.xy * scale + shadowProjection[3].xy;
        vec3 screen;
        screen.xy = ndc / aureliaShadowDistortScale(ndc) * 0.5 + 0.5;
        screen.z = (p.z * shadowProjection[2][2] + shadowProjection[3][2]) * 0.5 + 0.5;
        lit += textureLod(shadowtex0, screen, 0.0);
    }
    lit /= float(AURELIA_SHAFT_STEPS);

    // Henyey-Greenstein, g = 0.6, over an even floor, leaning further toward
    // the sun than the launch film's mix, which has no room haze behind it.
    float cosine = dot(direction, light);
    float d = 1.36 - 1.2 * cosine;
    float phase = 0.45 * (0.64 / (12.566 * d * sqrt(d))) + 0.045;
    return vec2(lit, phase * (1.0 - exp(-AURELIA_SHAFT_DENSITY * reach)));
}
#else
vec2 aureliaTraceShaft(vec3 playerPosition, float dither) {
    return vec2(0.0);
}
#endif
#endif

#ifdef AURELIA_CONTACT_SHADE
// Ambient occlusion from eight depth samples on a rotated spiral, in blocks:
// a sample shades this point when it rises above the point's own plane within
// reach. Block faces are flat, so a bare wall never shades itself.
float aureliaContactShade(sampler2D depthMap, vec2 uv, vec3 position, vec3 normal, float dither) {
    const float reach = 0.9;
    float distanceToCamera = -position.z;
    float fade = 1.0 - smoothstep(32.0, 56.0, distanceToCamera);
    if (fade <= 0.0) return 1.0;
    vec2 radius = min(reach * 0.5 / distanceToCamera, 0.16) * vec2(gbufferProjection[0][0], gbufferProjection[1][1]);
    float occlusion = 0.0;
    for (int i = 0; i < 8; ++i) {
        float r = (float(i) + 0.5) / 8.0;
        float angle = float(i) * 2.39996 + dither * 6.28318;
        vec2 at = uv + radius * r * vec2(cos(angle), sin(angle));
        vec3 delta = aureliaViewPosition(at, textureLod(depthMap, at, 0.0).r) - position;
        float span = length(delta);
        float rise = dot(delta, normal) / max(span, 1e-3);
        occlusion += max(rise - 0.12, 0.0) * (1.0 - smoothstep(0.5 * reach, 1.6 * reach, span));
    }
    return 1.0 - fade * min(occlusion * (1.7 / 8.0), 0.75);
}
#endif

#else

uniform sampler2D colortex7;

// How alike two view distances are, for weighting: near 50 for the same
// surface, near 0 across an edge.
float aureliaAirWeight(float distanceThere, float distanceHere) {
    return 1.0 / (0.02 + abs(distanceThere - distanceHere) / max(distanceHere, 1.0));
}

// x: light in the air, y: contact shade. Both weighted by how close each
// half-size texel's distance is to this pixel's: smooth across a wall, sharp
// at its edge. Shade is bilinear over four texels. Shafts take the plain mean
// of nine: composite2.fsh reads every third texel, and these fill its gaps, so
// together they average one solid 12x12 block and leave no weave.
vec2 aureliaReadAir(ivec2 pixel, float distanceToCamera) {
    ivec2 limit = textureSize(colortex7, 0) - 1;
    vec2 result = vec2(0.0, 1.0);
#ifdef AURELIA_SHAFTS
    float light = 0.0;
    float lightTotal = 0.0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            vec2 air = texelFetch(colortex7, clamp(pixel / 2 + ivec2(x, y), ivec2(0), limit), 0).rb;
            float weight = aureliaAirWeight(air.y, distanceToCamera);
            light += air.x * weight;
            lightTotal += weight;
        }
    }
    result.x = light / lightTotal;
#endif
#ifdef AURELIA_CONTACT_SHADE
    vec2 at = (vec2(pixel) + 0.5) * 0.5 - 0.5;
    ivec2 corner = ivec2(floor(at));
    vec2 along = at - vec2(corner);
    float shade = 0.0;
    float shadeTotal = 0.0;
    for (int y = 0; y <= 1; ++y) {
        for (int x = 0; x <= 1; ++x) {
            vec2 air = texelFetch(colortex7, clamp(corner + ivec2(x, y), ivec2(0), limit), 0).gb;
            vec2 near = mix(1.0 - along, along, vec2(x, y));
            float weight = near.x * near.y * aureliaAirWeight(air.y, distanceToCamera);
            shade += air.x * weight;
            shadeTotal += weight;
        }
    }
    result.y = shade / shadeTotal;
#endif
    return result;
}

#endif
