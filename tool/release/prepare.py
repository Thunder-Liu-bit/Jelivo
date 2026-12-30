"""Validate Jelivo release metadata and generate the GitHub updater assets."""

import argparse
import datetime as dt
import hashlib
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")


def names(version, build):
    identity = f"{version}+{build}"
    return [
        *(f"Jelivo_android_{identity}_{abi}.apk" for abi in ABIS),
        *(
            f"Jelivo_windows_{identity}{suffix}{ext}"
            for suffix in ("", "-NoImpeller")
            for ext in (".zip", "_setup.exe")
        ),
    ]


def metadata():
    source = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version: (\d+\.\d+\.\d+)\+(\d+)$", source, re.M)
    if not match or int(match[2]) < 1:
        raise ValueError("Expected version: X.Y.Z+build in pubspec.yaml")
    version, build = match[1], int(match[2])
    project = (ROOT / "lib/core/jelivo_project.dart").read_text(encoding="utf-8")
    base = re.search(r"upstreamVersion = '(\d+\.\d+\.\d+)'", project)
    if not base:
        raise ValueError("Set JelivoProject.upstreamVersion")
    upstream = base[1]
    docs = ROOT / "docs/releases"
    body = (docs / f"v{version}.md").read_text(encoding="utf-8")
    if f"Kelivo {upstream}" not in body or f"Jelivo {version}" not in body:
        raise ValueError("Name both Jelivo and its matching Kelivo version in the release notes")
    notes = json.loads((docs / f"v{version}.json").read_text(encoding="utf-8"))
    for lang in ("en", "zh"):
        sections = notes[lang]
        if not isinstance(sections, list) or not sections:
            raise ValueError(f"Missing {lang} notes")
        if f"Kelivo {upstream}" not in json.dumps(sections, ensure_ascii=False):
            raise ValueError(f"Missing Kelivo version in {lang} notes")
        for section in sections:
            if not isinstance(section["items"], list) or not section["items"]:
                raise ValueError("Each section must list changes")
            if not all(isinstance(i, str) and i.strip() for i in section["items"]):
                raise ValueError("Each change must contain text")
    return {"version": version, "build": build, "kelivo": upstream, "notes": notes}


def digest(path):
    if not path.is_file() or path.is_symlink() or path.stat().st_size == 0:
        raise ValueError(f"Missing or invalid release asset {path.name}")
    result = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def prepare(folder, date):
    manifest = metadata()
    packages = names(manifest["version"], manifest["build"])
    hashes = {name: digest(folder / name) for name in packages}
    manifest["date"] = date.isoformat()
    manifest["sha256"] = dict(hashes)
    target = folder / "release.json"
    target.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
                      encoding="utf-8", newline="\n")
    hashes[target.name] = digest(target)
    (folder / "SHA256SUMS.txt").write_text(
        "".join(f"{value}  {name}\n" for name, value in hashes.items()),
        encoding="utf-8", newline="\n",
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", nargs="?", type=Path, help="directory with seven signed/packaged binaries")
    parser.add_argument("--date", type=dt.date.fromisoformat, default=dt.date.today())
    args = parser.parse_args()
    data = metadata()
    print(f"Jelivo {data['version']}+{data['build']} / Kelivo {data['kelivo']}")
    if args.folder:
        prepare(args.folder, args.date)
        print("Prepared release.json and SHA256SUMS.txt")
