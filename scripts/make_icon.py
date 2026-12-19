#!/usr/bin/env python3
"""Generate the Glasslight app icon (aurora + glass slab + sparkle)."""
from PIL import Image, ImageDraw, ImageFilter

S = 1024
img = Image.new("RGB", (S, S))
px = img.load()
for y in range(S):
    for x in range(0, S, 4):
        t = (x + y) / (2 * S)
        r, g, b = int(30 + 90 * t), int(90 + 60 * (1 - t)), int(200 - 40 * t)
        for dx in range(4):
            px[x + dx, y] = (r, g, b)

glow = Image.new("RGB", (S, S), (0, 0, 0))
d = ImageDraw.Draw(glow)
d.ellipse([-200, -260, 560, 500], fill=(0, 180, 200))
d.ellipse([520, 80, 1240, 800], fill=(150, 60, 220))
d.ellipse([180, 620, 940, 1380], fill=(0, 170, 110))
img = Image.blend(img, glow.filter(ImageFilter.GaussianBlur(160)), 0.55)

d = ImageDraw.Draw(img, "RGBA")
d.rounded_rectangle([252, 252, 772, 772], radius=150,
                    fill=(255, 255, 255, 70), outline=(255, 255, 255, 220), width=6)
d.rounded_rectangle([292, 292, 732, 520], radius=110, fill=(255, 255, 255, 55))
cx = cy = 512
pts = [(cx, cy - 170), (cx + 42, cy - 42), (cx + 170, cy), (cx + 42, cy + 42),
       (cx, cy + 170), (cx - 42, cy + 42), (cx - 170, cy), (cx - 42, cy - 42)]
d.polygon(pts, fill=(255, 255, 255, 245))
img.save("Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
print("icon ok")
