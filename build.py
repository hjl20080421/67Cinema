import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import shutil
from urllib.request import urlopen
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo


ROOT = Path(__file__).resolve().parent
PACKAGE = ROOT / "package"
TOOLS = {
    "mpv.7z": (
        "https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261111/mpv-x86_64-20261111-git-bcde6b93cc.7z",
        "f259b5fd4b5c395617c948a4fadcdf55bba1c5282fb7c13e88626b3f71072baf",
    ),
    "aria2.zip": (
        "https://github.com/aria2/aria2/releases/download/release-1.37.0/aria2-1.37.0-win-64bit-build1.zip",
        "67d015301eef0b612191212d564c5bb0a14b5b9c4796b76454276a4d28d9b288",
    ),
    "python.zip": (
        "https://www.python.org/ftp/python/3.14.10/python-3.14.10-embed-amd64.zip",
        "90905e64a840557d8c1bc4f5b74db3d7ee85e3ffb217611cac1c7813acea4159",
    ),
}
PUBLIC_SETTINGS = {
    "tmdb_api_key", "tmdb_read_token", "tmdb_relay_url", "subdl_api_key",
    "deepseek_api_key", "subhd_cookie", "aria2_rpc_secret",
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def prepare_tools(cache):
    cache.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in TOOLS.items():
        archive = cache / name
        if not archive.exists():
            temporary = archive.with_suffix(".part")
            try:
                with urlopen(url, timeout=25) as source, temporary.open("wb") as output:
                    shutil.copyfileobj(source, output)
                if digest(temporary) != expected:
                    raise ValueError(f"SHA-256 mismatch: {name}")
                temporary.replace(archive)
            finally:
                temporary.unlink(missing_ok=True)
        if digest(archive) != expected:
            raise ValueError(f"SHA-256 mismatch: {name}")


def package_files(cache):
    entry = PACKAGE / "app"
    names = (PACKAGE / "app-files.txt").read_text(encoding="utf-8").splitlines()
    if len(names) != len(set(names)) or set(names) != {file.name for file in entry.iterdir()}:
        raise ValueError("Application payload differs from the release manifest.")
    for name in sorted(names):
        file = entry / name
        if not file.is_file() or file.is_symlink() or name.lower() in {"config.json", "tmdb-access.bin"}:
            raise ValueError(f"Unexpected application file: {name}")
        yield file, f"app/{name}"
    for name in ("Install-67CinemaFiles.ps1", "Setup-67Cinema.ps1", "Setup-67Cinema.cmd", "安装说明.txt", "第三方组件.txt"):
        yield PACKAGE / name, name
    yield ROOT / "LICENSE", "LICENSE-67Cinema.txt"
    for notice in sorted((PACKAGE / "licenses").iterdir()):
        if not notice.is_file() or notice.is_symlink():
            raise ValueError(f"Unexpected third-party notice: {notice.name}")
        yield notice, f"licenses/{notice.name}"
    for name in TOOLS:
        yield cache / name, f"dependencies/{name}"


def build(output, cache, bundled_tmdb=None):
    config = json.loads((PACKAGE / "app" / "config.example.json").read_text(encoding="utf-8-sig"))
    if any(config.get(name) for name in PUBLIC_SETTINGS) or "use_packaged_tmdb" in config:
        raise ValueError("Example settings contain personal or bundled credentials.")
    if bundled_tmdb:
        with gzip.open(bundled_tmdb, "rb") as key_file:
            if not re.fullmatch(rb"[0-9a-fA-F]{32}", key_file.read(33)):
                raise ValueError("Bundled TMDB file is not a valid v3 key envelope.")
    prepare_tools(cache)
    version = (PACKAGE / "app" / "version.txt").read_text(encoding="ascii").strip()
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"67Cinema-Windows-x64-Offline-v{version}.zip"
    temporary = target.with_suffix(".tmp")
    try:
        with ZipFile(temporary, "w") as archive:
            for path, name in package_files(cache):
                info = ZipInfo("67Cinema-Windows/" + name)
                info.compress_type = ZIP_STORED if name.startswith("dependencies/") else ZIP_DEFLATED
                if path.suffix.lower() in {".ps1", ".xaml", ".json", ".py", ".cs", ".lua", ".conf", ".md", ".txt", ".cmd"}:
                    contents = path.read_bytes().replace(b"\r\n", b"\n")
                    if path.suffix.lower() == ".cmd":
                        contents = contents.replace(b"\n", b"\r\n")
                    archive.writestr(info, contents)
                else:
                    with path.open("rb") as source, archive.open(info, "w") as destination:
                        shutil.copyfileobj(source, destination)
            if bundled_tmdb:
                archive.writestr("67Cinema-Windows/app/tmdb-access.bin", bundled_tmdb.read_bytes())
        with ZipFile(temporary) as archive:
            if archive.testzip():
                raise ValueError("Invalid ZIP")
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)
    hashes = output / f"{target.stem}-SHA256.txt"
    hashes.write_text(f"{digest(target)}  {target.name}\n", encoding="ascii")
    print(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=ROOT / "dist")
    parser.add_argument("--dependency-cache", type=Path, default=PACKAGE / "dependencies")
    parser.add_argument("--bundled-tmdb", type=Path, help="Private TMDB file supplied only to selected builds.")
    options = parser.parse_args()
    build(options.output, options.dependency_cache, options.bundled_tmdb)
