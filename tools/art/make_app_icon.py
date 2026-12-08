#!/usr/bin/env python3
"""Makes the app icons of the web build and of the Android app from the logo (assets/images/logo/logo.png):

  python tools/art/make_app_icon.py

Web: web/apple-touch-icon.png (180x180, what iPhone uses for "Add to Home Screen"), web/icon-192.png,
web/icon-512.png (the manifest icons of Android; icon-512 is also the Google Play store icon) and web/favicon.png
(48x48). The icons are opaque squares (iOS rounds the corners itself): a violet gradient with a soft glow and the
logo in the middle. tools/build_web.sh copies them next to index.html; web/engine_template.html links them.

Android app: an adaptive icon (Android 8 and later: the phone cuts it into its own shape, a circle or a rounded
square) and the old flat icon for older phones.
  android/bundle/android/res/drawable-anydpi-v26/icon.xml   the adaptive icon: background + foreground layers
  android/bundle/android/res/drawable-nodpi/icon_background.png   432x432: the same violet gradient and glow
  android/bundle/android/res/drawable-nodpi/icon_foreground.png   432x432: the logo alone on transparent
  android/icons/icon_<36..192>.png   the old icon: a rounded violet square with the logo
game.project points [android] app_icon_* at android/icons and [project] bundle_resources at android/bundle (bob
compiles android/res with aapt2; the XML has the same name "icon" as the PNGs, so phones on Android 8+ take it).
"""
import os

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
LOGO = os.path.join(ROOT, "assets", "images", "logo", "logo.png")
OUT = os.path.join(ROOT, "web")
BIG = 1024


ANDROID = os.path.join(ROOT, "android")
ANDROID_RES = os.path.join(ANDROID, "bundle", "android", "res")
LAYER = 432  # an adaptive icon layer at xxxhdpi: 108 dp x 4; the phone shows the middle 72 dp (288 px) of it
LOGO_IN_LAYER = 0.58  # logo width / layer width: 251 of the 288 visible pixels, clear of a circle mask too
LEGACY_SIZES = (36, 48, 72, 96, 144, 192)
ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Made by tools/art/make_app_icon.py: the GLOW launcher icon on Android 8 and later. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/icon_background" />
    <foreground android:drawable="@drawable/icon_foreground" />
</adaptive-icon>
"""


def the_logo():
    logo = Image.open(LOGO).convert("RGBA")
    return logo.crop(logo.getchannel("A").getbbox())


def background(size=BIG):
    top, bottom = (168, 140, 255), (110, 80, 214)
    bg = Image.new("RGB", (size, size))
    px = ImageDraw.Draw(bg)
    for y in range(size):
        t = y / (size - 1)
        px.line([(0, y), (size, y)], fill=tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse((size * 0.12, size * 0.2, size * 0.88, size * 0.8), fill=(255, 230, 250, 120))
    return Image.alpha_composite(bg.convert("RGBA"), glow.filter(ImageFilter.GaussianBlur(size * 0.08)))


def place_logo(canvas, width_share, logo=None):
    logo = logo or the_logo()
    size = canvas.width
    w = round(size * width_share)
    h = round(logo.height * w / logo.width)
    logo = logo.resize((w, h), Image.LANCZOS)
    canvas.alpha_composite(logo, ((size - w) // 2, (size - h) // 2 + round(size * 0.01)))
    return canvas


def icon(size):
    return place_logo(background(), 0.86).convert("RGB").resize((size, size), Image.LANCZOS)


def adaptive_layers():
    """The two layers of the adaptive icon at LAYER x LAYER: the background (drawn big, then shrunk, so the glow is
    as soft as on the web icon) and the logo on transparent, sized for the 288 px the phone shows."""
    bg = background().resize((LAYER, LAYER), Image.LANCZOS).convert("RGB")
    fg = place_logo(Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0)), LOGO_IN_LAYER).resize((LAYER, LAYER), Image.LANCZOS)
    return bg, fg


def legacy_icon(size):
    """The flat icon of phones before Android 8: the web icon in a rounded square with a thin transparent margin."""
    art = icon(BIG).convert("RGBA")
    mask = Image.new("L", (BIG, BIG), 0)
    pad = round(BIG * 0.04)
    ImageDraw.Draw(mask).rounded_rectangle((pad, pad, BIG - pad, BIG - pad), radius=round(BIG * 0.2), fill=255)
    out = Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0))
    out.paste(art, (0, 0), mask)
    return out.resize((size, size), Image.LANCZOS)


def write_android():
    nodpi = os.path.join(ANDROID_RES, "drawable-nodpi")
    anydpi = os.path.join(ANDROID_RES, "drawable-anydpi-v26")
    icons = os.path.join(ANDROID, "icons")
    for d in (nodpi, anydpi, icons):
        os.makedirs(d, exist_ok=True)
    bg, fg = adaptive_layers()
    bg.save(os.path.join(nodpi, "icon_background.png"), optimize=True)
    fg.save(os.path.join(nodpi, "icon_foreground.png"), optimize=True)
    with open(os.path.join(anydpi, "icon.xml"), "w", encoding="utf-8", newline="\n") as f:
        f.write(ADAPTIVE_XML)
    print("wrote android/bundle/android/res: icon.xml, icon_background.png, icon_foreground.png", LAYER)
    for size in LEGACY_SIZES:
        legacy_icon(size).save(os.path.join(icons, "icon_%d.png" % size), optimize=True)
    print("wrote android/icons/icon_<size>.png", LEGACY_SIZES)


def main():
    for name, size in (("apple-touch-icon.png", 180), ("icon-192.png", 192), ("icon-512.png", 512), ("favicon.png", 48)):
        icon(size).save(os.path.join(OUT, name), optimize=True)
        print("wrote web/" + name, size)
    write_android()


if __name__ == "__main__":
    main()
