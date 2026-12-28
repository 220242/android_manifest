#!/usr/bin/env python3
"""Draws what the TV shows while the box starts, two files that are committed:

  device/khadas/edge/kernel/logo.ppm.gz            the kernel's logo (build-kernel.sh)
  device/khadas/edge/media/bootanimation.zip       Android's boot animation

One wordmark at one size in both, so the kernel's picture turns into the animation
without a jump: the kernel centres its logo (fbcon=logo-pos:center, flash/boot.cmd),
bootanimation centres its frames, and the wordmark is in the middle of either.

    python3 build/dev/make-logo.py [--preview DIR]

Needs Pillow and the Inter font (apt install python3-pil fonts-inter). Run it only to
change the design; the build uses the committed files.
"""
import argparse
import gzip
import io
import math
import os
import zipfile

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')
DEV = os.path.join(ROOT, 'device', 'khadas', 'edge')
FONT = '/usr/share/fonts/opentype/inter/Inter-SemiBold.otf'

W, H = 640, 288             # the frame, and the kernel's logo
FPS = 30
TEXT = (226, 226, 233)      # Edge1 Tools' on_surface
ACCENT = (170, 199, 255)    # ... and its primary
TRACK = (40, 42, 47)
BAR_W, BAR_H, BAR_Y = 220, 4, 244
SS = 4                      # drawn larger and scaled down


def wordmark():
    """"edge1", the digit in the accent colour, centred in the frame."""
    big = Image.new('RGB', (W * SS, H * SS))
    d = ImageDraw.Draw(big)
    font = ImageFont.truetype(FONT, 112 * SS)
    parts = [('edge', TEXT), ('1', ACCENT)]
    width = sum(d.textlength(t, font=font) for t, _ in parts)
    x = (W * SS - width) / 2
    for text, colour in parts:
        d.text((x, (H * SS) / 2), text, font=font, fill=colour, anchor='lm')
        x += d.textlength(text, font=font)
    return big.resize((W, H), Image.LANCZOS)


def bar(img, t, fade):
    """The line under it: a highlight that runs to and fro; t is 0..1 of a loop."""
    strip = Image.new('RGB', (BAR_W * SS, BAR_H * SS))
    d = ImageDraw.Draw(strip)
    r = BAR_H * SS / 2
    d.rounded_rectangle((0, 0, BAR_W * SS - 1, BAR_H * SS - 1), r, fill=TRACK)
    pos = (1 - math.cos(2 * math.pi * t)) / 2       # eases at both ends, and loops
    seg = BAR_W * SS * 0.3
    x = pos * (BAR_W * SS - seg)
    d.rounded_rectangle((x, 0, x + seg - 1, BAR_H * SS - 1), r, fill=ACCENT)
    strip = strip.resize((BAR_W, BAR_H), Image.LANCZOS)
    if fade < 1:
        strip = strip.point(lambda v: int(v * fade))
    out = img.copy()
    out.paste(strip, ((W - BAR_W) // 2, BAR_Y))
    return out


def png(img):
    buf = io.BytesIO()
    img.quantize(128, dither=Image.Dither.NONE).save(buf, 'PNG', optimize=True)
    return buf.getvalue()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--preview', help='also write a few frames here')
    args = ap.parse_args()
    word = wordmark()

    # The kernel takes an ASCII PPM of at most 224 colours (scripts/pnmtologo).
    logo = word.quantize(64, dither=Image.Dither.NONE).convert('RGB')
    rows = ['P3', f'{W} {H}', '255']
    raw = logo.tobytes()
    for i in range(0, len(raw), 15):
        rows.append(' '.join(str(b) for b in raw[i:i + 15]))
    with open(os.path.join(DEV, 'kernel', 'logo.ppm.gz'), 'wb') as f:
        f.write(gzip.compress(('\n'.join(rows) + '\n').encode(), 9, mtime=0))

    # part0 once: the line fades in under the wordmark the kernel left on screen.
    # part1 until Android is up. Stored, not deflated: bootanimation maps the frames.
    start = [bar(word, 0, (i + 1) / 12) for i in range(12)]
    loop = [bar(word, i / (2 * FPS), 1) for i in range(2 * FPS)]
    path = os.path.join(DEV, 'media', 'bootanimation.zip')
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_STORED) as z:
        def add(name, data):
            z.writestr(zipfile.ZipInfo(name, (2009, 1, 1, 0, 0, 0)), data)
        add('desc.txt', f'{W} {H} {FPS}\np 1 0 part0\np 0 0 part1\n')
        for part, frames in (('part0', start), ('part1', loop)):
            for i, frame in enumerate(frames):
                add(f'{part}/{i:03d}.png', png(frame))
    print(f'bootanimation.zip: {os.path.getsize(path) // 1024} KiB')
    if args.preview:
        os.makedirs(args.preview, exist_ok=True)
        for i in (0, 15, 30):
            loop[i].save(os.path.join(args.preview, f'loop{i:02d}.png'))
        logo.save(os.path.join(args.preview, 'kernel.png'))


if __name__ == '__main__':
    main()
