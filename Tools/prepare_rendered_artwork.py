#!/usr/bin/env python3
"""Export the approved registered textures and icon without changing the animation geometry."""
from __future__ import annotations

import argparse
from io import BytesIO
import json
import math
from pathlib import Path
import random
import subprocess

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
MASTER_DIR = Path("Artwork Sources/Rendered")
BASELINE = "941e2b3"
PERSONALITIES = ("shy", "insistent", "zombie")
CATALOG = Path("Beddy Butler/Images.xcassets")
WEB = Path("Website/assets")
LANCZOS = Image.Resampling.LANCZOS


def baseline_image(repo: Path, path: Path) -> Image.Image:
    data = subprocess.check_output(["git", "-C", str(repo), "show", f"{BASELINE}:{path.as_posix()}"])
    with Image.open(BytesIO(data)) as image:
        return image.copy()


def texture(master: Image.Image, previous: Image.Image) -> Image.Image:
    """Keep the exact old alpha and extent for the baked skinning coordinates."""
    image = master.resize(previous.size, LANCZOS)
    image.putalpha(previous.getchannel("A"))
    return image


def social_card(icon: Image.Image) -> Image.Image:
    width, height = 1200, 630
    pixels = bytearray()
    for y in range(126):
        for x in range(240):
            glow = math.exp(-3 * (((x - 175) / 160) ** 2 + ((y - 63) / 100) ** 2))
            pixels.extend((int(7 + 6 * glow), int(17 + 15 * glow), int(34 + 29 * glow)))
    card = Image.frombytes("RGB", (240, 126), bytes(pixels)).resize((width, height), LANCZOS)
    d = ImageDraw.Draw(card)
    stars = random.Random(13)
    for _ in range(62):
        x, y = stars.randint(10, 1190), stars.randint(10, 620)
        shade = stars.randint(33, 92)
        d.point((x, y), fill=(shade, shade + 11, shade + 29))
    font_file = "/System/Library/Fonts/HelveticaNeue.ttc"
    regular = lambda size: ImageFont.truetype(font_file, size=size, index=0)
    bold = lambda size: ImageFont.truetype(font_file, size=size, index=1)
    d.text((76, 164), "R E V A M P E D   F O R   M O D E R N   M A C O S", font=bold(16), fill="#a6d9ff")
    d.text((73, 210), "Beddy Butler", font=bold(77), fill="#f7fbff")
    d.text((77, 327), "A gentler way to go to bed.", font=regular(26), fill="#ccdbed")
    d.rounded_rectangle((76, 419, 267, 476), radius=29, fill="#f4fbff")
    d.text((171, 448), "Download free", font=bold(20), anchor="mm", fill="#101e33")
    mask = Image.new("L", (540, 540))
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 539, 539), radius=105, fill=255)
    card.paste(icon.resize((480, 480), LANCZOS), (639, 75), mask.resize((480, 480), LANCZOS))
    return card


def render(repo: Path, masters: Path, output: Path) -> None:
    def write(path: Path, image: Image.Image, **kwargs: object) -> None:
        target = output / path
        target.parent.mkdir(parents=True, exist_ok=True)
        image.save(target, **kwargs)

    for name in PERSONALITIES:
        with Image.open(masters / f"{name}-paint-registered.png") as image:
            master = image.convert("RGBA")
        large = WEB / f"{name}-960.webp"
        previous = baseline_image(repo, large)
        if master.size != previous.size or master.getchannel("A").tobytes() != previous.getchannel("A").tobytes():
            raise ValueError(f"{name}: registered master must match the original rig canvas and matte")
        for size in (480, 960):
            path = WEB / f"{name}-{size}.webp"
            write(path, texture(master, baseline_image(repo, path)), quality=85, alpha_quality=100, method=6, exact=True)
        title = name.title()
        native = CATALOG / f"{title}Rig.imageset" / f"{title}Rig.png"
        write(native, texture(master, baseline_image(repo, native)), optimize=True)

    with Image.open(masters / "beddy-butler-painted-icon.png") as image:
        icon = image.convert("RGB")
    if icon.width != icon.height or icon.width < 1024:
        raise ValueError("Expected the full-bleed square painted icon")
    icons = CATALOG / "AppIcon.appiconset"
    definition = json.loads((repo / icons / "Contents.json").read_text())
    for entry in definition["images"]:
        px = int(entry["size"].split("x")[0]) * int(entry["scale"][0])
        write(icons / entry["filename"], icon.resize((px, px), LANCZOS), optimize=True)
    for px in (640, 1280):
        write(WEB / f"app-icon-{px}.webp", icon.resize((px, px), LANCZOS), quality=88, method=6)
    for file, px in (("apple-touch-icon.png", 180), ("favicon.png", 64)):
        write(WEB / file, icon.resize((px, px), LANCZOS), optimize=True)
    ico_sizes = (16, 32, 48, 64)
    ico_frames = [icon.resize((px, px), LANCZOS) for px in ico_sizes]
    write(
        WEB.parent / "favicon.ico",
        ico_frames[-1],
        format="ICO",
        bitmap_format="png",
        sizes=[(px, px) for px in ico_sizes],
        append_images=ico_frames[:-1],
    )
    write(WEB / "social-preview.jpg", social_card(icon), quality=91, optimize=True, progressive=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=ROOT)
    parser.add_argument("--masters", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    render(args.repo, args.masters or args.repo / MASTER_DIR, args.output or args.repo)
