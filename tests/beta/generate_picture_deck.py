#!/usr/bin/env python3
"""Generate a reproducible 100-slide image-heavy VisiDeck (.vdeck) fixture (#13).

Creates a deterministic format v7 deck from fixed seeds containing:
  - 100 slides, each with a title, multi-line body, and 1-3 pictures
  - Mix of baseline JPEG phone photos (3-5 MB each), PNG screenshots (~300 KB-1 MB),
    and small PNG icons (~4-35 KB)
  - Both distinct (single-slide) and repeated (shared-hash) pictures

Usage:
  python3 tests/beta/generate_picture_deck.py [--out build/beta/picture-deck-100.vdeck] [--seed 20261206]
"""

import argparse
import hashlib
import io
import json
import struct
import sys
import zlib
from pathlib import Path

from PIL import Image, ImageDraw

SLIDE_COUNT = 100
SLIDE_W = 12_192_000
SLIDE_H = 6_858_000
DEFAULT_TITLE_RECT = (727_881, 909_851, 10_736_239, 1_213_134)
DEFAULT_BODY_RECT = (727_881, 2_365_612, 5_400_000, 3_600_000)

# Shape kinds matching deck/shapes.odin
SHAPE_RECTANGLE = 0
SHAPE_PICTURE = 3

# Theme Ocean = 3, Office_Light = 0
THEME_OFFICE_LIGHT = 0


def _noise_tile(seed_bytes: bytes, side: int = 256) -> bytes:
    """Fast deterministic RGB noise tile via blake2b."""
    total = side * side * 3
    chunks = []
    n_blocks = (total + 63) // 64
    for i in range(n_blocks):
        chunks.append(hashlib.blake2b(seed_bytes + i.to_bytes(4, "little"), digest_size=64).digest())
    return b"".join(chunks)[:total]


def make_phone_photo_jpeg(seed: int, index: int) -> bytes:
    """Generate a deterministic 3-5 MB baseline JPEG phone photo (2560x1920)."""
    w, h = 2560, 1920
    tile_side = 256
    tile = _noise_tile(f"phone-{seed}-{index}".encode(), tile_side)
    row_bytes = tile_side * 3
    # Deterministic per-photo tint offset and row permutation so every photo is unique
    # and does not compress trivially under JPEG DCT.
    stride_y = 7 + (index % 11) * 2
    stride_x = 31 + (index % 13) * 4
    rows = []
    reps = (w // tile_side) + 1
    out_row_len = w * 3
    for y in range(h):
        base = ((y * stride_y + index * 19) % tile_side) * row_bytes
        shift = ((y * stride_x + index * 29) % tile_side) * 3
        r = tile[base : base + row_bytes]
        r = r[shift:] + r[:shift]
        rows.append((r * reps)[:out_row_len])
    img = Image.frombytes("RGB", (w, h), b"".join(rows))

    # Overlay a subtle deterministic color banner so photos are visually distinguishable.
    draw = ImageDraw.Draw(img)
    r_c = (40 + index * 37) % 210 + 30
    g_c = (70 + index * 53) % 210 + 30
    b_c = (110 + index * 71) % 210 + 30
    draw.rectangle([0, 0, w, 120], fill=(r_c, g_c, b_c))

    # Tune quality deterministically into the realistic 3.0-5.0 MB phone-photo band.
    for quality in (84, 80, 76, 88, 72, 92):
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=quality, subsampling=2, progressive=False)
        data = buf.getvalue()
        if 3_000_000 <= len(data) <= 5_000_000:
            return data
    raise RuntimeError(f"phone photo {index} size {len(data)} outside 3-5 MB target")


def make_screenshot_png(seed: int, index: int) -> bytes:
    """Generate a deterministic ~300 KB-1 MB UI-style PNG screenshot (1600x900)."""
    w, h = 1600, 900
    bg = (242 + (index % 10), 245, 250)
    img = Image.new("RGB", (w, h), bg)
    draw = ImageDraw.Draw(img)
    accent = ((35 + index * 41) % 180 + 30, (80 + index * 29) % 160 + 40, (140 + index * 17) % 110 + 90)
    # App chrome + sidebar + chart cards
    draw.rectangle([0, 0, w, 64], fill=accent)
    draw.rectangle([0, 64, 280, h], fill=(230, 234, 242))
    for row in range(8):
        y0 = 90 + row * 84
        draw.rectangle([24, y0, 256, y0 + 56], fill=(255, 255, 255), outline=(195, 204, 218), width=2)
    # Textured chart / preview area so zlib compresses realistically to ~350-900 KB
    tw, th = 640, 360
    tile = _noise_tile(f"shot-{seed}-{index}".encode(), 128)
    row_bytes = 128 * 3
    rows = []
    for y in range(th):
        base = ((y * 5 + index * 13) % 128) * row_bytes
        shift = ((y * 19 + index * 7) % 128) * 3
        r = tile[base : base + row_bytes]
        r = r[shift:] + r[:shift]
        rows.append((r * 6)[: tw * 3])
    patch = Image.frombytes("RGB", (tw, th), b"".join(rows))
    img.paste(patch, (330, 120))
    for i in range(6):
        x0 = 330 + i * 195
        bar_h = 80 + ((seed + index * 31 + i * 47) % 240)
        draw.rectangle([x0, h - 60 - bar_h, x0 + 130, h - 60], fill=accent, outline=(25, 40, 65), width=2)

    buf = io.BytesIO()
    img.save(buf, format="PNG", compress_level=6)
    return buf.getvalue()


def make_icon_png(seed: int, index: int) -> bytes:
    """Generate a deterministic small PNG icon (128x128, ~4-35 KB)."""
    side = 128
    img = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    fill = ((50 + index * 59) % 190 + 30, (90 + index * 43) % 180 + 30, (120 + index * 31) % 180 + 40, 255)
    ring = (255, 255, 255, 255)
    draw.rounded_rectangle([6, 6, side - 6, side - 6], radius=24, fill=fill, outline=(20, 30, 50, 255), width=4)
    if index % 3 == 0:
        draw.ellipse([28, 28, side - 28, side - 28], outline=ring, width=8)
    elif index % 3 == 1:
        draw.polygon([(64, 24), (104, 96), (24, 96)], fill=ring)
    else:
        draw.rectangle([30, 30, side - 30, side - 30], fill=ring)
    # Seeded inner micro-texture so distinct icons have distinct SHA-256 hashes and realistic KB sizes
    tile = _noise_tile(f"icon-{seed}-{index}".encode(), 48)
    patch = Image.frombytes("RGB", (48, 48), tile)
    img.paste(patch, (40, 40))

    buf = io.BytesIO()
    img.save(buf, format="PNG", compress_level=6)
    return buf.getvalue()


def build_deck(seed: int) -> tuple[bytes, dict]:
    """Build the 100-slide format v7 deck and its manifest."""
    distinct_photos = [make_phone_photo_jpeg(seed, i) for i in range(12)]
    repeated_photos = [make_phone_photo_jpeg(seed, 100 + i) for i in range(4)]
    distinct_shots = [make_screenshot_png(seed, i) for i in range(12)]
    repeated_shots = [make_screenshot_png(seed, 100 + i) for i in range(4)]
    distinct_icons = [make_icon_png(seed, i) for i in range(12)]
    repeated_icons = [make_icon_png(seed, 100 + i) for i in range(4)]

    all_assets: list[tuple[str, bytes, bytes]] = []
    seen_hashes: set[bytes] = set()

    def register(kind: str, raw: bytes) -> bytes:
        h = hashlib.sha256(raw).digest()
        if h not in seen_hashes:
            seen_hashes.add(h)
            all_assets.append((kind, h, raw))
        return h

    d_photo_h = [register("phone_jpeg_distinct", b) for b in distinct_photos]
    r_photo_h = [register("phone_jpeg_repeated", b) for b in repeated_photos]
    d_shot_h = [register("screenshot_png_distinct", b) for b in distinct_shots]
    r_shot_h = [register("screenshot_png_repeated", b) for b in repeated_shots]
    d_icon_h = [register("icon_png_distinct", b) for b in distinct_icons]
    r_icon_h = [register("icon_png_repeated", b) for b in repeated_icons]

    zero_hash = b"\x00" * 32
    next_shape_id = 1 << 48
    body_buf = bytearray()
    body_buf += b"VISIDECK"
    body_buf += struct.pack("<II", 7, SLIDE_COUNT)

    total_picture_refs = 0
    slide_picture_hashes: list[list[str]] = []

    for i in range(SLIDE_COUNT):
        slide_id = 1 + i * 2
        title_id = 2 + i * 2
        body_id = (1 << 64) - 1 - i
        notes_id = (1 << 63) - i

        if i == 0:
            title = "Slide 1 — Field Photos & Telemetry"
            body = (
                "Opening summary — café & Q4 rollout\n"
                "- High-resolution phone captures (3–5 MB JPEG)\n"
                "- Representative UI screenshots and icons"
            )
            notes = "Speaker note for slide 1: check opening render time."
        else:
            accent = " — café" if i % 5 == 0 else (" — résumé" if i % 7 == 0 else "")
            title = f"Slide {i + 1}: Field capture #{i + 1:03d}{accent}"
            body = (
                f"Observation batch {i + 1:03d} (seed {seed})\n"
                f"- Metric delta: +{(i * 7) % 45 + 3}%\n"
                f"  • Sub-item verified for slide {i + 1}"
            )
            notes = f"Notes for slide {i + 1}: review picture placement."

        shapes = []
        this_slide_hashes: list[str] = []

        # Slide 0 includes a draggable rectangle in the lower-right area for drag latency checks.
        if i == 0:
            shapes.append((
                next_shape_id, SHAPE_RECTANGLE, 0,
                (6_600_000, 4_750_000, 2_800_000, 1_300_000),
                (32, 135, 162, 255), (16, 88, 111, 255), 28_575, 114_300, zero_hash,
            ))
            next_shape_id += 1

        # Primary visual on every slide: distinct + repeated mix of phone photos and screenshots.
        if i < 12:
            main_h = d_photo_h[i]
            main_rect = (6_600_000, 2_200_000, 4_600_000, 2_350_000) if i == 0 else (6_400_000, 2_200_000, 4_900_000, 3_675_000)
        elif i < 24:
            main_h = d_shot_h[i - 12]
            main_rect = (6_400_000, 2_200_000, 5_000_000, 2_812_500)
        elif i % 2 == 0:
            main_h = r_photo_h[(i // 2) % len(r_photo_h)]
            main_rect = (6_400_000, 2_200_000, 4_900_000, 3_675_000)
        else:
            main_h = r_shot_h[(i // 2) % len(r_shot_h)]
            main_rect = (6_400_000, 2_200_000, 5_000_000, 2_812_500)

        shapes.append((
            next_shape_id, SHAPE_PICTURE, 0,
            main_rect, (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, main_h,
        ))
        next_shape_id += 1
        this_slide_hashes.append(main_h.hex())
        total_picture_refs += 1

        # Secondary badge/icon on every slide (12 distinct + 4 repeated across the deck).
        icon_h = d_icon_h[i] if i < 12 else r_icon_h[i % len(r_icon_h)]
        shapes.append((
            next_shape_id, SHAPE_PICTURE, 0,
            (10_700_000, 750_000, 760_000, 760_000),
            (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, icon_h,
        ))
        next_shape_id += 1
        this_slide_hashes.append(icon_h.hex())
        total_picture_refs += 1

        # Every 5th slide (except slide 0) also carries a second repeated screenshot or photo.
        if i > 0 and i % 5 == 0:
            extra_h = r_shot_h[(i // 5) % len(r_shot_h)] if i % 10 == 0 else r_photo_h[(i // 5) % len(r_photo_h)]
            shapes.append((
                next_shape_id, SHAPE_PICTURE, 0,
                (727_881, 5_100_000, 2_400_000, 1_350_000),
                (0, 0, 0, 0), (0, 0, 0, 0), 0, 0, extra_h,
            ))
            next_shape_id += 1
            this_slide_hashes.append(extra_h.hex())
            total_picture_refs += 1

        slide_picture_hashes.append(this_slide_hashes)

        tb = title.encode("utf-8")
        bb = body.encode("utf-8")
        nb = notes.encode("utf-8")
        body_buf += struct.pack("<QQI", slide_id, title_id, len(tb)) + tb
        body_buf += struct.pack("<QI", body_id, len(bb)) + bb
        body_buf += struct.pack("<8i", *DEFAULT_TITLE_RECT, *DEFAULT_BODY_RECT)
        body_buf += struct.pack("<QI", notes_id, len(nb)) + nb
        body_buf += struct.pack("<B", 0)  # Title_and_Content layout
        body_buf += struct.pack("<I", len(shapes))
        for sid, kind, line_ends, rect, fill, outline, outline_w, corner_r, img_h in shapes:
            body_buf += struct.pack(
                "<QBB4i4B4Bii",
                sid, kind, line_ends,
                *rect, *fill, *outline, outline_w, corner_r,
            ) + img_h

    for _, h, raw in all_assets:
        body_buf += h + struct.pack("<I", len(raw)) + raw

    body_buf += struct.pack("<B", THEME_OFFICE_LIGHT)
    crc = zlib.crc32(body_buf) & 0xFFFFFFFF
    body_buf += struct.pack("<I", crc)
    deck_bytes = bytes(body_buf)

    by_kind: dict[str, list[int]] = {}
    for kind, _, raw in all_assets:
        by_kind.setdefault(kind, []).append(len(raw))

    manifest = {
        "seed": seed,
        "format_version": 7,
        "slide_count": SLIDE_COUNT,
        "deck_bytes": len(deck_bytes),
        "deck_sha256": hashlib.sha256(deck_bytes).hexdigest(),
        "distinct_pictures": len(all_assets),
        "total_picture_refs": total_picture_refs,
        "categories": {
            k: {"count": len(v), "min_bytes": min(v), "max_bytes": max(v), "total_bytes": sum(v)}
            for k, v in by_kind.items()
        },
        "assets": {h.hex(): len(raw) for _, h, raw in all_assets},
        "slide_picture_hashes": slide_picture_hashes,
    }
    return deck_bytes, manifest


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate a reproducible 100-slide picture-heavy .vdeck fixture.")
    ap.add_argument("--seed", type=int, default=20261206, help="Fixed RNG seed (default: 20261206)")
    ap.add_argument("--out", type=Path, default=Path("build/beta/picture-deck-100.vdeck"), help="Output .vdeck path")
    ap.add_argument("--manifest", type=Path, default=None, help="Optional JSON manifest output path")
    args = ap.parse_args()

    deck_bytes, manifest = build_deck(args.seed)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(deck_bytes)
    if args.manifest is not None:
        args.manifest.parent.mkdir(parents=True, exist_ok=True)
        args.manifest.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    print(
        f"Generated {args.out}: {manifest['deck_bytes']:,} bytes ({manifest['deck_bytes'] / 1e6:.2f} MB), "
        f"{manifest['slide_count']} slides, {manifest['distinct_pictures']} distinct pictures "
        f"({manifest['total_picture_refs']} picture refs), sha256={manifest['deck_sha256'][:16]}..."
    )
    for k, v in manifest["categories"].items():
        print(f"  {k}: n={v['count']} min={v['min_bytes']:,}B max={v['max_bytes']:,}B total={v['total_bytes'] / 1e6:.2f}MB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
