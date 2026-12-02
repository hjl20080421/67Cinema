"""Check the encoding of tracked text files before building the Windows installer."""

from codecs import BOM_UTF8
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]


def check_file(path):
    data = path.read_bytes()
    try:
        data.decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return "invalid UTF-8"

    problems = []
    has_bom = data.startswith(BOM_UTF8)
    is_powershell = path.suffix.lower() in {".ps1", ".psm1"}
    if is_powershell and not has_bom:
        problems.append("Windows PowerShell scripts require a UTF-8 BOM")
    if not is_powershell and has_bom:
        problems.append("unexpected UTF-8 BOM")
    if b"\x00" in data:
        problems.append("contains a NUL byte")
    if b"\r" in data:
        problems.append("use LF line endings")
    if data.removeprefix(BOM_UTF8) and not data.endswith(b"\n"):
        problems.append("missing final newline")
    return ", ".join(problems)


def main():
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT)
    fields = subprocess.check_output(
        ["git", "check-attr", "-z", "--stdin", "text"], input=files, cwd=ROOT
    ).split(b"\x00")
    checked = 0
    failed = 0
    for name, _, text_attribute in zip(fields[0::3], fields[1::3], fields[2::3]):
        if text_attribute == b"unset":
            continue
        path = name.decode("utf-8")
        checked += 1
        problem = check_file(ROOT / path)
        if problem:
            failed += 1
            print(f"{path}: {problem}")

    print(f"{checked} tracked text files checked, {failed} with encoding problems.")
    return bool(failed)


if __name__ == "__main__":
    raise SystemExit(main())
