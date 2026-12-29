#!/usr/bin/env python3
"""Collects the license texts of all libraries that end up in the programs into
licenses/third-party-libraries.txt, which goes into ByteConnect.exe and ByteConnect.apk.

Run it after a change of a Cargo.lock or of pubspec.lock, in a shell where scripts/env.ps1 was loaded
and after `flutter pub get` (the list of the Dart packages comes from its .dart_tool folder):

    python scripts/licenses.py [FOLDER_WITH_CLIENT_FLUTTER]
"""
import json
import os
import re
import subprocess
import sys
import urllib.parse
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS = Path(os.environ.get("BYTECONNECT_TOOLS", r"C:\rdbuild"))
NAMES = re.compile(r"^(licen[sc]e|copying|copyright|notice|unlicense)", re.I)
OUT = ROOT / "licenses/third-party-libraries.txt"
VCPKG = ("inst-win/x64-windows-static", "inst-android/arm64-android", "inst-openssl/arm64-android", "inst-sodium/arm64-android")


def read(path):
    return "\n".join(line.rstrip() for line in path.read_text("utf-8", "replace").replace("\ufeff", "").splitlines()).strip()


def texts_in(folder):
    return [read(f) for f in sorted(folder.iterdir()) if f.is_file() and NAMES.match(f.name) and f.stat().st_size < 200_000]


def crates():
    """Every crate that is linked into a program for Windows or Android: (name, version) -> (license, home, texts)."""
    found = {}
    for part, rust, features in (("client", "1.75", ["--features", "flutter,hwcodec,vram"]), ("link", "stable", []), ("lan", "stable", []), ("rdp", "stable", []), ("noise", "stable", [])):
        for target in ("x86_64-pc-windows-msvc", "aarch64-linux-android"):
            out = subprocess.run(["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target, *features],
                                 cwd=ROOT / part, env=dict(os.environ, RUSTUP_TOOLCHAIN=rust), stdout=subprocess.PIPE, check=True).stdout
            data = json.loads(out)
            nodes = {n["id"]: n for n in data["resolve"]["nodes"]}
            packages = {p["id"]: p for p in data["packages"]}
            todo, seen = [data["resolve"]["root"]], set()
            while todo:
                i = todo.pop()
                if i in seen:
                    continue
                seen.add(i)
                todo += [d["pkg"] for d in nodes[i]["deps"] if any(k["kind"] is None for k in d["dep_kinds"])]
            for p in (packages[i] for i in seen):
                folder = Path(p["manifest_path"]).parent
                if p["source"] is None and "iroh" not in folder.parts and "netwatch" not in folder.parts:
                    continue  # a part of this repository
                texts = texts_in(folder)
                if not texts and p["source"] and p["source"].startswith("git+"):
                    # A workspace keeps its license in the folder above.
                    texts = next((t for up in list(folder.parents)[:3] if (t := texts_in(up))), [])
                found[p["name"], p["version"]] = (p["license"] or "see the text", p["repository"] or "", texts)
    return found


def dart(app):
    config = app / ".dart_tool/package_config.json"
    found = {}
    for p in json.loads(config.read_text("utf-8"))["packages"]:
        if not p["rootUri"].startswith("file:"):
            continue
        folder = Path(urllib.parse.unquote(p["rootUri"][8:]))
        texts = next((t for up in [folder, *list(folder.parents)[:2]] if up.is_dir() and (t := texts_in(up))), [])
        found[p["name"], folder.name.rpartition("-")[2] if "-" in folder.name else ""] = ("see the text", "https://pub.dev/packages/" + p["name"], texts)
    return found


def main():
    app = (Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT) / "client/flutter"
    groups = [("Rust libraries", crates()), ("Dart and Flutter packages", dart(app))]
    native = {}
    for place in VCPKG:
        for f in sorted((TOOLS / place / "share").glob("*/copyright")):
            if not re.match(r"vcpkg|pkgconf", f.parent.name):
                native.setdefault((f.parent.name, "Android" if "android" in place else "Windows"), ("see the text", "", [read(f)]))
    groups.append(("Native libraries", native))

    lines = ["Third-party libraries of Byte Connect", "", "This file is made by scripts/licenses.py. The first part names every library, the second part holds",
             "the license texts. The components with their own files are described in NOTICE.md.", ""]
    users, kinds, bare = defaultdict(list), defaultdict(int), []
    for title, found in groups:
        lines += ["=" * 100, f"{title} ({len(found)})", "=" * 100, ""]
        for (name, version), (license, home, texts) in sorted(found.items()):
            title_ = f"{name} {version}".strip()
            lines.append(" | ".join(x for x in (title_, license, home) if x))
            kinds[license] += 1
            for t in texts:
                users[t].append(title_)
            if not texts:
                bare.append(f"{title_} ({license})")
        lines.append("")
    if bare:
        lines += ["=" * 100, "Without a text in their package", "=" * 100, "",
                  "The license is the one that the library names. The texts of MIT, Apache-2.0 and BSD are below.", "", *bare, ""]
    for text, names in sorted(users.items(), key=lambda x: x[1][0].lower()):
        lines += ["=" * 100, "License text of: " + ", ".join(sorted(set(names))), "=" * 100, "", text, ""]
    OUT.write_text("\n".join(lines) + "\n", "utf-8", newline="\n")
    print(f"{OUT.name}: {OUT.stat().st_size // 1024} KB, {sum(len(f) for _, f in groups)} libraries, {len(users)} texts, {len(bare)} without a text")
    for k, n in sorted(kinds.items(), key=lambda x: -x[1]):
        print(f"{n:5} {k}")


if __name__ == "__main__":
    main()
