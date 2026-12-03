#!/usr/bin/env python3
"""Generate the Defold resources that mirror the generated assets.

    python3 tools/gen_defold.py            # from anywhere; paths are repo-relative
    python3 tools/gen_defold.py --check    # exit 1 if any output would change

Reads whatever exists (manifests may be missing or partial; directories are
scanned as the source of truth, manifests only add metadata):
  assets/images/**.png          + assets/images/manifest.json (optional: nine-slice;
                                built-in defaults cover the known panels/buttons)
  assets/sounds/{notes,sfx}/*.ogg + assets/sounds/manifest.json (optional: the
                                key of each effect, the mixer contract)
  assets/music/<district>/<stem>.ogg   (Ogg headers: every stem of a district
                                must have the same length -> error otherwise)
  assets/music/songs/<song>.ogg  (the jukebox songs: one looping mix each, its own
                                length; the catalogue is songs[] of content/districts.json)
  assets/fonts/*.ttf            (a missing TTF falls back to another one, so
                                every font name always exists)
  content/districts.json        (district ids)
  client/i18n.lua, client/i18n_ko.lua, content/districts.json   (extra glyphs the fonts must contain)

Writes (never edit these by hand, re-run the generator instead):
  assets/gen/*.atlas            game, ui, bit, logo, ... (see grouping)
  assets/gen/placeholder.png    8x8 white image present in every atlas ("white")
  assets/gen/fonts/*.font       title, button, number, body, small (+ the same five with _ko: Korean)
  assets/gen/audio.go           audio game object: main/audio.script + one sound
                                component per note (group "notes"), sfx (group
                                "sfx"), music stem and jukebox song (group "music"; the
                                songs are components of the same object, so they are loaded
                                and held exactly like the stems)
  assets/gen/audio_web.go, assets/gen/web_main.collection, assets/gen/stubs/music/**.ogg
                                the web build's twins of the audio object and of main/main.collection:
                                the same components, but the music the web archive does not carry points at
                                a tiny silent stub of its own (see "remote music" below)
  main/overlay.gui, screens/*/*.gui   minimal GUI scenes (script, fonts,
                                textures, materials); their nodes are built in Lua
  client/assets_index.lua       registry of everything above for the scripts

Atlas grouping:
  game  = pieces + specials + blockers + board + fx      (level)
  ui    = ui (incl. ui/icons)                            (every screen)
  meta  = a curated copy of the game images the meta screens show (goal
          icons, pre-level boosters, a few white fx sprites); only the town
          GUI loads it, so the town never holds the 8 MB game atlas. The
          registry marks these images with also = {"meta"}.
  any other folder = an atlas named after the folder
Loose images (not in any atlas): districts/**, backgrounds/**, bit/** (the
mascot), logo/** and the map decorations map/deco_<district>_<n>. They ship as custom resources (game.project) and
screens load only the ones on display with image.load + gui.new_texture, so
the town holds one district's pictures instead of all of them, and a big
picture used on one screen does not keep a whole atlas page in memory.
Animation id of an image = its path under assets/images without ".png",
"/" replaced by "_" (pieces/red.png -> "pieces_red"); two images that map to
the same id get "_2", "_3", ... Output is sorted, so re-running on the same
inputs gives byte-identical files.
"""
import argparse
import fnmatch
import hashlib
import json
import os
import re
import struct
import sys
import zlib

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
IMAGES = "assets/images"
SOUNDS = "assets/sounds"
MUSIC = "assets/music"
SONGS_DIR = "songs"  # assets/music/songs/: the jukebox songs (a folder of tracks, not a district)
FONTS = "assets/fonts"
GEN = "assets/gen"
INDEX = "client/assets_index.lua"
AUDIO_SCRIPT = "/main/audio.script"
AUDIO_GO = GEN + "/audio.go"
AUDIO_WEB_GO = GEN + "/audio_web.go"   # the web build's audio object (remote music = silent stubs)
MAIN_COLLECTION = "main/main.collection"
WEB_MAIN = GEN + "/web_main.collection"  # main.collection of the web build: the same, with AUDIO_WEB_GO
STUB_SRC = "tools/audio/stub_silent.ogg"  # a fixed, checked-in silent Ogg Vorbis (3.5 KB): never re-encoded here
STUBS_DIR = GEN + "/stubs"             # one stub per remote track: a sound resource is shared by path, so each
                                       # component needs its own file, which resource.set_sound then replaces

GAME_GROUPS = ("pieces", "specials", "blockers", "board", "fx")
UI_GROUPS = ("ui", "icons")
LOOSE_GROUPS = ("districts", "backgrounds", "bit", "logo", "mapbg", "notebook")  # custom resources, loaded on demand
MAP_DECO_PREFIX = "map/deco_"  # map/deco_<district>_<n>: loose too (see is_map_deco), though the map atlas is its folder
# game.project's custom_resources lists these folders (the map folder also holds atlas images: web_custom_resources
# leaves those out of the web archive)
LOOSE_DIRS = tuple("/assets/images/" + g for g in LOOSE_GROUPS) + ("/assets/images/map",)
MIN_BG = (720, 1280)  # backgrounds below this look soft on 3x phones

# Nine-slice borders (left, top, right, bottom) when the images manifest has
# none: the panels and buttons stretch badly without them.
NINE_SLICE_DEFAULTS = [
    ("board/board_frame", [24, 24, 24, 24]),
    ("ui/button_*", [30, 30, 30, 40]),
    ("ui/moves_badge", [64, 64, 64, 64]),
    ("ui/panel", [40, 40, 40, 40]),
    ("ui/panel_*", [40, 40, 40, 40]),
    ("ui/ribbon", [112, 0, 112, 0]),
]

HEADER_PB = "# Generated by tools/gen_defold.py - do not edit, re-run the generator.\n"

# Fonts: name -> (ttf, size, outline_width, shadow_alpha, shadow_blur, shadow_y).
# A missing TTF is replaced by the first existing one of FONT_FALLBACK, then
# any TTF in assets/fonts, then the engine's builtin font (Latin only).
FONT_FALLBACK = ("Nunito-Black.ttf", "Nunito-Bold.ttf", "Rubik-Bold.ttf")
BUILTIN_FONT = "/builtins/fonts/vera_mo_bd.ttf"
FONT_SPECS = {
    "title": ("Nunito-Black.ttf", 72, 3.5, 0.28, 3, -4.0),
    "button": ("Nunito-Black.ttf", 44, 2.2, 0.24, 2, -2.5),
    "number": ("Nunito-Black.ttf", 40, 2.2, 0.24, 2, -2.5),
    "body": ("Nunito-Bold.ttf", 32, 0.0, 0.0, 0, 0.0),
    "small": ("Nunito-Bold.ttf", 24, 0.0, 0.0, 0, 0.0),
    # Korean (client/ui.lua picks "<name>_ko" for the ko language and for any text that holds Hangul), cut by
    # tools/ko_fonts.py from assets/fonts/ko (SIL OFL). The HTML5 build pays for every glyph of every font, so the
    # Korean set is small: title and button are ONE bank (same ttf and numbers: the build stores it once), body and
    # small are one bank, and the number font holds no Hangul (a number text with Hangul uses the button font). The
    # sizes are smaller than the Latin ones: the distance-field fonts scale up cleanly and a bank grows with size^2.
    "title_ko": ("ko/Jua-KS1001.ttf", 48, 3.5, 0.33, 2, -3.5),
    "button_ko": ("ko/Jua-KS1001.ttf", 48, 3.5, 0.33, 2, -3.5),
    "number_ko": ("ko/NotoSansKR-Bold-KS1001.ttf", 32, 2.4, 0.30, 2, -2.4),
    "body_ko": ("ko/NotoSansKR-Bold-KS1001.ttf", 28, 0.0, 0.0, 0, 0.0),
    "small_ko": ("ko/NotoSansKR-Bold-KS1001.ttf", 28, 0.0, 0.0, 0, 0.0),
}

# Images copied into the "meta" atlas (fnmatch patterns over image keys of the
# game atlas): what the start window, the shop, chests and the town effects
# draw. Missing files are simply left out.
META_ATLAS = (
    "pieces/*",
    "specials/riff", "specials/sub", "specials/disco",
    "blockers/record_box_1", "blockers/concrete_1", "blockers/noise", "blockers/balloon_red",
    "blockers/column_1", "blockers/mic", "blockers/coconut", "blockers/chain_1", "blockers/carpet",
    "blockers/conveyor", "blockers/boombox_3", "blockers/ice_2", "blockers/hay_2",
    "blockers/fog", "blockers/portal_in",
    "fx/spark", "fx/star_particle", "fx/confetti", "fx/glow_dot", "fx/ring", "fx/note",
)

# GUI scenes: path -> (script, atlases, materials[, max_nodes]). Only atlases
# that exist are referenced. District and background pictures are loose
# images (above). Materials: name -> material file (referenced only when the
# file exists). The town hosts the meta popups (gui/*.lua): more nodes.
GUI_SPECS = {
    "main/overlay.gui": ("/main/overlay.gui_script", ["ui"], []),
    "screens/splash/splash.gui": ("/screens/splash/splash.gui_script", ["ui"], []),
    "screens/town/town.gui": ("/screens/town/town.gui_script", ["ui", "meta"], ["grey"], 2048),
    "screens/level/level.gui": ("/screens/level/level.gui_script", ["game", "ui"], []),
    # the map pools its nodes (client/map_model.lua): a few hundred live at once; it hosts the start window
    "screens/map/map.gui": ("/screens/map/map.gui_script", ["ui", "map", "meta"], []),
}
MATERIALS = {"grey": "render/gui_grey.material"}
GUI_MAX_NODES = 1024

BASE_CHARS = "".join(chr(c) for c in range(32, 127))
CYRILLIC = "".join(chr(c) for c in range(0x410, 0x450)) + "Ёё"
LATIN1 = "".join(chr(c) for c in range(0xC0, 0x100))  # é in "Café", ü, ñ, ...
EXTRA_CHARS = "«»—–…№•×−·°€₽©® ‘’“”„"


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
def rel(*parts):
    return os.path.join(ROOT, *parts)


def res_path(relpath):
    """Repo-relative path -> Defold resource path."""
    return "/" + relpath.replace(os.sep, "/")


def pb_string(s):
    """Protobuf text-format string literal (non-ASCII as octal UTF-8 bytes)."""
    out = []
    for b in s.encode("utf-8"):
        c = chr(b)
        if c == "\\":
            out.append("\\\\")
        elif c == '"':
            out.append('\\"')
        elif c == "'":
            out.append("\\'")
        elif c == "\n":
            out.append("\\n")
        elif 32 <= b < 127:
            out.append(c)
        else:
            out.append("\\%03o" % b)
    return '"' + "".join(out) + '"'


def lua_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if head[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    w, h = struct.unpack(">II", head[16:24])
    return w, h


def jpg_size(path):
    """(w, h) of a baseline / progressive JPEG from its SOF marker, None if it is no JPEG."""
    with open(path, "rb") as f:
        data = f.read(1 << 16)
    if data[:2] != b"\xff\xd8":
        return None
    i = 2
    while i + 9 < len(data):
        if data[i] != 0xFF:
            i += 1
            continue
        m = data[i + 1]
        if m == 0xFF:
            i += 1
            continue
        if m in (0xD8, 0x01) or 0xD0 <= m <= 0xD7:
            i += 2
            continue
        seg = struct.unpack(">H", data[i + 2:i + 4])[0]
        if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
            h, w = struct.unpack(">HH", data[i + 5:i + 9])
            return w, h
        i += 2 + seg
    return None


def white_png(size=8):
    raw = b"".join(b"\x00" + b"\xff\xff\xff\xff" * size for _ in range(size))

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def load_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def list_files(base, ext):
    """Sorted repo-relative paths of files with ext under base (recursive)."""
    out = []
    root = rel(base)
    if not os.path.isdir(root):
        return out
    for dp, dns, fns in os.walk(root):
        dns.sort()
        for fn in sorted(fns):
            if fn.lower().endswith(ext) and not fn.startswith("."):
                out.append(os.path.relpath(os.path.join(dp, fn), ROOT).replace(os.sep, "/"))
    return sorted(out)


def ident(s):
    return re.sub(r"[^A-Za-z0-9_]", "_", s)


# ---------------------------------------------------------------------------
# images -> atlases
# ---------------------------------------------------------------------------
def district_ids():
    data = load_json(rel("content", "districts.json")) or {}
    return [d["id"] for d in data.get("districts", []) if isinstance(d, dict) and "id" in d]


def default_slice9(key):
    for pattern, borders in NINE_SLICE_DEFAULTS:
        if fnmatch.fnmatchcase(key, pattern):
            return list(borders)
    return None


def valid_slice9(ns, w, h):
    """Borders fit the image: left + right < w and top + bottom < h."""
    return ns[0] + ns[2] < w and ns[1] + ns[3] < h


def collect_images(warnings):
    """{image_key: {path, w, h, slice9?}} for every png under assets/images."""
    manifest = load_json(rel(IMAGES, "manifest.json"))
    if not isinstance(manifest, dict):
        warnings.append("images manifest missing: built-in nine-slice defaults used")
        manifest = {}
    mfiles = manifest.get("files", {})
    if not isinstance(mfiles, dict):
        mfiles = {}
    images = {}
    seen = {}
    for p in sorted(list_files(IMAGES, ".png") + list_files(IMAGES, ".jpg")):
        key = p[len(IMAGES) + 1:-4]
        jpg = p.endswith(".jpg")
        if jpg and not is_loose(key):
            raise SystemExit("a .jpg is only allowed for loose images (opaque backgrounds): " + p)
        if key in seen:
            raise SystemExit("%s and %s are the same image key: keep one" % (seen[key], p))
        seen[key] = p
        size = jpg_size(rel(p)) if jpg else png_size(rel(p))
        if not size or size[0] <= 0 or size[1] <= 0:
            warnings.append("skip (not a %s): %s" % ("jpg" if jpg else "png", p))
            continue
        e = {"path": p, "w": size[0], "h": size[1]}
        m = mfiles.get(key + ".png")
        ns = m.get("nine_slice") if isinstance(m, dict) else None
        from_manifest = True
        if isinstance(ns, (int, float)) and not isinstance(ns, bool):
            ns = [ns, ns, ns, ns]
        elif not (isinstance(ns, list) and len(ns) == 4 and all(isinstance(v, (int, float)) for v in ns)):
            ns, from_manifest = default_slice9(key), False
        if ns is not None:
            if valid_slice9(ns, size[0], size[1]):
                e["slice9"] = list(ns)  # left, top, right, bottom
            elif from_manifest:
                warnings.append("nine-slice %s does not fit %s (%dx%d): dropped" % (ns, key, size[0], size[1]))
        images[key] = e
    return images


def is_map_deco(key):
    """A decoration of a district on the map (map/deco_<district>_<n>): the one kind of loose image that lives in a
    folder (assets/images/map) which also holds atlas images."""
    return key.startswith(MAP_DECO_PREFIX) and key.count("/") == 1


def is_loose(key):
    return ("/" in key and key.split("/")[0] in LOOSE_GROUPS) or is_map_deco(key)


def atlas_for(key):
    """Atlas name for an image key like 'pieces/red', None for a loose image."""
    parts = key.split("/")
    top = parts[0]
    if len(parts) == 1:
        return "misc"
    if is_loose(key):
        return None
    if top in GAME_GROUPS:
        return "game"
    if top in UI_GROUPS:
        return "ui"
    return ident(top)


def meta_keys(images):
    """Image keys of the curated meta atlas (only images of the game atlas)."""
    return sorted(k for k in images if atlas_for(k) == "game"
                  and any(fnmatch.fnmatchcase(k, p) for p in META_ATLAS))


def plan_atlases(images):
    atlases = {"game": [], "ui": []}
    for key in sorted(images):
        a = atlas_for(key)
        if a is not None:
            atlases.setdefault(a, []).append(key)
    extra = meta_keys(images)
    if extra:
        atlases["meta"] = extra
    return {k: sorted(v) for k, v in sorted(atlases.items())}


def plan_anim_ids(atlases, warnings):
    """{image_key: anim id}, unique within each atlas ("white" is reserved).
    Copies in the meta atlas keep the id of their primary atlas."""
    out = {}
    for name, keys in atlases.items():
        if name == "meta":
            continue
        used = {"white"}
        for key in keys:
            base = key.replace("/", "_")
            aid, n = base, 1
            while aid in used:
                n += 1
                aid = "%s_%d" % (base, n)
            if aid != base:
                warnings.append("animation id clash in atlas %s: %s -> %s" % (name, key, aid))
            used.add(aid)
            out[key] = aid
    return out


def check_loose(images, dids, warnings):
    for key, e in sorted(images.items()):
        if not is_loose(key):
            continue
        parts = key.split("/")
        if parts[0] == "districts" and parts[1] not in dids:
            warnings.append("image of a district that is not in content/districts.json: " + key)
        if is_map_deco(key) and map_deco_district(key, dids) is None:
            warnings.append("map decoration of a district that is not in content/districts.json: " + key)
        name = parts[-1]
        # the tiles of the map (mapbg/bg_*, 720 px wide, 1 logical px = 1 px) are drawn smaller than a full screen
        if parts[0] != "mapbg" and (parts[0] == "backgrounds" or name.startswith("bg")) and (e["w"] < MIN_BG[0] or e["h"] < MIN_BG[1]):
            warnings.append("low-res background %s (%dx%d): drawn at up to %.1fx on a 3x phone, ask for %dx%d" % (
                key, e["w"], e["h"], 1170 * 1280 / 720 / e["h"], MIN_BG[0], MIN_BG[1]))


def project_custom_resources():
    """The custom_resources entries of game.project, in order ([] when it cannot be read)."""
    try:
        with open(rel("game.project"), encoding="utf-8") as f:
            text = f.read()
    except OSError:
        return []
    m = re.search(r"^custom_resources\s*=\s*(.*)$", text, re.M)
    return [x.strip().rstrip("/") for x in (m.group(1).split(",") if m else []) if x.strip()]


def check_custom_resources(warnings):
    if not os.path.isfile(rel("game.project")):
        return
    have = set(project_custom_resources())
    for d in LOOSE_DIRS:
        if d not in have:
            warnings.append("game.project custom_resources lacks %s: its loose images will not load" % d)


# ---------------------------------------------------------------------------
# remote pictures of the web build
# ---------------------------------------------------------------------------
# The web archive must be small (players on slow links download all of it before the first frame), so it carries
# the shared loose images and those of the FIRST district of content/districts.json only. Every loose image of any
# other district is "remote": the web build ships it as a plain file next to index.html (packs/<path under
# assets/images>, copied by tools/build_web.sh from the list WEB_PACKS) and client/packs.lua downloads it when the
# player gets there. Its registry entry says remote = "packs/<path>?v=<content hash>" (a new picture is a new
# address, so a release never shows a stale one from the browser's cache), bytes (the size, checked on arrival) and
# district. Which district a picture belongs to comes from its key: districts/<id>/... , mapbg/<name>_<id> (the
# map tile bg_<id>, the gate gate_<id>) and map/deco_<id>_<n> (the decorations of the map), so a district added later
# needs no code here. Other platforms keep every picture in their archive: game.project lists the whole folders, and
# only the web build applies WEB_SETTINGS (bob --settings), whose custom_resources leave the remote files out; its
# [glow] packs = 1 tells the game to fetch.
#
# The map decorations are loose images that live next to atlas images (the nodes and the dots of the map, in
# assets/images/map): they are kept out of the map atlas (the decorations of districts the player has not reached
# must not cost the first download: all 142 were 6.1 MB of the archive) and the web archive carries the loose ones of
# the first district only. They are marked `lazy` in the registry: they are NOT in the pack of their district
# (client/packs.lua prefetches that, and content/map.json draws no decoration at the moment): the map screen asks
# for one when it is about to draw it.
WEB_SETTINGS = GEN + "/web.settings"
WEB_PACKS = GEN + "/web_packs.txt"
PACKS_DIR = "packs"
ANIMATIONS = "content/animations.json"
SHARED_PACK = "*"  # the "district" of the remote pictures that belong to no district (Bit's frames): packs.SHARED


def bit_remote_keys(warnings=None, images=None):
    """Image keys of the frames of the Bit animations that content/animations.json marks `remote: true` (frames the
    player does not see in the first minutes): files in packs/ in the web build, fetched in the background."""
    data = load_json(rel(ANIMATIONS)) or {}
    anims = (data.get("bit") or {}).get("anims") or {}
    out = set()
    for name in sorted(anims):
        a = anims[name]
        if not isinstance(a, dict) or a.get("remote") is not True:
            continue
        if isinstance(a.get("images"), list):
            keys = [k for k in a["images"] if isinstance(k, str)]
        elif isinstance(a.get("prefix"), str) and isinstance(a.get("frames"), int):
            keys = ["%s%d" % (a["prefix"], i) for i in range(1, a["frames"] + 1)]
        else:
            keys = []
        for k in keys:
            if images is not None and k not in images:
                if warnings is not None:
                    warnings.append("animation %s is remote but its picture %s does not exist" % (name, k))
            elif images is not None and not is_loose(k):
                if warnings is not None:
                    warnings.append("animation %s is remote but %s is not a loose image: left in the archive" % (name, k))
            else:
                out.add(k)
    return out


def map_deco_district(key, dids):
    """District id of a map decoration map/deco_<district>_<n> (district ids hold underscores too), or None."""
    m = re.match(r"^" + re.escape(MAP_DECO_PREFIX) + r"(.+)_[0-9]+$", key)
    return m.group(1) if m and m.group(1) in dids else None


def pack_district(key, dids):
    """District id a loose image belongs to (None: shared by every district)."""
    parts = key.split("/")
    if is_map_deco(key):
        return map_deco_district(key, dids)
    if parts[0] == "districts" and len(parts) >= 3:
        return parts[1]
    if parts[0] == "mapbg" and len(parts) == 2 and "_" in parts[1]:
        did = parts[1].split("_", 1)[1]
        if did in dids:
            return did
    return None


def pack_order(key):
    """Sort key of a remote image within its district: what the player sees first comes first (the room, the grey
    ghosts of the items not restored yet, the level background), then the restored items, the concert look, the map."""
    name = key.split("/")[-1]
    if key.startswith("mapbg/"):
        rank = 5
    elif name == "bg":
        rank = 0
    elif name.endswith("_ghost"):
        rank = 1
    elif name == "level_bg":
        rank = 2
    elif name.startswith("bg_"):
        rank = 4
    else:
        rank = 3
    return (rank, key)


def plan_remote(images, dids, bit_remote=()):
    """{image_key: {district, url, bytes, lazy}} of the loose images that are not in the web archive. Bit's frames of
    the animations marked remote (bit_remote) belong to the shared pack SHARED_PACK."""
    first = dids[0] if dids else None
    out = {}
    for key in sorted(images):
        if not is_loose(key):
            continue
        did = SHARED_PACK if key in bit_remote else pack_district(key, dids)
        if did is None or did == first:
            continue
        path = images[key]["path"]
        with open(rel(path), "rb") as f:
            data = f.read()
        out[key] = {
            "district": did,
            "url": "%s/%s?v=%s" % (PACKS_DIR, path[len(IMAGES) + 1:], hashlib.sha1(data).hexdigest()[:10]),
            "bytes": len(data),
            "lazy": is_map_deco(key),
        }
    return out


def web_custom_resources(remote_paths, atlas_paths=()):
    """game.project's custom_resources with every remote file left out: a folder that holds one is replaced by its
    folders and files that hold none (the smallest such list). The files of atlas images that lie in a listed folder
    (the nodes of the map next to its decorations) are left out too: the archive holds them in their atlas."""
    skip = set(remote_paths) | set(atlas_paths)

    def cover(relpath):
        full = rel(relpath)
        if not os.path.isdir(full):
            return [] if relpath in skip else ["/" + relpath]
        if not any(p == relpath or p.startswith(relpath + "/") for p in skip):
            return ["/" + relpath]
        out = []
        for name in sorted(os.listdir(full)):
            if not name.startswith("."):
                out += cover(relpath + "/" + name)
        return out

    entries = []
    for e in project_custom_resources():
        entries += cover(e.lstrip("/"))
    return entries


def web_settings_text(remote_paths, atlas_paths=()):
    # bob's settings parser takes no comment lines: the note that the file is generated is a key of [glow]
    return "\n".join([
        "[project]",
        "custom_resources = " + ",".join(web_custom_resources(remote_paths, atlas_paths)),
        "",
        "[bootstrap]",
        "main_collection = /" + WEB_MAIN + "c",
        "",
        "[glow]",
        "packs = 1",
        "packs_note = generated by tools/gen_defold.py for the web build only, do not edit",
    ]) + "\n"


def atlas_text(keys, images, anims):
    lines = [HEADER_PB.rstrip("\n")]
    entries = [("white", res_path(GEN + "/placeholder.png"))]
    entries += [(anims[k], res_path(images[k]["path"])) for k in keys]
    for aid, path in entries:
        lines += [
            "animations {",
            "  id: " + pb_string(aid),
            "  images {",
            "    image: " + pb_string(path),
            "  }",
            "  playback: PLAYBACK_NONE",
            "}",
        ]
    lines += ["margin: 2", "extrude_borders: 2", "inner_padding: 0"]
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------
# fonts
# ---------------------------------------------------------------------------
def is_hangul(c):
    return 0xAC00 <= ord(c) <= 0xD7A3


def _file_chars(paths):
    chars = set()
    for p in paths:
        try:
            with open(p, encoding="utf-8") as f:
                chars |= {c for c in f.read() if ord(c) >= 0x80}
        except OSError:
            pass
    return chars


def content_chars():
    """Non-ASCII, non-Hangul characters used by the UI strings and the content names."""
    chars = _file_chars((rel("client", "i18n.lua"), rel("content", "districts.json")))
    return "".join(sorted(c for c in chars if not is_hangul(c)))


def ko_content_chars():
    """Hangul syllables of every text, plus the other non-ASCII marks of the Korean texts only: the glyphs the ko
    fonts get (Latin accents and Cyrillic of the other languages are not in them)."""
    hangul = {c for c in _file_chars((rel("client", "i18n.lua"), rel("client", "i18n_ko.lua"),
                                       rel("content", "districts.json"), rel("content", "genres.json"))) if is_hangul(c)}
    marks = {c for c in _file_chars((rel("client", "i18n_ko.lua"),)) if not is_hangul(c) and not 0x400 <= ord(c) <= 0x4FF}
    return "".join(sorted(hangul | marks))


def font_cmap(ttf):
    try:
        from fontTools.ttLib import TTFont  # optional: filters glyphs the font lacks
    except ImportError:
        return None
    try:
        return set(TTFont(ttf).getBestCmap().keys())
    except Exception:  # noqa: BLE001 - a broken font should not stop the generator
        return None


def font_text(name, spec, chars, font_path):
    ttf, size, outline, shadow_a, shadow_blur, shadow_y = spec
    lines = [
        HEADER_PB.rstrip("\n"),
        "font: " + pb_string(font_path),
        'material: "/builtins/fonts/font-df.material"',
        "size: %d" % size,
        "antialias: 1",
        "alpha: 1.0",
        "outline_alpha: %.1f" % (1.0 if outline > 0 else 0.0),
        "outline_width: %.1f" % outline,
        "shadow_alpha: %.2f" % shadow_a,
        "shadow_blur: %d" % shadow_blur,
        "shadow_x: 0.0",
        "shadow_y: %.1f" % shadow_y,
        "output_format: TYPE_DISTANCE_FIELD",
        "all_chars: false",
        "cache_width: 0",
        "cache_height: 0",
        "render_mode: %s" % ("MODE_MULTI_LAYER" if (outline > 0 or shadow_a > 0) else "MODE_SINGLE_LAYER"),
        "characters: " + pb_string(chars),
    ]
    return "\n".join(lines) + "\n"


def resolve_ttf(ttf, warnings):
    """Resource path and local path of the TTF for a font spec, with fallbacks."""
    def usable(name):
        p = rel(FONTS, name)
        return os.path.isfile(p) and os.path.getsize(p) > 0
    if usable(ttf):
        return res_path(FONTS + "/" + ttf), rel(FONTS, ttf)
    others = [f for f in FONT_FALLBACK if usable(f)]
    others += [os.path.basename(p) for p in list_files(FONTS, ".ttf") if usable(os.path.basename(p))]
    if others:
        warnings.append("font %s missing: using %s" % (ttf, others[0]))
        return res_path(FONTS + "/" + others[0]), rel(FONTS, others[0])
    warnings.append("font %s missing and no TTF in %s: using the builtin font (no Cyrillic)" % (ttf, FONTS))
    return BUILTIN_FONT, None


def plan_fonts(warnings):
    """Every font name of FONT_SPECS, always (gui.set_font must never fail)."""
    wanted = BASE_CHARS + CYRILLIC + LATIN1 + EXTRA_CHARS + content_chars()
    wanted_ko = BASE_CHARS + "×−…‘’“”" + ko_content_chars()
    wanted_ko_plain = "".join(c for c in wanted_ko if not is_hangul(c))  # number_ko: no syllables
    out = {}
    for name, spec in sorted(FONT_SPECS.items()):
        font_path, local = resolve_ttf(spec[0], warnings)
        cmap = font_cmap(local) if local else None
        chars = sorted(set(wanted_ko_plain if name == "number_ko" else wanted_ko if name.endswith("_ko") else wanted))
        if cmap is not None:
            chars = [c for c in chars if ord(c) in cmap or c == " "]
        out[name] = (spec, "".join(chars), font_path)
    return out


# ---------------------------------------------------------------------------
# sounds -> audio game object
# ---------------------------------------------------------------------------
NOTE_RE = re.compile(r"^([a-z]+)_(\d+)$")
STEM_TOLERANCE = 0.001  # seconds
# The parts of the manifest's mixer contract the engine reads.
MIXER_KEYS = ("notes_same_tick", "group_gain_db", "music_in_level_db", "music_big_combo_db")


def ogg_duration(path):
    """(seconds, sample_rate) of an Ogg Vorbis file from its headers, or None."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return None
    i = data.find(b"OggS")
    if i < 0 or len(data) < i + 28:
        return None
    body = i + 27 + data[i + 26]
    packet = data[body:body + 16]
    if packet[:7] != b"\x01vorbis" or len(packet) < 16:
        return None
    rate = struct.unpack("<I", packet[12:16])[0]
    j = data.rfind(b"OggS")
    if rate <= 0 or j < 0 or len(data) < j + 14:
        return None
    granule = struct.unpack("<q", data[j + 6:j + 14])[0]
    if granule <= 0:
        return None
    return granule / rate, rate


def sounds_manifest(warnings):
    m = load_json(rel(SOUNDS, "manifest.json"))
    if not isinstance(m, dict):
        warnings.append("sounds manifest missing: no effect keys (tonal effects play in C), default mixer contract")
        return {}, {}
    keys = {}
    for e in m.get("sfx", []) if isinstance(m.get("sfx"), list) else []:
        if isinstance(e, dict) and isinstance(e.get("name"), str):
            k = e.get("key")
            if isinstance(k, str) and k:
                keys[e["name"]] = k
    src = m.get("mixer") if isinstance(m.get("mixer"), dict) else {}
    mixer = {k: src[k] for k in MIXER_KEYS if k in src}
    if isinstance(mixer.get("notes_same_tick"), dict):  # numbers only, not the prose
        mixer["notes_same_tick"] = {k: v for k, v in mixer["notes_same_tick"].items() if k != "rule"}
    return keys, mixer


def song_catalogue():
    """Ids of the jukebox songs named by content/districts.json and content/genres.json (songs[] of every genre)."""
    return [sid for sid, _ in song_owners()]


def song_owners():
    """[(song id, id of the district or genre whose songs[] lists it)] of content/districts.json, then genres.json."""
    data = load_json(rel("content", "districts.json")) or {}
    extra = load_json(rel("content", "genres.json")) or {}
    out = []
    for d in list(data.get("districts", [])) + list(extra.get("genres", [])):
        for s in (d.get("songs") or []) if isinstance(d, dict) else []:
            if isinstance(s, dict) and isinstance(s.get("id"), str):
                out.append((s["id"], d.get("id") if isinstance(d.get("id"), str) else ""))
    return out


def first_district_audio():
    """(id of the first district of content/districts.json, ids of its OWN songs[]): the music the web archive keeps.
    The songs of the genres that sit in that district (content/genres.json, "district": "cafe") are not its own."""
    data = load_json(rel("content", "districts.json")) or {}
    ds = [d for d in data.get("districts", []) if isinstance(d, dict) and isinstance(d.get("id"), str)]
    if not ds:
        return None, set()
    return ds[0]["id"], {s["id"] for s in (ds[0].get("songs") or []) if isinstance(s, dict) and isinstance(s.get("id"), str)}


# remote music
# ---------------------------------------------------------------------------
# The music of the web build, like its pictures, is fetched when the player needs it: the archive keeps the notes and
# effects, the theme stems of the FIRST district of content/districts.json and that district's OWN jukebox songs
# (songs[] of its entry); every other theme stem and every other song (the genres' too, whatever district they say)
# is "remote": the web archive holds a silent stub of its own in its place (STUBS_DIR, audio_web.go, web_main.collection),
# the real file ships as packs/music/<path under assets/music>?v=<content hash> next to index.html (tools/build_web.sh
# copies the files of WEB_PACKS) and client/music_gate.lua installs it with resource.set_sound once it has come. The
# rule reads content only: a district added later splits by itself. Other platforms and the tests keep audio.go.
def remote_music(path, district):
    with open(rel(path), "rb") as f:
        data = f.read()
    return {
        "path": path,
        "url": "%s/music/%s?v=%s" % (PACKS_DIR, path[len(MUSIC) + 1:], hashlib.sha1(data).hexdigest()[:10]),
        "bytes": len(data),
        "district": district,
        "stub": "%s/music/%s" % (STUBS_DIR, path[len(MUSIC) + 1:]),
    }


def plan_sounds(warnings, errors):
    notes, sfx, music, loops, songs = {}, {}, {}, {}, {}
    comps = []  # (id, path, looping, group)
    for p in list_files(SOUNDS + "/notes", ".ogg"):
        name = os.path.basename(p)[:-4]
        m = NOTE_RE.match(name)
        if not m:
            continue
        if ogg_duration(rel(p)) is None:
            warnings.append("skip (not an Ogg Vorbis file): " + p)
            continue
        cid = "note_" + ident(name)
        notes.setdefault(m.group(1), {})[int(m.group(2))] = cid
        comps.append((cid, p, 0, "notes"))
    for p in list_files(SOUNDS + "/sfx", ".ogg"):
        name = os.path.basename(p)[:-4]
        if ogg_duration(rel(p)) is None:
            warnings.append("skip (not an Ogg Vorbis file): " + p)
            continue
        cid = "sfx_" + ident(name)
        sfx[name] = cid
        comps.append((cid, p, 0, "sfx"))
    lengths = {}
    first, first_songs = first_district_audio()
    owner = dict(song_owners())
    remote, remote_groups = {}, {}  # music the web archive replaces by stubs: {component id: entry}, {district: [ids]}
    for p in list_files(MUSIC, ".ogg"):
        parts = p[len(MUSIC) + 1:-4].split("/")
        if len(parts) != 2:
            continue
        did, stem = parts
        info = ogg_duration(rel(p))
        if info is None:
            warnings.append("skip (not an Ogg Vorbis file): " + p)
            continue
        if did == SONGS_DIR:  # a jukebox song: one looping file, its own loop length
            cid = "song_" + ident(stem)
            songs[stem] = {"id": cid, "loop": round(info[0], 6)}
            comps.append((cid, p, 1, "music"))
            if stem not in first_songs:
                remote[cid] = remote_music(p, owner.get(stem, ""))
            continue
        cid = "music_" + ident(did) + "_" + ident(stem)
        music.setdefault(did, {})[stem] = cid
        lengths.setdefault(did, {})[stem] = info[0]
        comps.append((cid, p, 1, "music"))
        if did != first:
            remote[cid] = remote_music(p, did)
            remote_groups.setdefault(did, []).append(cid)
    for did, stems in sorted(lengths.items()):
        lo, hi = min(stems.values()), max(stems.values())
        loops[did] = round(max(stems.values()), 6)
        if hi - lo > STEM_TOLERANCE:
            detail = ", ".join("%s %.4f s" % (k, v) for k, v in sorted(stems.items()))
            errors.append("stems of %s differ in length by %.1f ms (they would drift apart): %s" % (
                did, (hi - lo) * 1000, detail))
    comps.sort()
    sfx_keys, mixer = sounds_manifest(warnings)
    sfx_keys = {k: v for k, v in sfx_keys.items() if k in sfx}
    for sid in song_catalogue():
        if sid not in songs:
            warnings.append("song %s of content/districts.json has no %s/%s/%s.ogg" % (sid, MUSIC, SONGS_DIR, sid))
    for sid in sorted(songs):
        if sid not in song_catalogue():
            warnings.append("%s/%s/%s.ogg is not a song of content/districts.json" % (MUSIC, SONGS_DIR, sid))
    return {"notes": notes, "sfx": sfx, "music": music, "loops": loops, "songs": songs, "sfx_keys": sfx_keys,
            "mixer": mixer, "remote": remote, "remote_groups": remote_groups}, comps


def audio_go_text(comps, remote=None):
    """The audio object. With `remote` (the web build's twin): the components of the remote music point at their stub."""
    remote = remote or {}
    lines = [
        HEADER_PB.rstrip("\n"),
        "components {",
        '  id: "audio"',
        "  component: " + pb_string(AUDIO_SCRIPT),
        "}",
    ]
    for cid, path, looping, group in comps:
        if cid in remote:
            path = remote[cid]["stub"]
        data = ("sound: %s\nlooping: %d\ngroup: %s\ngain: 1.0\npan: 0.0\nspeed: 1.0\nloopcount: 0\n"
                % (pb_string(res_path(path)), looping, pb_string(group)))
        lines += [
            "embedded_components {",
            "  id: " + pb_string(cid),
            '  type: "sound"',
            "  data: " + pb_string(data),
            "}",
        ]
    return "\n".join(lines) + "\n"


def web_audio_outputs(comps, remote, warnings):
    """The web build's audio object, its stubs and its main collection (see "remote music")."""
    outputs = {}
    try:
        with open(rel(STUB_SRC), "rb") as f:
            stub = f.read()
    except OSError:
        stub = b""
    if ogg_duration(rel(STUB_SRC)) is None:
        warnings.append("%s is not an Ogg Vorbis file: the web build cannot stub its remote music" % STUB_SRC)
    for r in remote.values():
        outputs[r["stub"]] = stub  # one file per component: a resource shared by path would share its data
    outputs[AUDIO_WEB_GO] = audio_go_text(comps, remote).encode("utf-8")
    try:
        with open(rel(MAIN_COLLECTION), "rb") as f:
            text = f.read().decode("utf-8").replace("\r\n", "\n")
    except OSError:
        return outputs
    needle = 'prototype: "/%s"' % AUDIO_GO
    if text.count(needle) != 1:
        raise SystemExit("%s must instance %s exactly once (the web build swaps it for %s)" % (MAIN_COLLECTION, AUDIO_GO, AUDIO_WEB_GO))
    outputs[WEB_MAIN] = text.replace(needle, 'prototype: "/%s"' % AUDIO_WEB_GO).encode("utf-8")
    return outputs


# ---------------------------------------------------------------------------
# GUI scenes
# ---------------------------------------------------------------------------
def gui_textures(groups, atlases):
    return [g for g in groups if g in atlases]


def gui_materials(names):
    return [n for n in names if n in MATERIALS and os.path.isfile(rel(MATERIALS[n]))]


def gui_text(script, textures, fonts, materials, max_nodes=GUI_MAX_NODES):
    lines = [HEADER_PB.rstrip("\n"), "script: " + pb_string(script)]
    for f in fonts:
        lines += ["fonts {", "  name: " + pb_string(f), "  font: " + pb_string(res_path(GEN + "/fonts/" + f + ".font")), "}"]
    for t in textures:
        lines += ["textures {", "  name: " + pb_string(t), "  texture: " + pb_string(res_path(GEN + "/" + t + ".atlas")), "}"]
    for m in materials:
        lines += ["materials {", "  name: " + pb_string(m), "  material: " + pb_string(res_path(MATERIALS[m])), "}"]
    lines += [
        'material: "/builtins/materials/gui.material"',
        "adjust_reference: ADJUST_REFERENCE_DISABLED",
        "max_nodes: %d" % max_nodes,
    ]
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------
# Lua registry
# ---------------------------------------------------------------------------
def lua_value(v, indent=""):
    """Plain JSON-like value -> Lua literal (sorted keys, deterministic)."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return "%.10g" % v if isinstance(v, float) else "%d" % v
    if isinstance(v, str):
        return lua_string(v)
    if isinstance(v, list):
        return "{ " + ", ".join(lua_value(x) for x in v) + " }" if v else "{}"
    if isinstance(v, dict):
        items = []
        for k in sorted(v):
            key = k if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k) else "[" + lua_string(k) + "]"
            items.append("%s = %s" % (key, lua_value(v[k])))
        return "{ " + ", ".join(items) + " }"
    return "nil"


def index_text(images, atlases, anims, fonts, sounds, guis, remote=None):
    remote = remote or {}
    also = set(atlases.get("meta", []))
    L = ["-- Generated by tools/gen_defold.py - do not edit, re-run the generator.",
         "-- Registry of the Defold resources built from assets/: scripts look",
         "-- things up here (usually through client/assets.lua) instead of",
         "-- hard-coding names, so a missing image or sound is a nil, not a crash.",
         "return {"]
    L.append("\tatlases = {")
    for name, keys in atlases.items():
        L.append("\t\t%s = { path = %s, anims = { %s } }," % (
            ident(name), lua_string(res_path(GEN + "/" + name + ".atlas")),
            ", ".join(lua_string(a) for a in ["white"] + [anims[k] for k in keys])))
    L.append("\t},")
    L.append("\t-- atlas images {atlas, anim, w, h, slice9?, also? = {atlases holding a copy}};")
    L.append("\t-- loose images {file, w, h}; those the web archive leaves out also {remote = address relative to")
    L.append("\t-- index.html, bytes, district} (client/packs.lua downloads them in the web build); lazy = true: not")
    L.append("\t-- prefetched with the pack of the district, the screen asks for it when it draws it (map decorations)")
    L.append("\timages = {")
    for key in sorted(images):
        e = images[key]
        extra = (", slice9 = { %s }" % ", ".join("%g" % v for v in e["slice9"])) if "slice9" in e else ""
        a = atlas_for(key)
        if a is None:
            r = remote.get(key)
            if r:
                extra += ", remote = %s, bytes = %d, district = %s" % (
                    lua_string(r["url"]), r["bytes"], lua_string(r["district"]))
                if r.get("lazy"):
                    extra += ", lazy = true"
            L.append("\t\t[%s] = { file = %s, w = %d, h = %d%s }," % (
                lua_string(key), lua_string(res_path(e["path"])), e["w"], e["h"], extra))
        else:
            if key in also:
                extra += ', also = { "meta" }'
            L.append("\t\t[%s] = { atlas = %s, anim = %s, w = %d, h = %d%s }," % (
                lua_string(key), lua_string(a), lua_string(anims[key]), e["w"], e["h"], extra))
    L.append("\t},")
    L.append("\t-- the remote images of each district (not the lazy ones), in the order they are fetched (pack_order)")
    L.append("\tpacks = {")
    groups = {}
    for key in sorted(remote, key=pack_order):
        if not remote[key].get("lazy"):
            groups.setdefault(remote[key]["district"], []).append(key)
    for did in sorted(groups):
        L.append("\t\t[%s] = { %s }," % (lua_string(did), ", ".join(lua_string(k) for k in groups[did])))
    L.append("\t},")
    L.append("\tfonts = {")
    for name in sorted(fonts):
        spec, _, font_path = fonts[name]
        L.append("\t\t%s = { path = %s, size = %d, ttf = %s }," % (
            name, lua_string(res_path(GEN + "/fonts/" + name + ".font")), spec[1], lua_string(font_path)))
    L.append("\t},")
    L.append("\tsounds = {")
    L.append("\t\tnotes = {")
    for color in sorted(sounds["notes"]):
        items = sounds["notes"][color]
        L.append("\t\t\t%s = { %s }," % (ident(color), ", ".join(
            "[%d] = %s" % (n, lua_string(items[n])) for n in sorted(items))))
    L.append("\t\t},")
    L.append("\t\tsfx = {")
    for name in sorted(sounds["sfx"]):
        L.append("\t\t\t[%s] = %s," % (lua_string(name), lua_string(sounds["sfx"][name])))
    L.append("\t\t},")
    L.append("\t\t-- key of each tonal effect (manifest): transposed to the district key like the notes")
    L.append("\t\tsfx_keys = %s," % lua_value(sounds["sfx_keys"]))
    L.append("\t\tmusic = {")
    for did in sorted(sounds["music"]):
        stems = sounds["music"][did]
        L.append("\t\t\t[%s] = { %s }," % (lua_string(did), ", ".join(
            "[%s] = %s" % (lua_string(s), lua_string(stems[s])) for s in sorted(stems))))
    L.append("\t\t},")
    L.append("\t\t-- loop length of each district track in seconds (from the Ogg headers)")
    L.append("\t\tloops = %s," % lua_value(sounds["loops"]))
    L.append("\t\t-- jukebox songs: one looping mix each {component id, loop length in seconds (from the Ogg header)}")
    L.append("\t\tsongs = %s," % lua_value(sounds["songs"]))
    L.append("\t\t-- the web build swaps these tracks (component id -> {address relative to index.html, bytes, district}) for")
    L.append("\t\t-- silent stubs and downloads the real files (client/packs.lua, client/music_gate.lua); the other builds")
    L.append("\t\t-- ignore this table. `packs`: the stems of each district's theme, fetched together")
    L.append("\t\tremote = {")
    for cid in sorted(sounds["remote"]):
        r = sounds["remote"][cid]
        L.append("\t\t\t[%s] = { remote = %s, bytes = %d, district = %s }," % (
            lua_string(cid), lua_string(r["url"]), r["bytes"], lua_string(r["district"])))
    L.append("\t\t},")
    L.append("\t\tpacks = {")
    for did in sorted(sounds["remote_groups"]):
        L.append("\t\t\t[%s] = { %s }," % (lua_string(did), ", ".join(lua_string(c) for c in sorted(sounds["remote_groups"][did]))))
    L.append("\t\t},")
    L.append("\t\t-- mixer contract of the audio agent (assets/sounds/manifest.json -> mixer)")
    L.append("\t\tmixer = %s," % lua_value(sounds["mixer"]))
    L.append("\t},")
    L.append("\tguis = {")
    for path in sorted(guis):
        tex, mats = guis[path]
        L.append("\t\t[%s] = { textures = %s, materials = %s }," % (
            lua_string(res_path(path)), lua_value(tex), lua_value(mats)))
    L.append("\t},")
    L.append("}")
    return "\n".join(L) + "\n"


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def build_outputs(warnings, errors):
    outputs = {}  # repo-relative path -> bytes
    images = collect_images(warnings)
    dids = district_ids()
    check_loose(images, dids, warnings)
    check_custom_resources(warnings)
    atlases = plan_atlases(images)
    anims = plan_anim_ids(atlases, warnings)
    outputs[GEN + "/placeholder.png"] = white_png()
    for name, keys in atlases.items():
        outputs[GEN + "/" + name + ".atlas"] = atlas_text(keys, images, anims).encode("utf-8")
    fonts = plan_fonts(warnings)
    for name, (spec, chars, font_path) in fonts.items():
        outputs[GEN + "/fonts/" + name + ".font"] = font_text(name, spec, chars, font_path).encode("utf-8")
    sounds, comps = plan_sounds(warnings, errors)
    outputs[AUDIO_GO] = audio_go_text(comps).encode("utf-8")
    outputs.update(web_audio_outputs(comps, sounds["remote"], warnings))
    guis = {}
    for path, spec in sorted(GUI_SPECS.items()):
        script, groups, mats = spec[:3]
        max_nodes = spec[3] if len(spec) > 3 else GUI_MAX_NODES
        tex = gui_textures(groups, atlases)
        mat = gui_materials(mats)
        guis[path] = (tex, mat)
        outputs[path] = gui_text(script, tex, sorted(fonts), mat, max_nodes).encode("utf-8")
    remote = plan_remote(images, dids, bit_remote_keys(warnings, images))
    remote_paths = {images[k]["path"] for k in remote}
    atlas_paths = {images[k]["path"] for k in images if atlas_for(k) is not None}
    outputs[WEB_SETTINGS] = web_settings_text(remote_paths, atlas_paths).encode("utf-8")
    remote_files = remote_paths | {r["path"] for r in sounds["remote"].values()}
    outputs[WEB_PACKS] = "".join(p + "\n" for p in sorted(remote_files)).encode("utf-8")
    outputs[INDEX] = index_text(images, atlases, anims, fonts, sounds, guis, remote).encode("utf-8")
    stats = {"images": len(images), "atlases": len(atlases), "fonts": len(fonts), "sounds": len(comps),
             "loose": sum(1 for k in images if is_loose(k)), "remote": len(remote),
             "remote_bytes": sum(r["bytes"] for r in remote.values()),
             "music_remote": len(sounds["remote"]), "music_bytes": sum(r["bytes"] for r in sounds["remote"].values())}
    return outputs, stats


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="exit 1 if outputs are out of date or assets are inconsistent")
    args = ap.parse_args()
    warnings, errors = [], []
    outputs, stats = build_outputs(warnings, errors)
    changed = []
    for path, data in sorted(outputs.items()):
        full = rel(path)
        try:
            with open(full, "rb") as f:
                if f.read() == data:
                    continue
        except OSError:
            pass
        changed.append(path)
        if not args.check:
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)
    # the generator owns assets/gen: remove outputs that are no longer produced
    stale = []
    gen_root = rel(GEN)
    if os.path.isdir(gen_root):
        for dp, _, fns in os.walk(gen_root):
            for fn in fns:
                p = os.path.relpath(os.path.join(dp, fn), ROOT).replace(os.sep, "/")
                if p not in outputs:
                    stale.append(p)
                    if not args.check:
                        os.remove(os.path.join(dp, fn))
    print("gen_defold: %(images)d images (%(loose)d loose, %(remote)d of them remote in the web build: "
          "%(remote_bytes)d bytes), %(atlases)d atlases, %(fonts)d fonts, %(sounds)d sound components "
          "(%(music_remote)d of them remote in the web build: %(music_bytes)d bytes)" % stats)
    for w in warnings:
        print("warning: " + w, file=sys.stderr)
    for p in changed:
        print(("out of date: " if args.check else "wrote ") + p)
    for p in sorted(stale):
        print(("stale: " if args.check else "removed ") + p)
    allow = os.environ.get("GLOW_ALLOW_STEM_MISMATCH") == "1"
    for e in errors:
        print(("warning: " if allow else "ERROR: ") + e, file=sys.stderr)
    if errors and not allow:
        print("gen_defold: fix the assets (or set GLOW_ALLOW_STEM_MISMATCH=1 to build anyway)", file=sys.stderr)
        sys.exit(1)
    if args.check and (changed or stale):
        sys.exit(1)


if __name__ == "__main__":
    main()
