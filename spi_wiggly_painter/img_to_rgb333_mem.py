#!/usr/bin/env python3
"""Convert any PNG/JPG image into a 320x240 9-bit RGB333 .mem file for SPI Retro Wiggly Painter.

Usage:
    python img_to_rgb333_mem.py <image_path> [--no-dither] [--out picture.mem]
    python img_to_rgb333_mem.py --sample [--out picture.mem]

Output format: exactly 76,800 lines (320 * 240), each a 3-digit hex value 000..1ff
representing {R[2:0], G[2:0], B[2:0]} (RGB333). A 320x240 preview PNG is also saved.
"""

import argparse
import os
import sys
from PIL import Image, ImageDraw

WIDTH = 320
HEIGHT = 240


def quant_channel_3bit(val: int) -> int:
    # Map 0..255 -> 0..7 rounded to nearest level
    return max(0, min(7, (val * 7 + 127) // 255))


def expand_3bit_to_8bit(c: int) -> int:
    return (c * 255 + 3) // 7


def apply_rgb333_dither(img: Image.Image, dither: bool) -> tuple[list[int], Image.Image]:
    """Quantize an RGB 320x240 image to 9-bit RGB333 with optional Floyd-Steinberg dithering."""
    rgb = img.convert("RGB")
    px = rgb.load()
    # Use float buffer when dithering so errors propagate accurately
    if dither:
        buf = [[[float(px[x, y][c]) for c in range(3)] for x in range(WIDTH)] for y in range(HEIGHT)]
    out_mem = []
    preview = Image.new("RGB", (WIDTH, HEIGHT))
    ppx = preview.load()

    for y in range(HEIGHT):
        for x in range(WIDTH):
            if dither:
                old_r, old_g, old_b = buf[y][x]
            else:
                old_r, old_g, old_b = px[x, y]

            r3 = quant_channel_3bit(int(round(max(0.0, min(255.0, old_r)))))
            g3 = quant_channel_3bit(int(round(max(0.0, min(255.0, old_g)))))
            b3 = quant_channel_3bit(int(round(max(0.0, min(255.0, old_b)))))

            new_r = expand_3bit_to_8bit(r3)
            new_g = expand_3bit_to_8bit(g3)
            new_b = expand_3bit_to_8bit(b3)

            out_mem.append((r3 << 6) | (g3 << 3) | b3)
            ppx[x, y] = (new_r, new_g, new_b)

            if dither:
                er = old_r - new_r
                eg = old_g - new_g
                eb = old_b - new_b
                if x + 1 < WIDTH:
                    buf[y][x + 1][0] += er * 7.0 / 16.0
                    buf[y][x + 1][1] += eg * 7.0 / 16.0
                    buf[y][x + 1][2] += eb * 7.0 / 16.0
                if y + 1 < HEIGHT:
                    if x > 0:
                        buf[y + 1][x - 1][0] += er * 3.0 / 16.0
                        buf[y + 1][x - 1][1] += eg * 3.0 / 16.0
                        buf[y + 1][x - 1][2] += eb * 3.0 / 16.0
                    buf[y + 1][x][0] += er * 5.0 / 16.0
                    buf[y + 1][x][1] += eg * 5.0 / 16.0
                    buf[y + 1][x][2] += eb * 5.0 / 16.0
                    if x + 1 < WIDTH:
                        buf[y + 1][x + 1][0] += er * 1.0 / 16.0
                        buf[y + 1][x + 1][1] += eg * 1.0 / 16.0
                        buf[y + 1][x + 1][2] += eb * 1.0 / 16.0

    return out_mem, preview


def generate_sample_image() -> Image.Image:
    """Create a vibrant 320x240 retro pixel-art orange cat portrait."""
    img = Image.new("RGB", (WIDTH, HEIGHT), (0x33, 0x99, 0xFF))
    draw = ImageDraw.Draw(img)

    # Sky bands
    draw.rectangle([0, 0, WIDTH, 48], fill=(0x22, 0x44, 0xBB))
    draw.rectangle([0, 48, WIDTH, 120], fill=(0x33, 0x99, 0xFF))
    draw.rectangle([0, 120, WIDTH, 175], fill=(0x22, 0xDD, 0xEE))

    # Sun
    draw.ellipse([236, 18, 294, 76], fill=(0xFF, 0xDD, 0x22), outline=(0xFF, 0x88, 0x11), width=4)
    draw.ellipse([248, 30, 268, 50], fill=(0xFF, 0xFF, 0xFF))

    # Clouds
    for cx, cy in [(52, 48), (170, 38)]:
        draw.ellipse([cx - 28, cy - 12, cx + 28, cy + 14], fill=(0xFF, 0xFF, 0xFF))
        draw.ellipse([cx - 18, cy - 22, cx + 12, cy + 10], fill=(0xFF, 0xFF, 0xFF))
        draw.ellipse([cx - 4, cy - 18, cx + 22, cy + 10], fill=(0xFF, 0xFF, 0xFF))

    # Rolling hills
    draw.ellipse([-50, 152, 200, 320], fill=(0x66, 0xDD, 0x33), outline=(0x11, 0x99, 0x44), width=3)
    draw.ellipse([130, 158, 380, 320], fill=(0x11, 0x99, 0x44))
    draw.rectangle([0, 202, WIDTH, HEIGHT], fill=(0x11, 0x99, 0x44))

    # Flowers
    for fx, fy, fc in [
        (36, 200, (0xEE, 0x22, 0x22)),
        (60, 222, (0xFF, 0xDD, 0x22)),
        (264, 196, (0xEE, 0x33, 0x99)),
        (292, 218, (0xFF, 0xDD, 0x22)),
        (246, 224, (0xEE, 0x22, 0x22)),
    ]:
        draw.ellipse([fx - 6, fy - 6, fx + 6, fy + 6], fill=fc)
        draw.ellipse([fx - 2, fy - 2, fx + 2, fy + 2], fill=(0xFF, 0xFF, 0xFF))

    # Cat body & red scarf
    draw.ellipse([98, 166, 222, 266], fill=(0xFF, 0x88, 0x11), outline=(0x11, 0x11, 0x11), width=4)
    draw.rectangle([104, 168, 216, 188], fill=(0xEE, 0x22, 0x22), outline=(0x11, 0x11, 0x11), width=3)
    draw.polygon([(182, 186), (210, 186), (220, 224), (192, 224)], fill=(0xEE, 0x22, 0x22), outline=(0x11, 0x11, 0x11))
    draw.ellipse([136, 196, 184, 240], fill=(0xFF, 0xCC, 0x99))

    # Ears
    draw.polygon([(94, 118), (104, 44), (150, 88)], fill=(0xFF, 0x88, 0x11), outline=(0x11, 0x11, 0x11))
    draw.polygon([(105, 106), (112, 60), (140, 88)], fill=(0xEE, 0x55, 0x99))
    draw.polygon([(226, 118), (216, 44), (170, 88)], fill=(0xFF, 0x88, 0x11), outline=(0x11, 0x11, 0x11))
    draw.polygon([(215, 106), (208, 60), (180, 88)], fill=(0xEE, 0x55, 0x99))

    # Head
    draw.ellipse([84, 76, 236, 184], fill=(0xFF, 0x88, 0x11), outline=(0x11, 0x11, 0x11), width=4)

    # Stripes
    for sx in [145, 160, 175]:
        draw.line([(sx, 83), (sx, 104)], fill=(0x88, 0x44, 0x22), width=5)

    # Muzzle
    draw.ellipse([122, 134, 198, 176], fill=(0xFF, 0xCC, 0x99))

    # Eyes
    for ex in [130, 190]:
        draw.ellipse([ex - 14, 110, ex + 14, 138], fill=(0xFF, 0xFF, 0xFF), outline=(0x11, 0x11, 0x11), width=3)
        draw.ellipse([ex - 7, 116, ex + 7, 132], fill=(0x11, 0x11, 0x11))
        draw.ellipse([ex - 4, 118, ex + 1, 123], fill=(0xFF, 0xFF, 0xFF))

    # Blush cheeks
    draw.ellipse([98, 136, 122, 152], fill=(0xEE, 0x55, 0x99))
    draw.ellipse([198, 136, 222, 152], fill=(0xEE, 0x55, 0x99))

    # Nose & smile
    draw.polygon([(160, 148), (150, 139), (170, 139)], fill=(0xEE, 0x22, 0x22))
    draw.arc([142, 146, 160, 162], start=0, end=180, fill=(0x11, 0x11, 0x11), width=3)
    draw.arc([160, 146, 178, 162], start=0, end=180, fill=(0x11, 0x11, 0x11), width=3)

    # Whiskers
    for wy_off, dy in [(-5, -4), (2, 0), (9, 5)]:
        draw.line([(114, 146 + wy_off), (68, 146 + wy_off + dy)], fill=(0x11, 0x11, 0x11), width=2)
        draw.line([(206, 146 + wy_off), (252, 146 + wy_off + dy)], fill=(0x11, 0x11, 0x11), width=2)

    return img


def center_crop_and_resize(img: Image.Image) -> Image.Image:
    img = img.convert("RGB")
    target_ratio = WIDTH / HEIGHT
    w, h = img.size
    src_ratio = w / h
    if src_ratio > target_ratio:
        new_w = int(round(h * target_ratio))
        x0 = (w - new_w) // 2
        img = img.crop((x0, 0, x0 + new_w, h))
    elif src_ratio < target_ratio:
        new_h = int(round(w / target_ratio))
        y0 = (h - new_h) // 2
        img = img.crop((0, y0, w, y0 + new_h))
    return img.resize((WIDTH, HEIGHT), Image.Resampling.LANCZOS)


def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description="Convert image to 320x240 9-bit RGB333 .mem for Basys 3")
    parser.add_argument("image", nargs="?", help="Path to source image (PNG/JPG)")
    parser.add_argument("--sample", action="store_true", help="Generate built-in retro cat sample")
    parser.add_argument("--no-dither", action="store_true", help="Disable Floyd-Steinberg dithering")
    parser.add_argument("--out", default=os.path.join(script_dir, "picture.mem"), help="Output .mem path")
    parser.add_argument("--preview", default=os.path.join(script_dir, "picture_preview.png"), help="Output 320x240 preview PNG path")
    args = parser.parse_args()

    if args.sample or args.image is None:
        src = generate_sample_image()
        dither = False
    else:
        src = center_crop_and_resize(Image.open(args.image))
        dither = not args.no_dither

    mem_vals, preview = apply_rgb333_dither(src, dither=dither)
    if len(mem_vals) != WIDTH * HEIGHT:
        print(f"ERROR: expected {WIDTH * HEIGHT} pixels, got {len(mem_vals)}", file=sys.stderr)
        sys.exit(1)

    # Emit only the two exact bank files for picture_rom.v (65,536 + 11,264 = 76,800)
    out_base, out_ext = os.path.splitext(args.out)
    out_b0 = f"{out_base}_0{out_ext}"
    out_b1 = f"{out_base}_1{out_ext}"
    with open(out_b0, "w", encoding="ascii", newline="\n") as f:
        for v in mem_vals[:65536]:
            f.write(f"{v:03x}\n")
    with open(out_b1, "w", encoding="ascii", newline="\n") as f:
        for v in mem_vals[65536:]:
            f.write(f"{v:03x}\n")

    preview.save(args.preview)
    print(f"Wrote bank 0 ({len(mem_vals[:65536])} lines) to {out_b0}")
    print(f"Wrote bank 1 ({len(mem_vals[65536:])} lines) to {out_b1}")
    print(f"Wrote 320x240 preview to {args.preview}")


if __name__ == "__main__":
    main()
