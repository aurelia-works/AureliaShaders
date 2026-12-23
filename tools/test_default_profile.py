"""A fresh install, with no profile chosen, must be the Balanced profile.

Iris starts from the #defines in lib/options.glsl. When they drift from
profile.BALANCED the menu shows "Custom" and nobody plays what was measured.
"""

import re
import sys
from pathlib import Path

SHADERS = Path(__file__).parent.parent / "shaders"


def main() -> int:
    options = (SHADERS / "lib/options.glsl").read_text(encoding="utf-8")
    properties = (SHADERS / "shaders.properties").read_text(encoding="utf-8")
    settings = re.search(r"^profile\.BALANCED\s*=\s*(.*)$", properties, re.M).group(1).split()
    drift = []
    for setting in settings:
        name, _, value = setting.lstrip("!").partition("=")
        define = re.search(rf"^[ \t]*(//)?[ \t]*#define[ \t]+{name}\b[ \t]*(\S*)", options, re.M)
        if define is None:
            drift.append(f"{name} is not in options.glsl")
        elif value:
            if float(define[2]) != float(value):
                drift.append(f"{name}: default {define[2]}, Balanced {value}")
        elif (define[1] is None) != (not setting.startswith("!")):
            drift.append(f"{name}: default {'on' if define[1] is None else 'off'}, Balanced the opposite")
    for line in drift:
        print(f"FAIL: {line}")
    if not drift:
        print(f"PASS: all {len(settings)} defaults match Balanced")
    return 1 if drift else 0


if __name__ == "__main__":
    sys.exit(main())
