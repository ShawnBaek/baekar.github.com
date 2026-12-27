#!/usr/bin/env python3
"""Draws assets/marker/baekar.png, the default marker. It has no third-party content.

Overlapping rotated squares and triangles of many sizes give corners at every
viewing distance. Usage: make_marker.py [OUT.png]
"""
import math, random, struct, sys, zlib

W, H = 600, 800
COLOURS = [(18, 18, 24), (245, 243, 236), (0, 168, 120), (235, 87, 60), (247, 190, 40), (45, 110, 210), (120, 70, 160)]

def main(path):
    rng = random.Random(2012)
    pixels = [[COLOURS[1]] * W for _ in range(H)]
    for i in range(260):
        size = 130 * (0.982 ** i) + 5
        cx, cy, turn = rng.uniform(0, W), rng.uniform(0, H), rng.uniform(0, math.tau)
        n = rng.choice([3, 4, 4])
        corners = [(cx + size * math.cos(turn + math.tau * k / n), cy + size * math.sin(turn + math.tau * k / n)) for k in range(n)]
        colour = rng.choice(COLOURS)
        for y in range(max(0, int(cy - size)), min(H, int(cy + size) + 1)):
            xs = []
            for (x0, y0), (x1, y1) in zip(corners, corners[1:] + corners[:1]):
                if (y0 <= y) != (y1 <= y):
                    xs.append(x0 + (y - y0) * (x1 - x0) / (y1 - y0))
            if len(xs) == 2:
                for x in range(max(0, math.ceil(min(xs))), min(W, math.floor(max(xs)) + 1)):
                    pixels[y][x] = colour
    raw = b"".join(b"\0" + bytes(c for p in row for c in p) for row in pixels)
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

main(sys.argv[1] if len(sys.argv) > 1 else "assets/marker/baekar.png")
