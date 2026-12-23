"""Regression test: exposure metering and light shafts stay steady.

Both faults were seen in game, in a station hall under a glazed roof:
- 96 metering taps let thin glazing bars slide on and off them as the camera
  moved, and the brightness of the whole picture trembled;
- shaft rays that sharpened contrast before the neighbouring rays were averaged
  turned the same bars into blotches on the ceiling. The sixteen ray offsets
  have to be averaged first, each exactly once, wherever the filter starts.

Run: python tools/test_air_and_exposure.py
"""

import re
from pathlib import Path

import numpy as np

SHADERS = Path(__file__).resolve().parent.parent / "shaders"


def source(name):
    return re.sub(r"//[^\n]*", "", (SHADERS / name).read_text(encoding="utf-8"))


def metering_wobble(u, v):
    """Spread of the metered log brightness while a 9-pixel grid slides by."""
    x, y = (u * 1920).astype(int), (v * 1080).astype(int)
    metered = []
    for shift in np.linspace(0, 27, 28):
        bar = (((x + shift) % 9) < 2) | (((y + shift * 0.6) % 9) < 2)
        metered.append(np.where(bar, -5.0, 2.0).mean())
    return float(np.ptp(metered))


def main():
    meter = source("composite1.fsh")
    count = int(re.search(r"i < (\d+);", meter).group(1))
    a, b = map(float, re.search(r"float\(i\) \* vec2\(([\d.]+), ([\d.]+)\)", meter).groups())
    i = np.arange(count)
    wobble = metering_wobble((0.5 + i * a) % 1, (0.5 + i * b) % 1)
    assert wobble < 0.35, f"metering wobbles by {wobble:.2f} EV under glazing"
    gx, gy = np.meshgrid((np.arange(12) + 0.5) / 12, (np.arange(8) + 0.5) / 8)
    before = metering_wobble(gx.ravel(), gy.ravel())
    assert before > 1.0, "the check no longer sees the original fault"

    gather = source("composite2.fsh")
    step = int(re.search(r"ivec2\(x, y\) \* (\d+) \+ 1", gather).group(1))
    for start in range(4):
        met = {(start + i * step) % 4 for i in range(-2, 2)}
        assert met == {0, 1, 2, 3}, f"a filter step of {step} skips ray offsets"
    assert gather.index("litTotal +=") < gather.index("* lit * smoothstep("), \
        "contrast must follow the averaging"
    assert "lit * smoothstep(" not in source("lib/air.glsl"), "contrast on single rays makes blotches"
    print(f"PASS: metering wobble {wobble:.2f} EV (was {before:.2f}); shaft filter meets all 16 offsets")


if __name__ == "__main__":
    main()
