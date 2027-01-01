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
# One BIG glass pane filling the canvas: thick translucent slab,
# bright rim, diagonal light streak, sparkle at the corner.
d.rounded_rectangle([96, 96, 928, 928], radius=210,
                    fill=(255, 255, 255, 64), outline=(255, 255, 255, 235), width=10)
d.rounded_rectangle([140, 140, 884, 884], radius=175,
                    outline=(255, 255, 255, 90), width=4)
# diagonal sheen
sheen = Image.new("RGBA", (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(sheen)
sd.polygon([(300, 928), (640, 96), (820, 96), (480, 928)], fill=(255, 255, 255, 52))
sd.polygon([(520, 928), (860, 96), (928, 96), (588, 928)], fill=(255, 255, 255, 30))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([96, 96, 928, 928], radius=210, fill=255)
img.paste(Image.alpha_composite(img.convert("RGBA"), sheen).convert("RGB"), (0, 0), mask)
d = ImageDraw.Draw(img, "RGBA")
d.rounded_rectangle([96, 96, 928, 928], radius=210, outline=(255, 255, 255, 235), width=10)
# big sparkle, lower right
cx, cy, r = 660, 650, 190
pts = [(cx, cy - r), (cx + r * 0.24, cy - r * 0.24), (cx + r, cy),
       (cx + r * 0.24, cy + r * 0.24), (cx, cy + r),
       (cx - r * 0.24, cy + r * 0.24), (cx - r, cy), (cx - r * 0.24, cy - r * 0.24)]
d.polygon(pts, fill=(255, 255, 255, 248))
# small sparkle, upper left
cx, cy, r = 330, 320, 84
pts = [(cx, cy - r), (cx + r * 0.24, cy - r * 0.24), (cx + r, cy),
       (cx + r * 0.24, cy + r * 0.24), (cx, cy + r),
       (cx - r * 0.24, cy + r * 0.24), (cx - r, cy), (cx - r * 0.24, cy - r * 0.24)]
d.polygon(pts, fill=(255, 255, 255, 220))
import os as _os, json as _json
_os.makedirs("Resources/Assets.xcassets/AppIcon.appiconset", exist_ok=True)
img.save("Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
# Single-size universal slot; idiom "iphone" + 1024 is invalid and Xcode
# silently drops the icon (no CFBundleIcons, blank home-screen icon).
with open("Resources/Assets.xcassets/AppIcon.appiconset/Contents.json", "w") as _f:
    _json.dump({"images": [{"filename": "icon-1024.png", "idiom": "universal",
                            "platform": "ios", "size": "1024x1024"}],
                "info": {"author": "xcode", "version": 1}}, _f)
print("icon ok")

# ---- Fetch official, clean app icons from the App Store at build time ----
# Source: Apple iTunes Lookup/Search API artwork (512px), which is the
# developer-submitted store icon without any promotional badges.
import json
import os
import urllib.parse
import urllib.request

APPS = {
    # id: (bundle_id, search_term, country)
    "wechat": ("com.tencent.xin", "微信", "CN"),
    "wecom": ("com.tencent.ww", "企业微信", "CN"),
    "qq": ("com.tencent.mqq", "QQ", "CN"),
    "xhs": ("com.xingin.discover", "小红书", "CN"),
    "bilibili": ("tv.danmaku.bilianime", "哔哩哔哩", "CN"),
    "dianping": ("com.dianping.dpscope", "大众点评", "CN"),
    "taobao": ("com.taobao.taobao4iphone", "淘宝", "CN"),
    "jd": ("com.360buy.jdmobile", "京东", "CN"),
    "weibo": ("com.sina.weibo", "微博", "CN"),
    "x": ("com.atebits.Tweetie2", "X", "US"),
    "tiktok": ("com.zhiliaoapp.musically", "TikTok", "US"),
    "facebook": ("com.facebook.Facebook", "Facebook", "US"),
    "instagram": ("com.burbn.instagram", "Instagram", "US"),
    "youtube": ("com.google.ios.youtube", "YouTube", "US"),
    # 探索页候选（与 Models.swift candidates 同步）：QQ 音乐官方已适配直板、
    # 酷狗音乐官方局部适配，已移出候选，不再抓取图标。
    "netease": ("com.netease.cloudmusic", "网易云音乐", "CN"),
    "tencentvideo": ("com.tencent.live4iphone", "腾讯视频", "CN"),
    "meituan": ("com.meituan.imeituan", "美团", "CN"),
    "dingtalk": ("com.laiwang.DingTalk", "钉钉", "CN"),
    "feishu": ("com.bytedance.ee.lark", "飞书", "CN"),
    "wps": ("com.kingsoft.www.office", "WPS", "CN"),
    "fliggy": ("com.taobao.trip", "飞猪旅行", "CN"),
}

def _get_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "GlasslightBuild/1.0"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode("utf-8"))

def _artwork(bundle_id, term, country):
    # 1) Exact bundle-id lookup in home storefront, then US.
    for c in dict.fromkeys([country, "US", "CN"]):
        try:
            data = _get_json("https://itunes.apple.com/lookup?" + urllib.parse.urlencode(
                {"bundleId": bundle_id, "country": c}))
            for res in data.get("results", []):
                if res.get("bundleId") == bundle_id and res.get("artworkUrl512"):
                    return res["artworkUrl512"], res.get("trackName", "")
        except Exception as e:
            print(f"lookup {bundle_id} {c} failed: {e}")
    # 2) Name search fallback, exact bundle match preferred.
    try:
        data = _get_json("https://itunes.apple.com/search?" + urllib.parse.urlencode(
            {"term": term, "country": country, "entity": "software", "limit": 10}))
        results = data.get("results", [])
        for res in results:
            if res.get("bundleId") == bundle_id and res.get("artworkUrl512"):
                return res["artworkUrl512"], res.get("trackName", "")
        for res in results:
            if term in res.get("trackName", "") and res.get("artworkUrl512"):
                return res["artworkUrl512"], res.get("trackName", "")
    except Exception as e:
        print(f"search {term} failed: {e}")
    return None, ""

# Pinned clean icons: these apps' current store artwork carries promo
# badge strips, so use the clean pre-promo artwork instead.
# bilibili's CN store icon currently carries a “跨年晚会” campaign banner;
# pin the clean mainland original (512px, pink TV-outline design,
# tv.danmaku.bilianime) from the upstream GlassForSlabs icon set.
OVERRIDES = {
    "bilibili": "https://raw.githubusercontent.com/VincentGan260/GlassForSlabs/main/Resources/AppIcons/bili.png",
    "dianping": "https://img01.yzcdn.cn/upload_files/2023/12/11/FjKqnMzUATfkfH1ET5zue36VOUil.png",
    "taobao": "https://is1-ssl.mzstatic.com/image/thumb/PurpleSource221/v4/8a/e7/ed/8ae7edcf-88a1-2aa5-111f-9b56afab4428/Placeholder.mill/400x400bb-75.webp",
    "netease": "https://img.95262.com/images/36/2f/26ce84f784563e49000ca7c14d6d6ad796e62f36.png",
    "tencentvideo": "https://raw.githubusercontent.com/VincentGan260/GlassForSlabs/main/Resources/AppIcons/tencentvideo.png",
}

def _to_png(blob):
    import io
    im = Image.open(io.BytesIO(blob)).convert("RGB")
    if im.size != (256, 256):
        im = im.resize((256, 256))
    out = io.BytesIO()
    im.save(out, "PNG")
    return out.getvalue()

for app_id, (bundle_id, term, country) in APPS.items():
    if app_id in OVERRIDES:
        url, track = OVERRIDES[app_id], "pinned-clean"
    else:
        url, track = _artwork(bundle_id, term, country)
    if not url:
        print(f"ICON MISSING {app_id} ({bundle_id})")
        continue
    # Ask Apple CDN for a crisp 256px PNG rendition.
    if app_id not in OVERRIDES:
        url = url.replace("512x512bb", "256x256bb").replace("512x512", "256x256")
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GlasslightBuild/1.0"})
        with urllib.request.urlopen(req, timeout=20) as r:
            blob = r.read()
        blob = _to_png(blob)
        # Write as an asset-catalog imageset so Xcode always bundles it.
        iset = f"Resources/Assets.xcassets/{app_id}.imageset"
        os.makedirs(iset, exist_ok=True)
        with open(f"{iset}/{app_id}.png", "wb") as f:
            f.write(blob)
        with open(f"{iset}/Contents.json", "w") as f:
            json.dump({"images": [{"filename": f"{app_id}.png", "idiom": "universal", "scale": "1x"}],
                       "info": {"author": "xcode", "version": 1}}, f)
        print(f"ICON OK {app_id} <- {track} ({len(blob)} bytes)")
    except Exception as e:
        print(f"ICON DOWNLOAD FAILED {app_id}: {e}")
