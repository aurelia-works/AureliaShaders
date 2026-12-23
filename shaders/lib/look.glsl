// ============================================================================
// Aurelia Look Contract v1  (see docs/LOOK-CONTRACT.md)
// ============================================================================
//
// Single source of truth for the visual quantities shared by Aurelia Shaders
// and, later, Aurelia LOD. Colour and curve constants here are the locked look
// (P3.2): change them deliberately and update docs/LOOK-CONTRACT.md with them.
//
// Binding rules
//   - Directions are world/player-space unit vectors. Player space is
//     camera-relative and unrotated (docs/PHASE2A.md). Celestial uniforms such
//     as sunPosition are view space, so they are rotated by
//     mat3(gbufferModelViewInverse) exactly once, here.
//   - Colours are linear RGB. sRGB decoding stays where a value first enters
//     the pipeline (lib/color.glsl); this file never re-encodes.
//   - GLSL is the source of truth. shaders.properties cannot read GLSL, so
//     option values that also shape the look are duplicated there of
//     necessity; docs/LOOK-CONTRACT.md lists them and the sync rule.
//   - Aurelia LOD mirrors this contract in Java in P3.7. Nothing here is read
//     by the LOD yet.
//
// Contract uniform inputs (declared once, here).
uniform vec3 sunPosition;             // view space, length 100
uniform vec3 moonPosition;            // view space, length 100
uniform vec3 fogColor;                // sRGB-encoded
uniform vec3 skyColor;                // sRGB-encoded
uniform float rainStrength;           // [0,1]
uniform mat4 gbufferModelViewInverse; // view space -> player/world space
// Shared by fog, clouds, wet terrain, waving and water. Declared once here;
// lib/waving.glsl is also used by shadow.vsh, which has no look.glsl, so it
// declares them itself only when this marker is absent.
uniform vec3 cameraPosition;          // world position of the camera
uniform float frameTimeCounter;       // seconds, wraps hourly in Iris
#define AURELIA_LOOK_TIME_AND_CAMERA

// --- Per-frame constants ----------------------------------------------------
// The sun/moon world directions and the linear sky/fog colours depend only on
// uniforms, yet were re-derived in every fragment (a mat3 rotate + normalize
// per body, and a vec3 pow per sRGB decode, several times per pixel). A
// program opts in by defining AURELIA_FRAME_VERTEX before including this file
// in its vertex stage (and calling aureliaWriteFrameConstants()) and
// AURELIA_FRAME_FRAGMENT in its fragment stage. The values then cross as flat
// varyings: computed once per vertex with the identical expression, so the
// result is the same value, not an approximation. Programs that do not opt in
// (final, and anything new) keep the direct uniform path below.
#if defined(AURELIA_FRAME_VERTEX)
flat out vec3 aureliaFrameSunDir;
flat out vec3 aureliaFrameMoonDir;
flat out vec3 aureliaFrameSkyLinear;
flat out vec3 aureliaFrameFogLinear;
#elif defined(AURELIA_FRAME_FRAGMENT)
flat in vec3 aureliaFrameSunDir;
flat in vec3 aureliaFrameMoonDir;
flat in vec3 aureliaFrameSkyLinear;
flat in vec3 aureliaFrameFogLinear;
#endif

// --- Sun direction and height ----------------------------------------------

vec3 aureliaSunDirection() {
#ifdef AURELIA_FRAME_FRAGMENT
    return aureliaFrameSunDir;
#else
    return normalize(mat3(gbufferModelViewInverse) * sunPosition);
#endif
}

// The moon is a separate body from the shadow light: shadowLightPosition is the
// highest celestial body (the sun by day), so the night disc must come from
// moonPosition, not from the shadow source.
vec3 aureliaMoonDirection() {
#ifdef AURELIA_FRAME_FRAGMENT
    return aureliaFrameMoonDir;
#else
    return normalize(mat3(gbufferModelViewInverse) * moonPosition);
#endif
}

// Linear forms of Minecraft's sRGB sky and fog colours. lib/color.glsl is
// always included before this file.
vec3 aureliaSkyColorLinear() {
#ifdef AURELIA_FRAME_FRAGMENT
    return aureliaFrameSkyLinear;
#else
    return aureliaSrgbToLinear(skyColor);
#endif
}

vec3 aureliaFogColorLinear() {
#ifdef AURELIA_FRAME_FRAGMENT
    return aureliaFrameFogLinear;
#else
    return aureliaSrgbToLinear(fogColor);
#endif
}

#ifdef AURELIA_FRAME_VERTEX
void aureliaWriteFrameConstants() {
    aureliaFrameSunDir = aureliaSunDirection();
    aureliaFrameMoonDir = aureliaMoonDirection();
    aureliaFrameSkyLinear = aureliaSkyColorLinear();
    aureliaFrameFogLinear = aureliaFogColorLinear();
}
#endif

float aureliaSunHeight() {
    return aureliaSunDirection().y;
}

// Directional-source visibility. Below the horizon the sun contributes no
// sunlight. v1 value, unchanged from lib/lighting.glsl.
float aureliaSunVisibility() {
    return smoothstep(-0.10, 0.08, aureliaSunHeight());
}

// Horizon warmth factor from sun height. v1 value.
float aureliaHorizonFactor(float height) {
    // Warm band spans up to ~28 deg of sun elevation, not 19: dawn and golden
    // hour both sit above the old band edge, so low-sun times rendered with no
    // warmth at all while the sun was plainly low in the sky.
    return 1.0 - smoothstep(0.05, 0.48, max(height, 0.0));
}

// Golden hour, 0..1: full while the sun stands between the horizon and about
// 12 degrees, gone by 25. Shades, haze and exposure follow it together, so the
// evening is a warm, deeper picture instead of noon with a longer shadow.
float aureliaGoldenHour() {
    float height = aureliaSunHeight();
    return smoothstep(-0.10, 0.02, height) * (1.0 - smoothstep(0.20, 0.42, height)) * (1.0 - rainStrength);
}

// --- Sun colour -------------------------------------------------------------

vec3 aureliaSunColor(float height) {
    float horizon = aureliaHorizonFactor(height);
    const vec3 noon   = vec3(1.00, 0.97, 0.91);
    const vec3 sunset = vec3(1.00, 0.57, 0.31);
    return mix(noon, sunset, horizon);
}

// Direct-sun irradiance relative to the sky fill. In-game against the
// Complementary reference (2026-10-02) sunlit ground was ~2x too dark and read
// teal because the cool fill dominated; the filmic curve has the headroom.
const float AURELIA_SUN_INTENSITY = 1.8;

// Nether fill (hasCeiling): the dimension has no sky light, so without this
// the only fill was the night floor and the Nether rendered near-black in game.
// Scaled by 5.28 = 2^(6.4 - 4.0) when the no-sky exposure floor rose from
// EV -6.4 to -4.0 (lib/exposure.glsl), so walls kept their brightness.
const vec3 AURELIA_NETHER_AMBIENT = vec3(0.26, 0.15, 0.11) * 5.28;
// End fill (!hasSkylight, no ceiling): no sun or sky, a cool violet void light.
const vec3 AURELIA_END_AMBIENT = vec3(0.20, 0.18, 0.26) * 5.28;
// Phase 5 radiance of Nether fog and sky per unit of Minecraft's linear fog
// colour, matched to walls lit by the Nether ambient above.
const float AURELIA_NETHER_FOG_SCALE = 0.25 * 5.28;

// --- Ambient / sky colours (linear) -----------------------------------------

const vec3  AURELIA_AMBIENT_NEUTRAL       = vec3(0.50);
const vec3  AURELIA_AMBIENT_SKY           = vec3(0.43, 0.50, 0.62);
const float AURELIA_AMBIENT_SKY_MIX_BASE  = 0.12;
const float AURELIA_AMBIENT_SKY_MIX_RANGE = 0.08;
// Raised with AURELIA_SUN_INTENSITY (in-game tuning): sun-averted faces sat at
// ~20% of lit tops, far harsher than Complementary's ~40-50%.
const float AURELIA_AMBIENT_SKY_SCALE     = 0.80;

vec3 aureliaAmbientTint(float skyLight) {
    return mix(AURELIA_AMBIENT_NEUTRAL, AURELIA_AMBIENT_SKY,
               AURELIA_AMBIENT_SKY_MIX_BASE + AURELIA_AMBIENT_SKY_MIX_RANGE * skyLight);
}

// Zenith gradient base. lib/sky.glsl blends it toward a night blue as the sun
// drops; the no-atmosphere fallback uses it unchanged.
const float AURELIA_ZENITH_SCALE  = 0.74;
const vec3  AURELIA_ZENITH_OFFSET = vec3(0.010, 0.020, 0.040);

vec3 aureliaZenithColor(vec3 skyColorLinear) {
    return skyColorLinear * AURELIA_ZENITH_SCALE + AURELIA_ZENITH_OFFSET;
}

// Horizon anchor: the linear form of fogColor, which is also where the fog
// resolves at maximum distance. Identity, kept named so sky and fog cannot
// silently drift apart.
vec3 aureliaHorizonColor(vec3 fogColorLinear) {
    return fogColorLinear;
}

// --- Fog curve --------------------------------------------------------------
// The band/mud problem came from a single global exponential: it hit hard at
// mid-range and clamped at 0.85, so any distant terrain was painted flat.
// The curve is gentler and the clamp is lower, so the far edge still shows
// terrain form through the haze (the MakeUp/Reimagined "depth" read) while
// nearby blocks stay crisp.
uniform float far; // Iris: render distance in blocks
// In-game tuning (2026-10-02, render distance 8): 0.0045 washed mid-distance
// terrain out long before the Complementary reference did. The atmosphere is
// now lighter, and the hard work of hiding the chunk edge moved to a border
// term tied to `far`, like vanilla's own fog.
const float AURELIA_FOG_DENSITY_K  = 0.0022;
const float AURELIA_FOG_RAIN_MIN   = 0.80;
const float AURELIA_FOG_RAIN_RANGE = 0.20;
const float AURELIA_FOG_MAX        = 0.78;

// Phase 5 aerial perspective (lib/sky.glsl aureliaFogTerms): haze extinction
// per block at the ground layer, thinning with height above it.
const float AURELIA_HAZE_EXTINCTION    = 0.00085;
// Above 1 the near air stays clear and depth builds with distance (the launch
// film's fog); a plain exponential veiled a hall from its first metres.
const float AURELIA_HAZE_CURVE         = 1.4;
const float AURELIA_HAZE_GROUND        = 63.0;
const float AURELIA_HAZE_SCALE_HEIGHT  = 90.0;

float aureliaFogFactor(float distanceToCamera, float density, float rain) {
    float fog = 1.0 - exp(-distanceToCamera * AURELIA_FOG_DENSITY_K * density);
    fog = clamp(fog * (AURELIA_FOG_RAIN_MIN + AURELIA_FOG_RAIN_RANGE * rain),
                0.0, AURELIA_FOG_MAX);
    // Border fog over the last 25% of render distance: the world's edge
    // resolves fully into the sky. Off when `far` is unknown (offline tools).
    float border = far > 0.0 ? smoothstep(0.75 * far, far, distanceToCamera) : 0.0;
    return max(fog, border);
}

// --- Underwater fog curve ---------------------------------------------------
// The air curve above (K 0.0045, cap 0.78) is tuned for hundreds of blocks of
// atmosphere. A water column extinguishes far sooner, so underwater has its own
// denser curve under AURELIA_WATER_UNDERWATER. It is the same curve shape and
// the same rain response, reusing AURELIA_FOG_RAIN_MIN/RANGE, so weather moves
// both media the same way; only the extinction constant and the cap differ.
// The cap stays below 1.0 so the deepest view keeps a little structure: this
// must read as water, never as opaque soup. None of the air constants above are
// touched, so with the option off this file is byte-identical to the accepted
// state.
#ifdef AURELIA_WATER_UNDERWATER
const float AURELIA_UNDERWATER_FOG_K   = 0.070;
const float AURELIA_UNDERWATER_FOG_MAX = 0.86;

float aureliaUnderwaterFogFactor(float distanceToCamera, float rain) {
    float fog = 1.0 - exp(-distanceToCamera * AURELIA_UNDERWATER_FOG_K);
    return clamp(fog * (AURELIA_FOG_RAIN_MIN + AURELIA_FOG_RAIN_RANGE * rain),
                 0.0, AURELIA_UNDERWATER_FOG_MAX);
}
#endif

// The fog APPLY step moved to lib/sky.glsl, next to the dome palette it now
// fades toward: sky, fog and water all evaluate aureliaSkyDome, so the three
// systems cannot drift apart. This file keeps the distance/density curve,
// which is unchanged.

// --- Weather attenuation ----------------------------------------------------

const float AURELIA_RAIN_SUN_DIM       = 0.72; // direct sun and its water glint (raised with AURELIA_SUN_INTENSITY: 0.38 left rainy tops sunlit, seen in game)
const float AURELIA_RAIN_SKY_FLATTEN   = 0.45; // sky ramp lerp toward horizon
const float AURELIA_RAIN_GLOW_DIM      = 0.55; // solar glow dimming
const float AURELIA_RAIN_SHADOW_SOFTEN = 0.35; // shadow-strength reduction
