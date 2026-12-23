#!/usr/bin/env python3
"""Source-contract test for the volumetric clouds (lib/clouds3d.glsl).

Pins three faults seen while building them:

* ray offsets leave hatching and sawtooth edges unless the read-back filter
  gives them all equal say wherever it starts, and four offsets were too few:
  distant clouds split into horizontal slices, sixteen join them up;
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

    # The numbers below repeat the shaders' own lines, so pin those lines first.
    dither = source("prepare2.fsh")
    for line in ("ivec2 cell = ivec2(gl_FragCoord.xy) & 3;", "ivec2 fine = cell & 1;", "ivec2 wide = cell >> 1;",
                 "4 * (fine.x * 2 + (fine.x ^ fine.y)) + wide.x * 2 + (wide.x ^ wide.y)",
                 "(float(order) + 0.5) / 16.0"):
        check(line in dither, f"prepare2.fsh changed its ray offsets; update this test: {line}")
    offset = np.array([[(4 * ((x & 1) * 2 + ((x ^ y) & 1)) + (x >> 1) * 2 + ((x >> 1) ^ (y >> 1)) + 0.5) / 16
                        for x in range(4)] for y in range(4)])
    check(np.allclose(np.sort(offset.ravel()), (np.arange(16) + 0.5) / 16), "the 16 rays must start at 16 even depths")

    deferred = source("deferred.fsh")
    for line in ("vec2 f = fract(texcoord * size);", "vec2 whole = floor(texcoord * size) - 2.0;",
                 "vec2[3](1.0 / (2.0 - f), vec2(2.0), 3.0 + f / (1.0 + f))", "vec2[3](2.0 - f, vec2(1.0), 1.0 + f)",
                 "(whole + 0.5 + vec2(offset[x].x, offset[y].y)) / size", "share[x].x * share[y].y / 16.0"):
        check(line in deferred, f"deferred.fsh changed its cloud filter; update this test: {line}")

    def reach(at):
        """Weight of each texel, one way, for a pixel at texel position `at`."""
        f, whole = at % 1.0, int(np.floor(at)) - 2
        weights = {}
        for tap, share in ((1 / (2 - f), 2 - f), (2.0, 1.0), (3 + f / (1 + f), 1 + f)):
            low = int(np.floor(tap))
            for texel, part in ((low, 1 - (tap - low)), (low + 1, tap - low)):
                weights[whole + texel] = weights.get(whole + texel, 0.0) + share * part / 4
        return weights

    # Wherever the pixel lies, all 16 offsets get equal say and the filter stays centred on it.
    for ay in np.arange(8.0, 12.0, 0.25):
        for ax in np.arange(8.0, 12.0, 0.25):
            wx, wy = reach(ax), reach(ay)
            say = np.zeros((4, 4))
            for y, v in wy.items():
                for x, u in wx.items():
                    say[y % 4, x % 4] += u * v
            check(np.allclose(say, 1 / 16), f"the filter favours some ray offsets at ({ax}, {ay})")
        centre = sum((x + 0.5) * w for x, w in reach(ay).items())
        check(abs(centre - ay) < 1e-9, f"the filter shifts the clouds at {ay}: {centre:.3f}")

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
