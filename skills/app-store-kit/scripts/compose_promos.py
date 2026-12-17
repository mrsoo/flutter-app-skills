"""Compose truthful store cards from existing captures. Requires Pillow."""
import argparse
import hashlib
import html
import json
import os
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps

CAPTURES = {'physical-device', 'simulator', 'widget-render', 'mock'}


def fit(draw, text, font_path, box, maximum):
    for size in range(maximum, max(12, maximum // 2) - 1, -1):
        font = ImageFont.truetype(str(font_path), size)
        bounds = draw.multiline_textbbox((0, 0), text, font=font, spacing=size // 8)
        if bounds[2] - bounds[0] <= box[2] and bounds[3] - bounds[1] <= box[3]:
            draw.multiline_text((box[0] - bounds[0], box[1] - bounds[1]), text,
                                font=font, fill=box[4], spacing=size // 8)
            return
    raise ValueError(f'Text does not fit; shorten it: {text!r}')


def compose(manifest_path, output):
    config = json.loads(manifest_path.read_text())
    base = manifest_path.parent
    font = (base / config['font']).resolve()
    small = (base / config.get('small_font', config['font'])).resolve()
    if not font.is_file() or not small.is_file():
        raise ValueError('Missing project-approved font')
    colors = {'paper': '#eee7d7', 'ink': '#201f1b', 'accent': '#ad352b'}
    colors.update(config.get('colors', {}))
    entries = config['images']
    if not entries:
        raise ValueError('No promotional images requested')
    plans, seen = [], set()
    for entry in entries:
        name = Path(entry['output'])
        if name.is_absolute() or '..' in name.parts or name.suffix.lower() != '.png':
            raise ValueError(f'Unsafe output name: {name}')
        dest = (output / name).resolve()
        if not dest.is_relative_to(output.resolve()) or dest in seen:
            raise ValueError(f'Duplicate/unsafe output: {name}')
        seen.add(dest)
        source = (base / entry['source']).resolve()
        if source == dest or not source.is_file():
            raise ValueError(f'Missing source or output aliases source: {source}')
        if entry.get('capture_source') not in CAPTURES:
            raise ValueError('Explicit capture_source required')
        if not isinstance(entry.get('ios_release_verified'), bool):
            raise ValueError('Explicit ios_release_verified boolean required')
        w, h = entry['width'], entry['height']
        if type(w) is not int or type(h) is not int or not (200 <= w < h <= 6000):
            raise ValueError('Expected portrait pixel dimensions between 200 and 6000')
        for field in ('headline', 'subtitle', 'locale', 'device'):
            if not isinstance(entry.get(field), str) or not entry[field].strip():
                raise ValueError(f'Missing {field}')
        plans.append((entry, source, dest))
    output.mkdir(parents=True, exist_ok=True)
    records, thumbs, figures = [], [], []
    for index, (entry, source, dest) in enumerate(plans, 1):
        w, h = entry['width'], entry['height']
        bg, fg = (colors['ink'], colors['paper']) if entry.get('dark') else (colors['paper'], colors['ink'])
        canvas = Image.new('RGB', (w, h), bg)
        draw = ImageDraw.Draw(canvas)
        margin = int(w * .07)
        # Tablets (aspect wider than 0.6) get a shorter caption band so the
        # screenshot keeps most of the width; phones keep the original layout.
        tablet = w / h > .6
        k = .6 if tablet else 1.0
        fit(draw, config['brand'], small, (margin, int(h * .035 * k), w * .78, h * .04 * k, fg), max(14, int(w * .035 * k)))
        fit(draw, entry['headline'], font, (margin, int(h * .105 * k), w - 2 * margin, h * .14 * k, fg), int(w * .093 * k))
        fit(draw, entry['subtitle'], small, (margin, int(h * .258 * k), w - 2 * margin, h * .05 * k, fg), int(w * .032 * k))
        draw.line((margin, int(h * .317 * k), margin + int(w * .25), int(h * .317 * k)), fill=colors['accent'], width=max(2, w // 300))
        with Image.open(source) as raw:
            shot = ImageOps.exif_transpose(raw).convert('RGB')
            top = .35 * k
            shot.thumbnail((int(w * .86), int(h * (.96 - top))), Image.Resampling.LANCZOS)
            x, y = (w - shot.width) // 2, int(h * top)
            draw.rectangle((x - 3, y - 3, x + shot.width + 2, y + shot.height + 2), fill=colors['accent'])
            canvas.paste(shot, (x, y))
        dest.parent.mkdir(parents=True, exist_ok=True)
        canvas.save(dest)
        thumb = canvas.copy()
        thumb.thumbnail((220, 460), Image.Resampling.LANCZOS)
        thumbs.append(thumb)
        record = {key: entry[key] for key in ('locale', 'device', 'width', 'height', 'capture_source', 'ios_release_verified')}
        record.update(file=dest.relative_to(output.resolve()).as_posix(), source=os.path.relpath(source, output),
                      sha256=hashlib.sha256(dest.read_bytes()).hexdigest(),
                      source_sha256=hashlib.sha256(source.read_bytes()).hexdigest())
        records.append(record)
        url = html.escape(record['file'], quote=True)
        label = html.escape(f"{entry['locale']} · {entry['device']} · {index}")
        figures.append(f'<figure><a href="{url}"><img src="{url}" alt="{label}" loading="lazy"></a><figcaption>{label} · <a href="{url}" download>PNG</a></figcaption></figure>')
    columns = min(7, len(thumbs))
    sheet = Image.new('RGB', (columns * 240, ((len(thumbs) + columns - 1) // columns) * 480), colors['paper'])
    for i, thumb in enumerate(thumbs):
        sheet.paste(thumb, ((i % columns) * 240 + (240 - thumb.width) // 2, (i // columns) * 480 + 10))
    sheet.save(output / 'preview.png')
    (output / 'manifest.json').write_text(json.dumps({'kind': 'composed-promotional-images', 'input': os.path.relpath(manifest_path, output), 'input_sha256': hashlib.sha256(manifest_path.read_bytes()).hexdigest(), 'expected_count': len(plans), 'expected_groups': sorted({(e['locale'], e['device']) for e in entries}), 'images': records}, ensure_ascii=False, indent=2) + '\n')
    (output / 'index.html').write_text('''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>App Store promotional images</title><style>body{font:16px/1.6 system-ui;background:#eee7d7;margin:24px}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:18px}figure{margin:0}img{width:100%;height:auto}figcaption{overflow-wrap:anywhere}</style><h1>Promotional screenshots</h1><p>Capture provenance and release verification are recorded per image in manifest.json. Composition does not certify release verification.</p><p><a href="preview.png">Contact sheet</a> · <a href="manifest.json">Manifest</a></p><div class="grid">''' + ''.join(figures) + '</div></html>')
    print(f'OK: {len(records)} promotional PNGs; {output / "index.html"}; {output / "preview.png"}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifest', type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    compose(args.manifest.resolve(), args.output.resolve())
