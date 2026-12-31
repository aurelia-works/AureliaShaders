#!/usr/bin/env python3
"""Non-GL regression test for held light (AURELIA_HELD_LIGHT).

Verifies:
  1. Every profile enables AURELIA_HELD_LIGHT and sets AURELIA_HELD_LIGHT_STRENGTH.
  2. LITE compiles the cheaper single-hand path (no AURELIA_HELD_LIGHT_FULL);
     BALANCED, HIGH, CINEMATIC and ADAPTIVE compile the full path.
  3. Every held-light-consuming program pair compiles and links cleanly under
     every profile and with AURELIA_HELD_LIGHT disabled.
  4. shaders/item.properties maps core light items and lib/lighting.glsl stands
     on Iris's heldBlockLightValue/2, heldItemId/2 and aureliaBlockLight().

Run: python3 tools/test_held_light.py
"""

from __future__ import annotations

import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from validate_shaderpack import (  # noqa: E402
    apply_defines,
    apply_profile,
    compile_pair,
    expand,
    preprocess,
    read_options,
    read_profiles,
    read_properties,
)

ROOT = Path(__file__).resolve().parents[1]
SHADERS = ROOT / "shaders"
AFFECTED_PROGRAMS = (
    "gbuffers_terrain",
    "gbuffers_terrain_solid",
    "gbuffers_water",
    "gbuffers_entities",
    "gbuffers_textured_lit",
)
PROFILES = ("LITE", "BALANCED", "HIGH", "CINEMATIC", "ADAPTIVE")


def main() -> int:
    validator = shutil.which("glslangValidator")
    if not validator:
        print("FAIL: glslangValidator not found on PATH", file=sys.stderr)
        return 1

    options = read_options(SHADERS)
    profiles = read_profiles(SHADERS)

    assert "AURELIA_HELD_LIGHT" in options.booleans and options.booleans["AURELIA_HELD_LIGHT"], (
        "AURELIA_HELD_LIGHT must be a default-on boolean option"
    )
    assert "AURELIA_HELD_LIGHT_STRENGTH" in options.valued, (
        "AURELIA_HELD_LIGHT_STRENGTH must be a valued slider option"
    )

    for profile in PROFILES:
        assignments = profiles[profile]
        assert "AURELIA_HELD_LIGHT" in assignments, f"{profile} must enable AURELIA_HELD_LIGHT"
        assert any(a.startswith("AURELIA_HELD_LIGHT_STRENGTH=") for a in assignments), (
            f"{profile} must set AURELIA_HELD_LIGHT_STRENGTH"
        )

    props = "\n".join(read_properties(SHADERS))
    assert "AURELIA_LAMP_GLOW AURELIA_HELD_LIGHT AURELIA_HELD_LIGHT_STRENGTH" in props, (
        "AURELIA_HELD_LIGHT and AURELIA_HELD_LIGHT_STRENGTH must sit beside the lamp settings in screen.LIGHTING"
    )

    item_props = (SHADERS / "item.properties").read_text(encoding="utf-8")
    for item in ("torch", "lantern", "glowstone", "lava_bucket", "soul_torch", "sea_lantern", "redstone_torch"):
        assert item in item_props, f"item.properties missing {item}"

    lighting = (SHADERS / "lib/lighting.glsl").read_text(encoding="utf-8")
    for token in (
        "heldBlockLightValue",
        "heldBlockLightValue2",
        "heldItemId",
        "heldItemId2",
        "aureliaBlockLight(",
        "if (heldBlockLightValue <= 0 && heldBlockLightValue2 <= 0) return vec3(0.0);",
    ):
        assert token in lighting, f"lib/lighting.glsl missing expected held-light token: {token}"

    with tempfile.TemporaryDirectory(prefix="aurelia-held-light-") as tmp:
        workdir = Path(tmp)
        expanded = {
            prog: (
                expand(SHADERS / f"{prog}.vsh", SHADERS),
                expand(SHADERS / f"{prog}.fsh", SHADERS),
            )
            for prog in AFFECTED_PROGRAMS
        }

        for profile in PROFILES:
            overrides, undefined, enabled = apply_profile(options, profiles[profile])
            for prog in AFFECTED_PROGRAMS:
                vsrc = apply_defines(expanded[prog][0], overrides, set(undefined), set(enabled))
                fsrc = apply_defines(expanded[prog][1], overrides, set(undefined), set(enabled))
                compile_pair(validator, workdir, f"{profile}-{prog}", vsrc, fsrc)

            # Verify LITE compiles the cheaper single-hand path and all higher
            # profiles compile the full dual-hand path.
            terrain_f = apply_defines(expanded["gbuffers_terrain_solid"][1], overrides, set(undefined), set(enabled))
            pp = preprocess(validator, workdir, f"pp-{profile}", "frag", terrain_f)
            has_dual_hand = "effectivePlaced" in pp
            if profile == "LITE":
                assert not has_dual_hand, "LITE must use the cheaper single-hand held-light path"
            else:
                assert has_dual_hand, f"{profile} should use the full dual-hand held-light path"

        # Verify AURELIA_HELD_LIGHT disabled also compiles cleanly.
        for prog in AFFECTED_PROGRAMS:
            vsrc = apply_defines(expanded[prog][0], {}, {"AURELIA_HELD_LIGHT"}, set())
            fsrc = apply_defines(expanded[prog][1], {}, {"AURELIA_HELD_LIGHT"}, set())
            compile_pair(validator, workdir, f"off-{prog}", vsrc, fsrc)

    print(
        f"PASS: held light compiles across all {len(PROFILES)} profiles (+ off) for "
        f"{len(AFFECTED_PROGRAMS)} programs; LITE uses cheaper path"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
