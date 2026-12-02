# -*- coding: utf-8 -*-
"""
离线生成 Kodi 媒体库元数据（不依赖任何国外网络）

用法:
    python make-nfo.py "C:\\Media\\Example Series"

做的事:
    1. 从文件夹名推断剧名和年份
    2. 从文件名推断季号、集号、集标题
    3. 生成 tvshow.nfo（剧集级）
    4. 为每集生成同名 .nfo（集级）
    5. 生成 poster.jpg / fanart.jpg 占位海报（有中文字体）
"""
import os
import re
import sys
import html

VIDEO_EXT = {'.mkv', '.mp4', '.avi', '.ts', '.m2ts', '.mov', '.wmv', '.flv', '.webm', '.rmvb'}

EP_PATTERNS = [
    re.compile(r'(?i)S(\d{1,2})[\s._-]*E(?:P)?(\d{1,3})'),
    re.compile(r'(?i)\b(\d{1,2})x(\d{1,3})\b'),
    re.compile(r'第\s*(\d{1,3})\s*[集话話]'),
]
EP_ONLY = re.compile(r'(?i)(?:^|[\s._\-\[])E(?:P)?(\d{1,3})(?:[\s._\-\]]|$)')


def parse_episode(name):
    base = os.path.splitext(name)[0]
    season, ep = None, None
    m = EP_PATTERNS[0].search(base)
    if m:
        season, ep = int(m.group(1)), int(m.group(2))
    else:
        m = EP_PATTERNS[1].search(base)
        if m:
            season, ep = int(m.group(1)), int(m.group(2))
        else:
            m = EP_PATTERNS[2].search(base)
            if m:
                ep = int(m.group(1))
            else:
                m = EP_ONLY.search(base)
                if m:
                    ep = int(m.group(1))
    return season, ep


def clean_title(base, show):
    t = base
    t = re.sub(r'(?i)S\d{1,2}[\s._-]*E(?:P)?\d{1,3}', '', t)
    t = re.sub(r'(?i)\b\d{1,2}x\d{1,3}\b', '', t)
    t = re.sub(r'第\s*\d{1,3}\s*[集话話]', '', t)
    t = re.sub(r'(?i)\bEP?\d{1,3}\b', '', t)
    t = re.sub(r'(?i)\b(2160p|1080p|720p|480p|WEB-?DL|WEBRip|BluRay|BDRip|HDTV|HEVC|'
               r'H\.?265|H\.?264|x265|x264|HDR10\+?|DV|AAC|DDP?5\.?1|DTS|TrueHD|Atmos|'
               r'10bit|8bit|REPACK|PROPER|MULTi|CHS|CHT|ENG|RARBG|iNTERNAL)\b', '', t)
    t = re.sub(r'[\[\]\(\)\{\}]', ' ', t)
    t = t.replace('.', ' ').replace('_', ' ')
    t = re.sub(r'\s{2,}', ' ', t).strip(' -_')
    if show and t.lower().startswith(show.lower()):
        t = t[len(show):].strip(' -_')
    return t.strip(' -_')


def write_xml(path, root, fields):
    lines = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>', '<%s>' % root]
    for k, v in fields.items():
        if v is None or v == '':
            continue
        lines.append('  <%s>%s</%s>' % (k, html.escape(str(v)), k))
    lines.append('</%s>' % root)
    with open(path, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines))


def make_poster(show, year, out_path):
    """生成一张占位海报（深色渐变 + 剧名）"""
    try:
        from PIL import Image, ImageDraw, ImageFont
    except ImportError:
        return False
    W, H = 680, 1000
    img = Image.new('RGB', (W, H), (18, 32, 44))
    d = ImageDraw.Draw(img)
    # 渐变
    for y in range(H):
        r = int(18 + 24 * y / H)
        g = int(32 + 46 * y / H)
        b = int(44 + 62 * y / H)
        d.line([(0, y), (W, y)], fill=(r, g, b))
    # 字体
    font_big = font_small = None
    for fp in (r'C:\Windows\Fonts\msyhbd.ttc', r'C:\Windows\Fonts\msyh.ttc',
               r'C:\Windows\Fonts\simhei.ttf', r'C:\Windows\Fonts\arialbd.ttf'):
        if os.path.exists(fp):
            try:
                font_big = ImageFont.truetype(fp, 62)
                font_small = ImageFont.truetype(fp, 34)
                break
            except Exception:
                continue

    def wrap(text, font, maxw):
        out, line = [], ''
        for ch in text:
            if d.textlength(line + ch, font=font) <= maxw:
                line += ch
            else:
                out.append(line)
                line = ch
        if line:
            out.append(line)
        return out

    lines = wrap(show, font_big, W - 80) if font_big else [show]
    total_h = len(lines) * 76
    y = (H - total_h) / 2 - 40
    for ln in lines:
        w = d.textlength(ln, font=font_big) if font_big else 0
        d.text(((W - w) / 2, y), ln, font=font_big, fill=(240, 246, 252))
        y += 76
    if year and font_small:
        w = d.textlength(str(year), font=font_small)
        d.text(((W - w) / 2, y + 10), str(year), font=font_small, fill=(120, 170, 200))
    # 底部色条
    d.rectangle([0, H - 16, W, H], fill=(0, 160, 200))
    img.save(out_path, 'JPEG', quality=92)
    return True


def main():
    if len(sys.argv) < 2:
        print('usage: make-nfo.py <show-folder>')
        return 2
    show_dir = sys.argv[1].rstrip('\\/')
    if not os.path.isdir(show_dir):
        print('not a directory:', show_dir)
        return 2

    folder = os.path.basename(show_dir)
    m = re.match(r'^(.*?)\s*\((\d{4})\)\s*$', folder)
    if m:
        show, year = m.group(1).strip(), m.group(2)
    else:
        show, year = folder.strip(), ''

    # 收集所有季文件夹和视频
    seasons = {}
    videos = []
    for root, dirs, files in os.walk(show_dir):
        for fn in files:
            if os.path.splitext(fn)[1].lower() in VIDEO_EXT:
                videos.append(os.path.join(root, fn))

    if not videos:
        print('no video files under', show_dir)
        return 1

    # tvshow.nfo
    all_seasons = sorted({parse_episode(os.path.basename(v))[0] or 0 for v in videos})
    max_season = max(all_seasons) if all_seasons else 1
    write_xml(os.path.join(show_dir, 'tvshow.nfo'), 'tvshow', {
        'title': show,
        'originaltitle': show,
        'year': year,
        'season': max_season,
        'episode': len(videos),
        'plot': '%s（本地元数据生成）' % show,
        'studio': 'Local',
    })
    print('tvshow.nfo  OK')

    # 每集 nfo
    count = 0
    for v in videos:
        base = os.path.splitext(os.path.basename(v))[0]
        s, e = parse_episode(os.path.basename(v))
        if not s:
            # 从父文件夹 Season XX 推
            parent = os.path.basename(os.path.dirname(v))
            mm = re.search(r'(?i)season\s*(\d+)|S(\d+)', parent)
            if mm:
                s = int(mm.group(1) or mm.group(2))
            else:
                s = 1
        if not e:
            continue
        ep_title = clean_title(base, show)
        # 去掉年份
        ep_title = re.sub(r'\b(19|20)\d{2}\b', '', ep_title)
        ep_title = re.sub(r'^[\s\-_·]+|[\s\-_·]+$', '', ep_title).strip()
        ep_title = re.sub(r'[\s\-_]{2,}', ' ', ep_title).strip(' -_')
        # 清理后没剩下有意义的内容（空 / 只剩剧名 / 太短）→ 用「第N集」
        low = ep_title.lower()
        if (not ep_title) or len(ep_title) < 2 or (show and show.lower() in low):
            ep_title = '第%d集' % e
        nfo_path = os.path.splitext(v)[0] + '.nfo'
        write_xml(nfo_path, 'episodedetails', {
            'title': ep_title,
            'season': s,
            'episode': e,
            'plot': '',
        })
        count += 1
    print('episode nfo  OK  x%d' % count)

    # 海报
    ok = make_poster(show, year, os.path.join(show_dir, 'poster.jpg'))
    print('poster.jpg  ' + ('OK' if ok else 'SKIP'))
    ok2 = make_poster(show, year, os.path.join(show_dir, 'folder.jpg'))
    print('folder.jpg  ' + ('OK' if ok2 else 'SKIP'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
