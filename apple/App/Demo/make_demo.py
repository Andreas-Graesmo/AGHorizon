#!/usr/bin/env python3
"""A made-up playlist for screenshots of the app (the CI's simulator): channels, movies and series with drawn posters
and logos, and a TV guide around now. Usage: make_demo.py <folder> <base url the folder is served at>"""
import datetime
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFont

out, base = sys.argv[1], sys.argv[2].rstrip('/')
random.seed(3)
os.makedirs(os.path.join(out, 'img'), exist_ok=True)


def font(size):
    for f in ('/System/Library/Fonts/Supplemental/Arial Bold.ttf', '/Library/Fonts/Arial Bold.ttf',
              '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'):
        if os.path.exists(f):
            return ImageFont.truetype(f, size)
    return ImageFont.load_default()


def picture(w, h, c1, c2, text, size, path):
    im = Image.new('RGB', (w, h))
    d = ImageDraw.Draw(im)
    for y in range(h):
        t = y / h
        d.line([(0, y), (w, y)], fill=tuple(int(c1[i] * (1 - t) + c2[i] * t) for i in range(3)))
    d.text((w // 2, h // 2), text, fill=(255, 255, 255), font=font(size), anchor='mm')
    im.save(path)


colours = [((200, 60, 60), (60, 20, 80)), ((40, 120, 200), (10, 30, 60)), ((30, 160, 110), (10, 50, 40)),
           ((220, 150, 40), (90, 40, 10)), ((120, 60, 200), (30, 10, 60)), ((200, 50, 140), (50, 10, 40))]
movies = ['Dune Part Two', 'The Matrix', 'Oppenheimer', 'Barbie', 'Inception', 'Interstellar', 'Arrival',
          'Blade Runner 2049', 'Heat', 'Alien', 'Gladiator', 'Avatar']
series = ['Lykkeland', 'Severance', 'The Bear', 'Succession', 'Dark', 'Shogun', 'Fargo', 'Andor']
channels = ['NRK1', 'NRK2', 'TV 2', 'TV3', 'Eurosport 1', 'Discovery', 'National Geographic', 'BBC One', 'CNN', 'V Sport 1']

for i, m in enumerate(movies):
    picture(300, 450, *colours[i % 6], m.split()[0], 34, os.path.join(out, 'img', f'm{i}.jpg'))
for i, s in enumerate(series):
    picture(300, 450, *colours[(i + 2) % 6], s.split()[0], 34, os.path.join(out, 'img', f's{i}.jpg'))
for i, c in enumerate(channels):
    picture(200, 200, *colours[(i + 4) % 6], c, 28, os.path.join(out, 'img', f'c{i}.png'))

lines = [f'#EXTM3U url-tvg="{base}/guide.xml"']
for i, c in enumerate(channels):
    group = 'Sport' if 'Sport' in c else 'Norge' if i < 4 else 'Dokumentar' if i < 7 else 'Nyheter'
    lines += [f'#EXTINF:-1 tvg-id="c{i}" tvg-logo="{base}/img/c{i}.png" group-title="{group}",{c}', f'{base}/live/{i}.ts']
for i, m in enumerate(movies):
    lines += [f'#EXTINF:-1 tvg-logo="{base}/img/m{i}.jpg" group-title="Filmer",{m} ({2010 + i})', f'{base}/movie/{i}.mkv']
for i, s in enumerate(series):
    for se in (1, 2):
        for e in (1, 2, 3):
            lines += [f'#EXTINF:-1 tvg-logo="{base}/img/s{i}.jpg" group-title="Serier",{s} S0{se}E0{e}', f'{base}/series/{i}{se}{e}.mkv']
with open(os.path.join(out, 'list.m3u'), 'w') as f:
    f.write('\n'.join(lines) + '\n')

now = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
start = now - now % 1800 - 3600
titles = ['Dagsrevyen', 'Nyheter', 'Premier League: Man Utd v Liverpool', 'Været', 'Dokumentar: Havet', 'Filmklubben',
          'Debatt', 'Sport i dag', 'Kveldsnytt', 'Nattkino']
stamp = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime('%Y%m%d%H%M%S +0000')
xml = ['<?xml version="1.0" encoding="UTF-8"?><tv>']
xml += [f'<channel id="c{i}"><display-name>{c}</display-name></channel>' for i, c in enumerate(channels)]
for i in range(len(channels)):
    t = start
    for k in range(12):
        d = random.choice([1800, 2700, 3600, 5400])
        xml.append(f'<programme start="{stamp(t)}" stop="{stamp(t + d)}" channel="c{i}"><title>{titles[(i + k) % len(titles)]}</title>'
                   '<desc>En beskrivelse av programmet.</desc></programme>')
        t += d
xml.append('</tv>')
with open(os.path.join(out, 'guide.xml'), 'w') as f:
    f.write('\n'.join(xml))
print('demo playlist in', out)
