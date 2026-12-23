#!/usr/bin/env python3
"""Source-contract tests for the railway blocks and the night balance of 2.0.

Defects guarded:

* block.properties named no Aurelia Transit Railway or MTR block, so station
  lamps lit the floor but were dull grey themselves, and glass roofs were
  shaded as rough stone.
* A block listed under two IDs takes whichever Iris reads last, silently.
* Lamp light fell off with the inverse square of the distance alone and stood
  about 240:1 over moonlight, so halls and streets were white dots on black.
  The launch film's ratio is about 20:1 with a broad pool.
"""

from __future__ import annotations

import re
import sys
from collections import Counter
from pathlib import Path

SHADERS = Path(__file__).resolve().parents[1] / "shaders"
ATR = "aurelia_transit_architecture:"


def groups() -> dict[int, list[str]]:
    text = re.sub(r"\\\r?\n", " ", (SHADERS / "block.properties").read_text(encoding="utf-8"))
    return {int(i): names.split() for i, names in re.findall(r"^block\.(\d+)=(.*)$", text, re.M)}


def constant(file: str, name: str) -> float:
    text = (SHADERS / file).read_text(encoding="utf-8")
    return float(re.search(rf"const float\s+{name}\s*=\s*(-?[0-9.]+)", text).group(1))


def falloff(level: float) -> float:
    """lib/lighting.glsl aureliaBlockFalloff, and proof that it is still that."""
    text = (SHADERS / "lib/lighting.glsl").read_text(encoding="utf-8")
    assert "return level * (0.85 * level * level + 0.05) + 0.55 / (distance * distance);" in text, "falloff changed: update this test"
    distance = 15.0 * (1.0 - level) + 1.0
    return level * (0.85 * level * level + 0.05) + 0.55 / (distance * distance)


def main() -> int:
    failures: list[str] = []

    def check(ok: bool, message: str) -> None:
        if not ok:
            failures.append(message)

    ids = groups()
    expected = {
        10023: [ATR + "platform_lamp", ATR + "hall_pendant_lamp", ATR + "canopy_light", "mtr:ceiling_light", "stratos:lighting_lantern"],
        10024: [ATR + "departures_board", ATR + "platform_pids", ATR + "next_train_display", "mtr:pids_1", "mtr:signal_light_1"],
        10025: [ATR + "exit_sign", ATR + "underground_station_sign", "mtr:railway_sign_3_odd"],
        10011: [ATR + "clear_float_glass", ATR + "hamburg_glass_roof", ATR + "curtain_wall_glass", "white_stained_glass"],
        10034: [ATR + "roof_truss", ATR + "steel_column_round", "mtr:metal"],
        10031: [ATR + "metro_terrazzo_floor", "mtr:marble_blue", "polished_andesite"],
        10032: [ATR + "platform_paving_light", "mtr:platform", "white_concrete"],
    }
    for number, names in expected.items():
        for name in names:
            check(name in ids.get(number, []), f"{name} is not in block.{number}")

    whole = Counter(name for names in ids.values() for name in names)
    check(not [n for n, c in whole.items() if c > 1], f"listed twice: {[n for n, c in whole.items() if c > 1]}")

    materials = (SHADERS / "lib/materials.glsl").read_text(encoding="utf-8")
    for number in ids:
        if number != 10010:  # water has its own shading in gbuffers_water
            check(f"id == {number}" in materials, f"block.{number} has no material in lib/materials.glsl")

    lamp = constant("lib/lighting.glsl", "AURELIA_BLOCK_LIGHT")
    moon = constant("lib/atmosphere.glsl", "AURELIA_MOON_IRRADIANCE")
    ratio = lamp * falloff(1.0) / moon
    check(10.0 <= ratio <= 60.0, f"lamp to moonlight ratio is {ratio:.0f}:1, not a film night")
    check(falloff(10 / 15) > 0.25 * falloff(14 / 15), "lamp light dies within a few blocks")
    levels = [falloff(i / 15) for i in range(16)]
    check(levels == sorted(levels), "lamp light does not grow with the light level")

    for failure in failures:
        print(f"FAIL: {failure}")
    if not failures:
        print(f"PASS: {sum(len(n) for n in ids.values())} blocks in {len(ids)} groups, lamp:moon {ratio:.0f}:1")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
