"""Normalize subtitle dialogue to UTF-8 SRT."""

import argparse
import ctypes
from pathlib import Path
import os
import re
import tempfile


HAN = re.compile(r'[\u3400-\u9fff\uf900-\ufaff]')
KANA = re.compile(r'[\u3040-\u30ff]')
LATIN_WORD = re.compile(r"\b[A-Za-z]{2,}\b")
ENGLISH_WORD = re.compile(r"\b(?:the|is|are|was|were|will|would|have|has|you|your|we|they|their|this|that|with|from|what|when|where|how|don't|can't|it's)\b", re.I)
TAG = re.compile(r'<[^>]+>')
TIME = re.compile(r'(?:(\d+):)?(\d{1,2}):(\d{2})[.,:](\d{1,3})')
EXTENSIONS = {'.ass', '.ssa', '.srt', '.vtt'}
SIMPLIFIED_CHINESE_LOCALE = 0x0804
LCMAP_SIMPLIFIED_CHINESE = 0x02000000


def read_text_auto(path):
    data = path.read_bytes()
    if data.startswith((b'\xff\xfe', b'\xfe\xff')):
        return data.decode('utf-16')
    legacy_encodings = ('big5', 'gb18030') if re.search(r'\b(?:cht|big5|tc)\b|繁', path.stem, re.I) else ('gb18030', 'big5')
    for encoding in ('utf-8-sig', *legacy_encodings):
        try:
            return data.decode(encoding)
        except UnicodeDecodeError:
            continue
    raise ValueError('无法识别字幕编码')


def timestamp(value):
    match = TIME.fullmatch(value.strip())
    if not match:
        raise ValueError(f'字幕时间无效 {value}')
    hours, minutes, seconds, fraction = match.groups()
    return ((int(hours or 0) * 60 + int(minutes)) * 60 + int(seconds)) * 1000 + int(fraction.ljust(3, '0'))


def format_timestamp(milliseconds):
    seconds, fraction = divmod(milliseconds, 1000)
    minutes, seconds = divmod(seconds, 60)
    hours, minutes = divmod(minutes, 60)
    return f'{hours:02d}:{minutes:02d}:{seconds:02d},{fraction:03d}'


def parse_ass(content):
    in_events = False
    fields = ['layer', 'start', 'end', 'style', 'name', 'marginl', 'marginr', 'marginv', 'effect', 'text']
    for line in content.splitlines():
        line = line.strip()
        if line.startswith('['):
            in_events = line.casefold() == '[events]'
        if not in_events or ':' not in line:
            continue
        key, body = line.split(':', 1)
        if key.casefold() == 'format':
            fields = [field.strip().casefold() for field in body.split(',')]
        elif key.casefold() == 'dialogue':
            parts = body.strip().split(',', len(fields) - 1)
            record = dict(zip(fields, parts))
            if not {'start', 'end', 'text'}.issubset(record):
                continue
            text = re.sub(r'\{[^}]*\}', '', record['text'])
            text = text.replace('\\N', '\n').replace('\\n', '\n').replace('\\h', ' ')
            yield record['start'], record['end'], text


def parse_srt(content):
    for block in re.split(r'\n[ \t]*\n', content.strip()):
        lines = block.split('\n')
        for index, line in enumerate(lines[:3]):
            if '-->' not in line:
                continue
            start, end = line.split('-->', 1)
            end_tokens = end.split()
            if end_tokens:
                yield start, end_tokens[0], '\n'.join(lines[index + 1:])
            break


def simplify_chinese(text):
    if os.name != 'nt':
        raise ValueError('简体转换需要 Windows')
    mapping = ctypes.windll.kernel32.LCMapStringW
    size = mapping(SIMPLIFIED_CHINESE_LOCALE, LCMAP_SIMPLIFIED_CHINESE, text, -1, None, 0)
    if not size:
        raise ValueError('简体转换失败')
    output = ctypes.create_unicode_buffer(size)
    if not mapping(SIMPLIFIED_CHINESE_LOCALE, LCMAP_SIMPLIFIED_CHINESE, text, -1, output, size):
        raise ValueError('简体转换失败')
    return output.value


def normalize(path, zh_only=False, require_bilingual=False, en_only=False):
    content = read_text_auto(path).replace('\r\n', '\n').replace('\r', '\n')
    entries = parse_ass(content) if path.suffix.lower() in {'.ass', '.ssa'} else parse_srt(content)
    cues = []
    chinese_cues = paired_cues = english_cues = 0
    for start, end, body in entries:
        body = body.strip()
        if zh_only:
            body = '\n'.join(line for line in body.splitlines() if HAN.search(TAG.sub('', line)) and not KANA.search(line))
        if en_only:
            body = '\n'.join(line for line in body.splitlines()
                             if LATIN_WORD.search(TAG.sub('', line)) and
                             not (HAN.search(line) or KANA.search(line)))
        if not body:
            continue
        try:
            start_ms, end_ms = timestamp(start), timestamp(end)
        except ValueError:
            continue
        if end_ms > start_ms:
            cues.append((start_ms, end_ms, body))
            if en_only and ENGLISH_WORD.search(TAG.sub('', body)):
                english_cues += 1
            if require_bilingual:
                lines = TAG.sub('', body).splitlines()
                has_chinese = any(HAN.search(line) and not KANA.search(line) for line in lines)
                has_english = any(not HAN.search(line) and not KANA.search(line) and
                                  len(LATIN_WORD.findall(line)) >= 2 for line in lines)
                chinese_cues += has_chinese
                paired_cues += has_chinese and has_english
    if not cues:
        raise ValueError('没有符合条件的字幕对白')
    if require_bilingual and (paired_cues < min(3, max(1, chinese_cues)) or
                              paired_cues * 5 < chinese_cues):
        raise ValueError('字幕里没有足够的中英双语对白')
    if en_only and (english_cues < min(3, len(cues)) or english_cues * 8 < len(cues)):
        raise ValueError('字幕里没有足够的英文对白')
    text = '\n\n'.join(
        f'{index}\n{format_timestamp(start)} --> {format_timestamp(end)}\n{body}'
        for index, (start, end, body) in enumerate(sorted(cues, key=lambda cue: cue[0]), 1)
    ) + '\n'
    return simplify_chinese(text) if zh_only or require_bilingual else text


def write_atomic(path, content):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', newline='\n', dir=path.parent, delete=False) as temp:
        temp_path = Path(temp.name)
        try:
            temp.write(content)
            temp.close()
            temp_path.replace(path)
        finally:
            temp.close()
            temp_path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('dir', nargs='?', type=Path)
    parser.add_argument('--file', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--keep-ass', action='store_true')
    parser.add_argument('--check', action='store_true')
    languages = parser.add_mutually_exclusive_group()
    languages.add_argument('--zh-only', action='store_true')
    languages.add_argument('--en-only', action='store_true')
    languages.add_argument('--require-bilingual', action='store_true')
    args = parser.parse_args()
    if args.file is not None:
        if args.dir or not args.output:
            parser.error('--file 需要配合 --output 使用')
        files = [args.file]
    elif args.dir is not None and args.dir.is_dir() and not args.output:
        files = sorted(path for path in args.dir.iterdir() if path.is_file() and path.suffix.lower() in EXTENSIONS)
    else:
        parser.error('请指定字幕目录，或同时传入 --file 和 --output')
    if not files:
        print('目录中没有可处理的字幕')
        return 1
    failed = False
    for path in files:
        destination = args.output or path.with_suffix('.srt')
        try:
            if path.suffix.lower() not in EXTENSIONS:
                raise ValueError('字幕格式不支持')
            text = normalize(path, args.zh_only, args.require_bilingual, args.en_only)
            if not args.check:
                if not args.output and path != destination and destination.exists():
                    raise ValueError(f'目标已存在 {destination.name}')
                write_atomic(destination, text)
                if not args.output and not args.keep_ass and path != destination and path.suffix.lower() in {'.ass', '.ssa'}:
                    path.unlink()
            print(f'已处理 {path.name}')
        except (OSError, ValueError) as error:
            print(f'处理失败 {path.name}，{error}')
            failed = True
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
