// Volumetric cumulus (AURELIA_CLOUD_VOLUME): a short ray march through a slab
// of cloud with flat bases, billowing tops and light that travels through it.
//
// prepare2.fsh marches it once per frame at half size, before the world is
// drawn, so no silhouette has to be repaired afterwards; deferred.fsh lays the
// result over the open sky. gbuffers_water marches its reflection directly
// with fewer steps, because a wave can mirror sky that is not on screen.
//
// The field is 2.5-dimensional: two octaves of the painted layer's noise say
// how tall the cloud is over a spot, and two octaves of 3D noise carve that
// column. Clear air costs one pair of fetches a step. Nothing depends on
// earlier frames.
//
// Included after lib/look.glsl and lib/atmosphere.glsl (LUT read).

#ifndef AURELIA_CLOUDS3D_GLSL
#define AURELIA_CLOUDS3D_GLSL

#include "/lib/clouds2d.glsl"

const float AURELIA_CUMULUS_BASE       = 320.0; // world Y of the flat undersides
const float AURELIA_CUMULUS_THICKNESS  = 170.0; // blocks to the tallest top
const float AURELIA_CUMULUS_EXTINCTION = 0.050; // per block, in the dense middle
const float AURELIA_CUMULUS_REACH      = 1100.0; // longest march through the slab

// Smooth 3D value noise from the 2D texture: two layers, blended by height.
float aureliaCloudNoise3(vec3 p) {
    float layer = floor(p.y);
    float f = p.y - layer;
    f = f * f * (3.0 - 2.0 * f);
    return mix(aureliaCloudNoise(p.xz + layer * vec2(37.0, 17.0)),
               aureliaCloudNoise(p.xz + (layer + 1.0) * vec2(37.0, 17.0)), f);
}

// The uncarved cloud, positive inside. `h` is 0 at the base and 1 at the top of
// the slab; `under` is how far the point lies under the top of its column.
float aureliaCumulusShape(vec2 p, float h, float coverage, out float under) {
    float column = clamp((aureliaCloudFbmCoarse(p * AURELIA_CLOUD_SCALE) - coverage) * 5.0, 0.0, 1.0);
    under = sqrt(column) - h;
    return min(under, h * 7.0);
}

float aureliaCumulusShape(vec2 p, float h, float coverage) {
    float under;
    return aureliaCumulusShape(p, h, coverage, under);
}

// Light scattered toward the eye, haze in front included (rgb), and what the
// cloud lets through (a): scene * a + rgb.
vec4 aureliaMarchCumulus(vec3 direction, vec3 sunDirection, vec3 moonDirection, float rain, int steps, float dither) {
    const vec4 clear = vec4(0.0, 0.0, 0.0, 1.0);
    float height = AURELIA_CUMULUS_BASE - cameraPosition.y;
    if (direction.y <= 0.015 || height <= 8.0) return clear;

    float start = height / direction.y;
    float span = min(AURELIA_CUMULUS_THICKNESS / direction.y, AURELIA_CUMULUS_REACH);
    float stride = span / float(steps);
    vec2 drift = cameraPosition.xz + AURELIA_CLOUD_WIND * frameTimeCounter;
    float coverage = mix(0.415, 0.20, rain);

    bool day = sunDirection.y > -0.04;
    vec3 light = day ? sunDirection : moonDirection;
    vec3 direct = aureliaLutTexel(AURELIA_LUT_CLOUD_LIGHT).rgb * (1.0 - 0.85 * rain);
    vec3 above = aureliaLutTexel(AURELIA_LUT_SKY_UP).rgb;
    vec3 below = aureliaLutTexel(AURELIA_LUT_SKY_DOWN).rgb;

    // Light is scattered many times inside a cloud. Three orders stand in for
    // all of them, each weaker, reaching deeper and less directional.
    float nu = dot(direction, light);
    vec3 phase;
    for (int i = 0; i < 3; ++i) {
        float g = 0.80 * pow(0.45, float(i));
        phase[i] = mix((1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * nu, 1.5), 1.0, 0.45) / (4.0 * AURELIA_PI);
    }
    phase = min(phase, vec3(1.1)) * vec3(1.70, 1.45, 1.15);

    // Detail finer than the march itself only turns into grain far away.
    float detail = 1.0 - smoothstep(1500.0, 4500.0, start);

    vec3 glow = vec3(0.0);
    float through = 1.0;
    float depth = 0.0;
    float weight = 0.0;
    for (int i = 0; i < steps; ++i) {
        float t = start + (float(i) + dither) * stride;
        vec3 p = direction * t;
        float h = (p.y - height) / AURELIA_CUMULUS_THICKNESS;
        p.xz += drift;
        float under;
        float shape = aureliaCumulusShape(p.xz, h, coverage, under);
        if (shape <= 0.0) continue;

        // Billows: the folded noise leaves round lumps with sharp creases.
        float carve = abs(2.0 * aureliaCloudNoise3(p / 46.0) - 1.0) * 0.62;
        carve += mix(0.17, abs(2.0 * aureliaCloudNoise3(p / 17.0 + 9.0) - 1.0) * 0.34, detail);
        float density = clamp((shape - (0.62 - carve) * mix(0.42, 0.62, h) * (1.0 - 0.5 * rain)) * 1.5, 0.0, 1.0);
        if (density <= 0.003) continue;

        // How much cloud lies between here and the light.
        vec3 toLight = light * vec3(1.0, 1.0 / AURELIA_CUMULUS_THICKNESS, 1.0);
        float near = aureliaCumulusShape(p.xz + toLight.xz * 24.0, h + toLight.y * 24.0, coverage);
        float far_ = aureliaCumulusShape(p.xz + toLight.xz * 75.0, h + toLight.y * 75.0, coverage);
        float tau = AURELIA_CUMULUS_EXTINCTION * (14.0 * density + 34.0 * clamp(near * 2.5, 0.0, 1.0)
                                                 + 62.0 * clamp(far_ * 2.5, 0.0, 1.0)
                                                 // Everything overhead: tall clouds have grey bellies.
                                                 + 130.0 * under * light.y);
        float sunlit = dot(phase, exp(-tau * vec3(1.0, 0.32, 0.09)));
        vec3 radiance = direct * sunlit
                      + above * ((0.70 / AURELIA_PI) * mix(1.0, 0.22, clamp(under * 1.4, 0.0, 1.0)))
                      + below * ((0.55 / AURELIA_PI) * (1.0 - h));

        float passed = exp(-AURELIA_CUMULUS_EXTINCTION * density * stride);
        float share = through * (1.0 - passed);
        glow += radiance * share;
        depth += t * share;
        weight += share;
        through *= passed;
        if (through < 0.02) break;
    }
    if (weight <= 0.0) return clear;
    // The march stops at 2%; the moon and stars must not shine through that.
    through = max(through - 0.02, 0.0) / 0.98;

    // Rain: a grey deck. Distance: the far cloud sinks into the haze behind it.
    glow = mix(glow, vec3(dot(glow, vec3(0.2126, 0.7152, 0.0722))) * vec3(0.94, 0.97, 1.02), 0.7 * rain);
    float seen = exp(-depth / weight * 1.5e-4) * smoothstep(0.015, 0.09, direction.y);
    // Into the sky's own colour, not into transparency: the moon and stars
    // showed through distant clouds that only the haze had thinned.
    vec3 haze = aureliaSkyRadiance(direction, sunDirection) * (1.0 - through);
    return vec4(mix(haze, glow, seen), through);
}

#endif
