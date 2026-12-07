#!/usr/bin/env python3
"""Generate deterministic 1024x1024 opaque RGB AppIcon assets for iOS and watchOS.

Uses only the Python standard library (zlib, struct, math, json, pathlib).
Produces PNG color type 2 (RGB, 8-bit, no alpha channel) compatible with
Xcode 15/16 actool and App Store validation rules.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
import zlib
from pathlib import Path

SIZE = 1024
HALF = SIZE / 2.0
REPO_ROOT = Path(__file__).resolve().parent.parent

IOS_ASSETS_DIR = REPO_ROOT / "Apps" / "iOS" / "Resources" / "Assets.xcassets"
WATCH_ASSETS_DIR = REPO_ROOT / "Apps" / "Watch" / "Resources" / "Assets.xcassets"


def _clamp_u8(value: float) -> int:
    if value <= 0.0:
        return 0
    if value >= 255.0:
        return 255
    return int(value + 0.5)


def _smoothstep(edge0: float, edge1: float, x: float) -> float:
    if x <= edge0:
        return 0.0
    if x >= edge1:
        return 1.0
    t = (x - edge0) / (edge1 - edge0)
    return t * t * (3.0 - 2.0 * t)


def _dist_point_to_segment(
    px: float,
    py: float,
    ax: float,
    ay: float,
    bx: float,
    by: float,
) -> tuple[float, float]:
    """Return (euclidean distance to segment AB, normalized t in [0, 1])."""
    vx = bx - ax
    vy = by - ay
    wx = px - ax
    wy = py - ay
    seg_len_sq = vx * vx + vy * vy
    if seg_len_sq <= 1e-9:
        return math.hypot(wx, wy), 0.0
    t = (wx * vx + wy * vy) / seg_len_sq
    if t < 0.0:
        t = 0.0
    elif t > 1.0:
        t = 1.0
    dx = px - (ax + t * vx)
    dy = py - (ay + t * vy)
    return math.hypot(dx, dy), t


def _png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def _encode_rgb_png(width: int, height: int, rgb_rows: list[bytes]) -> bytes:
    """Encode raw RGB rows (each prefixed with PNG filter 0) into deterministic PNG bytes."""
    raw = b"".join(b"\x00" + row for row in rgb_rows)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    compressed = zlib.compress(raw, level=9)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", compressed)
        + _png_chunk(b"IEND", b"")
    )


def _render_icon_rgb_rows(size: int = SIZE) -> list[bytes]:
    """Render an opaque 1024x1024 deep-navy & gold global market watch dial."""
    cx = size * 0.5
    cy = size * 0.5
    inv_max_r = 1.0 / (size * 0.72)

    # Precompute 12 major timezone markers and 60 minute ticks as segment specs:
    # (ax, ay, bx, by, half_width, color_rgb, bbox)
    ticks: list[tuple[float, float, float, float, float, tuple[float, float, float], tuple[int, int, int, int]]] = []
    for idx in range(60):
        angle = (idx / 60.0) * 2.0 * math.pi - math.pi * 0.5
        cos_a = math.cos(angle)
        sin_a = math.sin(angle)
        is_hour = idx % 5 == 0
        is_cardinal = idx % 15 == 0
        r_outer = 358.0
        if is_cardinal:
            r_inner = 304.0
            half_w = 5.5
            col = (246.0, 214.0, 128.0)
        elif is_hour:
            r_inner = 318.0
            half_w = 3.6
            col = (218.0, 180.0, 92.0)
        else:
            r_inner = 340.0
            half_w = 1.5
            col = (118.0, 146.0, 188.0)
        ax = cx + r_inner * cos_a
        ay = cy + r_inner * sin_a
        bx = cx + r_outer * cos_a
        by = cy + r_outer * sin_a
        pad = half_w + 2.5
        bbox = (
            max(0, int(min(ax, bx) - pad)),
            max(0, int(min(ay, by) - pad)),
            min(size - 1, int(max(ax, bx) + pad)),
            min(size - 1, int(max(ay, by) + pad)),
        )
        ticks.append((ax, ay, bx, by, half_w, col, bbox))

    # Subtle upward market pulse polyline inside the lower dial face.
    pulse_pts = [
        (cx - 175.0, cy + 128.0),
        (cx - 102.0, cy + 92.0),
        (cx - 44.0, cy + 114.0),
        (cx + 28.0, cy + 52.0),
        (cx + 96.0, cy + 72.0),
        (cx + 178.0, cy - 8.0),
    ]
    pulse_segs: list[tuple[float, float, float, float, tuple[int, int, int, int]]] = []
    for (ax, ay), (bx, by) in zip(pulse_pts, pulse_pts[1:]):
        pad = 10.0
        pulse_segs.append(
            (
                ax,
                ay,
                bx,
                by,
                (
                    max(0, int(min(ax, bx) - pad)),
                    max(0, int(min(ay, by) - pad)),
                    min(size - 1, int(max(ax, bx) + pad)),
                    min(size - 1, int(max(ay, by) + pad)),
                ),
            )
        )

    # Classic 10:10 watch hands (angle in radians from 12 o'clock clockwise).
    hour_angle = ((10.0 + 10.0 / 60.0) / 12.0) * 2.0 * math.pi - math.pi * 0.5
    min_angle = (10.0 / 60.0) * 2.0 * math.pi - math.pi * 0.5
    sec_angle = (37.0 / 60.0) * 2.0 * math.pi - math.pi * 0.5

    hour_hand = (
        cx - 26.0 * math.cos(hour_angle),
        cy - 26.0 * math.sin(hour_angle),
        cx + 205.0 * math.cos(hour_angle),
        cy + 205.0 * math.sin(hour_angle),
    )
    min_hand = (
        cx - 34.0 * math.cos(min_angle),
        cy - 34.0 * math.sin(min_angle),
        cx + 292.0 * math.cos(min_angle),
        cy + 292.0 * math.sin(min_angle),
    )
    sec_hand = (
        cx - 56.0 * math.cos(sec_angle),
        cy - 56.0 * math.sin(sec_angle),
        cx + 318.0 * math.cos(sec_angle),
        cy + 318.0 * math.sin(sec_angle),
    )

    # Five global market relay arcs on the outer bezel track (degrees around center).
    # Each tuple: (start_deg, end_deg, color_rgb)
    relay_arcs = [
        (-86.0, -24.0, (56.0, 189.0, 248.0)),   # Tokyo / Seoul Asia early
        (-16.0, 52.0, (244.0, 196.0, 78.0)),    # Shanghai / Hong Kong
        (60.0, 128.0, (52.0, 211.0, 153.0)),    # Transition / Europe bridge
        (136.0, 212.0, (251.0, 191.0, 36.0)),   # US Regular & Extended
        (220.0, 266.0, (99.0, 102.0, 241.0)),   # Overnight / Pacific relay
    ]

    rows: list[bytes] = []
    # Keep hot-path locals bound outside loops for fast pure-Python rendering.
    hypot = math.hypot
    atan2 = math.atan2
    pi = math.pi
    deg_factor = 180.0 / pi

    for y in range(size):
        dy = y - cy
        row = bytearray(size * 3)
        # Filter active tick/pulse segments for this scanline.
        row_ticks = [t for t in ticks if t[6][1] <= y <= t[6][3]]
        row_pulse = [p for p in pulse_segs if p[4][1] <= y <= p[4][3]]

        for x in range(size):
            dx = x - cx
            r = hypot(dx, dy)

            # 1. Deep ocean navy radial background gradient with subtle top sheen.
            t_bg = min(1.0, r * inv_max_r)
            top_sheen = max(0.0, (cy - y) / size) * 0.18
            bg_r = 10.0 + (1.0 - t_bg) * 14.0 + top_sheen * 18.0
            bg_g = 26.0 + (1.0 - t_bg) * 34.0 + top_sheen * 34.0
            bg_b = 58.0 + (1.0 - t_bg) * 62.0 + top_sheen * 48.0

            red, green, blue = bg_r, bg_g, bg_b

            # 2. Inner dial dark sapphire disc (r <= 372).
            if r < 375.0:
                disc_alpha = 1.0 - _smoothstep(371.0, 374.0, r)
                inner_t = min(1.0, r / 372.0)
                d_r = 7.0 + (1.0 - inner_t) * 10.0
                d_g = 19.0 + (1.0 - inner_t) * 26.0
                d_b = 45.0 + (1.0 - inner_t) * 52.0
                red = red * (1.0 - disc_alpha) + d_r * disc_alpha
                green = green * (1.0 - disc_alpha) + d_g * disc_alpha
                blue = blue * (1.0 - disc_alpha) + d_b * disc_alpha

            # 3. Subtle concentric latitude rings on the dial face.
            for ring_r, ring_alpha in ((148.0, 0.20), (242.0, 0.24), (292.0, 0.28)):
                ring_d = abs(r - ring_r)
                if ring_d < 2.2:
                    a = ring_alpha * (1.0 - _smoothstep(0.5, 2.2, ring_d))
                    red = red * (1.0 - a) + 96.0 * a
                    green = green * (1.0 - a) + 150.0 * a
                    blue = blue * (1.0 - a) + 218.0 * a

            # 4. Five global timezone relay arcs on track r in [378, 392].
            if 376.0 <= r <= 394.0:
                track_a = (1.0 - _smoothstep(389.0, 393.0, r)) * _smoothstep(377.0, 381.0, r)
                if track_a > 0.0:
                    deg = atan2(dy, dx) * deg_factor
                    if deg < -90.0:
                        deg += 360.0
                    for start_deg, end_deg, arc_col in relay_arcs:
                        if start_deg <= deg <= end_deg:
                            edge = min(deg - start_deg, end_deg - deg)
                            a = track_a * _smoothstep(0.0, 2.2, edge) * 0.92
                            red = red * (1.0 - a) + arc_col[0] * a
                            green = green * (1.0 - a) + arc_col[1] * a
                            blue = blue * (1.0 - a) + arc_col[2] * a
                            break

            # 5. Outer metallic gold bezel ring (r in [398, 420]).
            if 395.0 <= r <= 423.0:
                bezel_a = (1.0 - _smoothstep(417.0, 421.5, r)) * _smoothstep(396.5, 401.0, r)
                if bezel_a > 0.0:
                    # Subtle directional highlight on gold bezel.
                    shine = 0.5 + 0.5 * ((-dx - dy) / max(1.0, r * 1.414))
                    g_r = 186.0 + 62.0 * shine
                    g_g = 144.0 + 68.0 * shine
                    g_b = 58.0 + 52.0 * shine
                    red = red * (1.0 - bezel_a) + g_r * bezel_a
                    green = green * (1.0 - bezel_a) + g_g * bezel_a
                    blue = blue * (1.0 - bezel_a) + g_b * bezel_a

            # 6. Minute & hour/timezone ticks.
            for ax, ay, bx, by, half_w, col, bbox in row_ticks:
                if bbox[0] <= x <= bbox[2]:
                    dist, _ = _dist_point_to_segment(x, y, ax, ay, bx, by)
                    if dist <= half_w + 1.5:
                        a = 1.0 - _smoothstep(half_w - 0.8, half_w + 1.2, dist)
                        red = red * (1.0 - a) + col[0] * a
                        green = green * (1.0 - a) + col[1] * a
                        blue = blue * (1.0 - a) + col[2] * a

            # 7. Subtle ascending market curve in lower half.
            for ax, ay, bx, by, bbox in row_pulse:
                if bbox[0] <= x <= bbox[2]:
                    dist, _ = _dist_point_to_segment(x, y, ax, ay, bx, by)
                    if dist <= 9.0:
                        glow = (1.0 - _smoothstep(2.0, 9.0, dist)) * 0.28
                        core = 1.0 - _smoothstep(1.8, 3.6, dist)
                        a = min(1.0, glow + core * 0.78)
                        red = red * (1.0 - a) + 72.0 * a
                        green = green * (1.0 - a) + 218.0 * a
                        blue = blue * (1.0 - a) + 245.0 * a

            # 8. Watch hands (hour, minute, gold second needle, center cap).
            if r <= 326.0:
                # Hour hand (warm champagne gold)
                d_h, _ = _dist_point_to_segment(x, y, *hour_hand)
                if d_h <= 11.5:
                    a = 1.0 - _smoothstep(8.2, 11.2, d_h)
                    red = red * (1.0 - a) + 248.0 * a
                    green = green * (1.0 - a) + 225.0 * a
                    blue = blue * (1.0 - a) + 158.0 * a

                # Minute hand (crisp platinum ivory)
                d_m, _ = _dist_point_to_segment(x, y, *min_hand)
                if d_m <= 8.5:
                    a = 1.0 - _smoothstep(5.6, 8.2, d_m)
                    red = red * (1.0 - a) + 246.0 * a
                    green = green * (1.0 - a) + 249.0 * a
                    blue = blue * (1.0 - a) + 255.0 * a

                # Fine amber-gold second hand
                d_s, _ = _dist_point_to_segment(x, y, *sec_hand)
                if d_s <= 4.0:
                    a = 1.0 - _smoothstep(1.6, 3.6, d_s)
                    red = red * (1.0 - a) + 245.0 * a
                    green = green * (1.0 - a) + 178.0 * a
                    blue = blue * (1.0 - a) + 54.0 * a

                # Center bezel & jewel cap
                if r <= 26.0:
                    cap_a = 1.0 - _smoothstep(22.5, 25.5, r)
                    red = red * (1.0 - cap_a) + 236.0 * cap_a
                    green = green * (1.0 - cap_a) + 194.0 * cap_a
                    blue = blue * (1.0 - cap_a) + 92.0 * cap_a
                if r <= 12.0:
                    dot_a = 1.0 - _smoothstep(9.0, 11.8, r)
                    red = red * (1.0 - dot_a) + 14.0 * dot_a
                    green = green * (1.0 - dot_a) + 32.0 * dot_a
                    blue = blue * (1.0 - dot_a) + 68.0 * dot_a

            idx3 = x * 3
            row[idx3] = _clamp_u8(red)
            row[idx3 + 1] = _clamp_u8(green)
            row[idx3 + 2] = _clamp_u8(blue)

        rows.append(bytes(row))
    return rows


def _write_json(path: Path, payload: dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(payload, indent=2, ensure_ascii=False) + "\n"
    path.write_bytes(text.encode("utf-8"))


def generate_icons(
    ios_assets_dir: Path = IOS_ASSETS_DIR,
    watch_assets_dir: Path = WATCH_ASSETS_DIR,
) -> dict[str, str]:
    """Generate both iOS and watchOS Assets.xcassets and return output SHA-256 digests."""
    rows = _render_icon_rgb_rows(SIZE)
    png_bytes = _encode_rgb_png(SIZE, SIZE, rows)
    png_sha = hashlib.sha256(png_bytes).hexdigest()

    root_contents = {
        "info": {
            "author": "xcode",
            "version": 1,
        }
    }

    platforms = [
        ("ios", ios_assets_dir),
        ("watchos", watch_assets_dir),
    ]

    digests: dict[str, str] = {}
    for platform_name, assets_dir in platforms:
        assets_dir.mkdir(parents=True, exist_ok=True)
        _write_json(assets_dir / "Contents.json", root_contents)

        appiconset_dir = assets_dir / "AppIcon.appiconset"
        appiconset_dir.mkdir(parents=True, exist_ok=True)
        icon_path = appiconset_dir / "icon-1024.png"
        icon_path.write_bytes(png_bytes)

        appicon_contents = {
            "images": [
                {
                    "filename": "icon-1024.png",
                    "idiom": "universal",
                    "platform": platform_name,
                    "size": "1024x1024",
                }
            ],
            "info": {
                "author": "xcode",
                "version": 1,
            },
        }
        _write_json(appiconset_dir / "Contents.json", appicon_contents)
        digests[str(icon_path)] = png_sha

    return digests


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate 1024x1024 opaque RGB AppIcon assets for iOS and watchOS."
    )
    parser.add_argument("--ios-assets-dir", type=Path, default=IOS_ASSETS_DIR)
    parser.add_argument("--watch-assets-dir", type=Path, default=WATCH_ASSETS_DIR)
    args = parser.parse_args(argv)

    digests = generate_icons(
        ios_assets_dir=args.ios_assets_dir,
        watch_assets_dir=args.watch_assets_dir,
    )
    for path_str, digest in digests.items():
        print(f"Generated {path_str} (1024x1024 RGB PNG, sha256={digest[:16]}...)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
