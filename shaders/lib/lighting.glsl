// Physically based forward lighting (Phase 5).
//
// Light comes from five sources, all in the shader units of lib/atmosphere.glsl
// and all read from the sky-view LUT the prepare pass bakes each frame:
//   - the sun and the moon (direct, shadow-mapped), coloured by the air they
//     cross, so noon is white, golden hour amber and a low moon dim and warm;
//   - the sky dome (irradiance from five directions, occluded by Minecraft's
//     sky light level and the vertex AO);
//   - block light, a warm 2700 K-like source with an inverse-square-like
//     falloff over Minecraft's light levels;
//   - emission from lamp blocks (lib/materials.glsl).
// Surfaces are Lambertian diffuse plus a GGX specular lobe for the sun and a
// split-sum sky reflection. Smooth surfaces also get screen-space reflections
// in deferred.fsh, which corrects the sky reflection added here where the
// reflected ray finds geometry.
//
// Inputs are world/player-space normals and the camera-relative player-space
// position; the camera sits at the origin.
#include "/lib/color.glsl"
#include "/lib/look.glsl"
#include "/lib/sky.glsl"
#include "/lib/materials.glsl"
#include "/lib/brdf.glsl"

uniform vec3 shadowLightPosition;

#include "/lib/shadows.glsl"

// Block light: the launch film's warm hall lamp (4.2, 2.75, 1.45), normalised.
const vec3  AURELIA_BLOCK_LIGHT_COLOR = vec3(1.00, 0.655, 0.345);
const float AURELIA_BLOCK_LIGHT       = 3.0;
// By day lamps compete with the sky: the film runs them at 0.4 of their night
// level at dusk, or every torch in the shade outshines the sky around it.
const float AURELIA_BLOCK_LIGHT_DAY   = 0.45;
// Light that reaches everywhere, even a sealed cave: keeps black from being
// pure black. AURELIA_NIGHT_LIFT scales it (0.16 is the reference).
const float AURELIA_MIN_LIGHT         = 0.011;
// Daylight that has bounced into an enclosed space off lit ground and walls.
// Only where the sky light level says the sky is near but mostly hidden.
const float AURELIA_ROOM_BOUNCE       = 0.95;
// Interreflection: light the LUT's sky integral cannot see, bounced between
// nearby sunlit walls, streets and foliage. Physically the open sky alone
// leaves a shaded wall about three stops under a sunlit one; neighbouring
// lit surfaces lift that to the two-and-a-bit stops a city street shows.
const float AURELIA_SKY_FILL          = 1.35;
const float AURELIA_NIGHT_FILL        = 1.8;  // ... and how much more of it the land gets by night
const float AURELIA_SKY_FILL_COLOUR   = 0.55; // how much of the sky's blue its fill light keeps in the open
const float AURELIA_SKY_FILL_INDOORS  = 0.22; // ... and under a roof, where the eye has only that light to call white

// Block light irradiance at a light level (0..1). Level 15 is the source's
// own block; each step is a block further away. A pure inverse square of that
// distance is right for one bare bulb, but Minecraft's level already merges a
// whole ceiling of lamps into one number, and it left halls black between
// small hot spots; the film's broad 0.8 l^2 + 0.1 l lit a whole platform evenly.
// The cube sits between them: wide pools with real shade between two lamps.
// The inverse-square term keeps a hotter core at the lamp.
float aureliaBlockFalloff(float level) {
    float distance = 15.0 * (1.0 - level) + 1.0;
    return level * (0.85 * level * level + 0.05) + 0.55 / (distance * distance);
}

vec3 aureliaBlockLight(float level) {
    level = clamp(level, 0.0, 1.0);
    float day = aureliaNoSky() ? 0.0 : aureliaSunVisibility();
    return AURELIA_BLOCK_LIGHT_COLOR * (AURELIA_BLOCK_LIGHT * AURELIA_LAMP_LIGHT * mix(1.0, AURELIA_BLOCK_LIGHT_DAY, day)
         * aureliaBlockFalloff(level) * smoothstep(0.0, 0.07, level));
}

#ifdef AURELIA_HELD_LIGHT
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;
uniform int heldItemId;
uniform int heldItemId2;
// From the player's eyes to the camera. Zero in first person.
uniform vec3 relativeEyePosition;

// LITE disables relief and SSR; use that to select the cheaper single-hand
// path without exposing a second menu switch.
#if defined(AURELIA_RELIEF) || defined(AURELIA_SSR)
#define AURELIA_HELD_LIGHT_FULL
#endif

// Light colour for a held item ID from item.properties, falling back to the
// pack's own warm block-light colour for any unmapped or modded light item.
vec3 aureliaHeldItemColor(int itemId, out float flame) {
    flame = 0.0;
    if (itemId == 11001) { flame = 1.0; return AURELIA_BLOCK_LIGHT_COLOR; }
    if (itemId == 11002) { flame = 1.0; return vec3(1.00, 0.48, 0.18); }
    if (itemId == 11003) return vec3(1.00, 0.78, 0.44);
    if (itemId == 11004) { flame = 1.0; return vec3(0.32, 0.84, 1.00); }
    if (itemId == 11005) return vec3(0.64, 0.94, 0.98);
    if (itemId == 11006) return vec3(1.00, 0.24, 0.16);
    if (itemId == 11007) return vec3(1.00, 0.92, 0.86);
    if (itemId == 11008) return vec3(0.58, 0.96, 0.70);
    if (itemId == 11009) return vec3(0.76, 0.46, 1.00);
    return AURELIA_BLOCK_LIGHT_COLOR;
}

// Irradiance contributed by one held light source on top of `placedLevel`.
// Stands directly on aureliaBlockLight() so falloff, range, day/night balance
// and lamp-light scaling match placed torches. Screen-blending the level with
// `placedLevel` adds smoothly to dim corners without washing out a lit room.
vec3 aureliaHeldHandLight(int lightVal, int itemId, float dist, float facing, float placedLevel) {
    // Soft-core distance prevents an over-bright hotspot on the floor right at
    // the player's feet while keeping the real range intact at 6..15 blocks.
    float effDist = sqrt(dist * dist + 0.55);
    float reach = float(lightVal);
    if (effDist >= reach) return vec3(0.0);
    float heldLevel = clamp((reach - effDist) / 15.0, 0.0, 1.0);
    float combined = placedLevel + heldLevel * (1.0 - placedLevel);
    vec3 delta = aureliaBlockLight(combined) - aureliaBlockLight(placedLevel);
    float flame;
    vec3 itemColor = aureliaHeldItemColor(itemId, flame);
    vec3 tint = itemColor / AURELIA_BLOCK_LIGHT_COLOR;
    float scale = AURELIA_HELD_LIGHT_STRENGTH * facing * (aureliaNoSky() ? 2.8 : 1.0);
#ifdef AURELIA_HELD_LIGHT_FULL
    if (flame > 0.5) {
        // Gentle, slow flame breath (~2.5%): alive without visible flicker.
        scale *= 1.0 + 0.018 * sin(frameTimeCounter * 4.3) + 0.010 * sin(frameTimeCounter * 7.1 + 1.3);
    }
#endif
    return max(delta, vec3(0.0)) * tint * scale;
}

// Total held-light irradiance at a player-space position and shading normal.
// Early-outs when neither hand holds a light, leaving unlit frames untouched.
vec3 aureliaHeldLight(vec3 playerPosition, vec3 n, float placedLevel, out vec3 lightDir) {
    lightDir = vec3(0.0, 1.0, 0.0);
    if (heldBlockLightValue <= 0 && heldBlockLightValue2 <= 0) return vec3(0.0);

    // Hand height, a little below the player's eyes. Positions here are measured
    // from the camera, which stands several blocks away in third person.
    vec3 toLight = vec3(0.0, -0.20, 0.0) - relativeEyePosition - playerPosition;
    float dist = length(toLight);
    lightDir = toLight / max(dist, 1e-3);

    // Soft half-Lambert facing: faces turned to the player glow warmly,
    // perpendicular walls stay readable, back faces keep a soft cave bounce.
    float NdotL = dot(n, lightDir);
    float facing = mix(0.30, 0.96, clamp(NdotL * 0.5 + 0.5, 0.0, 1.0));

    vec3 total = vec3(0.0);
#ifdef AURELIA_HELD_LIGHT_FULL
    if (heldBlockLightValue > 0) {
        total += aureliaHeldHandLight(heldBlockLightValue, heldItemId, dist, facing, placedLevel);
    }
    if (heldBlockLightValue2 > 0) {
        float firstLevel = heldBlockLightValue > 0
            ? clamp((float(heldBlockLightValue) - dist) / 15.0, 0.0, 1.0)
            : 0.0;
        float effectivePlaced = placedLevel + firstLevel * (1.0 - placedLevel);
        total += aureliaHeldHandLight(heldBlockLightValue2, heldItemId2, dist, facing, effectivePlaced);
    }
#else
    int bestVal = heldBlockLightValue;
    int bestId = heldItemId;
    if (heldBlockLightValue2 > bestVal) {
        bestVal = heldBlockLightValue2;
        bestId = heldItemId2;
    }
    total = aureliaHeldHandLight(bestVal, bestId, dist, facing, placedLevel);
#endif

#ifdef AURELIA_WATER_UNDERWATER
    if (isEyeInWater == 1) {
        total *= exp(-(AURELIA_WATER_ABSORPTION + AURELIA_WATER_SCATTERING) * (dist * 0.5));
    }
#endif
    return total;
}
#endif

// Light bounced into a room from the daylight outside it: the ground bounce
// the LUT already holds, strongest where the sky level is halfway (inside a
// doorway, under a deep canopy) and gone in the open, where the sky integral
// covers it, and in sealed rooms. Floors face it least, ceilings most.
vec3 aureliaRoomBounce(vec3 n, float skyLevel, float skyVisibility) {
    // Bounced light reaches deeper than the sky level, which drops by a step a
    // block: the upper walls of a day-lit train shed were black.
    float enclosed = max(pow(skyLevel, 0.65) - skyVisibility, 0.0);
    return aureliaLutTexel(AURELIA_LUT_SKY_DOWN).rgb * vec3(1.10, 1.00, 0.86)
         * (AURELIA_ROOM_BOUNCE * AURELIA_BOUNCE_LIGHT * enclosed * (1.0 - 0.6 * n.y));
}

#ifdef AURELIA_GROUND_VARIATION
#ifndef AURELIA_NOISETEX_DECLARED
#define AURELIA_NOISETEX_DECLARED
uniform sampler2D noisetex;     // Iris built-in, 256x256 random bytes, linear
#endif
// Living ground is never one colour: patches of turf, leaves and soil run
// drier and yellower or richer and darker over some twenty blocks.
vec3 aureliaGroundTone(int id, vec3 world) {
    if (id != 10037 && id != 10036 && (id < 10001 || id > 10004)) return vec3(1.0);
    vec2 p = (world.xz + 0.35 * world.y) / 19.0;
    float patch_ = textureLod(noisetex, p / 256.0, 0.0).b * 0.65 + textureLod(noisetex, p * 3.7 / 256.0, 0.0).b * 0.35;
    return mix(vec3(0.76, 0.82, 0.80), vec3(1.20, 1.10, 0.98), patch_);
}
#endif

// --- Rain on surfaces ------------------------------------------------------------
#ifdef AURELIA_WET_SURFACES
    #ifdef AURELIA_TERRAIN_FRAGMENT
        #define AURELIA_WET_TERRAIN
    #endif
#endif
#ifdef AURELIA_WET_TERRAIN
uniform float wetness;          // Iris: rainStrength eased over wetnessHalflife
#ifndef AURELIA_NOISETEX_DECLARED
#define AURELIA_NOISETEX_DECLARED
uniform sampler2D noisetex;     // Iris built-in, 256x256 random bytes, linear
#endif

float aureliaWetNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return textureLod(noisetex, (i + f + 0.5) / 256.0, 0.0).g;
}

// One raindrop ring per cell: a jittered centre, a random start time, a ring
// that grows and fades over its life. Returns the ring's surface slope (xz).
vec2 aureliaRippleSlope(vec2 p, float time) {
    vec2 cell = floor(p);
    vec3 random = textureLod(noisetex, (cell + 0.5) / 256.0, 0.0).rgb;
    vec2 local = fract(p) - 0.25 - 0.5 * random.xy;
    float age = fract(time * 0.9 + random.z);
    float distanceToCentre = length(local);
    float band = 1.0 - smoothstep(0.0, 0.05, abs(distanceToCentre - age * 0.45));
    return local / max(distanceToCentre, 1e-3) * (band * (1.0 - age));
}

// Rain under open sky. Porous surfaces darken as water fills them; hard wet
// surfaces turn glossy (a film over the grain, still rough enough that SSR
// blurs what it reflects); up-facing hard ground collects puddles where a
// world-space noise field dips, mirror-smooth and flat apart from raindrop
// rings. Soil, sand and turf (material `drains`) take the water instead:
// darker, a faint sheen, no standing water. The reflections themselves come
// from the shading below and from SSR.
void aureliaWetSurface(inout vec3 albedo, inout AureliaMaterial m, inout vec3 normal,
                       vec3 playerPosition, float skyLevel) {
    float wet = wetness * smoothstep(0.86, 0.97, skyLevel);
    if (wet <= 0.002) return;
    float up = smoothstep(0.70, 0.95, normal.y);
    vec2 world = playerPosition.xz + cameraPosition.xz;
    float field = 0.65 * aureliaWetNoise(world * 0.045) + 0.35 * aureliaWetNoise(world * 0.16 + 31.7);
    float edge = 0.62 - 0.12 * wetness;
    float puddle = smoothstep(edge, edge + 0.06, field) * up * wet * (1.0 - m.translucency) * (1.0 - m.drains);

    // Darkening: a wet surface's albedo moves toward its own square.
    float soak = wet * mix(0.45, 1.0, up) * m.porosity + puddle * 0.5;
    albedo = mix(albedo, albedo * albedo, clamp(soak, 0.0, 1.0));
    float film = mix(0.66, 0.30, m.drains);
    m.smoothness = mix(m.smoothness, max(m.smoothness, film), wet * mix(0.35, 1.0, up) * (1.0 - m.translucency));
    m.smoothness = mix(m.smoothness, 0.97, puddle);
    m.f0 = mix(m.f0, 0.02, puddle);

    if (puddle > 0.0 && rainStrength > 0.0) {
        vec2 slope = aureliaRippleSlope(world * 1.4, frameTimeCounter)
                   + aureliaRippleSlope(world * 1.4 + vec2(0.5, 0.37), frameTimeCounter * 1.13 + 0.4);
        slope *= 0.30 * rainStrength;
        normal = normalize(mix(normal, normalize(vec3(-slope.x, 1.0, -slope.y)), puddle));
    }
}
#endif

// --- Shadows -----------------------------------------------------------------------

vec3 aureliaShadowDirection() {
    return normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
}

// Sun and moon shadow factors, (sun, moon), each 1.0 where unshadowed or where
// that body is not the one the shadow camera is rendering.
//
// Iris points the shadow camera at the highest celestial body and flips from the
// sun to the moon when the sun crosses the horizon. Each body only reads the
// map while the camera actually points at it, and the weight ramps in over the
// first few degrees above the horizon so the hand-over never pops.
vec2 aureliaShadowTerms(vec3 playerPosition, vec3 normal, float skyLight) {
    vec2 terms = vec2(1.0);
#ifdef AURELIA_SHADOWS
    vec3 shadowDir = aureliaShadowDirection();
    vec3 sunDir = aureliaSunDirection();
    vec3 moonDir = aureliaMoonDirection();
    float sunMap = step(0.5, dot(shadowDir, sunDir)) * smoothstep(0.0, 0.05, sunDir.y);
    float moonMap = step(0.5, dot(shadowDir, moonDir)) * smoothstep(0.0, 0.06, moonDir.y);
    if (skyLight > 0.002 && sunMap + moonMap > 0.0) {
        float visibility = aureliaShadowReceive(playerPosition, normal, shadowDir, rainStrength);
        terms = vec2(mix(1.0, visibility, sunMap), mix(1.0, visibility, moonMap));
    }
#endif
    return terms;
}

// Debug-view helper: the combined shadow factor for a fully sky-lit pixel.
float aureliaShadowDebug(vec3 playerPosition, vec3 worldNormal) {
    vec2 terms = aureliaShadowTerms(playerPosition, normalize(worldNormal), 1.0);
    return terms.x * terms.y;
}

// --- Shading -----------------------------------------------------------------------

// The direct contribution of one celestial body: Lambert + GGX, and light
// through thin foliage.
vec3 aureliaDirect(vec3 albedo, vec3 n, vec3 v, vec3 l, vec3 irradiance, AureliaMaterial m,
                   vec3 f0, float alpha, float NdotV) {
    float NdotL = dot(n, l);
    vec3 result = vec3(0.0);
    if (NdotL > 0.0) {
        vec3 h = normalize(l + v);
        float NdotH = max(dot(n, h), 0.0);
        float VdotH = max(dot(v, h), 0.0);
        // The sun is a disc, not a point: its highlight never gets sharper
        // than about alpha 0.02 however smooth the surface.
        float specAlpha = max(alpha, 0.02);
        vec3 fresnel = aureliaSchlick(f0, VdotH);
        vec3 specular = fresnel * (aureliaGgx(NdotH, specAlpha) * aureliaSmithVisibility(NdotV, NdotL, specAlpha));
        vec3 diffuse = albedo * ((1.0 - m.metal) / AURELIA_PI) * (1.0 - fresnel);
        result = (diffuse + specular) * (irradiance * NdotL);
    }
    if (m.translucency > 0.0) {
        // Light through a leaf: diffuse transmission off the back face, with a
        // forward-scattering lobe when the camera looks toward the light.
        float back = max(-NdotL, 0.0);
        float forward = max(dot(-v, l), 0.0);
        forward *= forward;
        forward *= forward;
        result += albedo * albedo * irradiance
                * (m.translucency * (0.35 * back + 0.9 * forward + 0.08) / AURELIA_PI);
    }
    return result;
}

// Full shading of an opaque surface. albedo is linear and excludes the
// vertex AO, which only occludes the indirect terms. `n` is the shading normal
// and `face` the flat surface under it, which receives the shadow. Returns
// radiance.
vec3 aureliaShade(vec3 albedo, vec3 n, vec3 face, vec2 lightLevel, vec3 playerPosition, AureliaMaterial m, float ao,
                  out float sunShadow) {
    vec3 v = -normalize(playerPosition); // surface to eye
    vec3 sunDir = aureliaSunDirection();
    vec3 moonDir = aureliaMoonDirection();
    float NdotV = max(dot(n, v), 1e-3);
    float alpha = aureliaAlpha(m.smoothness);
    float roughness = sqrt(alpha);
    vec3 f0 = mix(vec3(m.f0), albedo, m.metal);

    float skyLevel = clamp(lightLevel.y, 0.0, 1.0);
    float skyVisibility = aureliaSkyVisibility(skyLevel);
    // Direct light needs a view of the sky at all: beyond the shadow map, and
    // under Potato's missing one, this keeps the sun out of caves.
    float openSky = smoothstep(0.30, 0.85, skyLevel);
    vec2 shadowTerms = aureliaShadowTerms(playerPosition, face, skyLevel);
    sunShadow = shadowTerms.x;

    // Seen from under water, a surface is lit through the water above it.
    // Every water block dims sky light by one level, so the level gives the
    // depth away. Sun and moon lose red first along their slant path; the
    // sky fill, already dimmed by the lower level, takes only the colour.
    // The path back to the camera is the underwater fog's job.
    vec3 directThrough = vec3(1.0);
    vec3 skyTint = vec3(1.0);
#ifdef AURELIA_WATER_UNDERWATER
    if (isEyeInWater == 1) {
        float depth = 15.0 * (1.0 - skyLevel);
        vec3 extinction = AURELIA_WATER_ABSORPTION + AURELIA_WATER_SCATTERING;
        directThrough = exp(-extinction * (depth / max(abs(sunDir.y), 0.3)));
        vec3 column = exp(-extinction * depth);
        skyTint = column / max(column.b, max(column.g, column.r));
    }
#endif

    vec3 color = vec3(0.0);
    if (!aureliaNoSky()) {
        vec3 sunLight = aureliaSunLight() * directThrough * (shadowTerms.x * openSky * AURELIA_DIRECT_LIGHT);
        vec3 moonLight = aureliaMoonLight() * directThrough * (shadowTerms.y * openSky);
        // One of the two is always down or in shadow; its terms are all zero.
        if (sunLight.r > 1e-5) color += aureliaDirect(albedo, n, v, sunDir, sunLight, m, f0, alpha, NdotV);
        if (moonLight.b > 1e-5) color += aureliaDirect(albedo, n, v, moonDir, moonLight, m, f0, alpha, NdotV);
    }

    // Indirect: sky dome, block light and the floor, through the vertex AO.
    vec3 envSpecular = aureliaEnvBrdf(f0, NdotV, roughness);
    vec3 diffuseWeight = albedo * ((1.0 - m.metal) / AURELIA_PI) * (1.0 - envSpecular);
    vec3 skyIrradiance = aureliaNoSky() ? vec3(0.0) : aureliaSkyAmbient(n, sunDir) * (skyVisibility * skyTint);
    // The eye white-balances to its surroundings. Left at the sky's own blue,
    // every shaded wall and every hall under a glass roof read as teal.
    skyIrradiance = mix(vec3(aureliaLuma(skyIrradiance)), skyIrradiance,
                        mix(AURELIA_SKY_FILL_INDOORS, AURELIA_SKY_FILL_COLOUR, smoothstep(0.80, 1.0, skyLevel)))
                  * mix(vec3(1.0), vec3(1.22, 0.98, 0.72), aureliaGoldenHour());
    // At night the eye reads shaded land by this light alone, where the moon does
    // not reach; the sky itself stays as dark as it is.
    skyIrradiance *= mix(AURELIA_NIGHT_FILL, 1.0, aureliaSunVisibility());
    vec3 room = aureliaBlockLight(lightLevel.x);
#ifdef AURELIA_HELD_LIGHT
    vec3 heldDir;
    vec3 heldLight = aureliaHeldLight(playerPosition, n, clamp(lightLevel.x, 0.0, 1.0), heldDir);
    room += heldLight;
#ifdef AURELIA_HELD_LIGHT_FULL
    if ((heldBlockLightValue > 0 || heldBlockLightValue2 > 0) && m.smoothness > 0.05) {
        float NdotLLight = max(dot(n, heldDir), 0.0);
        if (NdotLLight > 0.0) {
            vec3 h = normalize(heldDir + v);
            float specAlpha = max(alpha, 0.14);
            vec3 fresnel = aureliaSchlick(f0, max(dot(v, h), 0.0));
            color += fresnel * (aureliaGgx(max(dot(n, h), 0.0), specAlpha) * aureliaSmithVisibility(NdotV, NdotLLight, specAlpha))
                   * heldLight * (NdotLLight * 0.18);
        }
    }
#endif
#endif
    room += aureliaNoSky() ? aureliaNoSkyAmbient() * 1.5 : aureliaRoomBounce(n, skyLevel, skyVisibility);
    vec3 indirect = skyIrradiance * (AURELIA_SKY_FILL + 0.4 * m.translucency)
                  + room + vec3(AURELIA_MIN_LIGHT * (AURELIA_NIGHT_LIFT / 0.16));
    color += diffuseWeight * indirect * ao;
    // The room itself, seen in glossy and metal surfaces. Without it steel
    // under a station roof reflected only a sky it could not see: black.
    color += envSpecular * room * (ao / AURELIA_PI);

    // Sky reflection. Rough lobes see an average of the dome, so they fade to
    // the irradiance; the sky light level squared stands in for occlusion of
    // the reflected ray indoors. deferred.fsh swaps in SSR where it hits.
    if (!aureliaNoSky() && skyVisibility > 0.01) {
        vec3 r = reflect(-v, n);
        r.y = max(r.y, -0.2);
        vec3 reflected = mix(aureliaSkyRadiance(r, sunDir) * skyTint, skyIrradiance / AURELIA_PI, roughness);
        color += envSpecular * reflected * (skyVisibility * skyVisibility * mix(ao, 1.0, m.smoothness));
    }

    color += albedo * (m.emission * AURELIA_LAMP_GLOW);
    return color;
}

// Entities, hands and anything else without a block ID: the default rough
// dielectric, full AO.
vec3 aureliaForwardLight(vec3 albedo, vec3 worldNormal, vec2 lightLevel, vec3 playerPosition) {
    float shadow;
    vec3 n = normalize(worldNormal);
    return aureliaShade(albedo, n, n, lightLevel, playerPosition, aureliaDefaultMaterial(), 1.0, shadow);
}

// Fog is not applied here: the vertex stages evaluate the shared aerial
// perspective (lib/sky.glsl, aureliaFogTerms) per vertex from the camera-
// relative PLAYER-space position, and the fragment stages apply it with
// aureliaApplyFogTerms.
