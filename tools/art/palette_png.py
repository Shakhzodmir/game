#!/usr/bin/env python3
"""256-colour (palette) PNG versions of the big pictures that stay in the web archive: Bit's frames, the logo and the
paper of the songbook. Waits for the producer's OK (docs/handoff/slim.md): the pixels change a little (mean error about
1-2 of 255, a few edge pixels up to ~50), the size drops to about a fifth. Nothing here runs by itself.

  python3 tools/art/palette_png.py sizes              # dry run: bytes now and as a palette PNG, and the colour error
  python3 tools/art/palette_png.py preview OUTDIR     # before/after sheets (game size and 2x) of some of them
  python3 tools/art/palette_png.py apply [--only bit|logo|paper]   # rewrites the files in assets/images (then run
                                                       # python3 tools/gen_defold.py: the registry holds file sizes)

The map tile and the gate (mapbg/*) are NOT in the list: their soft gradients show banding in 256 colours.
The palette keeps one entry for exact transparency (no haze over the background) and clusters the rest with k-means
(alpha counts three times a colour channel, so a semi-transparent edge keeps its alpha). Needs numpy, scipy, Pillow.
The game reads the files with image.load (stb_image): a palette PNG with per-entry alpha (tRNS) decodes to RGBA.
"""
import io
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy.cluster.vq import kmeans2
from scipy.spatial import cKDTree

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
IMAGES = os.path.join(ROOT, "assets", "images")
GROUPS = {
    "bit": [os.path.join("bit", f) for f in sorted(os.listdir(os.path.join(IMAGES, "bit"))) if f.endswith(".png")],
    "logo": [os.path.join("logo", "logo.png")],
    "paper": [os.path.join("notebook", "paper_sheet.png")],
}
PREVIEW = ["bit/idle_breathe_2", "bit/cheer_3", "bit/dance_a_3", "bit/write_4", "bit/surprised_2", "bit/worried", "logo/logo",
           "notebook/paper_sheet"]


def quantize(im, colors=256):
    """(palette PNG bytes, the decoded RGBA image) of a picture."""
    rng = np.random.default_rng(7)
    a = np.array(im.convert("RGBA"), dtype=np.uint8)
    a[a[..., 3] == 0] = 0  # the colour of a fully transparent pixel is never seen (the game premultiplies alpha)
    h, w, _ = a.shape
    uniq, inv, counts = np.unique(a.reshape(-1, 4), axis=0, return_inverse=True, return_counts=True)
    inv = inv.reshape(-1)
    clear = uniq[:, 3] == 0  # fully transparent: its own palette entry, exactly
    keep = np.where(~clear)[0]
    pts = uniq[keep].astype(np.float32)
    pts_w = pts.copy()
    pts_w[:, 3] *= 3.0
    wts = counts[keep].astype(np.float64)
    reserved = 1 if clear.any() else 0
    n_col = colors - reserved
    if len(pts) <= n_col:
        pal = pts
    else:
        take = rng.choice(len(pts), size=min(len(pts), 60000), replace=False, p=wts / wts.sum())
        pal, _ = kmeans2(pts_w[take], n_col, minit="++", seed=3, iter=12, missing="warn")
        pal = np.nan_to_num(pal)
        pal[:, 3] /= 3.0
    pal = np.clip(np.rint(pal), 0, 255).astype(np.uint8)
    pal_w = pal.astype(np.float32)
    pal_w[:, 3] *= 3.0
    _, idx = cKDTree(pal_w).query(pts_w, workers=-1)
    full = np.zeros(len(uniq), dtype=np.int64)  # index 0 stays transparent
    full[keep] = idx.astype(np.int64) + reserved
    if reserved:
        pal = np.vstack([np.zeros((1, 4), np.uint8), pal])
    p = Image.fromarray(full[inv].reshape(h, w).astype(np.uint8), "P")
    flat = [int(v) for rgba in pal for v in rgba[:3]]
    p.putpalette(flat + [0] * (768 - len(flat)))
    buf = io.BytesIO()
    p.save(buf, "PNG", optimize=True, transparency=bytes(int(v) for v in pal[:, 3]))
    data = buf.getvalue()
    return data, Image.open(io.BytesIO(data)).convert("RGBA")


def error(a, b):
    """[(mean, max) abs colour error on a white and on a dark ground] of two RGBA pictures."""
    x = np.array(a.convert("RGBA"), dtype=np.float32)
    y = np.array(b.convert("RGBA"), dtype=np.float32)
    out = []
    for ground in (255.0, 40.0):
        def comp(z):
            al = z[..., 3:4] / 255.0
            return z[..., :3] * al + ground * (1 - al)
        d = np.abs(comp(x) - comp(y))
        out.append((float(d.mean()), float(d.max())))
    return out


def files(only=None):
    out = []
    for name, rels in GROUPS.items():
        if only in (None, name):
            out += rels
    return out


def cmd_sizes(only=None):
    before = after = 0
    worst = 0.0
    for rel in files(only):
        path = os.path.join(IMAGES, rel)
        im = Image.open(path).convert("RGBA")
        data, back = quantize(im)
        e = error(im, back)
        worst = max(worst, e[0][0], e[1][0])
        before += os.path.getsize(path)
        after += len(data)
    print("%d files: %d -> %d bytes (%d saved); worst mean colour error %.2f of 255" % (len(files(only)), before, after, before - after, worst))


def cmd_apply(only=None):
    saved = 0
    for rel in files(only):
        path = os.path.join(IMAGES, rel)
        data, _ = quantize(Image.open(path).convert("RGBA"))
        saved += os.path.getsize(path) - len(data)
        with open(path, "wb") as f:
            f.write(data)
    print("rewrote %d files, %d bytes saved: now run python3 tools/gen_defold.py" % (len(files(only)), saved))


def cmd_preview(outdir):
    os.makedirs(outdir, exist_ok=True)
    font = ImageFont.load_default()
    for key in PREVIEW:
        im = Image.open(os.path.join(IMAGES, key.replace("/", os.sep) + ".png")).convert("RGBA")
        data, back = quantize(im)
        game_w = 340 if key.startswith("logo") else 320 if key.startswith("notebook") else 220
        gh = round(im.height * game_w / im.width)
        e = error(im, back)
        label = "%s  %d KB -> %d KB  mean err %.2f  max %.0f" % (key, os.path.getsize(os.path.join(IMAGES, key + ".png")) // 1024,
                                                                  len(data) // 1024, max(e[0][0], e[1][0]), max(e[0][1], e[1][1]))
        w2 = game_w * 2
        sheet = Image.new("RGB", (w2 * 2 + 30, 22 + gh + 8 + gh * 2 + 12), (255, 255, 255))
        ImageDraw.Draw(sheet).text((10, 4), label + "   (left: now, right: palette; game size, then 2x)", fill=(0, 0, 0), font=font)

        def paste(img, at):
            base = Image.new("RGBA", img.size, (236, 228, 250, 255))
            base.alpha_composite(img)
            sheet.paste(base.convert("RGB"), at)
        for k, src in enumerate((im, back)):
            paste(src.resize((game_w, gh), Image.LANCZOS), (10 + k * (game_w + 10), 22))
            paste(src.resize((w2, gh * 2), Image.LANCZOS), (10 + k * (w2 + 10), 22 + gh + 8))
        sheet.save(os.path.join(outdir, "palette_" + key.replace("/", "_") + ".png"))
        print(label)


def main():
    args = sys.argv[1:]
    only = args[args.index("--only") + 1] if "--only" in args else None
    if only not in (None, "bit", "logo", "paper"):
        raise SystemExit("--only bit|logo|paper")
    if not args or args[0] == "sizes":
        cmd_sizes(only)
    elif args[0] == "preview" and len(args) >= 2:
        cmd_preview(args[1])
    elif args[0] == "apply":
        cmd_apply(only)
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
