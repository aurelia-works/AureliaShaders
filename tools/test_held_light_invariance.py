#!/usr/bin/env python3
"""GL regression test: held light is pixel-exact invariant when no light is held,
and illuminates nearby dark cave terrain while keeping distant cave dark.

Imports preview_render so CI skips it (requires an OpenGL context).
Run: tools/.venv/Scripts/python.exe tools/test_held_light_invariance.py
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from preview_held_light import build_cave_scene, render_shot  # noqa: E402
from preview_render import Sky  # noqa: E402
from preview_scene import build_atlas  # noqa: E402


def main() -> int:
    atlas = build_atlas(seed=7)
    cave_batches, cave_cam = build_cave_scene()
    sky = Sky(time=0.75, rain=0.0)

    # 1. Zero-change invariance when no light is held (both BALANCED and LITE).
    for profile in ("BALANCED", "LITE"):
        img_on = render_shot(
            cave_batches, atlas, cave_cam, sky,
            profile=profile, held_light=(0, 0), width=320, height=180, frames=3,
        )
        img_off = render_shot(
            cave_batches, atlas, cave_cam, sky,
            profile=profile, held_light=(0, 0), undef_extra={"AURELIA_HELD_LIGHT"},
            width=320, height=180, frames=3,
        )
        max_diff = int(np.abs(img_on.astype(np.int16) - img_off.astype(np.int16)).max())
        assert max_diff == 0, f"{profile}: held light changed pixels when heldBlockLightValue=0 (max_diff={max_diff})"

    # 2. Holding a torch lights the cave without lighting the far tunnel (>15m).
    img_dark = render_shot(
        cave_batches, atlas, cave_cam, sky,
        profile="BALANCED", held_light=(0, 0), width=320, height=180, frames=4,
    )
    img_torch = render_shot(
        cave_batches, atlas, cave_cam, sky,
        profile="BALANCED", held_light=(14, 0), held_item=(11001, -1),
        width=320, height=180, frames=4,
    )
    dark_mean = float(img_dark[:, :, :3].mean()) / 255.0
    torch_mean = float(img_torch[:, :, :3].mean()) / 255.0
    assert torch_mean > dark_mean + 0.20, f"torch did not brighten dark cave ({dark_mean:.3f} -> {torch_mean:.3f})"

    # Centre-top patch looks straight down the 28m tunnel (beyond 14m reach).
    far_patch = img_torch[45:75, 115:145, :3].astype(np.float32) / 255.0
    assert float(far_patch.mean()) < 0.08, f"far cave beyond torch reach is not dark ({far_patch.mean():.3f})"

    print(
        f"PASS: 0-pixel diff when unheld (BALANCED & LITE); cave mean {dark_mean:.3f} -> {torch_mean:.3f}, "
        f"far tunnel {far_patch.mean():.3f}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
