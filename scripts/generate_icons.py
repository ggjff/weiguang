#!/usr/bin/env python3
"""生成微光 App 图标三变体（默认 / 深色 / 染色），1024x1024。

设计：深靛蓝夜空 + 地平线上一轮暖光（微光），无气泡元素。
CI 在构建前运行本脚本，PNG 不入库。
"""
import math
import random
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

S = 1024
OUT = Path(__file__).resolve().parent.parent / \
    "Resources/Assets.xcassets/AppIcon.appiconset"


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def make(top, mid, hill, glow_alpha, sun, ray, stars=True):
    img = Image.new("RGB", (S, S))
    px = img.load()
    for y in range(S):
        t = y / S
        c = lerp(top, mid, min(1.0, t / 0.72)) if t < 0.72 else \
            lerp(mid, hill, (t - 0.72) / 0.28)
        for x in range(S):
            px[x, y] = c
    if stars:
        rng = random.Random(42)
        d = ImageDraw.Draw(img, "RGBA")
        for _ in range(90):
            x, y = rng.uniform(0, S), rng.uniform(0, S * 0.55)
            r = rng.uniform(0.8, 2.4)
            d.ellipse([x - r, y - r, x + r, y + r],
                      fill=(255, 255, 255, rng.randint(60, 170)))
    # 光晕
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    cx, cy = S // 2, int(S * 0.60)
    for r in range(340, 0, -10):
        a = int(glow_alpha * (1 - r / 340) ** 2)
        gd.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(255, 176, 72, a))
    img = Image.alpha_composite(img.convert("RGBA"),
                                glow.filter(ImageFilter.GaussianBlur(30)))
    d = ImageDraw.Draw(img, "RGBA")
    # 光线
    for ang in (-165, -140, -115, -90, -65, -40, -15):
        rad = math.radians(ang)
        r1, r2 = 150, 235
        d.line([cx + r1 * math.cos(rad), cy + r1 * math.sin(rad),
                cx + r2 * math.cos(rad), cy + r2 * math.sin(rad)],
               fill=ray + (210,), width=13)
    # 太阳
    d.ellipse([cx - 105, cy - 105, cx + 105, cy + 105], fill=sun + (255,))
    d.ellipse([cx - 62, cy - 62, cx + 62, cy + 62],
              fill=(255, 246, 224, 255))
    # 地平线山丘
    pts = [(0, S), (0, int(S * 0.84))]
    for x in range(0, S + 1, 16):
        y = S * 0.84 - 46 * math.sin(x / S * math.pi * 0.9) - x / S * 30
        pts.append((x, y))
    pts.append((S, S))
    d.polygon(pts, fill=hill + (255,))
    return img.convert("RGB")


def tinted():
    img = Image.new("RGB", (S, S), (0, 0, 0))
    d = ImageDraw.Draw(img)
    cx, cy = S // 2, int(S * 0.60)
    for ang in (-165, -140, -115, -90, -65, -40, -15):
        rad = math.radians(ang)
        d.line([cx + 150 * math.cos(rad), cy + 150 * math.sin(rad),
                cx + 235 * math.cos(rad), cy + 235 * math.sin(rad)],
               fill=(200, 200, 200), width=13)
    d.ellipse([cx - 105, cy - 105, cx + 105, cy + 105], fill=(235, 235, 235))
    pts = [(0, S), (0, int(S * 0.84))]
    for x in range(0, S + 1, 16):
        y = S * 0.84 - 46 * math.sin(x / S * math.pi * 0.9) - x / S * 30
        pts.append((x, y))
    pts.append((S, S))
    d.polygon(pts, fill=(90, 90, 90))
    return img


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    # 正常（浅色）模式：白底 + 图标
    make((255, 255, 255), (252, 246, 236), (24, 32, 72), 70,
         (255, 196, 86), (245, 158, 44), stars=False).save(OUT / "icon-1024.png")
    make((6, 10, 34), (24, 30, 68), (4, 6, 20), 190,
         (255, 232, 186), (255, 200, 110)).save(OUT / "icon-1024-dark.png")
    tinted().save(OUT / "icon-1024-tinted.png")
    print("icons generated in", OUT)


if __name__ == "__main__":
    main()
