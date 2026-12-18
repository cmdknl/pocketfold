"""Render one of these 32x32 pixel-art SVGs to the 1024 px app icon PNG.

Only understands what the files here use: <rect x y width height fill="#RRGGBB">, integer
coordinates, later rects painting over earlier ones. No dependencies.

    python3 docs/icons/render.py docs/icons/1-handheld.svg \
        ios/PocketFold/Assets.xcassets/AppIcon.appiconset/AppIcon.png
"""
import re
import struct
import sys
import zlib

GRID, SIZE = 32, 1024


def pixels(svg: str) -> list[list[bytes]]:
    grid = [[b"\x00\x00\x00"] * GRID for _ in range(GRID)]
    for attrs in re.findall(r"<rect ([^>]*)/>", svg):
        a = dict(re.findall(r'(\w+)="([^"]*)"', attrs))
        x, y, w, h = (int(a[k]) for k in ("x", "y", "width", "height"))
        colour = bytes.fromhex(a["fill"].lstrip("#"))
        for row in range(y, y + h):
            for col in range(x, x + w):
                grid[row][col] = colour
    return grid


def png(grid: list[list[bytes]]) -> bytes:
    scale = SIZE // GRID
    raw = b"".join(
        b"\x00" + b"".join(c * scale for c in row)
        for row in grid
        for _ in range(scale))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    # 8-bit RGB, no alpha: App Store icons must be opaque.
    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


if __name__ == "__main__":
    src, dst = sys.argv[1:3]
    with open(src) as f:
        data = png(pixels(f.read()))
    with open(dst, "wb") as f:
        f.write(data)
