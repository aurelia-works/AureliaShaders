#!/usr/bin/env python3
"""Render headless before/after previews for held light across four scenes.

Scenes:
  1. cave        - dark underground stone cavern with pillars, a water pool,
                   and a deep receding tunnel (sky=0, block=0).
  2. night_field - procedural island plateau at midnight (time=0.75).
  3. lit_house   - enclosed wooden/stone room lit by placed glowstone lamps.
  4. nether      - hasCeiling=True, hasSkylight=False, dark crimson cavern.

Also verifies pixel-exact invariance when no light is held (AURELIA_HELD_LIGHT
on vs off with heldBlockLightValue=0, heldBlockLightValue2=0).
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))

from preview import contact_sheet, preset_enabled, presets, write_png  # noqa: E402
from preview_render import Camera, PreviewRenderer, Sky  # noqa: E402
from preview_scene import (  # noqa: E402
    ATLAS_COLS,
    ATLAS_ROWS,
    BRICKS,
    COBBLE,
    GLOWSTONE,
    GRAVEL,
    LOG_SIDE,
    PLANKS,
    STONE,
    TINT_WATER,
    TINT_WHITE,
    WATER,
    Batch,
    _Builder,
    block_id,
    build_atlas,
    load_scene,
)

SHADERS_ROOT = (Path(__file__).resolve().parents[1] / "shaders").resolve()


def _tile_uvs(tile: int) -> np.ndarray:
    col = tile % ATLAS_COLS
    row = tile // ATLAS_COLS
    eps = 0.002
    u0 = col / ATLAS_COLS + eps
    u1 = (col + 1) / ATLAS_COLS - eps
    v0 = row / ATLAS_ROWS + eps
    v1 = (row + 1) / ATLAS_ROWS - eps
    return np.array([[u0, v0], [u1, v0], [u1, v1], [u0, v1]], np.float32)


def _add_box(
    builder: _Builder,
    x0: float,
    y0: float,
    z0: float,
    x1: float,
    y1: float,
    z1: float,
    tile: int,
    tint: np.ndarray = TINT_WHITE,
    light: tuple[float, float] = (0.0, 0.0),
    entity: float = 0.0,
    inward: bool = False,
    ao: float = 1.0,
) -> None:
    """Emit axis-aligned box faces tiled per block (1x1 UV per face unit)."""
    uvs = _tile_uvs(tile)
    ao4 = (ao, ao, ao, ao)
    # Six faces with outward normals and CCW corners from outside.
    faces = [
        ((0, 1, 0), [(x0, y1, z0), (x0, y1, z1), (x1, y1, z1), (x1, y1, z0)]),   # +Y
        ((0, -1, 0), [(x0, y0, z1), (x0, y0, z0), (x1, y0, z0), (x1, y0, z1)]),  # -Y
        ((1, 0, 0), [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)]),   # +X
        ((-1, 0, 0), [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)]),  # -X
        ((0, 0, 1), [(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)]),   # +Z
        ((0, 0, -1), [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)]),  # -Z
    ]
    for normal, corners in faces:
        if inward:
            normal = (-normal[0], -normal[1], -normal[2])
            corners = list(reversed(corners))
        builder.add(corners, normal, uvs, tint, ao4, light, entity)


def _add_tiled_quad(
    builder: _Builder,
    p0: tuple[float, float, float],
    du: tuple[float, float, float],
    dv: tuple[float, float, float],
    nu: int,
    nv: int,
    normal: tuple[float, float, float],
    tile: int,
    tint: np.ndarray = TINT_WHITE,
    light_fn=None,
    entity: float = 0.0,
) -> None:
    """Subdivide a wall/floor/ceiling into 1x1 block quads for real textures & falloff.

    Automatically ensures counter-clockwise winding relative to ``normal`` so
    OpenGL back-face culling never drops floors or ceilings.
    """
    uvs = _tile_uvs(tile)
    p0v = np.asarray(p0, np.float32)
    duv = np.asarray(du, np.float32)
    dvv = np.asarray(dv, np.float32)
    nrm = np.asarray(normal, np.float32)
    flip = float(np.dot(np.cross(duv, dvv), nrm)) < 0.0
    for iu in range(nu):
        for iv in range(nv):
            c00 = p0v + duv * iu + dvv * iv
            c10 = c00 + duv
            c11 = c10 + dvv
            c01 = c00 + dvv
            center = 0.25 * (c00 + c10 + c11 + c01)
            light = light_fn(center) if light_fn is not None else (0.0, 0.0)
            ao = 0.85 if (iu == 0 or iv == 0 or iu == nu - 1 or iv == nv - 1) else 1.0
            corners = [c00, c01, c11, c10] if flip else [c00, c10, c11, c01]
            builder.add(corners, normal, uvs, tint, (ao, ao, ao, ao), light, entity)


def build_cave_scene() -> tuple[dict[str, Batch], Camera]:
    """Dark underground cavern: stone/cobble walls, pillars at 4..20m, water pool."""
    opaque = _Builder()
    water = _Builder()
    # Cavern spans X in [-5, 5], Y in [0, 6], Z in [-2, 28].
    # Recessed water pool on X in [0, 4], Z in [2, 16], bed at Y=-2, surface at Y=-0.15.
    # Left floor (dry stone): X in [-5, 0], Z in [-2, 28], Y=0.
    _add_tiled_quad(opaque, (-5, 0, -2), (1, 0, 0), (0, 0, 1), 5, 30, (0, 1, 0), STONE)
    # Right floor ledge: X in [4, 5], Z in [-2, 28], Y=0.
    _add_tiled_quad(opaque, (4, 0, -2), (1, 0, 0), (0, 0, 1), 1, 30, (0, 1, 0), COBBLE)
    # Floor before/after pool: X in [0, 4], Z in [-2, 2] and [16, 28].
    _add_tiled_quad(opaque, (0, 0, -2), (1, 0, 0), (0, 0, 1), 4, 4, (0, 1, 0), STONE)
    _add_tiled_quad(opaque, (0, 0, 16), (1, 0, 0), (0, 0, 1), 4, 12, (0, 1, 0), STONE)
    # Pool bed and walls: Y=-2, X in [0, 4], Z in [2, 16].
    _add_tiled_quad(opaque, (0, -2, 2), (1, 0, 0), (0, 0, 1), 4, 14, (0, 1, 0), GRAVEL)
    _add_tiled_quad(opaque, (0, -2, 2), (0, 0, 1), (0, 1, 0), 14, 2, (1, 0, 0), COBBLE)
    _add_tiled_quad(opaque, (4, -2, 16), (0, 0, -1), (0, 1, 0), 14, 2, (-1, 0, 0), COBBLE)
    _add_tiled_quad(opaque, (0, -2, 16), (1, 0, 0), (0, 1, 0), 4, 2, (0, 0, -1), COBBLE)
    _add_tiled_quad(opaque, (4, -2, 2), (-1, 0, 0), (0, 1, 0), 4, 2, (0, 0, 1), COBBLE)
    # Water surface (block ID 10010).
    water_id = block_id("water")
    _add_tiled_quad(water, (0, -0.15, 2), (1, 0, 0), (0, 0, 1), 4, 14, (0, 1, 0), WATER, TINT_WATER, entity=water_id)

    # Walls & ceiling (sealed cave, sky=0, block=0).
    _add_tiled_quad(opaque, (-5, 0, 28), (0, 0, -1), (0, 1, 0), 30, 6, (1, 0, 0), STONE)
    _add_tiled_quad(opaque, (5, 0, -2), (0, 0, 1), (0, 1, 0), 30, 6, (-1, 0, 0), STONE)
    _add_tiled_quad(opaque, (-5, 6, 28), (1, 0, 0), (0, 0, -1), 10, 30, (0, -1, 0), COBBLE)
    _add_tiled_quad(opaque, (5, 0, 28), (-1, 0, 0), (0, 1, 0), 10, 6, (0, 0, -1), STONE)
    _add_tiled_quad(opaque, (-5, 0, -2), (1, 0, 0), (0, 1, 0), 10, 6, (0, 0, 1), STONE)

    # Stone/cobble columns & ledges at escalating distances (3.5, 6.5, 10.5, 14.5, 20.0)
    # to show facing shading, falloff over real range, and dark far cave beyond reach.
    _add_box(opaque, -4.5, 0, 3.5, -2.5, 4.0, 5.0, COBBLE)
    _add_box(opaque, -3.5, 0, 7.5, -1.5, 5.5, 9.0, STONE)
    _add_box(opaque, 3.0, 0, 11.0, 4.8, 5.0, 12.5, COBBLE)
    _add_box(opaque, -4.0, 0, 14.5, -2.0, 5.5, 16.0, STONE)
    _add_box(opaque, -1.0, 0, 20.5, 1.5, 5.5, 22.0, COBBLE)
    # A small ore/metal block on the left floor at 4.5m to test glossy/metal sheen.
    _add_box(opaque, -2.2, 0, 4.5, -1.2, 1.0, 5.5, STONE, entity=block_id("iron_block"))

    batches = {"opaque": opaque.finish(), "cutout": Batch(), "water": water.finish()}
    camera = Camera(eye=(-0.8, 1.8, 0.2), yaw=0.06, pitch=-0.08, fov=72.0)
    return batches, camera


def build_lit_house_scene() -> tuple[dict[str, Batch], Camera]:
    """Warm enclosed room lit by two placed glowstone lamps (high placed block light)."""
    opaque = _Builder()
    lamps = [np.array([-2.5, 3.5, 4.5], np.float32), np.array([2.5, 3.5, 8.5], np.float32)]

    def room_light(pos: np.ndarray) -> tuple[float, float]:
        best = 0.0
        for lp in lamps:
            d = float(np.linalg.norm(pos - lp))
            best = max(best, max(0.0, (15.0 - d) / 15.0))
        return (best, 0.0)

    # Room X in [-5, 5], Y in [0, 5], Z in [-2, 12].
    _add_tiled_quad(opaque, (-5, 0, -2), (1, 0, 0), (0, 0, 1), 10, 14, (0, 1, 0), PLANKS, light_fn=room_light)
    _add_tiled_quad(opaque, (-5, 5, 12), (1, 0, 0), (0, 0, -1), 10, 14, (0, -1, 0), PLANKS, light_fn=room_light)
    _add_tiled_quad(opaque, (-5, 0, 12), (0, 0, -1), (0, 1, 0), 14, 5, (1, 0, 0), BRICKS, light_fn=room_light)
    _add_tiled_quad(opaque, (5, 0, -2), (0, 0, 1), (0, 1, 0), 14, 5, (-1, 0, 0), BRICKS, light_fn=room_light)
    _add_tiled_quad(opaque, (5, 0, 12), (-1, 0, 0), (0, 1, 0), 10, 5, (0, 0, -1), PLANKS, light_fn=room_light)
    _add_tiled_quad(opaque, (-5, 0, -2), (1, 0, 0), (0, 1, 0), 10, 5, (0, 0, 1), PLANKS, light_fn=room_light)

    # Support pillars and table.
    _add_box(opaque, -4.8, 0, 4.0, -3.8, 5.0, 5.0, LOG_SIDE, light=room_light(np.array([-4.0, 2.0, 4.5])))
    _add_box(opaque, 3.8, 0, 8.0, 4.8, 5.0, 9.0, LOG_SIDE, light=room_light(np.array([4.0, 2.0, 8.5])))
    _add_box(opaque, -1.0, 0, 5.5, 1.0, 1.0, 7.0, PLANKS, light=room_light(np.array([0.0, 1.0, 6.2])))

    # Placed glowstone lamps (emissive block ID 10020).
    glow_id = block_id("glowstone")
    for lp in lamps:
        _add_box(
            opaque,
            lp[0] - 0.5, lp[1] - 0.5, lp[2] - 0.5,
            lp[0] + 0.5, lp[1] + 0.5, lp[2] + 0.5,
            GLOWSTONE, light=(1.0, 0.0), entity=glow_id,
        )

    batches = {"opaque": opaque.finish(), "cutout": Batch(), "water": Batch()}
    camera = Camera(eye=(0.0, 1.8, 0.2), yaw=0.0, pitch=-0.04, fov=72.0)
    return batches, camera


def build_nether_scene() -> tuple[dict[str, Batch], Camera]:
    """Nether cavern: dark netherrack-tinted stone, fortress brick pillars, distant lava."""
    opaque = _Builder()
    netherrack_tint = np.array([0.52, 0.22, 0.20], np.float32)
    brick_tint = np.array([0.36, 0.16, 0.18], np.float32)

    # Wide Nether cavern X in [-10, 10], Y in [0, 9], Z in [-3, 28].
    _add_tiled_quad(opaque, (-10, 0, -3), (1, 0, 0), (0, 0, 1), 20, 31, (0, 1, 0), COBBLE, netherrack_tint)
    _add_tiled_quad(opaque, (-10, 9, 28), (1, 0, 0), (0, 0, -1), 20, 31, (0, -1, 0), COBBLE, netherrack_tint)
    _add_tiled_quad(opaque, (-10, 0, 28), (0, 0, -1), (0, 1, 0), 31, 9, (1, 0, 0), STONE, netherrack_tint)
    _add_tiled_quad(opaque, (10, 0, -3), (0, 0, 1), (0, 1, 0), 31, 9, (-1, 0, 0), STONE, netherrack_tint)
    _add_tiled_quad(opaque, (10, 0, 28), (-1, 0, 0), (0, 1, 0), 20, 9, (0, 0, -1), STONE, netherrack_tint)

    # Nether fortress brick pillars & arch at 4.5m, 9m, 16m.
    _add_box(opaque, -4.5, 0, 4.5, -2.5, 9.0, 6.5, BRICKS, brick_tint)
    _add_box(opaque, 2.5, 0, 5.5, 4.5, 9.0, 7.5, BRICKS, brick_tint)
    _add_box(opaque, -1.5, 0, 10.5, 1.0, 5.0, 12.5, COBBLE, netherrack_tint)
    _add_box(opaque, -5.0, 0, 17.0, -3.0, 9.0, 19.0, BRICKS, brick_tint)
    _add_box(opaque, 3.0, 0, 17.0, 5.0, 9.0, 19.0, BRICKS, brick_tint)
    # Distant glowstone cluster on the far wall (24m away) for scale.
    glow_id = block_id("glowstone")
    _add_box(opaque, -1.0, 5.0, 25.0, 1.0, 7.0, 27.0, GLOWSTONE, light=(1.0, 0.0), entity=glow_id)

    batches = {"opaque": opaque.finish(), "cutout": Batch(), "water": Batch()}
    camera = Camera(eye=(0.0, 2.0, 0.0), yaw=0.0, pitch=-0.04, fov=72.0)
    return batches, camera


def render_shot(
    batches: dict[str, Batch],
    atlas: np.ndarray,
    camera: Camera,
    sky: Sky,
    profile: str = "BALANCED",
    held_light: tuple[int, int] = (0, 0),
    held_item: tuple[int, int] = (-1, -1),
    has_ceiling: bool = False,
    has_skylight: bool = True,
    nether_fog: bool = False,
    undef_extra: set[str] | None = None,
    width: int = 640,
    height: int = 360,
    frames: int = 6,
) -> np.ndarray:
    overrides, undefined = presets(SHADERS_ROOT, profile)
    enabled = preset_enabled(SHADERS_ROOT, profile)
    if undef_extra:
        undefined = set(undefined) | set(undef_extra)
        enabled = set(enabled) - set(undef_extra)
    renderer = PreviewRenderer(
        SHADERS_ROOT,
        width=width,
        height=height,
        overrides=overrides,
        undefined=undefined,
        enabled=enabled,
        held_light=held_light,
        held_item=held_item,
        has_ceiling=has_ceiling,
        has_skylight=has_skylight,
    )
    if nether_fog:
        orig = renderer._common_uniforms

        def patched(cam, sk, adapt):
            u = orig(cam, sk, adapt)
            u["fogColor"] = np.array([0.20, 0.05, 0.03], np.float32)
            u["skyColor"] = np.array([0.20, 0.05, 0.03], np.float32)
            return u

        renderer._common_uniforms = patched
    try:
        image = None
        for _ in range(max(1, frames)):
            image, _ = renderer.render(batches, atlas, camera, sky, draw_sky=not has_ceiling)
        assert image is not None
        return image
    finally:
        renderer.close()


def _stats(label: str, img: np.ndarray) -> None:
    rgb = img[:, :, :3].astype(np.float32) / 255.0
    luma = rgb @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    print(f"  {label:24s} mean={luma.mean():.3f}  p95={np.percentile(luma, 95):.3f}  max={luma.max():.3f}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=Path("preview/held-light"))
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--height", type=int, default=360)
    parser.add_argument("--frames", type=int, default=6)
    args = parser.parse_args()

    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    atlas = build_atlas(seed=7)

    cave_batches, cave_cam = build_cave_scene()
    house_batches, house_cam = build_lit_house_scene()
    nether_batches, nether_cam = build_nether_scene()
    island_atlas, island_world, island_batches = load_scene(seed=11, atlas_seed=7)
    # Night field: standing at player eye height (~1.6 blocks above terrain) looking across grass & trees.
    gx, gz = -18, -18
    ground_y = float(island_world.surface_y(gx, gz)) if hasattr(island_world, "surface_y") else 22.0
    night_cam = Camera(eye=(float(gx), ground_y + 1.8, float(gz)), yaw=np.pi * 0.25, pitch=-0.12, fov=72.0)

    night_sky = Sky(time=0.75, rain=0.0)
    day_sky = Sky(time=0.25, rain=0.0)

    print("1) Checking zero-change invariance when no light is held ...")
    cave_on_zero = render_shot(cave_batches, atlas, cave_cam, night_sky, held_light=(0, 0), width=args.width, height=args.height, frames=args.frames)
    cave_off_zero = render_shot(cave_batches, atlas, cave_cam, night_sky, held_light=(0, 0), undef_extra={"AURELIA_HELD_LIGHT"}, width=args.width, height=args.height, frames=args.frames)
    diff_cave = int(np.abs(cave_on_zero.astype(np.int16) - cave_off_zero.astype(np.int16)).max())

    field_on_zero = render_shot(island_batches, island_atlas, night_cam, night_sky, held_light=(0, 0), width=args.width, height=args.height, frames=args.frames)
    field_off_zero = render_shot(island_batches, island_atlas, night_cam, night_sky, held_light=(0, 0), undef_extra={"AURELIA_HELD_LIGHT"}, width=args.width, height=args.height, frames=args.frames)
    diff_field = int(np.abs(field_on_zero.astype(np.int16) - field_off_zero.astype(np.int16)).max())
    print(f"  invariance max pixel diff: cave={diff_cave}, night_field={diff_field}")
    if diff_cave != 0 or diff_field != 0:
        print("FAIL: held-light changed pixels when no light was held!", file=sys.stderr)
        return 1

    print("2) Rendering before/after shots for 4 scenes ...")
    cave_before = cave_on_zero
    cave_torch = render_shot(cave_batches, atlas, cave_cam, night_sky, held_light=(14, 0), held_item=(11001, -1), width=args.width, height=args.height, frames=args.frames)
    cave_soul = render_shot(cave_batches, atlas, cave_cam, night_sky, held_light=(10, 0), held_item=(11004, -1), width=args.width, height=args.height, frames=args.frames)
    cave_lava = render_shot(cave_batches, atlas, cave_cam, night_sky, held_light=(15, 0), held_item=(11002, -1), width=args.width, height=args.height, frames=args.frames)
    cave_lite = render_shot(cave_batches, atlas, cave_cam, night_sky, profile="LITE", held_light=(14, 0), held_item=(11001, -1), width=args.width, height=args.height, frames=args.frames)

    field_before = field_on_zero
    field_torch = render_shot(island_batches, island_atlas, night_cam, night_sky, held_light=(14, 0), held_item=(11001, -1), width=args.width, height=args.height, frames=args.frames)

    house_before = render_shot(house_batches, atlas, house_cam, night_sky, held_light=(0, 0), width=args.width, height=args.height, frames=args.frames)
    house_torch = render_shot(house_batches, atlas, house_cam, night_sky, held_light=(14, 0), held_item=(11001, -1), width=args.width, height=args.height, frames=args.frames)

    nether_before = render_shot(nether_batches, atlas, nether_cam, day_sky, held_light=(0, 0), has_ceiling=True, has_skylight=False, nether_fog=True, width=args.width, height=args.height, frames=args.frames)
    nether_torch = render_shot(nether_batches, atlas, nether_cam, day_sky, held_light=(14, 0), held_item=(11001, -1), has_ceiling=True, has_skylight=False, nether_fog=True, width=args.width, height=args.height, frames=args.frames)

    shots = {
        "cave-before.png": cave_before,
        "cave-torch.png": cave_torch,
        "cave-soul-torch.png": cave_soul,
        "cave-lava.png": cave_lava,
        "cave-lite-torch.png": cave_lite,
        "night-field-before.png": field_before,
        "night-field-torch.png": field_torch,
        "lit-house-before.png": house_before,
        "lit-house-torch.png": house_torch,
        "nether-before.png": nether_before,
        "nether-torch.png": nether_torch,
    }
    for name, img in shots.items():
        write_png(out / name, img)
        _stats(name, img)

    sheet_4 = contact_sheet([
        ("cave_before", cave_before), ("cave_torch", cave_torch),
        ("field_before", field_before), ("field_torch", field_torch),
        ("house_before", house_before), ("house_torch", house_torch),
        ("nether_before", nether_before), ("nether_torch", nether_torch),
    ], columns=2)
    write_png(out / "compare-4scenes.png", sheet_4)

    sheet_items = contact_sheet([
        ("cave_torch", cave_torch), ("cave_soul", cave_soul),
        ("cave_lava", cave_lava), ("cave_lite", cave_lite),
    ], columns=2)
    write_png(out / "compare-cave-items.png", sheet_items)
    print(f"wrote {len(shots) + 2} images to {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
