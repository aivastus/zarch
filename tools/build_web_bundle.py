#!/usr/bin/env python3
"""
Builds a single-file self-contained WebGL2 browser bundle of Virus (Zarch) 2026 HD:
  - Compresses all 13 extracted assets/*.bin with gzip + base64 (~55 KB total!)
  - Concatenates web/js/*.js in dependency order into one zero-dependency `zarch.js`
  - Generates manifest.json, apple-touch-icon.png (180x180), icon-512.png (512x512), og-image.png (1200x630)
  - Writes output to web/dist/ and optionally deploys to --deploy <dir> (e.g. ../aivastus.github.io/zarch)
"""
import argparse
import base64
import gzip
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

ASSET_FILES = [
    'title_screen.bin', 'palettes.bin', 'sin_lut.bin', 'atan_lut.bin',
    'sqrt_lut.bin', 'font.bin', 'launchpad_map.bin', 'virus_colors.bin',
    'models.bin', 'scenery_table.bin', 'audio_waves.bin', 'audio_sfx.bin',
    'waves.bin',
]

JS_ORDER = [
    'assets.js',
    'math.js',
    'terrain.js',
    'paula_audio.js',
    'game_engine.js',
    'hd_geometry.js',
    'webgl_renderer.js',
    'main.js',
]


def strip_esm(src: str) -> str:
    # Remove single-line and multi-line ES imports
    src = re.sub(r'^\s*import\s+[\s\S]*?from\s+[\'"][^\'"]+[\'"];?\s*$', '', src, flags=re.MULTILINE)
    # Strip `export ` prefixes
    src = re.sub(r'^\s*export\s+(?=(?:const|let|var|function|async|class)\b)', '', src, flags=re.MULTILINE)
    return src


def generate_icons(root: Path, out_dir: Path):
    src_pad = root / 'work' / 'virus_style_pad.png'
    if not src_pad.exists():
        src_pad = root / 'work' / 'hd_pad.png'
    src_og = root / 'work' / 'virus_style_demo300.png'
    if not src_og.exists():
        src_og = root / 'work' / 'hd_demo300.png'
    try:
        from PIL import Image
        if src_pad.exists():
            im = Image.open(src_pad).convert('RGB')
            w, h = im.size
            # Center-crop square focusing on the emerald lander & launchpad
            side = min(w, h)
            left = (w - side) // 2
            top = (h - side) // 2
            sq = im.crop((left, top, left + side, top + side))
            sq.resize((180, 180), Image.Resampling.LANCZOS).save(out_dir / 'apple-touch-icon.png', optimize=True)
            sq.resize((512, 512), Image.Resampling.LANCZOS).save(out_dir / 'icon-512.png', optimize=True)
        if src_og.exists():
            im = Image.open(src_og).convert('RGB')
            # Fit nicely to 1200x630 OpenGraph aspect
            w, h = im.size
            target_h = int(w * 630 / 1200)
            top = max(0, (h - target_h) // 2 - 20)
            og = im.crop((0, top, w, min(h, top + target_h))).resize((1200, 630), Image.Resampling.LANCZOS)
            og.save(out_dir / 'og-image.png', optimize=True)
    except Exception as e:
        print(f"Warning: icon generation skipped ({e})")


def build_bundle(root: Path, out_dir: Path, version: int = 1):
    assets_dir = root / 'assets'
    web_dir = root / 'web'
    js_dir = web_dir / 'js'

    if not (assets_dir / 'models.bin').exists():
        raise SystemExit(f"Error: extracted assets not found in {assets_dir}. Run tools/extract_virus.py first.")

    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Gzip + base64 pack all 13 extracted .bin files
    packed = {}
    raw_total = 0
    gz_total = 0
    for name in ASSET_FILES:
        raw = (assets_dir / name).read_bytes()
        gz = gzip.compress(raw, compresslevel=9)
        packed[name] = base64.b64encode(gz).decode('ascii')
        raw_total += len(raw)
        gz_total += len(gz)

    # 2. Concatenate JS modules into single self-contained IIFE `zarch.js`
    parts = [
        '// Virus (Zarch, 1988) — 2026 HD WebGL2 + WebAudio Browser Port\n',
        '// Clean-room reverse-engineered bundle (aivastus.github.io/zarch)\n',
        '(function() {\n"use strict";\n',
        f'window.__VIRUS_ASSETS_GZ__ = {json.dumps(packed, separators=(",", ":"))};\n',
    ]
    for fname in JS_ORDER:
        src = (js_dir / fname).read_text(encoding='utf-8')
        parts.append(f'\n// === {fname} ===\n')
        parts.append(strip_esm(src))
        parts.append('\n')
    parts.append('})();\n')

    bundle_js = ''.join(parts)
    (out_dir / 'zarch.js').write_text(bundle_js, encoding='utf-8')

    # 3. Write production index.html pointing to bundled zarch.js
    html = (web_dir / 'index.html').read_text(encoding='utf-8')
    html = html.replace(
        '<!-- BUNDLE_SCRIPT -->\n  <script type="module" src="js/main.js"></script>',
        f'<script src="zarch.js?v={version}"></script>',
    )
    (out_dir / 'index.html').write_text(html, encoding='utf-8')

    # 4. Write PWA manifest.json
    manifest = {
        "name": "Virus (Zarch) — 2026 HD",
        "short_name": "Virus",
        "start_url": ".",
        "display": "fullscreen",
        "orientation": "landscape",
        "background_color": "#040714",
        "theme_color": "#040714",
        "icons": [
            {"src": "apple-touch-icon.png", "sizes": "180x180", "type": "image/png"},
            {"src": "icon-512.png", "sizes": "512x512", "type": "image/png"},
        ],
    }
    (out_dir / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')

    # 5. Generate icons & OG card
    generate_icons(root, out_dir)

    print(f"Built WebGL2 bundle -> {out_dir}/zarch.js ({len(bundle_js):,} bytes; assets {raw_total:,} B -> {gz_total:,} B gzipped)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=None, help='Output directory (default: web/dist)')
    ap.add_argument('--deploy', default=None, help='Optional deploy target directory (e.g. ../aivastus.github.io/zarch)')
    ap.add_argument('--version', type=int, default=1)
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    out_dir = Path(args.out) if args.out else (root / 'web' / 'dist')
    build_bundle(root, out_dir, version=args.version)

    if args.deploy:
        deploy_dir = Path(args.deploy).resolve()
        deploy_dir.mkdir(parents=True, exist_ok=True)
        for f in out_dir.iterdir():
            if f.is_file():
                shutil.copy2(f, deploy_dir / f.name)
        print(f"Deployed bundle -> {deploy_dir}")


if __name__ == '__main__':
    main()
