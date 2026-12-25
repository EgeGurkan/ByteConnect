#!/usr/bin/env python3
"""Signs dist/ByteConnect.exe and dist/ByteConnect.apk and publishes them as a GitHub release.

The version comes from client/Cargo.toml. The release stays a draft until every file is there, so the
apps never see half of it. Needs `pip install cryptography`, the environment variable GITHUB_TOKEN and
signing/update-key.txt (never in the repository). `--dry-run` only signs and checks.
"""
import argparse, base64, datetime, json, os, re, subprocess, sys, urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

from check_private import found_in

REPO = "EgeGurkan/ByteConnect"
ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "client/res/update/generate_update_metadata.py"
BASE = f"https://github.com/{REPO}/releases/download"


def api(method, url, data=None, kind="application/json"):
    if not url.startswith("https://"):
        url = f"https://api.github.com/repos/{REPO}/{url}"
    if data is not None and not isinstance(data, bytes):
        data = json.dumps(data).encode()
    request = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + os.environ["GITHUB_TOKEN"].strip(),
        "Accept": "application/vnd.github+json", "Content-Type": kind, "User-Agent": "release-script"})
    with urllib.request.urlopen(request, timeout=600) as answer:
        body = answer.read()
    return json.loads(body) if body else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--notes", default="", help="what is new, in Markdown")
    parser.add_argument("--commit", default="main", help="the commit that the files were built from")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    version = re.search(r'^version = "([0-9.]+)"', (ROOT / "client/Cargo.toml").read_text("utf-8"), re.M).group(1)
    pubspec = re.search(r"^version: ([0-9.]+)\+", (ROOT / "client/flutter/pubspec.yaml").read_text("utf-8"), re.M).group(1)
    if version != pubspec:
        sys.exit(f"Cargo.toml says {version}, pubspec.yaml says {pubspec}")
    tag = f"v{version}"
    dist = ROOT / "dist"
    exe, apk = dist / "ByteConnect.exe", dist / "ByteConnect.apk"
    metadata, signature = dist / "byteconnect-update.json", dist / "byteconnect-update.json.sig"

    stage = Path(os.environ.get("BYTECONNECT_TOOLS", r"C:\rdbuild")) / "stage/ByteConnect"
    if not stage.is_dir():
        sys.exit(f"{stage} is missing: build first")
    if private := found_in([exe, apk, stage]):
        sys.exit("private content in: " + ", ".join(private))

    seed = (ROOT / "signing/update-key.txt").read_text().strip()
    public = ed25519.Ed25519PrivateKey.from_private_bytes(base64.b64decode(seed)).public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    env = dict(os.environ, BYTECONNECT_UPDATE_ED25519_SEED=seed,
               BYTECONNECT_UPDATE_ED25519_PUBLIC_KEY=base64.b64encode(public).decode())

    def tool(*more):
        subprocess.run([sys.executable, str(TOOL), *map(str, more)], check=True, env=env, cwd=ROOT / "client")

    same = ["--version", version, "--release-id", tag, "--package-id", "byteconnect", "--release-base-url", BASE]
    tool("check-key")
    tool("sign", "--artifact", "windows", "x86_64", "exe", exe, "--artifact", "android", "aarch64", "apk", apk,
         "--published-at", datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
         "--metadata-out", metadata, "--signature-out", signature, *same)
    tool("verify", "--metadata", metadata, "--signature", signature, "--artifact", exe, "--artifact", apk, *same)
    print(f"signed {tag}")
    if args.dry_run:
        return

    release = api("POST", "releases", {"tag_name": tag, "target_commitish": args.commit, "name": f"Byte Connect {version}",
                                       "body": args.notes, "draft": True})
    upload = release["upload_url"].split("{")[0]
    for file in (exe, apk, metadata, signature):
        asset = api("POST", f"{upload}?name={file.name}", file.read_bytes(), "application/octet-stream")
        if asset["size"] != file.stat().st_size:
            sys.exit(f"{file.name} did not arrive completely; the release stays a draft")
        print("uploaded", file.name)
    print("published", api("PATCH", f"releases/{release['id']}", {"draft": False, "make_latest": "true"})["html_url"])


if __name__ == "__main__":
    main()
