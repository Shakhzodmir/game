#!/usr/bin/env python3
"""Writes shell.json next to index.html of a web bundle: the files the game page needs to start, with their SHA-1.

    python3 tools/web_shell.py dist/GLOW

web/packs_sw.js reads it: a file whose hash it already holds is answered from the browser (no download after a
release that did not change it, and the game opens with no connection at all); see the header of that file.
The list is the page, the engine, the archive and the page's own scripts. packs/ is not in it (those files carry
their hash in the address), nor are the pages and pictures the game page does not load.
"""
import hashlib
import json
import os
import sys

SKIP_DIRS = ("packs",)
SKIP_FILES = ("shell.json", "packs_sw.js", "auth_test.html", "auth_echo.html", "auth_return.html", "404.html",
              "privacy.html", "og.png", "icon-512.png", "DEBUG_BUILD_DO_NOT_PUBLISH")


def shell(out):
    files = {}
    for root, dirs, names in os.walk(out):
        rel_root = os.path.relpath(root, out).replace(os.sep, "/")
        if rel_root == ".":
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
            rel_root = ""
        for name in sorted(names):
            rel = (rel_root + "/" if rel_root else "") + name
            if not rel_root and name in SKIP_FILES:
                continue
            with open(os.path.join(root, name), "rb") as f:
                files[rel] = hashlib.sha1(f.read()).hexdigest()
    if "index.html" not in files:
        raise SystemExit("error: no index.html in " + out)
    build = hashlib.sha1(json.dumps(files, sort_keys=True).encode("utf-8")).hexdigest()
    return {"v": 1, "build": build, "files": files}


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    out = sys.argv[1]
    data = shell(out)
    with open(os.path.join(out, "shell.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, sort_keys=True, separators=(",", ":"))
        f.write("\n")
    print("shell.json: %d files, build %s" % (len(data["files"]), data["build"][:12]))


if __name__ == "__main__":
    main()
