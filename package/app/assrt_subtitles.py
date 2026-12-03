"""Match and validate Assrt subtitles without passing credentials to child processes."""

import argparse
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys
import tempfile
import unicodedata
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode, urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from zipfile import BadZipFile, ZipFile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from normalize_subs import normalize

API = "https://api.assrt.net/v1"
EXTENSIONS = {".srt", ".ass", ".ssa", ".vtt"}
TAGS = {"zh": "zh-Hans", "bilingual": "zh-Hans-en", "en": "en"}
MAX_SUBTITLE = 2 * 1024 * 1024
MAX_ARCHIVE = 16 * 1024 * 1024
EPISODE = re.compile(r"(?i)(?<![a-z0-9])s(\d{1,2})[ ._-]*e(?:p)?(\d{1,3})(?!\d)|(?<!\d)(\d{1,2})x(\d{1,3})(?!\d)|第\s*(\d{1,2})\s*季\s*第?\s*(\d{1,3})\s*[集话話]")
EPISODE_ONLY = re.compile(r"(?i)第\s*(\d{1,3})\s*[集话話]|(?<![a-z0-9])e(?:p)?(\d{1,3})(?!\d)|(?:^|[ ._-])[-–—]\s*(\d{1,3})(?:\D|$)")
SEASON = re.compile(r"(?i)(?<![a-z0-9])(?:s|season[ ._-]*)(\d{1,2})(?!\d)|第\s*(\d{1,2})\s*季")
YEAR = re.compile(r"(?<!\d)(?:18|19|20)\d{2}(?!\d|[xX]\d)")

MESSAGES = {
    "missing": "请配置 Assrt Token",
    "login": "Assrt Token 无效，请重新配置",
    "limit": "Assrt 请求过于频繁，请稍后重试",
    "connection": "Assrt 暂时无法连接",
    "nomatch": "没有找到匹配此版本或集号的字幕",
    "local": "字幕保存失败，请检查文件夹权限",
}


class SubtitleError(Exception):
    def __init__(self, state):
        self.state = state
        super().__init__(MESSAGES[state])


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def read_bounded(stream, limit):
    data = stream.read(limit + 1)
    if len(data) > limit:
        raise ValueError("Oversized subtitle response")
    return data


def download_address(value):
    url = urlsplit(value)
    host = url.hostname or ""
    if (
        url.scheme not in {"http", "https"} or url.username or url.password
        or url.port not in {None, 80 if url.scheme == "http" else 443}
        or not re.fullmatch(r"(?:file[0-9]*\.)?assrt\.net|api\.assrt\.net", host)
    ):
        raise ValueError("Unsupported Assrt download host")
    # The API's documented file links may use HTTP. Try the same endpoint via HTTPS.
    path = quote(url.path, safe="/%:@!$&'()*+,;=-._~")
    query = quote(url.query, safe="=%&+;:/?@,.$!-_~")
    return urlunsplit(("https", host, path, query, ""))


class Assrt:
    def __init__(self, token):
        self.token = token
        self.opener = build_opener(NoRedirect())
        self.queries = {}
        self.details = {}
        self.budget = 16
        self.available = False

    def api(self, route, arguments):
        if not self.token:
            raise SubtitleError("missing")
        if not re.fullmatch(r"[A-Za-z0-9]{32}", self.token):
            raise SubtitleError("login")
        if self.budget == 0:
            raise SubtitleError("limit")
        self.budget -= 1
        headers = {"Authorization": "Bearer " + self.token, "User-Agent": "67Cinema/0.1.1"}
        request = Request(API + route + "?" + urlencode(arguments), headers=headers)
        try:
            with self.opener.open(request, timeout=7) as response:
                data = json.loads(read_bounded(response, MAX_SUBTITLE))
        except HTTPError as error:
            raise SubtitleError({401: "login", 403: "login", 429: "limit"}.get(error.code, "connection")) from None
        except (URLError, OSError, ValueError):
            raise SubtitleError("connection") from None
        if not isinstance(data, dict):
            raise SubtitleError("connection")
        status = data.get("status")
        if status != 0:
            raise SubtitleError({1: "login", 20001: "login", 30900: "limit", 101: "nomatch"}.get(status, "connection"))
        self.available = True
        return data.get("sub", {}).get("subs", [])

    def search(self, query):
        if query not in self.queries:
            self.queries[query] = self.api("/sub/search", {"q": query, "cnt": 12, "filelist": 1})
        return self.queries[query]

    def detail(self, subtitle_id):
        if subtitle_id not in self.details:
            items = self.api("/sub/detail", {"id": subtitle_id})
            self.details[subtitle_id] = next((row for row in items if row.get("id") == subtitle_id), {})
        return self.details[subtitle_id]

    def fetch(self, url, limit):
        # This request carries neither the API credential nor a per-user header.
        request = Request(download_address(url), headers={"User-Agent": "67Cinema/0.1.1"})
        try:
            with self.opener.open(request, timeout=10) as response:
                return read_bounded(response, limit)
        except (URLError, OSError):
            raise ValueError("Assrt file unavailable") from None


def key(value):
    return "".join(char for char in unicodedata.normalize("NFKC", value).casefold() if char.isalnum())


def episode_number(name):
    match = EPISODE.search(name)
    if match:
        fields = [field for field in match.groups() if field is not None]
        return tuple(map(int, fields))
    partial = EPISODE_ONLY.search(name)
    if partial:
        return None, int(next(field for field in partial.groups() if field is not None))
    return None, None


def seasons_in(name):
    return {int(a or b) for a, b in SEASON.findall(name)}


def release_family(name):
    if re.search(r"(?i)blu[ ._-]?ray|b[dr]rip|\bbd\b", name):
        return "disc"
    if re.search(r"(?i)web[ ._-]?(?:dl|rip)|\bwebrip\b", name):
        return "web"
    if re.search(r"(?i)hdtv", name):
        return "tv"
    return ""


def candidate_score(item, title, target, mode):
    code = item.get("id")
    if not isinstance(code, int) or not 0 < code <= 999999999:
        return None
    names = [str(item.get(field) or "") for field in ("native_name", "videoname")]
    text = " ".join(names)
    if not title or not any(title in key(name) for name in names):
        return None
    if target["year"] and YEAR.findall(text) and target["year"] not in YEAR.findall(text):
        return None
    candidate_seasons = seasons_in(text)
    if target["kind"] != "movie" and candidate_seasons and target["season"] not in candidate_seasons:
        return None
    release = release_family(text)
    if target["release"] and release and target["release"] != release:
        return None
    language = item.get("lang") or {}
    desc = str(language.get("desc", "")) + " " + text
    flags = language.get("langlist") or {}
    bilingual = flags.get("langdou") or re.search(r"(?i)中英|简英|繁英|双语|bilingual|chs.?eng", desc)
    simplified = flags.get("langchs") or re.search(r"(?i)简体|简中|CHS|Simplified", desc)
    score = (40 if bilingual else 0) if mode == "bilingual" else (40 if simplified else 0)
    if mode == "en" and flags.get("langen"):
        score += 40
    if release and target["release"] == release:
        score += 12
    if episode_number(text) == (target["season"], target["episode"]) and target["episode"]:
        score += 18
    return score


def file_matches(name, candidate, target):
    if target["kind"] == "movie":
        family = release_family(name)
        years = YEAR.findall(name)
        return not (target["release"] and family and family != target["release"]) and not (
            target["year"] and years and target["year"] not in years
        )
    season, episode = episode_number(name)
    stated_seasons = seasons_in(name)
    if stated_seasons and target["season"] not in stated_seasons:
        return False
    if episode is None:
        season, episode = episode_number(candidate)
    if not target["episode"] or episode != target["episode"]:
        return False
    return season == target["season"] if season is not None else seasons_in(candidate) == {target["season"]}


def members(client, detail, description, target):
    rows = list(detail.get("filelist") or []) + [{"f": detail.get("filename"), "url": detail.get("url")}]
    for row in rows[:96]:
        name, url = str(row.get("f") or ""), row.get("url")
        ext = PurePosixPath(name).suffix.lower()
        if not url:
            continue
        try:
            if ext in EXTENSIONS and file_matches(name, description, target):
                yield ext, client.fetch(url, MAX_SUBTITLE)
            if ext == ".zip":
                with ZipFile(io.BytesIO(client.fetch(url, MAX_ARCHIVE))) as archive:
                    for entry in archive.infolist()[:160]:
                        ext = PurePosixPath(entry.filename).suffix.lower()
                        if (ext in EXTENSIONS and 0 < entry.file_size <= MAX_SUBTITLE
                                and file_matches(entry.filename, description, target)):
                            with archive.open(entry) as stream:
                                yield ext, read_bounded(stream, MAX_SUBTITLE)
        except (ValueError, OSError, RuntimeError, BadZipFile):
            continue


def normalized(path, mode):
    return normalize(path, zh_only=mode == "zh", require_bilingual=mode == "bilingual", en_only=mode == "en")


def local_modes(video, modes):
    found = {}
    for path in video.parent.iterdir():
        if (path.suffix.lower() not in EXTENSIONS or path.is_symlink() or not path.is_file()
                or not (path.stem.casefold() == video.stem.casefold()
                        or path.stem.casefold().startswith(video.stem.casefold() + "."))
                or path.stat().st_size > MAX_SUBTITLE):
            continue
        for mode in modes:
            if mode in found:
                continue
            try:
                found[mode] = normalized(path, mode)
            except (ValueError, OSError):
                pass
    return found


def save_without_overwriting(video, mode, text):
    target = video.with_name(video.stem + "." + TAGS[mode] + ".srt")
    if target.exists():
        return False
    # Write and flush a sibling first, then publish it without replacing an existing file.
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", newline="\n", dir=video.parent, delete=False) as handle:
        temporary = Path(handle.name)
        handle.write(text)
    try:
        # Windows rename fails when an existing destination would be replaced.
        if os.name == "nt":
            temporary.rename(target)
        else:
            os.link(temporary, target)
    except FileExistsError:
        return False
    finally:
        temporary.unlink(missing_ok=True)
    return True


def match_video(client, video, title, target, modes, scratch):
    existing = local_modes(video, modes)
    if modes[0] in existing:
        return ""
    fallback = existing.get("zh")
    season_query = title
    if target["kind"] != "movie":
        season_query += f" S{target['season']:02d}"
    elif target["year"]:
        season_query += " " + target["year"]
    query = season_query
    if target["kind"] != "movie" and target["single"] and target["episode"]:
        query += f"E{target['episode']:02d}"
    query = query if len(query) >= 3 else query + " 电影"
    try:
        rows = client.search(query)
        candidates = [(candidate_score(row, key(title), target, modes[0]), row) for row in rows if isinstance(row, dict)]
        candidates = [(score, row) for score, row in candidates if score is not None]
        if not candidates and query != season_query and len(season_query) >= 3:
            candidates = [(candidate_score(row, key(title), target, modes[0]), row)
                          for row in client.search(season_query) if isinstance(row, dict)]
        candidates = sorted((item for item in candidates if item[0] is not None), key=lambda item: item[0], reverse=True)
        for _, item in candidates[:5]:
            detail = client.detail(item["id"])
            description = " ".join(str(item.get(field) or "") for field in ("native_name", "videoname"))
            for ext, data in members(client, detail, description, target):
                path = scratch / ("candidate" + ext)
                path.write_bytes(data)
                try:
                    primary = normalized(path, modes[0])
                    if save_without_overwriting(video, modes[0], primary):
                        return ""
                except ValueError:
                    pass
                if len(modes) > 1 and fallback is None:
                    try:
                        fallback = normalized(path, "zh")
                    except ValueError:
                        pass
    except SubtitleError:
        if fallback is None:
            raise
    if fallback is not None:
        if "zh" not in existing:
            save_without_overwriting(video, "zh", fallback)
        return ""
    raise SubtitleError("nomatch")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("request", type=Path)
    args = parser.parse_args()
    payload = json.loads(args.request.read_text(encoding="utf-8-sig"))
    config_path = Path(payload["config"])
    config = json.loads(config_path.read_text(encoding="utf-8-sig")) if config_path.is_file() else {}
    token = str(config.get("assrt_token") or os.environ.get("ASSRT_TOKEN") or "").strip()
    client = Assrt(token)
    covered = 0
    final_state = ""
    with tempfile.TemporaryDirectory(prefix="67-assrt-") as scratch:
        for item in payload["videos"]:
            video = Path(item["path"])
            target = dict(payload, **item, release=release_family(video.stem))
            modes = ["bilingual", "zh"] if item["mode"] == "auto-en" else [item["mode"]]
            try:
                reason = match_video(client, video, payload["title"], target, modes, Path(scratch))
            except SubtitleError as error:
                reason = str(error)
                if error.state in {"missing", "login", "limit", "connection"}:
                    final_state = error.state
            except (OSError, ValueError, TypeError, AttributeError):
                reason = MESSAGES["local"]
            if not reason:
                covered += 1
            print("67CINEMA_SUBTITLE_FILE " + json.dumps({"Path": str(video), "Reason": reason}, ensure_ascii=False))
    if final_state or client.available:
        print("67CINEMA_SUBTITLE_SITE " + (final_state or "ready"))
    total = len(payload["videos"])
    state = "complete" if total and covered == total else "partial" if covered else "failed"
    print(f"67CINEMA_SUBTITLES {state} {covered} {total}")
    return 0 if state == "complete" else 1


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError):
        print(MESSAGES["local"], file=sys.stderr)
        sys.exit(1)
