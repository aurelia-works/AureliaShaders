# Aurelia Shaders

Aurelia is a lightweight, original Iris shaderpack for Minecraft Java 1.20.1 and
1.20.4. Version 2.0 is tuned on Windows with an RTX 5060 and takes its light from
the ATR launch film: warm lamp pools, deep navy nights, soft shafts of sun under
a station roof. The sky, water and materials are physically based. Nothing is
carried from frame to frame except the exposure, so nothing ghosts, and there is
no compute. The last version tuned for Apple Silicon is kept as `legacy/mac-1.x`.

## Pipeline

- **Physical sky, computed once.** `prepare` marches single scattering
  through Rayleigh, Mie and ozone into a 128x129 sky-view LUT (`colortex5`);
  `prepare1` integrates the sky's own irradiance from it. Every program reads
  sky radiance, sun and moon light and ambient light from that LUT with one
  fetch, so the sky, the haze, the ambient light, water and reflections all
  agree (`lib/atmosphere.glsl`).
- **Forward lighting, thin deferred stage.** Terrain, entities, textured
  geometry, water, clouds, weather and the sky are lit in their own gbuffers
  programs with one GGX BRDF (`lib/brdf.glsl`, `lib/lighting.glsl`). Opaque
  programs also write a small G-buffer (`colortex1`, RGBA8: octahedral
  normal, smoothness, sky light, metal flag) that one `deferred` pass reads
  for screen-space reflections, blurred by roughness from the scene's mip
  chain, and for the cloud layer on open sky. It then copies the opaque scene
  to `colortex6` for water refraction.
- **Materials without a resource pack.** `block.properties` IDs give each
  block group a smoothness, F0, metalness, emission, foliage translucency and
  porosity (`lib/materials.glsl`). Rain darkens porous surfaces, glazes hard
  ones and leaves puddles on hard ground; soil and turf soak it up.
- **Volumetric clouds.** `prepare2` marches flat-based cumulus at half size
  before the world is drawn, lit through their own depth; `deferred` lays them
  over the open sky (`lib/clouds3d.glsl`). No noise, no history.
- **Surface relief.** Bumps, grooves and their shade are read from the block
  texture itself within 40 blocks (`lib/relief.glsl`), so it works with any
  resource pack.
- **Water as a medium.** Per-channel Beer-Lambert absorption over the real
  column depth, in-scatter lit by the LUT, Snell refraction of the opaque
  copy, Fresnel, SSR and a GGX glint; Snell's window from below
  (`lib/water.glsl`).
- **Light in the air.** `composite` marches the shadow map at half resolution
  for sun shafts and finds soft contact shade where surfaces meet (High,
  Cinematic, Adaptive); `composite2` filters both without crossing edges and
  gathers bloom (`lib/air.glsl`). Iris skips either pass when nothing uses it.
- **One scene target.** `colortex0` is linear `RGBA16F`. `composite1` meters
  the frame into a 1x1 exposure history (`colortex4`); `final` smooths edges
  (`lib/edge_aa.glsl`), then applies eye adaptation, the Purkinje shift, the film curve and the one sRGB transfer,
  plus the optional lens flare, god rays, bloom and sharpening
  (`lib/sun_effects.glsl`, `lib/post.glsl`).
- **Solid terrain without `discard`.** Opaque blocks draw through
  `gbuffers_terrain_solid`, which has no alpha test, so Apple's tile GPUs can
  skip shading hidden fragments. Cutout blocks keep `gbuffers_terrain`.
- **Optional shadow map.** One Iris shadow map, directional sun only. Receivers
  sample `shadowtex0` with hardware depth comparison, so one fetch is already a
  bilinear four-sample PCF. Tiers cost 1, 2, 4 or 9 fetches (`Maximum shadow
  filter` 1 to 4; tier 4 also searches for the caster, so shadows are crisp at
  its foot and soft far away; tier 3 may adapt down to two or one fetch with Adaptive
  shadow filtering). Turning shadows off also empties the caster pass.
- **Frame-constant hoisting.** Sun and moon directions and their light are
  computed once per vertex and cross to the fragment stage as `flat`
  varyings (`lib/look.glsl`). Terrain, entity and textured fog is computed
  per vertex.
- **Look Contract.** `docs/LOOK-CONTRACT.md` and `shaders/lib/look.glsl` define
  the shared visual quantities (sun, ambient, sky, haze, weather).

## Profiles

| Profile | Shadow map | Adds | For |
| --- | --- | --- | --- |
| Lite | 1024, 64 blocks | sky, water, waving plants | integrated graphics |
| Balanced (default) | 1536, 96 blocks | volumetric clouds, surface relief, bloom, smooth edges, puddles and sharp reflections, high clouds, lens flare | everyday play |
| High | 2048, 128 blocks | finer clouds, distance-soft shadows, light shafts, contact shade, blurred reflections on satin floors | mid-range cards |
| Cinematic | 4096, 160 blocks | more shaft and reflection steps | screenshots and video |
| Adaptive | 1536, 96 blocks | shafts and contact shade; the shadow filter follows the frame rate | uneven loads |

Median frame time in ms, RTX 5060 8 GB and i5-14400F, Minecraft 1.20.1, Iris
1.7.6, render distance 16, St Pancras built with ATR, three interleaved runs:

| Scene | 1.x Balanced | Lite | Balanced | High | Cinematic | MakeUp 9.6b Medium |
| --- | --- | --- | --- | --- | --- | --- |
| Night hall, 1080p | 2.36 | 2.22 | 2.38 | 3.10 | 3.26 | 3.15 |
| Noon front, 1080p | 1.32 | 1.19 | 1.36 | 1.88 | 2.45 | 1.95 |
| Night hall, 4K | 3.90 | 3.42 | 4.39 | 6.55 | 7.77 | 6.39 |
| Noon front, 4K | 2.74 | 2.50 | 3.19 | 4.61 | 5.71 | 5.54 |

At 1080p the processor sets much of the time; the 4K rows show the graphics cost.
No other card has been measured. Every effect has its own switch, and map size,
distance and most effects take a shader reload.

## Installation

1. Install Minecraft Java 1.20.1 or 1.20.4 with Fabric and a compatible Iris release.
2. Zip the *contents* of this repository so `shaders/` is at the archive root,
   or copy this folder into `.minecraft/shaderpacks/`
   (`tools/install_shaderpack.py` builds that zip and writes it to `dist/`, or
   to the folder named with `--target`).
3. In Iris: Video Settings -> Shader Packs -> **Aurelia Shaders**.
4. Pick a profile, then reload shaders after changing any compile-time option.
5. Debug view (Debug screen) shows lighting, frame pacing, final-colour bypass,
   raw shadow map, shadow factor and adaptive shadow tier; set it back to Off
   for normal play.

## In-game checks

- Sunrise, noon, sunset, night, rain, caves, torch-lit interiors, foliage,
  entities, water (shore and underwater) and shadow-map edges.
- A busy area for two minutes after thermal warm-up.

## Developer tools

- `tools/validate_shaderpack.py` expands Iris includes and compiles and links
  every program pair with `glslangValidator`, under the defaults, every preset,
  every boolean toggled alone, every option value alone, the shadow-filter by
  adaptive grid and the experimental distant-rain curtain. It also checks that
  every option is reachable from a screen, labelled in `lang/en_us.lang`, set by
  every profile and actually tested by a shader, and that custom-uniform
  expressions are well formed. It cannot emulate Iris's runtime.
- `tools/preview.py` renders the pack's own GLSL offscreen for look work; see
  `docs/PREVIEW.md`. `tools/test_*.py` are its regression tests.

A change is not certified by these tools alone; visual claims need an in-game
check on a real Iris install.

## Attribution

All GLSL in this repository is original. MakeUp Ultra Fast was inspected only
as an architectural and performance reference; no MakeUp source was copied or
adapted.

Design history: `docs/PHASE1.md` (baseline), `docs/PHASE2A.md` (shadows),
`docs/PHASE2B-WATER-AUDIT.md` (water), `docs/PHASE3.md` (plan),
`docs/PHASE4.md` (speed and effects), `docs/PHASE5.md` (physically based
realism).

`tools/bench_gpu.py` times each stage on the GPU for A/B work.
