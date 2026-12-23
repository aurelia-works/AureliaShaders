// Eye adaptation (Phase 5). composite.fsh meters the frame into a 1x1
// history target (colortex4: r = adapted log2 luminance, a = 1 once valid);
// final.fsh turns it into an exposure. Partial adaptation: scenes darker than
// AURELIA_EV_MIN are not brightened further, so night and caves stay dark,
// and a bright snowfield is not pulled below AURELIA_EV_MAX.
#ifndef AURELIA_EXPOSURE_GLSL
#define AURELIA_EXPOSURE_GLSL

const float AURELIA_EV_MIN = -5.5;  // moonlit field: night stays night, but the land under the moon can be read
// Nether and End: no night to keep dark, and at -6.4 the 17.6x gain blew
// lava, glowstone and fire out to cream (seen in game; vanilla lava is
// orange). Their ambient and fog in lib/look.glsl are scaled by the same
// 2^(6.4 - 4.0) so unlit surfaces keep their brightness.
const float AURELIA_EV_MIN_NO_SKY = -4.0;
const float AURELIA_EV_MAX = 1.2;   // sunlit snow and sand
const float AURELIA_EXPOSURE_KEY = 0.21; // the metered average lands a little over mid grey

uniform bool hasCeiling;   // Nether
uniform bool hasSkylight;  // false in the Nether and the End

float aureliaEvMin() {
    return (hasCeiling || !hasSkylight) ? AURELIA_EV_MIN_NO_SKY : AURELIA_EV_MIN;
}

#ifdef AURELIA_EXPOSURE_READ
uniform sampler2D colortex4;

// Linear multiplier for the scene before the film curve.
float aureliaExposure() {
#ifdef AURELIA_AUTO_EXPOSURE
    vec4 metered = texelFetch(colortex4, ivec2(0), 0);
    float ev = metered.a > 0.5 ? metered.r : -1.0;
#else
    // Fixed exposure keyed to the time of day: the LUT's light on flat ground.
    vec3 sun = aureliaLutTexel(AURELIA_LUT_SUN).rgb;
    float ground = dot(sun * max(aureliaSunDirection().y, 0.0) + aureliaLutTexel(AURELIA_LUT_SKY_UP).rgb
                     + aureliaLutTexel(AURELIA_LUT_MOON).rgb * max(aureliaMoonDirection().y, 0.0),
                       vec3(0.2126, 0.7152, 0.0722)) * (0.25 / AURELIA_PI);
    float ev = clamp(log2(max(ground, 1e-6)), aureliaEvMin(), AURELIA_EV_MAX);
#endif
    // A lamp-lit night is still night: metered to mid grey, platforms came out
    // as cream as noon. Unlit scenes sit at the floor already and keep theirs.
    // The Nether and the End have no night: the hour must not reach them.
    float lampNight = (hasCeiling || !hasSkylight) ? 0.0 : (1.0 - aureliaSunVisibility()) * smoothstep(0.0, 2.0, ev - aureliaEvMin());
    return AURELIA_EXPOSURE_KEY * exp2(-ev) * (1.0 - 0.28 * aureliaGoldenHour()) * (1.0 - 0.38 * lampNight);
}
#endif

#endif
