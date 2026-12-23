#version 330 compatibility

// Sky-view LUT, once per frame, before any geometry (lib/atmosphere.glsl).
// 16k texels of a 20-step single-scattering march plus eight reserved texels
// (light colours and sky irradiance); every later program reads the result
// with one fetch instead of evaluating a sky model per pixel.

#include "/lib/options.glsl"
#include "/lib/color.glsl"
#include "/lib/look.glsl"
#define AURELIA_ATMOSPHERE_INTEGRATE
#include "/lib/atmosphere.glsl"

uniform int moonPhase; // 0 full .. 4 new .. 7

/*
const int colortex5Format = RGBA16F;
const bool colortex5Clear = false;
*/

/* RENDERTARGETS: 5 */
layout(location = 0) out vec4 aureliaLut;

// Night-sky floor: a deep navy dome that brightens toward the horizon, the
// night of the launch film (zenith 0.012 0.022 0.055, horizon 0.045 0.068
// 0.13 against lamps of 4.2, scaled to this pack's lamps). It is also the
// night's ambient light, so streets and roofs stay readable without a moon.
const vec3 AURELIA_NIGHT_ZENITH_GLOW  = vec3(0.0030, 0.0060, 0.0155);
const vec3 AURELIA_NIGHT_HORIZON_GLOW = vec3(0.0065, 0.0125, 0.0290);

vec3 aureliaNightGlow(vec3 direction, float night, float overcast) {
    vec3 dome = mix(AURELIA_NIGHT_HORIZON_GLOW, AURELIA_NIGHT_ZENITH_GLOW, pow(max(direction.y, 0.0), 0.55));
    // A cloud deck hides the airglow and leaves a flatter, greyer dark.
    dome = mix(dome, vec3(0.0050, 0.0066, 0.0100), 0.7 * overcast);
    return dome * (night * mix(1.0, 0.45, smoothstep(0.0, -0.55, direction.y)));
}

// Urban skyglow: city light scattered back down by the low air, warm (sodium
// and warm-white LED) and hugging the horizon. Night only; overcast doubles
// it, because a cloud deck reflects the city back.
vec3 aureliaCityGlow(vec3 direction, float night, float overcast) {
#ifdef AURELIA_CITY_GLOW
    float low = exp(-max(direction.y, 0.0) * 7.0);
    return vec3(0.0050, 0.0034, 0.0018) * (low * night * (1.0 + overcast));
#else
    return vec3(0.0);
#endif
}

// Colour of the clear sky as a photograph keeps it. The scattering above is
// right about brightness, but twenty steps of white-ish multiple scattering
// leave a grey band along the horizon, and everything that takes its colour
// from there goes grey with it: distant hills, haze, and every lake. Noon gets
// a clean pale blue band under a deeper zenith; a low sun gets its amber near
// the sun and a rose belt opposite. Only the visible dome is graded: the light
// on surfaces (the reserved texels) stays as computed.
vec3 aureliaGradeClearSky(vec3 sky, vec3 direction, vec3 sunDirection) {
    float up = max(direction.y, 0.0);
    float low = exp(-3.4 * up);
    float high = smoothstep(0.18, 0.55, sunDirection.y);
    float golden = smoothstep(-0.12, 0.02, sunDirection.y) * (1.0 - high);
    float luma = dot(sky, vec3(0.2126, 0.7152, 0.0722));
    sky = max(mix(vec3(luma), sky, 1.0 + 0.20 * high + 0.45 * golden), 0.0);
    vec3 noon = mix(vec3(0.92, 0.98, 1.06), vec3(0.70, 0.99, 1.17), low);
    vec2 axis = aureliaSunAzimuthAxis(sunDirection);
    float toward = 0.5 + 0.5 * dot(direction.xz, axis) / max(length(direction.xz), 1e-4);
    vec3 band = mix(vec3(1.20, 0.92, 0.94), vec3(1.42, 0.95, 0.58), toward);
    vec3 evening = mix(vec3(1.04, 0.95, 1.06), band, low);
    return sky * mix(vec3(1.0), noon, high) * mix(vec3(1.0), evening, golden);
}

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    vec3 sunDirection = aureliaSunDirection();
    float altitude = aureliaCameraAltitude(cameraPosition.y);
    float overcast = clamp(rainStrength, 0.0, 1.0);
    float phase = float(moonPhase);
    float moonIrradiance = AURELIA_MOON_IRRADIANCE * mix(0.25, 1.0, 0.5 + 0.5 * cos(phase * (AURELIA_PI / 4.0)));
    float night = 1.0 - smoothstep(-0.20, 0.02, sunDirection.y);

    // Light under the cloud deck on flat ground: what the deck lets through
    // of the clear-day sun and sky, as one diffuse quantity. Closed form, so
    // every LUT texel can blend toward overcast without integrating the sky.
    float muSun = sunDirection.y;
    vec3 sunGround = AURELIA_SUN_IRRADIANCE * aureliaTransmittanceToSpace(altitude, max(muSun, 0.02))
                   * smoothstep(-0.12, 0.25, muSun) * (max(muSun, 0.0) + 0.12);
    vec3 moonGround = moonIrradiance * aureliaTransmittanceToSpace(altitude, max(-muSun, 0.02))
                    * smoothstep(-0.12, 0.25, -muSun) * (max(-muSun, 0.0) + 0.12);
    vec3 underDeck = 0.30 * (sunGround + moonGround) * vec3(0.92, 0.97, 1.05);

    if (texel.y < AURELIA_LUT_ROWS) {
        vec3 direction = aureliaSkyLutDirection(gl_FragCoord.xy, sunDirection);
        // Below the horizon the camera would see the planet's ground a few
        // kilometres off; in Minecraft that is the world past the render
        // distance, which the fog has to dissolve into. So the lower half is
        // the horizon haze along the same azimuth, dimming toward the nadir.
        float below = smoothstep(0.0, -0.55, direction.y);
        vec3 rayDirection = direction.y < 0.012
            ? normalize(vec3(direction.xz, 0.012).xzy) : direction;
        vec3 clear = aureliaScatter(altitude, rayDirection, sunDirection, AURELIA_SUN_IRRADIANCE, moonIrradiance * AURELIA_MOON_SKY, 20)
                   * mix(1.0, 0.45, below);
        clear = aureliaGradeClearSky(clear, direction, sunDirection);
        vec3 sky = mix(clear, aureliaOvercastRadiance(direction, underDeck), overcast);
        sky += 0.6 * aureliaNightGlow(direction, night, overcast) + 0.6 * aureliaCityGlow(direction, night, overcast);
        aureliaLut = vec4(sky, 1.0);
        return;
    }

    // The sky irradiance texels (up, toward, away, down) are integrated from
    // this LUT by prepare1.fsh; here only the direct light.
    vec3 light = vec3(0.0);
    if (texel.x == AURELIA_LUT_SUN) {
        // The deck blocks nearly all of the direct beam.
        light = AURELIA_SUN_IRRADIANCE * aureliaTransmittanceToSpace(altitude, muSun) * (1.0 - 0.94 * overcast);
    } else if (texel.x == AURELIA_LUT_MOON) {
        light = moonIrradiance * aureliaTransmittanceToSpace(altitude, -muSun) * (1.0 - 0.94 * overcast);
    } else if (texel.x == AURELIA_LUT_CLOUD_LIGHT) {
        // Direct light at the cloud deck (~1.6 km): clouds stay sunlit, and
        // turn pink, for minutes after the ground has fallen into shadow.
        float cloudAltitude = max(altitude, 1600.0);
        light = AURELIA_SUN_IRRADIANCE * aureliaTransmittanceToSpace(cloudAltitude, muSun)
              + (0.6 * moonIrradiance) * aureliaTransmittanceToSpace(cloudAltitude, -muSun);
    }
    aureliaLut = vec4(light, 1.0);
}
