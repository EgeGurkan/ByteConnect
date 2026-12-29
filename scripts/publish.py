#!/usr/bin/env python3
"""Signs dist/ByteConnect.exe and the two dist/ByteConnect-<version>-*.apk and publishes them as a GitHub release,
with the small dist/ByteConnect.apk beside them.

Signed metadata (`byteconnect-update.json`, `.sig`, and `latest.json`) is stored on the dedicated
`updates` branch so GitHub Releases only lists the installable files (just like
Byte Notes). Pass `--with-release-sidecar` if you also want the sidecars attached to the Release.

The version comes from client/Cargo.toml. The release stays a draft until every file is there, so the
apps never see half of it. Needs `pip install cryptography`, the environment variable GITHUB_TOKEN and
signing/update-key.txt (never in the repository). `--dry-run` only signs and checks.
"""
import argparse, base64, datetime, json, os, re, subprocess, sys, tempfile, urllib.error, urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

from check_private import found_in

REPO = "EgeGurkan/ByteConnect"
UPDATES_BRANCH = "updates"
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


def push_updates_branch(files: dict[str, bytes], message: str):
    """Commits `files` (path -> bytes) onto the dedicated orphan `updates` branch via GitHub API."""
    parent_sha = None
    base_tree = None
    try:
        ref = api("GET", f"git/ref/heads/{UPDATES_BRANCH}")
        parent_sha = ref["object"]["sha"]
        base_tree = api("GET", f"git/commits/{parent_sha}")["tree"]["sha"]
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise

    tree_entries = []
    for path, content in files.items():
        blob = api("POST", "git/blobs", {
            "content": base64.b64encode(content).decode("ascii"),
            "encoding": "base64",
        })
        tree_entries.append({"path": path, "mode": "100644", "type": "blob", "sha": blob["sha"]})

    tree_body = {"tree": tree_entries}
    if base_tree is not None:
        tree_body["base_tree"] = base_tree
    tree = api("POST", "git/trees", tree_body)

    commit_body = {"message": message, "tree": tree["sha"], "parents": [parent_sha] if parent_sha else []}
    commit = api("POST", "git/commits", commit_body)

    if parent_sha is None:
        api("POST", "git/refs", {"ref": f"refs/heads/{UPDATES_BRANCH}", "sha": commit["sha"]})
    else:
        api("PATCH", f"git/refs/heads/{UPDATES_BRANCH}", {"sha": commit["sha"]})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--notes", default="", help="what is new, in Markdown")
    parser.add_argument("--commit", default="main", help="the commit that the files were built from")
    parser.add_argument("--with-release-sidecar", action="store_true",
                        help="also attach byteconnect-update.json(.sig) to the GitHub Release")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    version = re.search(r'^version = "([0-9.]+)"', (ROOT / "client/Cargo.toml").read_text("utf-8"), re.M).group(1)
    pubspec = re.search(r"^version: ([0-9.]+)\+", (ROOT / "client/flutter/pubspec.yaml").read_text("utf-8"), re.M).group(1)
    if version != pubspec:
        sys.exit(f"Cargo.toml says {version}, pubspec.yaml says {pubspec}")
    tag = f"v{version}"
    dist = ROOT / "dist"
    exe = dist / "ByteConnect.exe"
    # The second word is what a device calls its own processor (`current_update_arch` of the app).
    apks = {"aarch64": dist / f"ByteConnect-{version}-64bit.apk", "arm": dist / f"ByteConnect-{version}-32bit.apk"}
    # The small one that fetches the right one of the others. No device gets it as an update, so it is not signed here.
    setup = dist / "ByteConnect.apk"
    files = [exe, *apks.values()]
    if missing := [f.name for f in [*files, setup] if not f.is_file()]:
        sys.exit("build first, missing: " + ", ".join(missing))

    stage = Path(os.environ.get("BYTECONNECT_TOOLS", r"C:\rdbuild")) / "stage/ByteConnect"
    if not stage.is_dir():
        sys.exit(f"{stage} is missing: build first")
    if private := found_in([*files, setup, stage]):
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
    with tempfile.TemporaryDirectory(prefix="byteconnect-publish-") as tmp_dir:
        tmp = Path(tmp_dir)
        metadata, signature = tmp / "byteconnect-update.json", tmp / "byteconnect-update.json.sig"
        tool("sign", "--artifact", "windows", "x86_64", "exe", exe,
             *(x for arch, apk in apks.items() for x in ("--artifact", "android", arch, "apk", apk)),
             "--published-at", datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
             "--metadata-out", metadata, "--signature-out", signature, *same)
        tool("verify", "--metadata", metadata, "--signature", signature, *(x for f in files for x in ("--artifact", f)), *same)
        print(f"signed {tag}")
        if args.dry_run:
            return

        # 1. Stage signed metadata on the `updates` branch before publishing the release.
        push_updates_branch(
            {
                f"{tag}/byteconnect-update.json": metadata.read_bytes(),
                f"{tag}/byteconnect-update.json.sig": signature.read_bytes(),
            },
            f"metadata for {tag}",
        )
        print(f"staged metadata on branch {UPDATES_BRANCH}/{tag}")

        # 2. Upload only the installable binaries (unless --with-release-sidecar is set) and publish.
        release = api("POST", "releases", {"tag_name": tag, "target_commitish": args.commit, "name": f"Byte Connect {version}",
                                           "body": args.notes, "draft": True})
        upload = release["upload_url"].split("{")[0]
        assets = [*files, setup, *([metadata, signature] if args.with_release_sidecar else [])]
        for file in assets:
            asset = api("POST", f"{upload}?name={file.name}", file.read_bytes(), "application/octet-stream")
            if asset["size"] != file.stat().st_size:
                sys.exit(f"{file.name} did not arrive completely; the release stays a draft")
            print("uploaded", file.name)
        html_url = api("PATCH", f"releases/{release['id']}", {"draft": False, "make_latest": "true"})["html_url"]
        print("published", html_url)

        # 3. Point updates/latest.json to this release only after assets are live.
        latest_json = json.dumps({"version": version, "tag": tag}, indent=2).encode("utf-8") + b"\n"
        push_updates_branch({"latest.json": latest_json}, f"latest -> {tag}")
        print(f"updated {UPDATES_BRANCH}/latest.json -> {tag}")


if __name__ == "__main__":
    main()
