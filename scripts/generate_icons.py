#!/usr/bin/env python3
"""以 Resources/icon-source.png（白底官方眼睛 logo，1024x1024）为源，
生成简微 App 图标三变体（默认 / 深色 / 染色）。

- 默认：白底原图
- 深色：从边缘泛洪把连通的白色背景换黑，眼睛内部的白圈不连通边缘、保留
- 染色：背景换黑后整体灰阶
CI 在构建前运行本脚本。
"""
from collections import deque
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "Resources" / "icon-source.png"
OUT = ROOT / "Resources/Assets.xcassets/AppIcon.appiconset"


def is_near_white(px):
    return px[0] > 242 and px[1] > 242 and px[2] > 242


def background_mask(img):
    """从四边泛洪，标记与边缘连通的近白像素（即背景）。"""
    w, h = img.size
    px = img.load()
    mask = bytearray(w * h)
    queue = deque()
    for x in range(w):
        queue.append((x, 0))
        queue.append((x, h - 1))
    for y in range(h):
        queue.append((0, y))
        queue.append((w - 1, y))
    while queue:
        x, y = queue.popleft()
        idx = y * w + x
        if mask[idx] or not is_near_white(px[x, y]):
            continue
        mask[idx] = 1
        if x > 0:
            queue.append((x - 1, y))
        if x < w - 1:
            queue.append((x + 1, y))
        if y > 0:
            queue.append((x, y - 1))
        if y < h - 1:
            queue.append((x, y + 1))
    return mask


def with_black_background(img, mask):
    """深色版：背景换黑，黑色线条/圆点换暖白（与知简同款白）。"""
    out = img.copy()
    w, h = out.size
    px = out.load()
    for y in range(h):
        row = y * w
        for x in range(w):
            if mask[row + x]:
                px[x, y] = (0, 0, 0)
            else:
                r, g, b = px[x, y]
                if r < 80 and g < 80 and b < 80:
                    px[x, y] = (252, 250, 244)
    return out


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    src = Image.open(SRC).convert("RGB")
    if src.size != (1024, 1024):
        src = src.resize((1024, 1024), Image.LANCZOS)
    src.save(OUT / "icon-1024.png")
    mask = background_mask(src)
    dark = with_black_background(src, mask)
    dark.save(OUT / "icon-1024-dark.png")
    dark.convert("L").convert("RGB").save(OUT / "icon-1024-tinted.png")
    print("icons generated in", OUT)


if __name__ == "__main__":
    main()
