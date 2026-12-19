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
    "qqmusic": ("com.tencent.QQMusic", "QQ音乐", "CN"),
    "netease": ("com.netease.cloudmusic", "网易云音乐", "CN"),
    "kugou": ("com.kugou.kugou1002", "酷狗音乐", "CN"),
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

# Some store icons currently carry promo badges at the bottom
# (e.g. Taobao/Dianping during sales). Crop the badge strip and
# re-center the artwork on its background color for a clean icon.
CLEAN_CROP = {"dianping": 0.70, "taobao": 0.72, "netease": 0.74, "tencentvideo": 0.66}

def _clean(app_id, blob):
    if app_id not in CLEAN_CROP:
        return blob
    import io
    im = Image.open(io.BytesIO(blob)).convert("RGB")
    w, h = im.size
    side = int(h * CLEAN_CROP[app_id])
    canvas = Image.new("RGB", (w, h), im.getpixel((4, 4)))
    canvas.paste(im.crop((0, 0, w, side)), (0, (h - side) // 2))
    out = io.BytesIO()
    canvas.save(out, "PNG")
    return out.getvalue()

for app_id, (bundle_id, term, country) in APPS.items():
    url, track = _artwork(bundle_id, term, country)
    if not url:
        print(f"ICON MISSING {app_id} ({bundle_id})")
        continue
    # Ask Apple CDN for a crisp 256px PNG rendition.
    url = url.replace("512x512bb", "256x256bb").replace("512x512", "256x256")
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GlasslightBuild/1.0"})
        with urllib.request.urlopen(req, timeout=20) as r:
            blob = r.read()
        blob = _clean(app_id, blob)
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
