#!/usr/bin/env python3
"""Render the README hero and divider as dithered pixel art: readme_art.py <output dir> (normally .github/assets)."""

import base64, math, struct, sys, zlib

out = sys.argv[1]
CELL = 3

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

class Pal:
    def __init__(self):
        self.colors, self.index = [], {}
    def __call__(self, h):
        if h not in self.index:
            self.index[h] = len(self.colors)
            self.colors.append(h)
        return self.index[h]

def png(grid, pal, scale):
    h, w = len(grid), len(grid[0])
    raw = bytearray()
    for row in grid:
        line = bytes(v for v in row for _ in range(scale))
        for _ in range(scale):
            raw += b"\0" + line
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    plte = b"".join(bytes(hexrgb(c)) for c in pal.colors)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w * scale, h * scale, 8, 3, 0, 0, 0))
            + chunk(b"PLTE", plte) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b""))

SKY = ["#020106", "#0e0a30", "#3a1a78"]
BODY = ["#231456", "#4a3fc0", "#6b63e6", "#9a62d6", "#cf6a94"]
RING = ["#7a5cf0", "#a865d8", "#d0668f", "#e9a56b", "#f3c48e"]

def planet_cells(cx, cy, r, tilt=-16.0):
    """cell -> hex colour for a dithered ringed planet centred on (cx, cy)."""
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

def rects(cells, cell, ox=0.0, oy=0.0):
    """merge horizontal runs of one colour into rects."""
    outp = []
    for (x, y) in sorted(cells, key=lambda p: (p[1], p[0])):
        col = cells[(x, y)]
        if cells.get((x - 1, y)) == col:
            continue
        n = 1
        while cells.get((x + n, y)) == col:
            n += 1
        outp.append(f'<rect x="{x * cell + ox:g}" y="{y * cell + oy:g}" width="{n * cell}" height="{cell}" fill="{col}"/>')
    return "".join(outp)

FONT = "-apple-system,BlinkMacSystemFont,'SF Pro Display','Segoe UI',Helvetica,Arial,sans-serif"

def hero():
    W, H = 300, 108
    t, scale = 14.0, 7.2
    pal = Pal()
    pcx, pcy, pr = 150.0, 37.0, 17.0
    grid = []
    for y in range(H):
        row = []
        for x in range(W):
            ux = ((x + 0.5) / W - 0.5) * W / H
            uy = 0.5 - (y + 0.5) / H
            v = field(ux * scale, uy * scale, t)
            d = math.hypot(x + 0.5 - pcx, (y + 0.5 - pcy) * 1.15)
            v = v * 0.85 + 0.75 * math.exp(-((d / 44.0) ** 2))
            row.append(pal(dithered(v, SKY, x, y)))
        grid.append(row)
    rand = rng(0x0B17)
    twinkle = []
    for _ in range(190):
        x, y = int(rand() * W), int(rand() * H)
        bright = rand() > 0.8
        big = bright and rand() > 0.55
        phase, rate = rand(), rand()
        near_planet = math.hypot(x - pcx, y - pcy) < pr * 2.3
        over_text = 62 < y < 94 and 60 < x < 240
        if near_planet or over_text:
            continue
        if bright:
            twinkle.append((x, y, 2 if big else 1, phase, rate))
        else:
            grid[y][x] = pal("#8d93d8" if rand() > 0.5 else "#565a9a")
    for (x, y), col in planet_cells(pcx, pcy, pr).items():
        if 0 <= x < W and 0 <= y < H:
            grid[y][x] = pal(col)
    data = base64.b64encode(png(grid, pal, CELL * 2)).decode()
    stars = []
    for x, y, size, phase, rate in twinkle:
        dur = 2.4 + rate * 4.2
        stars.append(f'<rect class="s" style="animation-duration:{dur:.1f}s;animation-delay:-{phase * dur:.1f}s" '
                     f'x="{x * CELL}" y="{y * CELL}" width="{size * CELL}" height="{size * CELL}"/>')
    px, py = pcx * CELL, pcy * CELL
    moons = []
    for rx, ry, dur, col, size, begin in [(118, 31, 13, "#f3c48e", 6, 0), (176, 50, 23, "#9db4ff", 6, 7), (246, 72, 37, "#ff9ec4", 3, 15)]:
        path = f"M{-rx} 0A{rx} {ry} 0 1 0 {rx} 0A{rx} {ry} 0 1 0 {-rx} 0"
        moons.append(f'<rect class="m" x="{-size / 2:g}" y="{-size / 2:g}" width="{size}" height="{size}" fill="{col}">'
                     f'<animateMotion dur="{dur}s" begin="-{begin}s" repeatCount="indefinite" path="{path}"/></rect>')
    w, h = W * CELL, H * CELL
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" role="img" aria-label="Orbit">
<style>
.px{{image-rendering:crisp-edges;image-rendering:pixelated}}
.s{{fill:#fff;animation:tw 4s steps(4,jump-none) infinite}}
@keyframes tw{{0%,100%{{opacity:.12}}50%{{opacity:1}}}}
@media (prefers-reduced-motion:reduce){{.s{{animation:none;opacity:.8}}.m{{display:none}}}}
</style>
<defs><clipPath id="c"><rect width="{w}" height="{h}" rx="24"/></clipPath></defs>
<g clip-path="url(#c)" shape-rendering="crispEdges">
<image class="px" width="{w}" height="{h}" href="data:image/png;base64,{data}"/>
{"".join(stars)}
<g transform="translate({px:g} {py:g}) rotate(-16)">{"".join(moons)}</g>
</g>
<text x="{w / 2:g}" y="240" text-anchor="middle" font-family="{FONT}" font-size="58" font-weight="700" letter-spacing="-1.5" fill="#fff">Orbit</text>
<text x="{w / 2:g}" y="274" text-anchor="middle" font-family="{FONT}" font-size="18" font-weight="500" fill="#fff" fill-opacity=".8">The open-source Arc we have all been waiting for.</text>
</svg>
"""

def divider():
    w, h, cell, step = 900, 54, 3, 9
    mid = h // 2
    rand = rng(0x116)
    ramp = ["#7a5cf0", "#a865d8", "#d0668f", "#e9a56b"]
    dots, lit = [], []
    for i, x in enumerate(range(12, w - 12, step)):
        if abs(x + 1.5 - w / 2) < 58:
            continue
        edge = min(x - 12, w - 12 - x) / 240.0
        if edge < 1 and edge < bayer(i, 0) * 0.9 + 0.08:
            continue
        col = ramp[min(3, int(x / w * 4))]
        dots.append(f'<rect x="{x}" y="{mid - 1}" width="{cell}" height="{cell}" fill="{col}"/>')
        lit.append(f'<rect x="{x - 1}" y="{mid - 2}" width="{cell + 2}" height="{cell + 2}"/>')
    stars = []
    while len(stars) < 30:
        x, y = int(rand() * (w - 12) / cell) * cell + 6, int(rand() * (h - 9) / cell) * cell + 3
        if abs(y - mid) < 8 or abs(x - w / 2) < 70:
            continue
        size = cell * 2 if rand() > 0.82 else cell
        dur = 2.4 + rand() * 4.2
        col = ramp[min(3, int(x / w * 4))]
        stars.append(f'<rect class="s" style="animation-duration:{dur:.1f}s;animation-delay:-{rand() * dur:.1f}s" '
                     f'x="{x}" y="{y}" width="{size}" height="{size}" fill="{col}"/>')
    planet = rects(planet_cells(0, 0, 6), cell)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" role="img" aria-label="">
<style>
.s{{animation:tw 4s steps(4,jump-none) infinite}}
@keyframes tw{{0%,100%{{opacity:.15}}50%{{opacity:1}}}}
@media (prefers-reduced-motion:reduce){{.s{{animation:none;opacity:.7}}.m{{display:none}}}}
</style>
<defs><clipPath id="p"><rect class="m" x="-90" y="0" width="54" height="{h}">
<animate attributeName="x" values="-90;{w + 36};{w + 36}" keyTimes="0;.45;1" dur="8s" repeatCount="indefinite"/>
</rect></clipPath></defs>
<g shape-rendering="crispEdges">
{"".join(dots)}
<g clip-path="url(#p)" fill="#c9bcff">{"".join(lit)}</g>
{"".join(stars)}
<g transform="translate({w / 2:g} {mid})">{planet}
<g transform="rotate(-16)"><rect class="m" x="-1.5" y="-1.5" width="3" height="3" fill="#e9a56b">
<animateMotion dur="7s" repeatCount="indefinite" path="M-48 0A48 14 0 1 0 48 0A48 14 0 1 0 -48 0"/>
</rect></g></g>
</g>
</svg>
"""

open(f"{out}/hero.svg", "w").write(hero())
open(f"{out}/divider.svg", "w").write(divider())
