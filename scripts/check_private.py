#!/usr/bin/env python3
"""Looks for the words of signing/private-words.txt (names, keys, folders) in built files.

    python scripts/check_private.py FILE_OR_FOLDER...

ByteConnect.exe is compressed, so check the folder that it was packed from (stage) as well.
"""
import sys
import zipfile
from pathlib import Path

WORDS = Path(__file__).resolve().parent.parent / "signing/private-words.txt"


def found_in(paths):
    words = [w.strip().lower() for w in WORDS.read_text("utf-8").splitlines() if w.strip()]
    # Dart writes folders with other signs.
    words += [w.replace("\\", "/") for w in words if "\\" in w]
    patterns = [w.encode(code) for w in words for code in ("utf-8", "utf-16-le")]
    bad = []

    def look(name, data):
        data = data.lower()
        if any(p in data for p in patterns):
            bad.append(name)

    for path in map(Path, paths):
        for file in [path] if path.is_file() else (f for f in path.rglob("*") if f.is_file()):
            look(str(file), file.read_bytes())
            if file.suffix == ".apk":
                with zipfile.ZipFile(file) as apk:
                    for name in apk.namelist():
                        look(f"{file.name}/{name}", apk.read(name))
    return bad


if __name__ == "__main__":
    hits = found_in(sys.argv[1:])
    print("\n".join(["PRIVATE CONTENT IN:"] + hits) if hits else "nothing private")
    sys.exit(bool(hits))