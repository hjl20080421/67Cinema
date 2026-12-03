"""Exercise Assrt ranking, download boundaries and sidecar writes with local fixtures."""

import io
import json
from pathlib import Path
import sys
import tempfile
from zipfile import ZipFile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "package" / "app"))
from assrt_subtitles import Assrt, SubtitleError, download_address, match_video

EN_ZH = "1\n00:00:01,000 --> 00:00:04,000\n这是一个测试。\nThis is a test.\n"
ZH = "1\n00:00:01,000 --> 00:00:04,000\n这是一个测试。\n"


class Fixture:
    def __init__(self, options):
        self.options = options
        self.requests = []

    def search(self, query):
        return [
            {"id": index, "native_name": name, "lang": {"langlist": {flag: True}}}
            for index, (name, flag, _) in enumerate(self.options, 1)
        ]

    def detail(self, subtitle_id):
        self.requests.append(subtitle_id)
        name, _, files = self.options[subtitle_id - 1]
        return {
            "filename": name + ".zip",
            "url": "https://file0.assrt.net/" + str(subtitle_id),
            "files": files,
        }

    def fetch(self, url, limit):
        buffer = io.BytesIO()
        with ZipFile(buffer, "w") as archive:
            for name, text in self.options[int(url.rsplit("/", 1)[1]) - 1][2].items():
                archive.writestr(name, text)
        return buffer.getvalue()


def check(condition, message):
    if not condition:
        raise AssertionError(message)
    print("PASS " + message)


def main():
    address = download_address("http://file0.assrt.net/sub/字幕.srt?signature=sample")
    check(address.startswith("https://file0.assrt.net/sub/%E5"), "documented download URL is upgraded and encoded")
    try:
        download_address("https://file0.assrt.net.example.org/sub.srt")
    except ValueError:
        print("PASS unrelated download host is rejected")
    else:
        raise AssertionError("unrelated host accepted")

    client = Assrt("A" * 32)
    requests = []

    class MockOpener:
        def open(self, request, timeout):
            requests.append(request)
            return io.BytesIO(json.dumps({"status": 0, "sub": {"subs": []}}).encode())

    client.opener = MockOpener()
    client.search("Example")
    client.fetch("https://file0.assrt.net/sub.srt", 1024)
    check(requests[0].get_header("Authorization") == "Bearer " + "A" * 32
          and not requests[1].get_header("Authorization")
          and not any("token=" in request.full_url for request in requests),
          "personal authorization is sent only to the API header")

    with tempfile.TemporaryDirectory(prefix="67-assrt-test-") as directory:
        root = Path(directory)
        scratch = root / "scratch"
        scratch.mkdir()
        target = {"kind": "tv", "year": "", "release": "", "season": 1, "episode": 1, "single": True}
        film = root / "Example.S01E01.mp4"
        film.touch()
        two = Fixture([
            ("Example S02E01", "langdou", {"Example.S02E01.srt": EN_ZH}),
            ("Example S01E01", "langchs", {"Example.S01E01.srt": ZH}),
            ("Example S01E01", "langdou", {"Example.S01E01.srt": EN_ZH}),
        ])
        match_video(two, film, "Example", target, ["bilingual", "zh"], scratch)
        sub = film.with_name(film.stem + ".zh-Hans-en.srt")
        check(sub.is_file() and two.requests == [3], "English prefers a validated bilingual match and skips the wrong season")
        original = sub.read_bytes()
        miss = Assrt("")
        match_video(miss, film, "Example", target, ["bilingual", "zh"], scratch)
        check(sub.read_bytes() == original, "an existing local subtitle works without a token and is preserved")
        film2 = root / "Example.alt.S01E01.mp4"
        film2.touch()
        simplified = Fixture([("Example S01E01", "langchs", {"Example.S01E01.srt": ZH})])
        match_video(simplified, film2, "Example", target, ["bilingual", "zh"], scratch)
        check(film2.with_name(film2.stem + ".zh-Hans.srt").is_file(), "English falls back to Simplified Chinese")
        film3 = root / "Example.JA.S01E01.mp4"
        film3.touch()
        match_video(two, film3, "Example", target, ["zh"], scratch)
        check(film3.with_name(film3.stem + ".zh-Hans.srt").is_file() and two.requests[-1] == 2,
              "other languages default to a validated Simplified Chinese sidecar")
        film4 = root / "Example.none.S01E01.mp4"
        film4.touch()
        try:
            match_video(miss, film4, "Example", target, ["zh"], scratch)
        except SubtitleError as error:
            check(error.state == "missing", "missing token is reported separately")
        else:
            raise AssertionError("search unexpectedly worked with no token")


if __name__ == "__main__":
    main()
