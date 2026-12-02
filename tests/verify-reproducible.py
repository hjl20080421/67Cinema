"""Rebuild the release ZIP from an independent source directory and verify its manifest."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--dependency-cache", type=Path, default=ROOT / "package" / "dependencies")
    parser.add_argument("--mpv-bundle", type=Path)
    args = parser.parse_args()
    archive = args.archive.resolve()
    manifest_path = archive.with_name(archive.stem + "-BuildManifest.json")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if sha256(archive) != manifest["sha256"]:
        raise ValueError("ZIP does not match its build manifest.")
    with ZipFile(archive) as payload:
        if sorted(payload.namelist()) != sorted(manifest["entries"]):
            raise ValueError("ZIP members do not match the build manifest.")
        for member in payload.infolist():
            with payload.open(member) as stream:
                member_hash = hashlib.file_digest(stream, "sha256").hexdigest()
            if member_hash != manifest["entries"][member.filename]:
                raise ValueError(f"ZIP member hash mismatch: {member.filename}")
    if args.mpv_bundle:
        bundle = args.mpv_bundle.resolve()
        player = manifest["player_build"]
        if (
            player["binary_sha256"] != manifest["entries"]["67Cinema-Windows/dependencies/mpv.7z"]
            or player["source_sha256"] != sha256(bundle / player["source_archive"])
            or player["build_info_sha256"] != sha256(bundle / "BUILDINFO-x86_64.txt")
        ):
            raise ValueError("The player binary, source archive, or build information differs.")
    with tempfile.TemporaryDirectory(prefix="cinema-repro-") as temporary:
        source = Path(temporary) / "independent-source"
        shutil.copytree(ROOT / "package", source / "package", ignore=shutil.ignore_patterns("dependencies"))
        shutil.copy2(ROOT / "LICENSE", source)
        shutil.copy2(ROOT / "build.py", source)
        output = source / "dist"
        command = [
            sys.executable, str(source / "build.py"), "--output", str(output),
            "--dependency-cache", str(args.dependency_cache.resolve()),
        ]
        if args.mpv_bundle:
            command += ["--mpv-bundle", str(bundle)]
        if manifest["source_revision"]:
            command += ["--source-revision", manifest["source_revision"]]
        subprocess.run(command, cwd=source, check=True)
        if sha256(output / archive.name) != sha256(archive):
            raise ValueError("The independent build did not reproduce the ZIP.")
        if (output / manifest_path.name).read_bytes() != manifest_path.read_bytes():
            raise ValueError("The independent build did not reproduce the build manifest.")
    print("PASS byte-identical ZIP and manifest from a separate source directory.")


if __name__ == "__main__":
    main()
