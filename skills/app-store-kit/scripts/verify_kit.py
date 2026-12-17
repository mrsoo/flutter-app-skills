"""Check App Store text and image artifacts; optionally package a portable kit. Stdlib only."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import zipfile

LIMITS = {'name': 30, 'subtitle': 30, 'promotional_text': 170, 'description': 4000, 'keywords': 100}
CAPTURES = {'physical-device', 'simulator', 'widget-render', 'mock'}
# App Store Connect iPhone screenshot slots (portrait sizes; landscape is the swap). Observed 2026-11-30:
# "iPhone with Dynamic Island (medium display)" is the required slot; 6.9" sizes only fit a large-display slot.
IPHONE_MEDIUM = {(1206, 2622), (1179, 2556)}
IPHONE_LARGE = {(1320, 2868), (1290, 2796)}


def both_orientations(sizes):
    return sizes | {(h, w) for w, h in sizes}


def verify(root):
    metadata = json.loads((root / 'metadata.json').read_text())
    locales = metadata['localizations']
    if not locales:
        raise ValueError('No metadata localizations')
    for locale, fields in locales.items():
        for field, limit in LIMITS.items():
            value = fields[field]
            if not isinstance(value, str) or not value.strip() or 'TODO_' in value:
                raise ValueError(f'{locale}/{field}: empty or unresolved')
            count = len(value.encode('utf-8')) if field == 'keywords' else len(value)
            if count > limit:
                raise ValueError(f'{locale}/{field}: {count} > {limit}')
        print(f'{locale}: all text fields within baseline limits')
    output = root / 'designed'
    manifest = json.loads((output / 'manifest.json').read_text())
    records = manifest['images']
    input_file = (output / manifest['input']).resolve()
    if not input_file.is_relative_to(root) or hashlib.sha256(input_file.read_bytes()).hexdigest() != manifest['input_sha256']:
        raise ValueError('Promotional input changed or lies outside portable kit')
    if len(records) != manifest['expected_count']:
        raise ValueError('Missing requested promotional exports')
    if not records:
        raise ValueError('No actual promotional image records')
    groups, seen = set(), set()
    medium_locales, large_locales = set(), set()
    for entry in records:
        file = (output / entry['file']).resolve()
        if not file.is_relative_to(output) or file in seen:
            raise ValueError('Unsafe or duplicate image output')
        seen.add(file)
        data = file.read_bytes()
        if data[:8] != b'\x89PNG\r\n\x1a\n' or struct.unpack('>II', data[16:24]) != (entry['width'], entry['height']):
            raise ValueError(f'Wrong PNG/dimensions: {file}')
        if hashlib.sha256(data).hexdigest() != entry['sha256']:
            raise ValueError(f'Output hash mismatch: {file}')
        source = (output / entry['source']).resolve()
        if not source.is_relative_to(root):
            raise ValueError('For a portable kit, copy originals into screenshots/ before composing')
        if hashlib.sha256(source.read_bytes()).hexdigest() != entry['source_sha256']:
            raise ValueError(f'Source changed: {source}')
        if entry['capture_source'] not in CAPTURES or not isinstance(entry['ios_release_verified'], bool):
            raise ValueError('Missing capture/release provenance')
        groups.add((entry['locale'], entry['device']))
        if entry['device'].lower().startswith('iphone'):
            size = (entry['width'], entry['height'])
            if size not in both_orientations(IPHONE_MEDIUM | IPHONE_LARGE):
                raise ValueError(f'iPhone screenshot {size[0]}x{size[1]} fits no App Store Connect slot: {file.name} '
                                 '(use 1206x2622)')
            if size in both_orientations(IPHONE_MEDIUM):
                medium_locales.add(entry['locale'])
            else:
                large_locales.add(entry['locale'])
    missing_medium = large_locales - medium_locales
    if missing_medium:
        raise ValueError(f'Locales with only 6.9" iPhone images, rejected in the required medium-display slot: '
                         f'{sorted(missing_medium)} (export 1206x2622)')
    if groups != {tuple(g) for g in manifest['expected_groups']}:
        raise ValueError('Missing requested locale/device group')
    if set(locales) - {locale for locale, _ in groups}:
        raise ValueError('Metadata locales missing promotional exports')
    for relative in ('index.html', 'preview.png'):
        if not (output / relative).is_file():
            raise ValueError(f'Missing promotional {relative}')
    gallery = (output / 'index.html').read_text()
    for entry in records:
        if entry['file'] not in gallery:
            raise ValueError(f'Image absent from gallery: {entry["file"]}')
    for name in ('copy-paste.md', 'submission.md', 'privacy-and-support.md', 'publish-guide.md'):
        if not (root / name).is_file():
            raise ValueError(f'Missing handoff document: {name}')
    allowed = {'copy-paste.md', 'publish-guide.md', 'submission.md', 'privacy-and-support.md',
               'metadata.json', 'promo-input.json', 'screenshots', 'designed'}
    extra = sorted(p.name for p in root.iterdir() if p.name not in allowed and p.name != '.DS_Store')
    if extra:
        raise ValueError(f'Kit folder has files outside the fixed layout, delete or move them '
                         f'(scripts to tool/app_store/, facts into publish-guide.md): {extra}')
    if '\\n' in (root / 'copy-paste.md').read_text():
        raise ValueError('copy-paste.md contains a literal \\n: write real line breaks, not JSON-escaped text')
    print(f'OK: {len(records)} promotional images; groups={sorted(groups)}; originals and hashes verified')
    print('iPhone sizes checked against the medium-display slot (1206x2622). Visual quality, owner facts, signing '
          'and release behavior need separate verification; recheck Apple slots if App Store Connect changes them.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kit', type=Path)
    parser.add_argument('--zip', type=Path)
    args = parser.parse_args()
    root = args.kit.resolve()
    verify(root)
    if args.zip:
        archive = args.zip.resolve()
        if archive.is_relative_to(root):
            raise ValueError('ZIP must be outside the kit directory')
        archive.parent.mkdir(parents=True, exist_ok=True)
        files = [p for p in root.rglob('*') if p.is_file() and not any(x.startswith('.') for x in p.relative_to(root).parts)]
        if any(not p.resolve().is_relative_to(root) for p in files):
            raise ValueError('Kit contains files linked outside its directory')
        with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as bundle:
            for file in sorted(files):
                bundle.write(file, root.name + '/' + file.relative_to(root).as_posix())
        with zipfile.ZipFile(archive) as bundle:
            if bundle.testzip() is not None:
                raise ValueError('ZIP integrity failure')
        print(f'ZIP: {archive}')
