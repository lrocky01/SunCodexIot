#!/usr/bin/env python3
"""Generate the small bitmap subset used by the embedded status page."""
from pathlib import Path
import argparse
import math
import re
from PIL import Image, ImageDraw, ImageFont

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--font', required=True, help='Path to a font licensed for the intended glyph redistribution; public release uses Noto Sans CJK SC Regular under SIL OFL 1.1')
args = parser.parse_args()
root = Path(__file__).resolve().parent.parent
main = root / 'firmware/hfp-ble-probe/main'
font = ImageFont.truetype(args.font, 16)
codes = set(range(32, 127)) | {ord(c) for c in re.findall(r'[\u4e00-\u9fff]', (main/'display_render.c').read_text())}
lines = ['/* SPDX-License-Identifier: OFL-1.1',
         ' * Generated Noto Sans CJK SC Regular bitmap subset; see third_party/noto-cjk/OFL.txt.',
         ' * Original font copyright: (c) 2014-2021 Adobe (http://www.adobe.com/).',
         ' * Regenerate with tools/generate-display-font.py --font <licensed-font>. */',
         '#pragma once', '#include <stdint.h>',
         'typedef struct { uint32_t code; uint8_t width; uint16_t rows[18]; } probe_glyph_t;',
         'static const probe_glyph_t probe_font[] = {']
for code in sorted(codes):
    char = chr(code)
    width = min(16, max(1, math.ceil(font.getlength(char))))
    image = Image.new('L', (16, 18))
    ImageDraw.Draw(image).text((0, 14), char, font=font, fill=255, anchor='ls')
    rows = [sum(1 << (15-x) for x in range(width) if image.getpixel((x,y)) >= 90) for y in range(18)]
    if code >= 0x4e00:
        assert any(rows), f'Missing glyph: {char}'
    lines.append(f'    {{0x{code:04x}, {width}, {{'+','.join(f'0x{n:04x}' for n in rows)+'}},')
lines.append('};')
small_font = ImageFont.truetype(args.font, 12)
lines.append('/* Compact digits inside the battery outline; same typeface. */')
lines.append('static const probe_glyph_t probe_battery_font[] = {')
for code in [45, *range(48, 58)]:
    char = chr(code)
    width = min(16, max(1, math.ceil(small_font.getlength(char))))
    image = Image.new('L', (16, 18))
    ImageDraw.Draw(image).text((0, 12), char, font=small_font, fill=255, anchor='ls')
    rows = [sum(1 << (15-x) for x in range(width) if image.getpixel((x,y)) >= 90) for y in range(18)]
    lines.append(f'    {{0x{code:04x}, {width}, {{'+','.join(f'0x{n:04x}' for n in rows)+'}},')
lines.append('};')
(main/'display_font.h').write_text('\n'.join(lines)+'\n')
print(f'Generated {len(codes)} bitmap glyphs and 11 compact battery digits; no font file is needed at runtime.')
