# -*- coding: utf-8 -*-
"""AtomMon 图标：用户桌面参考图 → Launchpad 圆角网格。
画布 1024，画面 824 居中(100,100)，超椭圆 n=5 半径 185，8 倍遮罩 BOX 缩小。"""
import math
import os

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'icon_ref.jpg')
OUT = os.path.join(HERE, 'build')
ICONSET = os.path.join(OUT, 'AppIcon.iconset')

CANVAS = 1024
ART = 824
INSET = (CANVAS - ART) // 2
RADIUS = 185
N = 5.0


def superellipse_mask(size, radius, n, scale=8):
    big = size * scale
    img = Image.new('L', (big, big), 0)
    d = ImageDraw.Draw(img)
    cx = cy = big / 2.0
    pts = []
    steps = 4096
    for i in range(steps + 1):
        t = 2 * math.pi * i / steps
        ct, st = math.cos(t), math.sin(t)
        x = cx + big / 2.0 * math.copysign(abs(ct) ** (2.0 / n), ct)
        y = cy + big / 2.0 * math.copysign(abs(st) ** (2.0 / n), st)
        pts.append((x, y))
    d.polygon(pts, fill=255)
    return img.resize((size, size), Image.BOX)


def main():
    os.makedirs(ICONSET, exist_ok=True)
    src = Image.open(SRC).convert('RGB')
    art = src.resize((ART, ART), Image.LANCZOS).convert('RGBA')
    canvas = Image.new('RGBA', (CANVAS, CANVAS), (0, 0, 0, 0))
    canvas.paste(art, (INSET, INSET))
    mask = superellipse_mask(ART, RADIUS, N)
    full = Image.new('L', (CANVAS, CANVAS), 0)
    full.paste(mask, (INSET, INSET))
    canvas.putalpha(full)
    bbox = full.getbbox()
    print('icon artwork ok; alpha bbox =', bbox)

    for s in (16, 32, 64, 128, 256, 512, 1024):
        canvas.resize((s, s), Image.LANCZOS).save(os.path.join(ICONSET, 'raw_%d.png' % s))
    pairs = [(16, 'icon_16x16.png'), (32, 'icon_16x16@2x.png'),
             (32, 'icon_32x32.png'), (64, 'icon_32x32@2x.png'),
             (128, 'icon_128x128.png'), (256, 'icon_128x128@2x.png'),
             (256, 'icon_256x256.png'), (512, 'icon_256x256@2x.png'),
             (512, 'icon_512x512.png'), (1024, 'icon_512x512@2x.png')]
    for s, name in pairs:
        canvas.resize((s, s), Image.LANCZOS).save(os.path.join(ICONSET, name))
    canvas.save(os.path.join(OUT, 'icon_1024.png'))


if __name__ == '__main__':
    main()