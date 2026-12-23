# Handoff: Aurelia Shaders 2.0, Project Radiance (2026-12-23)

Branch `radiance/2.0`, worktree `C:\Users\itsel\radiance\AureliaShaders`. Nothing is committed or pushed.

## Done
- Film-look lighting, exposure, sky, clouds, wet streets, light shafts, contact shade, edge AA.
- Profiles Lite, Balanced (default), High, Cinematic, Adaptive. Every effect has its own switch.
- Block IDs and lamp materials for ATR and MTR blocks; `tools/ingame/` drives an isolated game for shots and timing.
- Package `dist/AureliaShaders-2.0.zip`. Old Mac version: branch `legacy/mac-1.x` (97e206b) and zips in `C:\Users\itsel\radiance\legacy`.
- Gallery `C:\Users\itsel\radiance\AureliaShaders-2.0-gallery.html` (all images inside).

## Results (RTX 5060, i5-14400F, 1.20.1, render distance 16)
- Validator: 147 option combinations. `tools/test_*.py`: 17 of 17 pass.
- Balanced against 1.x Balanced: 1080p +1% to +3%, 4K +13% to +16%, so the 10% target is met at 1080p only.
- Balanced takes 31% to 42% less time than MakeUp Medium at 4K. Slowest profile, 4K: Cinematic, 129 FPS.
- Blind review out of 10: see the gallery. Average 5.9 (Balanced), 5.7 (High), 5.6 (MakeUp Medium), 3.6 (1.x). Nothing reached 9.

## Known faults
- A ring shows on water where Aurelia LOD water begins. Needs the LOD to use this pack's water colour (docs/LOOK-CONTRACT.md).
- Shafts are faint in the hall at dusk and golden hour. Station floors look cool by day. Clouds still look soft and smeared close up. Land at night by a lake is near black.
- Nether faces with no light at the edge of a short render distance are pure black.
- Balanced leaves shafts and contact shade off for speed.

## Not tested
- RTX 3070 Ti, AMD, Intel, macOS. Moving trains, headlights, signals, live displays, underground stations, a busy city.

## Next
1. Jah plays with it and answers the check-in page. 2. Commit and PR when Jah says.
3. LOD water ring, together with the Aurelia LOD session.

## Resume
```
cd C:\Users\itsel\radiance\AureliaShaders
python tools/validate_shaderpack.py
python tools/ingame/session.py start --world station   # wait for the MEASURING lock before timing
```
