import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tarfile
from urllib.request import urlopen
from zipfile import ZIP_STORED, ZipFile, ZipInfo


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
    "deepseek_api_key", "subhd_cookie", "assrt_token", "aria2_rpc_secret",
}
TEXT_EXTENSIONS = {".ps1", ".psm1", ".xaml", ".json", ".py", ".cs", ".lua", ".conf", ".md", ".txt", ".cmd"}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def zip_entry(name):
    # Fixed ZIP metadata and stored bytes keep packaging independent of OS and zlib.
    info = ZipInfo("67Cinema-Windows/" + name, (1980, 1, 1, 0, 0, 0))
    info.create_system = 0
    info.external_attr = 0x20
    info.compress_type = ZIP_STORED
    return info


def prepare_tools(cache, verified_mpv=None):
    cache.mkdir(parents=True, exist_ok=True)
    paths = {}
    for name, (url, expected) in TOOLS.items():
        if name == "mpv.7z" and verified_mpv:
            paths[name] = verified_mpv[0]
            continue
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
        paths[name] = archive
    return paths


def check_mpv_bundle(directory):
    name = "67Cinema-mpv-Windows-x64.7z"
    binary = directory / name
    checksum = (directory / f"{name}.sha256").read_text(encoding="ascii").split()
    if len(checksum) != 2 or checksum[1] != name or checksum[0] != digest(binary):
        raise ValueError("mpv build artifact checksum mismatch.")
    info = directory / "BUILDINFO-x86_64.txt"
    sources = directory / "67Cinema-mpv-corresponding-source.tar.xz"
    if not info.is_file() or not sources.is_file():
        raise ValueError("mpv build information and matching sources must accompany the binary.")
    with tarfile.open(sources, "r|xz") as archive:
        manifest = archive.next()
        if not manifest or manifest.name != "SOURCES.txt" or not manifest.isfile() or manifest.size > 128 * 1024:
            raise ValueError("The mpv source archive is missing its dependency manifest.")
        with archive.extractfile(manifest) as stream:
            source_rows = {row for row in stream.read().decode("utf-8").splitlines() if row and not row.startswith("#")}
    build_rows = info.read_text(encoding="utf-8").splitlines()
    libraries = "Libraries (package, repository or archive, commit or SHA-256):"
    if libraries not in build_rows:
        raise ValueError("mpv build information is missing the dependency list.")
    dependency_rows = {row for row in build_rows[build_rows.index(libraries) + 1:] if row}
    components = {row.split()[0] for row in dependency_rows}
    if not {"mpv", "ffmpeg", "luajit"} <= components or not dependency_rows <= source_rows:
        raise ValueError("mpv binary and corresponding-source manifests do not match.")
    return binary, info, sources


def package_files(tools, verified_mpv):
    entry = PACKAGE / "app"
    names = (PACKAGE / "app-files.txt").read_text(encoding="utf-8").splitlines()
    if len(names) != len(set(names)) or set(names) != {file.name for file in entry.iterdir()}:
        raise ValueError("Application payload differs from the release manifest.")
    for name in sorted(names):
        file = entry / name
        if not file.is_file() or file.is_symlink() or name.lower() in {"config.json", "tmdb-access.bin"}:
            raise ValueError(f"Unexpected application file: {name}")
        yield file, f"app/{name}"
    for name in ("Install-67CinemaFiles.ps1", "Setup-67Cinema.ps1", "Setup-67Cinema.cmd", "安装说明.txt"):
        yield PACKAGE / name, name
    if not verified_mpv:
        yield PACKAGE / "第三方组件.txt", "第三方组件.txt"
    yield ROOT / "LICENSE", "LICENSE-67Cinema.txt"
    for notice in sorted((PACKAGE / "licenses").iterdir(), key=lambda file: file.name):
        if not notice.is_file() or notice.is_symlink():
            raise ValueError(f"Unexpected third-party notice: {notice.name}")
        if not verified_mpv or notice.name.startswith(("aria2-", "Python-")):
            yield notice, f"licenses/{notice.name}"
    for name, path in tools.items():
        yield path, f"dependencies/{name}"


def build(output, cache, bundled_tmdb=None, mpv_bundle=None, source_revision=None):
    if source_revision and not re.fullmatch(r"[0-9a-f]{40}", source_revision):
        raise ValueError("Source revision must be a 40-character Git commit ID.")
    config = json.loads((PACKAGE / "app" / "config.example.json").read_text(encoding="utf-8-sig"))
    if any(config.get(name) for name in PUBLIC_SETTINGS) or "use_packaged_tmdb" in config:
        raise ValueError("Example settings contain personal or bundled credentials.")
    if bundled_tmdb:
        with gzip.open(bundled_tmdb, "rb") as key_file:
            if not re.fullmatch(rb"[0-9a-fA-F]{32}", key_file.read(33)):
                raise ValueError("Bundled TMDB file is not a valid v3 key envelope.")
    verified_mpv = check_mpv_bundle(mpv_bundle) if mpv_bundle else None
    tools = prepare_tools(cache, verified_mpv)
    version = (PACKAGE / "app" / "version.txt").read_text(encoding="ascii").strip()
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"67Cinema-Windows-x64-Offline-v{version}.zip"
    temporary = target.with_suffix(".tmp")
    try:
        with ZipFile(temporary, "w") as archive:
            payload_hashes = {}
            for path, name in package_files(tools, verified_mpv):
                info = zip_entry(name)
                if path.suffix.lower() in TEXT_EXTENSIONS:
                    contents = path.read_bytes().replace(b"\r\n", b"\n")
                    if verified_mpv and name == "Install-67CinemaFiles.ps1":
                        old_hash = TOOLS["mpv.7z"][1].upper().encode("ascii")
                        upgrade_flag = b"$replacePlayerOnUpgrade = $false"
                        if contents.count(old_hash) != 1 or contents.count(upgrade_flag) != 1:
                            raise ValueError("The installer player hash or upgrade flag changed.")
                        contents = contents.replace(old_hash, digest(verified_mpv[0]).upper().encode("ascii"))
                        contents = contents.replace(upgrade_flag, b"$replacePlayerOnUpgrade = $true")
                    if path.suffix.lower() == ".cmd":
                        contents = contents.replace(b"\n", b"\r\n")
                    archive.writestr(info, contents)
                    if name.startswith("app/"):
                        payload_hashes[name[4:]] = hashlib.sha256(contents).hexdigest()
                else:
                    with path.open("rb") as source, archive.open(info, "w") as destination:
                        shutil.copyfileobj(source, destination)
                    if name.startswith("app/"):
                        payload_hashes[name[4:]] = digest(path)
            if verified_mpv:
                binary, info, sources = verified_mpv
                notices = (PACKAGE / "第三方组件.txt").read_text(encoding="utf-8-sig")
                other_notices = notices[notices.index("aria2 1.37.0"):]
                archive.writestr(zip_entry("第三方组件.txt"), (
                    "67影院 · 第三方组件\n\n"
                    "mpv 由 67影院公开构建流程从固定源码构建，作为独立程序运行。\n"
                    "播放器及依赖的许可证位于安装后的 tools/mpv/licenses。\n"
                    "对应源码档案与本安装包一起提供，可以从同一 GitHub 预发行版下载。\n\n"
                    f"播放器 SHA-256：{digest(binary)}\n"
                    f"{sources.name} SHA-256：{digest(sources)}\n\n"
                    + info.read_text(encoding="utf-8") + "\n" + other_notices
                ))
            if bundled_tmdb:
                key_bytes = bundled_tmdb.read_bytes()
                archive.writestr(zip_entry("app/tmdb-access.bin"), key_bytes)
                payload_hashes["tmdb-access.bin"] = hashlib.sha256(key_bytes).hexdigest()
            archive.writestr(zip_entry("AppPayload-SHA256.json"), json.dumps(payload_hashes, sort_keys=True) + "\n")
        with ZipFile(temporary) as archive:
            if archive.testzip():
                raise ValueError("Invalid ZIP")
            contents = {}
            for entry in archive.infolist():
                with archive.open(entry) as member:
                    contents[entry.filename] = hashlib.file_digest(member, "sha256").hexdigest()
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)
    hashes = output / f"{target.stem}-SHA256.txt"
    archive_hash = digest(target)
    hashes.write_text(f"{archive_hash}  {target.name}\n", encoding="ascii", newline="\n")
    manifest = {
        "schema": 1,
        "source_revision": source_revision,
        "archive": target.name,
        "sha256": archive_hash,
        "entries": contents,
    }
    if verified_mpv:
        binary, build_info, sources = verified_mpv
        manifest["player_build"] = {
            "binary_sha256": digest(binary),
            "build_info_sha256": digest(build_info),
            "source_archive": sources.name,
            "source_sha256": digest(sources),
        }
    (output / f"{target.stem}-BuildManifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n"
    )
    print(target)
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=ROOT / "dist")
    parser.add_argument("--dependency-cache", type=Path, default=PACKAGE / "dependencies")
    parser.add_argument("--bundled-tmdb", type=Path, help="Private TMDB file supplied only to selected builds.")
    parser.add_argument("--mpv-bundle", type=Path, help="Directory containing one verified mpv build and its corresponding-source archive.")
    parser.add_argument("--source-revision", default=os.environ.get("GITHUB_SHA"), help="Git commit for the build manifest.")
    options = parser.parse_args()
    build(options.output, options.dependency_cache, options.bundled_tmdb, options.mpv_bundle, options.source_revision)
