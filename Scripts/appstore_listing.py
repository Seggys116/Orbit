#!/usr/bin/env python3
"""Compose the App Store screenshots and product page art from raw simulator captures.

    appstore_listing.py --raw <captures dir> --out AppStore [--only <substring>]

The captures come from Scripts/mobile-screenshots (and simctl launches with the same demo arguments); this script only
frames them: the README's dithered sky, a caption, and a plain bezel that is not a picture of any Apple product.
Needs rsvg-convert and ImageMagick's `magick` on PATH.
"""

from __future__ import annotations

import argparse
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

# the palette and field of Scripts/readme_art.py, which writes files on import and so cannot be imported here.
SKY = ["#020106", "#0e0a30", "#3a1a78"]
BODY = ["#231456", "#4a3fc0", "#6b63e6", "#9a62d6", "#cf6a94"]
RING = ["#7a5cf0", "#a865d8", "#d0668f", "#e9a56b", "#f3c48e"]
FONT = "System Font"


def rng(seed):
    s = seed & 0xFFFFFFFF

    def nxt():
        nonlocal s
        s = (s + 0x6D2B79F5) & 0xFFFFFFFF
        t = s
        t = ((t ^ (t >> 15)) * (t | 1)) & 0xFFFFFFFF
        t ^= (t + ((t ^ (t >> 7)) * (t | 61) & 0xFFFFFFFF)) & 0xFFFFFFFF
        return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296

    return nxt


def bayer2(x, y):
    x, y = math.floor(x), math.floor(y)
    return (x / 2.0 + y * y * 0.75) % 1.0


def bayer(x, y, depth=4):
    v = bayer2(x, y)
    if depth:
        v += bayer(0.5 * x, 0.5 * y, depth - 1) * 0.25
    return v % 1.0 if depth == 4 else v


def flow(px, py, t):
    return math.sin(px + math.sin(py + t * 0.1)) * math.sin(py * px * 0.1 + t * 0.2)


def field(px, py, t):
    ep = 0.05
    gx = gy = 0.0
    for _ in range(20):
        t0 = flow(px, py, t)
        gx = (flow(px + ep, py, t) - t0) / ep
        gy = (flow(px, py + ep, t) - t0) / ep
        px += -gy * 0.5 + gx * 0.005 + math.sin(t * 0.25) * 0.1
        py += gx * 0.5 + gy * 0.005 + math.cos(t * 0.25) * 0.1
    return math.hypot(gx, gy)


def dithered(value, stops, x, y):
    v = max(0.0, min(1.0, value)) * (len(stops) - 1)
    i = min(int(v), len(stops) - 2)
    return stops[i + 1] if (v - i) > bayer(x, y) else stops[i]


def hexrgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))


def planet_cells(cx, cy, r, tilt=-16.0):
    cells = {}
    ca, sa = math.cos(math.radians(tilt)), math.sin(math.radians(tilt))
    rx, ry, band = r * 2.05, r * 0.52, max(1.0, r * 0.17)
    lx, ly, lz = -0.5, -0.62, 0.6
    n = math.sqrt(lx * lx + ly * ly + lz * lz)
    lx, ly, lz = lx / n, ly / n, lz / n
    span = int(rx + band + 2)
    for y in range(int(cy) - span, int(cy) + span + 1):
        for x in range(int(cx) - span, int(cx) + span + 1):
            dx, dy = x + 0.5 - cx, y + 0.5 - cy
            u, v = dx * ca + dy * sa, -dx * sa + dy * ca
            e = math.hypot(u / rx, v / ry)
            on_ring = abs(e - 1.0) * min(rx, ry * 2.2) < band and not (u > 0 and v < 0)
            d = math.hypot(dx, dy)
            ring_col = dithered((u / rx + 1) / 2, RING, x, y)
            if d <= r:
                if on_ring and v > 0:
                    cells[(x, y)] = ring_col
                    continue
                gap = abs(e - 1.0) * min(rx, ry * 2.2) < band * 2.1 and v > 0
                nz = math.sqrt(max(0.0, 1 - (d / r) ** 2))
                lum = max(0.0, (dx / r) * lx + (dy / r) * ly + nz * lz)
                lum = 0.12 + 0.95 * lum ** 0.9
                if gap:
                    lum *= 0.25
                cells[(x, y)] = dithered(lum, BODY, x, y)
            elif on_ring:
                cells[(x, y)] = ring_col
    return cells


def write_png(path, grid, colors, scale):
    h, w = len(grid), len(grid[0])
    raw = bytearray()
    for row in grid:
        line = bytes(v for v in row for _ in range(scale))
        raw += (b"\0" + line) * scale

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    plte = b"".join(bytes(hexrgb(c)) for c in colors)
    with open(path, "wb") as handle:
        handle.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w * scale, h * scale, 8, 3, 0, 0, 0))
                     + chunk(b"PLTE", plte) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b""))


def sky(path, width, height, cell, glows, planet, seed, keep_clear):
    """Writes the dithered sky for a canvas and returns the stars as svg rects.

    glows: (x, y, radius, strength) in canvas pixels; planet: (x, y, radius) in canvas pixels or None;
    keep_clear: canvas rects (x, y, w, h) that get no bright stars.
    """
    cols, rows = math.ceil(width / cell), math.ceil(height / cell)
    unit = min(cols, rows)
    colors = SKY + ["#8d93d8", "#565a9a"] + BODY + RING
    index = {c: i for i, c in enumerate(colors)}
    grid = []
    for y in range(rows):
        row = []
        for x in range(cols):
            ux = (x + 0.5 - cols / 2) / unit
            uy = (rows / 2 - y - 0.5) / unit
            v = field(ux * 4.6, uy * 4.6, 14.0) * 0.5
            for gx, gy, gr, gs in glows:
                d = math.hypot(x + 0.5 - gx / cell, y + 0.5 - gy / cell)
                v += gs * math.exp(-((d / (gr / cell)) ** 2))
            row.append(index[dithered(v, SKY, x, y)])
        grid.append(row)

    def clear(x, y):
        px, py = x * cell, y * cell
        return any(rx <= px <= rx + rw and ry <= py <= ry + rh for rx, ry, rw, rh in keep_clear)

    rand = rng(seed)
    stars = []
    for _ in range(int(cols * rows / 240)):
        x, y = int(rand() * cols), int(rand() * rows)
        bright = rand() > 0.8
        big = bright and rand() > 0.55
        tone = rand()
        if planet and math.hypot(x - planet[0] / cell, y - planet[1] / cell) < planet[2] / cell * 2.4:
            continue
        if bright:
            if clear(x, y):
                continue
            size = (2 if big else 1) * cell
            stars.append(f'<rect x="{x * cell}" y="{y * cell}" width="{size}" height="{size}" fill="#fff" '
                         f'fill-opacity="{0.45 + tone * 0.5:.2f}"/>')
        elif not clear(x, y):
            grid[y][x] = index["#8d93d8" if tone > 0.5 else "#565a9a"]
    if planet:
        for (x, y), col in planet_cells(planet[0] / cell, planet[1] / cell, planet[2] / cell).items():
            if 0 <= x < cols and 0 <= y < rows:
                grid[y][x] = index[col]
    write_png(path, grid, colors, cell)
    return "".join(stars)


def image_size(path):
    with open(path, "rb") as handle:
        head = handle.read(24)
    return struct.unpack(">II", head[16:24])


# bezel per capture family: (screen corner radius, bezel thickness) as fractions of the screen's short side.
BEZELS = {
    "phone": (0.142, 0.027),
    "pad": (0.030, 0.036),
    "duo": (0.105, 0.024),
}


def device(capture, family, x, y, w, h, uid):
    """A plain dark bezel around a capture drawn at (x, y, w, h); the capture is clipped to the screen's corners."""
    radius_f, bezel_f = BEZELS[family]
    short = min(w, h)
    r, b = short * radius_f, short * bezel_f
    return f"""
<g filter="url(#shadow)"><rect x="{x - b:.1f}" y="{y - b:.1f}" width="{w + 2 * b:.1f}" height="{h + 2 * b:.1f}" rx="{r + b:.1f}" fill="#07060d"/></g>
<rect x="{x - b:.1f}" y="{y - b:.1f}" width="{w + 2 * b:.1f}" height="{h + 2 * b:.1f}" rx="{r + b:.1f}" fill="#0b0a12" stroke="url(#edge)" stroke-width="{max(2.0, b * 0.14):.1f}"/>
<clipPath id="clip{uid}"><rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{r:.1f}"/></clipPath>
<image href="{os.path.basename(capture)}" x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" preserveAspectRatio="none" clip-path="url(#clip{uid})"/>
<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{r:.1f}" fill="none" stroke="#000" stroke-opacity=".55" stroke-width="2"/>"""


def esc(text):
    return text.replace("&", "&amp;").replace("<", "&lt;")


def caption(lines, sub, cx, top, size, anchor="middle"):
    """Headline lines then a quieter line under them; returns (svg, bottom y)."""
    out = []
    y = top + size * 0.82
    for line in lines:
        out.append(f'<text x="{cx:.1f}" y="{y:.1f}" text-anchor="{anchor}" font-family="{FONT}" font-size="{size:.1f}" '
                   f'font-weight="700" letter-spacing="{-size * 0.026:.2f}" fill="#fff">{esc(line)}</text>')
        y += size * 1.1
    y -= size * 1.1
    bottom = y + size * 0.2
    if sub:
        sub_size = size * 0.4
        y += size * 0.3
        for line in sub:
            y += sub_size * 1.36
            out.append(f'<text x="{cx:.1f}" y="{y:.1f}" text-anchor="{anchor}" font-family="{FONT}" font-size="{sub_size:.1f}" '
                       f'font-weight="500" fill="#fff" fill-opacity=".78">{esc(line)}</text>')
        bottom = y + sub_size * 0.3
    return "".join(out), bottom


DEFS = """<defs>
<filter id="shadow" x="-30%" y="-30%" width="160%" height="160%" color-interpolation-filters="sRGB">
<feGaussianBlur in="SourceAlpha" stdDeviation="{blur:.1f}"/><feOffset dy="{dy:.1f}"/>
<feComponentTransfer><feFuncA type="linear" slope=".7"/></feComponentTransfer></filter>
<linearGradient id="edge" x1="0" y1="0" x2="1" y2="1">
<stop offset="0" stop-color="#6f6a86"/><stop offset=".5" stop-color="#2a2738"/><stop offset="1" stop-color="#4b4760"/></linearGradient>
</defs>"""


def render(svg, work, out_path, width, height):
    svg_path = os.path.join(work, "frame.svg")
    png_path = os.path.join(work, "frame.png")
    with open(svg_path, "w") as handle:
        handle.write(svg)
    subprocess.run(["rsvg-convert", "--unlimited", "-w", str(width), "-h", str(height), svg_path, "-o", png_path], check=True)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    # the store rejects an alpha channel
    subprocess.run(["magick", png_path, "-background", "#020106", "-alpha", "remove", "-alpha", "off",
                    "-define", "png:color-type=2", "-strip", out_path], check=True)
    got = image_size(out_path)
    if got != (width, height):
        raise SystemExit(f"error: {out_path} is {got[0]}x{got[1]}, wanted {width}x{height}")


def link(work, path):
    target = os.path.join(work, os.path.basename(path))
    if not os.path.exists(target):
        shutil.copyfile(path, target)
    return target


def compose_shot(shot, raw, out_path, width, height, work):
    """One store screenshot: caption over a framed capture, or a caption beside it when `side` is set."""
    captures = [os.path.join(raw, name) for name in shot["captures"]]
    for path in captures:
        if not os.path.exists(path):
            raise SystemExit(f"error: missing capture {path}")
        link(work, path)
    family = shot["family"]
    radius_f, bezel_f = BEZELS[family]
    portrait = height > width
    short = min(width, height)
    cell = max(4, round(short / 165))
    margin = short * 0.075
    size = short * (0.083 if portrait else 0.074) * shot.get("type_scale", 1.0)
    cap_top = margin * (1.25 if portrait else 0.85)
    planet_px = None
    if shot.get("crest"):
        # the hero's planet over the caption, on the shot that opens a set
        pr = short * (0.05 if portrait else 0.036)
        planet_px = (width / 2, cap_top * (0.8 if portrait else 0.7) + pr, pr)
        cap_top = planet_px[1] + pr * 1.75
    cap_svg, cap_bottom = caption(shot["headline"], shot.get("sub"), width / 2, cap_top, size)
    gap = size * (0.62 if portrait else 0.5)
    box_x, box_y = margin, cap_bottom + gap
    box_w = width - 2 * margin
    box_h = height - box_y - margin * (0.9 if portrait else 0.75)
    sizes = [image_size(p) for p in captures]
    spacing = short * 0.035
    # the captures sit side by side at one height
    aspect = sum(w / h for w, h in sizes)
    bezel_allow = 1 + 2 * bezel_f
    h = min(box_h / bezel_allow, (box_w - spacing * (len(captures) - 1)) / (aspect * bezel_allow))
    if shot.get("bleed"):
        # a tall capture runs off the bottom edge so the chrome at its top reads larger
        h = (box_w / bezel_allow) / aspect
    widths = [h * w / hh for w, hh in sizes]
    total = sum(widths) + (spacing + 2 * h * bezel_f) * (len(captures) - 1)
    x = (width - total) / 2
    y = box_y + h * bezel_f
    if not shot.get("bleed"):
        y += max(0.0, (box_h - h * bezel_allow) / 2)
    devices = []
    for i, (path, w) in enumerate(zip(captures, widths)):
        devices.append(device(path, family, x, y, w, h, i))
        x += w + spacing + 2 * h * bezel_f
    sky_path = os.path.join(work, "sky.png")
    stars = sky(sky_path, width, height, cell,
                [(width / 2, y + h * 0.42, short * 0.62, 0.62), (width / 2, cap_bottom, short * 0.5, 0.2)],
                planet_px, shot.get("seed", 0x0B17),
                [(0, 0, width, box_y), (x - total - spacing, y - h * bezel_f, total + spacing * 2, h * bezel_allow)])
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 {width} {height}" width="{width}" height="{height}">
{DEFS.format(blur=short * 0.03, dy=short * 0.022)}
<image href="sky.png" width="{math.ceil(width / cell) * cell}" height="{math.ceil(height / cell) * cell}"/>
<g shape-rendering="crispEdges">{stars}</g>
{cap_svg}
{"".join(devices)}
</svg>"""
    render(svg, work, out_path, width, height)


def compose_art(art, raw, out_path, work):
    """Product page header, search and universal art: the sky, the planet, the name and optional framed captures."""
    width, height = art["size"]
    sx, sy, sw, sh = art["safe"]
    short = min(width, height)
    cell = max(4, round(height / 108))
    cx, cy = sx + sw / 2, sy + sh / 2
    pr = sh * art.get("planet_scale", 0.2)
    py = sy + pr * 1.25
    stars = sky(os.path.join(work, "sky.png"), width, height, cell,
                [(cx, py, sh * 0.62, 0.8), (cx, cy, width * 0.33, 0.25)], (cx, py, pr), 0x0B17,
                [(sx, sy, sw, sh)])
    name_size = sh * 0.27
    name_y = py + pr * 1.55 + name_size * 0.8
    line_size = sh * 0.074
    text = (f'<text x="{cx:.1f}" y="{name_y:.1f}" text-anchor="middle" font-family="{FONT}" font-size="{name_size:.1f}" '
            f'font-weight="700" letter-spacing="{-name_size * 0.026:.2f}" fill="#fff">Orbit</text>'
            f'<text x="{cx:.1f}" y="{name_y + line_size * 1.9:.1f}" text-anchor="middle" font-family="{FONT}" '
            f'font-size="{line_size:.1f}" font-weight="500" fill="#fff" fill-opacity=".8">{esc(art["line"])}</text>')
    devices = []
    for i, (name, family, fx, fy, fh) in enumerate(art.get("captures", [])):
        path = link(work, os.path.join(raw, name))
        w, h = image_size(path)
        dh = fh * height
        dw = dh * w / h
        devices.append(device(path, family, fx * width - dw / 2, fy * height - dh / 2, dw, dh, i))
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}">
{DEFS.format(blur=short * 0.02, dy=short * 0.014)}
<image href="sky.png" width="{math.ceil(width / cell) * cell}" height="{math.ceil(height / cell) * cell}"/>
<g shape-rendering="crispEdges">{stars}</g>
{"".join(devices)}
{text}
</svg>"""
    render(svg, work, out_path, width, height)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--raw", required=True, help="directory of raw captures")
    parser.add_argument("--out", required=True, help="the AppStore directory")
    parser.add_argument("--only", default="", help="render only outputs whose path contains this text")
    args = parser.parse_args()
    from appstore_manifest import ART, SETS
    count = 0
    for folder, sizes, shots in SETS:
        for number, shot in enumerate(shots, 1):
            landscape = shot.get("landscape", False)
            for label, (w, h) in sizes.items():
                width, height = (h, w) if landscape else (w, h)
                name = f"{number:02d}-{shot['slug']}-{width}x{height}.png"
                out_path = os.path.join(args.out, "screenshots", "en-US", folder if len(sizes) == 1 else f"{folder}-{label}", name)
                if args.only and args.only not in out_path:
                    continue
                with tempfile.TemporaryDirectory() as work:
                    compose_shot(shot, args.raw, out_path, width, height, work)
                print(f"appstore-listing: {out_path} {width}x{height}")
                count += 1
    for art in ART:
        out_path = os.path.join(args.out, art["path"])
        if args.only and args.only not in out_path:
            continue
        with tempfile.TemporaryDirectory() as work:
            compose_art(art, args.raw, out_path, work)
        print(f"appstore-listing: {out_path} {art['size'][0]}x{art['size'][1]}")
        count += 1
    print(f"appstore-listing: wrote {count} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
