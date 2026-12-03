"""Probe for tests/client/packs_split_test.lua: the web split of tools/gen_defold.py is derived from
content/districts.json and from the keys of the images, never from a district name. Runs the generator's own
functions on the real assets with another order of the districts and prints "packs_split_probe: ok".

    python3 -I tests/client/packs_split_probe.py      (from the repository root)
"""
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import gen_defold as g  # noqa: E402


def check(cond, msg):
    if not cond:
        print("packs_split_probe: FAIL " + msg)
        sys.exit(1)


def main():
    # the kinds of image
    check(g.is_loose("map/deco_cafe_1"), "a map decoration is loose")
    check(not g.is_loose("map/node_day_done") and not g.is_loose("map/path_dot"), "the map pieces are atlas images")
    check(not g.is_loose("pieces/red") and g.is_loose("bit/idle") and g.is_loose("mapbg/bg_cafe"), "other kinds unchanged")
    check(not g.is_loose("map/sub/deco_cafe_1"), "only a file of the map folder itself")

    # the district of a decoration: ids hold underscores, unknown ones are nobody's
    dids = ["cafe", "sunset_bossa", "late_club", "late"]
    check(g.pack_district("map/deco_sunset_bossa_3", dids) == "sunset_bossa", "underscored id")
    check(g.pack_district("map/deco_late_club_12", dids) == "late_club", "longest id, two-digit number")
    check(g.pack_district("map/deco_nowhere_1", dids) is None, "unknown district")
    check(g.pack_district("map/node_day_done", dids) is None, "not a decoration")
    check(g.pack_district("districts/cafe/bg", dids) == "cafe" and g.pack_district("mapbg/gate_late_club", dids) == "late_club",
          "rooms and map tiles as before")

    # the split follows the first district of content/districts.json
    images = g.collect_images([])
    real = g.district_ids()
    check(len(real) > 3, "the real districts")
    plan = g.plan_remote(images, real)
    swapped = [real[1], real[0]] + real[2:]
    plan2 = g.plan_remote(images, swapped)
    for did, other in ((real[0], real[1]), (real[1], real[0])):
        deco0 = [k for k in images if g.is_map_deco(k) and g.map_deco_district(k, real) == did]
        check(deco0, "decorations of " + did)
        for k in deco0:
            first_in_plan = did == real[0]
            check((k in plan) == (not first_in_plan), "%s remote in the real order only for a district but the first" % k)
            check((k in plan2) == first_in_plan, "%s: the other way round when the districts swap" % k)
    for k, r in plan.items():
        check(r["lazy"] == g.is_map_deco(k), "%s: lazy exactly for a decoration" % k)
        check(r["district"] == g.pack_district(k, real), k)
    # the lists of the web settings follow
    atlas = {images[k]["path"] for k in images if g.atlas_for(k) is not None}
    text = g.web_settings_text({images[k]["path"] for k in plan}, atlas)
    first_deco = "/" + images["map/deco_%s_1" % real[0]]["path"]
    other_deco = "/" + images["map/deco_%s_1" % real[1]]["path"]
    check(first_deco in text and other_deco not in text, "web.settings keeps the first district's decorations and leaves the others out")
    check("/assets/images/map/node_day_done.png" not in text, "the nodes ride in their atlas only")
    print("packs_split_probe: ok")


main()
