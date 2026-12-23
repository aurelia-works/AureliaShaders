#!/usr/bin/env python3
"""Source-contract test for the volumetric clouds (lib/clouds3d.glsl).

Pins three faults seen while building them:

* the 2x2 ray offsets left hatching and sawtooth edges until the read-back
  filter gave all four equal say wherever it starts;
* a march that stops at 2% let the moon and the stars shine through solid
  cloud, and so did fading distant cloud into transparency;
* relief lighting must not move the shadow receiver: the shadow map is offset
  along the flat face, or every bump gets its own acne.
"""

import re
import sys
from pathlib import Path

import numpy as np

SHADERS = Path(__file__).resolve().parents[1] / "shaders"


def source(name):
    return re.sub(r"//[^\n]*", "", (SHADERS / name).read_text(encoding="utf-8"))


def main() -> int:
    failures = []

    def check(ok, message):
        if not ok:
            failures.append(message)

    deferred = source("deferred.fsh")
    check("(2 - abs(x)) * (2 - abs(y))" in deferred, "deferred.fsh changed its cloud filter; update this test")
    weights = np.array([[(2 - abs(x)) * (2 - abs(y)) / 16 for x in (-1, 0, 1)] for y in (-1, 0, 1)])
    dither = source("prepare2.fsh")
    check("cell.x * 2 + (cell.x ^ cell.y)" in dither, "prepare2.fsh changed its ray offsets; update this test")
    offset = np.array([[(x * 2 + (x ^ y) + 0.5) / 4 for x in (0, 1)] for y in (0, 1)])
    check(sorted(offset.ravel()) == [0.125, 0.375, 0.625, 0.875], "the four rays must start at four even depths")
    for sy in (0, 1):
        for sx in (0, 1):
            mean = sum(weights[y, x] * offset[(sy + y) % 2, (sx + x) % 2] for y in range(3) for x in range(3))
            check(abs(mean - 0.5) < 1e-9, f"the filter favours some ray offsets at ({sx}, {sy}): {mean:.3f}")

    march = source("lib/clouds3d.glsl")
    stop = re.search(r"if \(through < ([\d.]+)\) break;", march)
    floor = re.search(r"through = max\(through - ([\d.]+), 0\.0\)", march)
    check(stop and floor and float(floor[1]) >= float(stop[1]), "solid cloud must let nothing through")
    check(re.search(r"return vec4\(mix\(haze, glow, seen\), through\);", march) is not None,
          "distance must fade a cloud into the sky's colour, not into transparency")

    terrain = source("lib/terrain_fragment.glsl")
    check("aureliaShade(albedo, lit, normal," in terrain, "terrain must pass the flat face beside the relief normal")
    check("aureliaEncodeGbuffer(normal," in terrain, "the G-buffer must keep the flat face")
    check("aureliaShadowTerms(playerPosition, face," in source("lib/lighting.glsl"),
          "the shadow receiver must use the flat face")

    for failure in failures:
        print("FAIL:", failure)
    if not failures:
        print("PASS: cloud dither cancels, solid cloud is opaque, relief leaves shadows alone")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
