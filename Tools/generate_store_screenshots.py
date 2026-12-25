#!/usr/bin/env python3
"""Create polished Mac App Store screenshots from verified native UI captures."""

from __future__ import annotations

import argparse
import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "AppStore" / "Screenshots"

W, H = 2880, 1800
FONT_PATHS = [
    Path("/System/Library/Fonts/SFNS.ttf"),
    Path("/System/Library/Fonts/Supplemental/Arial.ttf"),
]
FONT = next(path for path in FONT_PATHS if path.exists())
APP_ICON = ROOT / "Artwork Sources/Rendered/beddy-butler-painted-icon.png"
MARGIN = 180
# The Butlers' shoes rest on this line in every picture.
FLOOR = 1640
# Preferences windows sit right-aligned at MARGIN, clear of the copy column.
PREFERENCES_WIDTH = 1300
COPY_WIDTH = 1080
HEADLINE_SIZE = 128
PREFERENCES_HEIGHT = 1615
# Native captures are @2x, so 24 px is the 12 pt window and popover corner.
CAPTURE_CORNER_RADIUS = 24
CARD_CORNER_RADIUS = 48
INSET_HEIGHT = 760
# Preferences cards are separated by 16 pt (32 px) of plain window background.
# A row counts as background when no pixel steps more than QUIET_EDGE in
# luminance over four pixels, and a gap must be MIN_CARD_GAP rows tall.
QUIET_EDGE = 6
MIN_CARD_GAP = 24
# Plain rows added beyond the outer cards of a cropped window, so they sit clear of its edge.
CROP_MARGIN = 26
# Band indices in a full-height Preferences capture: 0 is the header.
TONIGHT_CARD = 1
BEDTIME_CARD = 2
NUDGE_CARD = 4
WEEKDAYS = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

parser = argparse.ArgumentParser(
    description="Create Mac App Store marketing screenshots from verified native UI captures."
)
parser.add_argument(
    "--preferences",
    type=Path,
    default=ROOT / "tmp" / "visual-qa" / "preferences.png",
    help="Path to the captured Preferences window.",
)
parser.add_argument(
    "--popover",
    type=Path,
    default=ROOT / "tmp" / "visual-qa" / "tonight-popover.png",
    help="Path to the captured Tonight popover.",
)
parser.add_argument(
    "--preferences-personality",
    type=Path,
    help="Preferences capture for 02, framed from the Nudge card (default: --preferences).",
)
parser.add_argument(
    "--preferences-schedules",
    type=Path,
    help="Preferences capture for 03, framed from the Bedtime window card (default: --preferences).",
)
parser.add_argument(
    "--preferences-tonight",
    type=Path,
    help="Preferences capture for 05 and its Tonight card inset (default: --preferences).",
)
parser.add_argument(
    "--popover-visual",
    type=Path,
    help="Tonight popover capture for 04 (default: --popover).",
)
parser.add_argument(
    "--active-nights",
    default=",".join(WEEKDAYS),
    help="Comma-separated nights selected in the 03 schedules capture, e.g. Mon,Tue,Sun.",
)
parser.add_argument(
    "--output-dir",
    type=Path,
    default=OUT,
    help="Directory for the rendered screenshots.",
)
args = parser.parse_args()
args.preferences_personality = args.preferences_personality or args.preferences
args.preferences_schedules = args.preferences_schedules or args.preferences
args.preferences_tonight = args.preferences_tonight or args.preferences
args.popover_visual = args.popover_visual or args.popover
active_nights = {night.strip().title()[:3] for night in args.active_nights.split(",")}
if not active_nights <= set(WEEKDAYS):
    parser.error(f"--active-nights must use {', '.join(WEEKDAYS)}")

for source in (
    args.preferences,
    args.preferences_personality,
    args.preferences_schedules,
    args.preferences_tonight,
    args.popover,
    args.popover_visual,
    APP_ICON,
):
    if not source.is_file():
        parser.error(f"Required source not found: {source}")
args.output_dir.mkdir(parents=True, exist_ok=True)


def font(size: int, weight: int = 400) -> ImageFont.FreeTypeFont:
    """The system font at a weight; a face without variations keeps its own."""
    face = ImageFont.truetype(str(FONT), size)
    try:
        # Width, optical size, grade, weight.
        face.set_variation_by_axes([100, min(max(size, 17), 96), 400, weight])
    except OSError:
        pass
    return face


def background(
    accent: tuple[int, int, int],
    secondary: tuple[int, int, int],
) -> Image.Image:
    """Render a smooth midnight gradient with two soft glows."""
    scale = 6
    width, height = W // scale, H // scale
    a0, a1, a2 = accent[0] * 0.23, accent[1] * 0.22, accent[2] * 0.25
    s0, s1, s2 = secondary[0] * 0.14, secondary[1] * 0.13, secondary[2] * 0.15
    rx_term = [((x - width * 0.82) / (width * 0.58)) ** 2 for x in range(width)]
    lx_term = [((x - width * 0.03) / (width * 0.62)) ** 2 for x in range(width)]
    vx_term = [(x / width) - 0.5 for x in range(width)]
    buf = bytearray(width * height * 3)
    offset = 0
    for y in range(height):
        ry = ((y - height * 0.20) / (height * 0.72)) ** 2
        ly = ((y - height * 0.90) / (height * 0.70)) ** 2
        vy = (y / height) - 0.5
        vy2 = vy * vy
        for x in range(width):
            rg = 1.0 - (rx_term[x] + ry)
            if rg < 0.0:
                rg = 0.0
            lg = 1.0 - (lx_term[x] + ly)
            if lg < 0.0:
                lg = 0.0
            vig = math.sqrt(vx_term[x] * vx_term[x] + vy2) - 0.25
            if vig < 0.0:
                vig = 0.0
            r = int(5 + a0 * rg + s0 * lg - 9 * vig)
            g = int(14 + a1 * rg + s1 * lg - 10 * vig)
            b = int(31 + a2 * rg + s2 * lg - 7 * vig)
            buf[offset] = 0 if r < 0 else (255 if r > 255 else r)
            buf[offset + 1] = 0 if g < 0 else (255 if g > 255 else g)
            buf[offset + 2] = 0 if b < 0 else (255 if b > 255 else b)
            offset += 3
    image = Image.frombytes("RGB", (width, height), bytes(buf))
    image = image.resize((W, H), Image.Resampling.BICUBIC).convert("RGBA")
    # ImageDraw replaces RGBA pixels instead of blending, so translucent
    # shapes go on a transparent layer that is composited afterwards.
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    stars = [
        (560, 150, 4),
        (1190, 70, 2),
        (910, 130, 3),
        (1290, 260, 2),
        (1710, 60, 3),
        (2640, 250, 3),
        (2430, 650, 2),
        (410, 1450, 3),
        (1240, 1650, 2),
        (2260, 1740, 2),
        (2760, 1190, 3),
    ]
    for x, y, radius in stars:
        draw.ellipse(
            (x - radius, y - radius, x + radius, y + radius),
            fill=(157, 218, 255, 205),
        )
    draw.arc(
        (2080, -430, 3220, 710),
        22,
        152,
        fill=(132, 188, 255, 28),
        width=3,
    )
    image.alpha_composite(layer)
    return image


def wrap_lines(
    draw: ImageDraw.ImageDraw,
    value: str,
    text_font: ImageFont.FreeTypeFont,
    max_width: int,
) -> list[str]:
    """Wrap to a width, keeping the line breaks already in the text."""
    lines: list[str] = []
    for part in value.split("\n"):
        line = ""
        for word in part.split():
            candidate = f"{line} {word}".strip()
            if not line or draw.textlength(candidate, font=text_font) <= max_width:
                line = candidate
            else:
                lines.append(line)
                line = word
        if line:
            lines.append(line)
    return lines


def add_text(canvas: Image.Image, headline: str, body: str, *, y: int = 220) -> None:
    draw = ImageDraw.Draw(canvas)
    headline_font = font(HEADLINE_SIZE, 700)
    for value in wrap_lines(draw, headline, headline_font, COPY_WIDTH):
        # Large letters carry side bearing, so nudge them onto the body text's edge.
        draw.text((MARGIN - 8, y), value, font=headline_font, fill=(248, 251, 255))
        y += round(HEADLINE_SIZE * 1.12)
    y += 34
    body_font = font(48)
    for value in wrap_lines(draw, body, body_font, COPY_WIDTH - 60):
        draw.text((MARGIN, y), value, font=body_font, fill=(196, 210, 229))
        y += 70


def rounded_mask(size: tuple[int, int], radius: float) -> Image.Image:
    """Return an antialiased rounded-rectangle alpha mask by supersampling only the corners."""
    width, height = size
    r = max(1, min(round(radius), width // 2, height // 2))
    supersample = 4
    corner = Image.new("L", (r * supersample, r * supersample), 0)
    ImageDraw.Draw(corner).pieslice(
        (0, 0, r * supersample * 2 - 1, r * supersample * 2 - 1),
        180,
        270,
        fill=255,
    )
    tl = corner.resize((r, r), Image.Resampling.LANCZOS)
    mask = Image.new("L", size, 255)
    mask.paste(tl, (0, 0))
    mask.paste(tl.transpose(Image.Transpose.FLIP_LEFT_RIGHT), (width - r, 0))
    mask.paste(tl.transpose(Image.Transpose.FLIP_TOP_BOTTOM), (0, height - r))
    mask.paste(
        tl.transpose(Image.Transpose.ROTATE_180),
        (width - r, height - r),
    )
    return mask


def round_corners(image: Image.Image, radius: float) -> Image.Image:
    image = image.copy()
    image.putalpha(
        ImageChops.multiply(image.getchannel("A"), rounded_mask(image.size, radius))
    )
    return image


def quiet_runs(image: Image.Image, min_length: int) -> list[tuple[int, int]]:
    """Return [start, end) runs of rows that contain no hard horizontal edges."""
    image = image.convert("RGBA")
    flat = Image.new("RGB", image.size, (0, 0, 0))
    flat.paste(image, mask=image.getchannel("A"))
    luminance = flat.convert("L")
    # Ignore the outermost columns, where a windowed capture's transparent
    # corners would otherwise read as an edge on every row.
    inset = max(1, round(luminance.width * 0.01))
    luminance = luminance.crop((inset, 0, luminance.width - inset, luminance.height))
    edges = ImageChops.difference(
        luminance.crop((4, 0, luminance.width, luminance.height)),
        luminance.crop((0, 0, luminance.width - 4, luminance.height)),
    ).point(lambda step: 255 if step > QUIET_EDGE else 0)
    data = edges.tobytes()
    blank = bytes(edges.width)
    runs: list[tuple[int, int]] = []
    start: int | None = None
    for row in range(edges.height + 1):
        quiet = (
            row < edges.height
            and data[row * edges.width : (row + 1) * edges.width] == blank
        )
        if quiet and start is None:
            start = row
        elif not quiet and start is not None:
            if row - start >= min_length:
                runs.append((start, row))
            start = None
    return runs


def card_bands(image: Image.Image) -> list[tuple[int, int]]:
    """Split a Preferences capture into card bands, each padded to its gaps' midpoints."""
    gaps = quiet_runs(image, MIN_CARD_GAP)
    cuts = [0] + [(top + bottom) // 2 for top, bottom in gaps] + [image.height]
    bands = [
        (top, bottom)
        for top, bottom in zip(cuts, cuts[1:])
        if not any(
            gap_top <= top and bottom <= gap_bottom for gap_top, gap_bottom in gaps
        )
        and bottom - top > MIN_CARD_GAP
    ]
    return bands


def frame_preferences(
    image: Image.Image,
    first_card: int,
    max_height: int,
    max_width: int,
    label: str,
) -> Image.Image:
    """Crop a tall Preferences capture between cards, with an even plain margin."""
    bands = card_bands(image)
    print(f"{label}: card bands {bands}")
    if first_card >= len(bands):
        raise SystemExit(
            f"{label}: capture has {len(bands)} card bands; card {first_card} is missing"
        )
    top = 0 if first_card == 0 else bands[first_card][0]
    above = 0 if first_card == 0 else CROP_MARGIN
    limit = top + max_height * image.width / max_width - above - CROP_MARGIN
    bottom = max(
        (band_bottom for _, band_bottom in bands[first_card:] if band_bottom <= limit),
        default=None,
    )
    below = CROP_MARGIN if bottom and bottom < image.height else 0
    if bottom is None:
        print(f"warning: {label}: no card gap fits; cutting at the height limit")
        bottom = round(limit)
    crop = image.crop((0, top, image.width, min(bottom, image.height)))
    framed = Image.new(crop.mode, (crop.width, above + crop.height + below))
    first_row = crop.crop((0, 0, crop.width, 1))
    last_row = crop.crop((0, crop.height - 1, crop.width, crop.height))
    framed.paste(first_row.resize((crop.width, max(1, above))), (0, 0))
    framed.paste(last_row.resize((crop.width, max(1, below))), (0, framed.height - max(1, below)))
    framed.paste(crop, (0, above))
    return framed


def card_inset(image: Image.Image, card: int, label: str) -> Image.Image:
    """Crop one card just inside its border, as far across as its controls reach."""
    bands = card_bands(image)
    if card >= len(bands):
        raise SystemExit(f"{label}: capture has no card band {card}")
    band = image.crop((0, bands[card][0], image.width, bands[card][1]))
    # Transposed, each row is one column of the band: find the plain margins.
    columns = quiet_runs(band.transpose(Image.Transpose.TRANSPOSE), 1)
    left = next((end for start, end in columns if start == 0), 0)
    right = next((start for start, end in columns if end == band.width), band.width)
    half_gap, border = 16, 4  # the band runs from mid-gap to mid-gap
    inside = band.crop(
        (left + border, half_gap + border, right - border, band.height - half_gap - border)
    )
    # The controls sit on the leading side, so an inset of those alone can be shown larger.
    padding = 32
    core = inside.crop((padding, padding, inside.width - padding, inside.height - padding))
    plain = quiet_runs(core.transpose(Image.Transpose.TRANSPOSE), 1)
    reach = next((start for start, end in plain if end == core.width), core.width)
    return inside.crop((0, 0, min(inside.width, reach + 2 * padding), inside.height))


def composite_drop_shadow(
    canvas: Image.Image,
    subject: Image.Image,
    x: int,
    y: int,
    *,
    offset_x: int = 0,
    offset_y: int = 28,
    blur_radius: int = 48,
    opacity: float = 0.30,
) -> None:
    """Composite a tight, downscaled Gaussian drop shadow behind subject."""
    pad = blur_radius * 3
    box_w = subject.width + pad * 2
    box_h = subject.height + pad * 2
    downscale = 2 if blur_radius >= 24 else 1
    small_w = max(1, round(box_w / downscale))
    small_h = max(1, round(box_h / downscale))
    small_subject = subject.resize(
        (max(1, round(subject.width / downscale)), max(1, round(subject.height / downscale))),
        Image.Resampling.BILINEAR,
    )
    shadow = Image.new("RGBA", (small_w, small_h), (0, 0, 0, 0))
    shadow.alpha_composite(
        small_subject,
        (round(pad / downscale), round(pad / downscale)),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(blur_radius / downscale))
    shadow = shadow.resize((box_w, box_h), Image.Resampling.BILINEAR)
    shadow.putalpha(shadow.getchannel("A").point(lambda alpha: int(alpha * opacity)))
    dest_x = x + offset_x - pad
    dest_y = y + offset_y - pad
    crop_left = max(0, -dest_x)
    crop_top = max(0, -dest_y)
    crop_right = min(box_w, canvas.width - dest_x)
    crop_bottom = min(box_h, canvas.height - dest_y)
    if crop_right > crop_left and crop_bottom > crop_top:
        canvas.alpha_composite(
            shadow.crop((crop_left, crop_top, crop_right, crop_bottom)),
            (max(0, dest_x), max(0, dest_y)),
        )


def add_icon(canvas: Image.Image, x: int, y: int, size: int) -> None:
    icon = Image.open(APP_ICON).convert("RGBA")
    icon = icon.resize((size, size), Image.Resampling.LANCZOS)
    # The asset is full-bleed; macOS draws it inside a rounded (squircle) mask.
    icon = round_corners(icon, size * 0.2237)
    composite_drop_shadow(canvas, icon, x, y, offset_y=7, blur_radius=30, opacity=0.28)
    canvas.alpha_composite(icon, (x, y))


def add_window(
    canvas: Image.Image,
    source: Path | Image.Image,
    x: int,
    y: int | None,
    *,
    height: int,
    max_width: int = 1500,
    corner_radius: float = CAPTURE_CORNER_RADIUS,
    align_right: bool = False,
) -> tuple[int, int]:
    """Place a capture; x is its right edge when align_right, y None centres it."""
    if isinstance(source, Path):
        source = Image.open(source)
    source = source.convert("RGBA")
    scale = min(max_width / source.width, height / source.height)
    source = source.resize(
        (round(source.width * scale), round(source.height * scale)),
        Image.Resampling.LANCZOS,
    )
    source = round_corners(source, corner_radius * scale)
    if align_right:
        x -= source.width
    if y is None:
        y = (H - source.height) // 2
    composite_drop_shadow(canvas, source, x, y, offset_y=28, blur_radius=48, opacity=0.30)
    edge = 2
    ring = Image.new("RGBA", (source.width + 2 * edge, source.height + 2 * edge), (150, 180, 225, 0))
    ring.putalpha(
        rounded_mask(ring.size, corner_radius * scale + edge).point(lambda alpha: alpha * 92 // 255)
    )
    canvas.alpha_composite(ring, (x - edge, y - edge))
    canvas.alpha_composite(source, (x, y))
    return source.size


def add_character(canvas: Image.Image, name: str, centre: int, height: int) -> None:
    """Stand a Butler on the floor line, sized and centred by his painted outline."""
    character = Image.open(ROOT / f"Artwork Sources/Rendered/{name}-paint-registered.png").convert("RGBA")
    character = character.crop(
        character.getchannel("A").point(lambda alpha: 255 if alpha > 24 else 0).getbbox()
    )
    width = round(character.width * height / character.height)
    character = character.resize((width, height), Image.Resampling.LANCZOS)
    x, y = centre - width // 2, FLOOR - height
    shadow = Image.new("RGBA", (width + 160, 120), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).ellipse((80, 44, width + 80, 76), fill=(0, 4, 14, 190))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(16)), (x - 80, FLOOR - 66))
    canvas.alpha_composite(character, (x, y))


def smooth_box(
    canvas: Image.Image,
    box: tuple[int, int, int, int],
    radius: int,
    fill: tuple[int, int, int, int],
    outline: tuple[int, int, int, int] | None = None,
) -> None:
    """Draw a rounded box (x, y, width, height) at four times the size, so its curves shrink smooth."""
    x, y, width, height = box
    large = Image.new("RGBA", (width * 4, height * 4), (0, 0, 0, 0))
    ImageDraw.Draw(large).rounded_rectangle(
        (0, 0, width * 4 - 1, height * 4 - 1),
        radius=radius * 4,
        fill=fill,
        outline=outline,
        width=8,
    )
    canvas.alpha_composite(large.resize((width, height), Image.Resampling.LANCZOS), (x, y))


def pill(
    canvas: Image.Image,
    label: str,
    x: int,
    y: int,
    width: int,
    *,
    accent: tuple[int, int, int] = (95, 170, 235),
    selected: bool = False,
) -> None:
    fill = (*accent, 255) if selected else (22, 39, 72, 255)
    outline = (*accent, 255) if selected else (92, 116, 151, 255)
    smooth_box(canvas, (x, y, width, 78), 39, fill, outline)
    dot_fill = (7, 18, 37, 230) if selected else (*accent, 235)
    label_fill = (7, 18, 37) if selected else (245, 250, 255)
    smooth_box(canvas, (x + 26, y + 27, 24, 24), 12, dot_fill)
    ImageDraw.Draw(canvas).text((x + 70, y + 20), label, font=font(30, 600), fill=label_fill)


def add_day_selector(canvas: Image.Image, x: int, y: int, nights: set[str]) -> None:
    draw = ImageDraw.Draw(canvas)
    day_font = font(31, 600)
    for index, night in enumerate(WEEKDAYS):
        left = x + index * 118
        selected = night in nights
        fill = (68, 144, 210, 225) if selected else (255, 255, 255, 20)
        outline = (135, 208, 255, 155) if selected else (255, 255, 255, 48)
        smooth_box(canvas, (left, y, 88, 88), 24, fill, outline)
        day = night[0]
        text_width = draw.textlength(day, font=day_font)
        draw.text(
            (left + (88 - text_width) / 2, y + 26),
            day,
            font=day_font,
            fill=(239, 248, 255) if selected else (135, 153, 178),
        )


def save(canvas: Image.Image, name: str) -> None:
    path = args.output_dir / name
    canvas.convert("RGB").save(path, "PNG", optimize=True)
    print(path)


# 01: Lead with the emotional promise and the fast menu bar experience.
first = background((64, 147, 246), (80, 71, 183))
add_text(
    first,
    "Made for\nnight owls with\nmornings ahead.",
    "Gentle bedtime reminders, living beautifully in your Mac’s menu bar.",
)
add_character(first, "shy", 720, 760)
add_window(
    first, args.popover, W - MARGIN, 220, height=1320, max_width=1280, align_right=True
)
save(first, "01-gentler-evenings.png")

# 02: Explain the product's memorable personality system.
second = background((105, 89, 230), (47, 81, 166))
add_text(
    second,
    "Three voices.\nOne bedtime.",
    "Begin with a polite hint. Let Beddy become more persuasive as bedtime approaches.",
)
add_character(second, "shy", 300, 720)
add_character(second, "insistent", 670, 720)
add_character(second, "zombie", 1070, 720)
add_window(
    second,
    frame_preferences(
        Image.open(args.preferences_personality),
        NUDGE_CARD,
        PREFERENCES_HEIGHT,
        PREFERENCES_WIDTH,
        "02 personality",
    ),
    W - MARGIN,
    None,
    height=PREFERENCES_HEIGHT,
    max_width=PREFERENCES_WIDTH,
    align_right=True,
)
save(second, "02-progressive-personalities.png")

# 03: Show that a real-life week can be expressed without workarounds.
third = background((51, 165, 157), (47, 89, 165))
add_text(
    third,
    "Every week\nis welcome.",
    "Choose any nights, add an observance schedule, or follow a rotating shift cycle.",
)
add_day_selector(third, 180, 1160, active_nights)
pill(third, "Observance", 180, 1305, 300, accent=(231, 161, 98), selected=True)
pill(third, "Shift cycle", 510, 1305, 320, accent=(128, 196, 112), selected=True)
add_window(
    third,
    frame_preferences(
        Image.open(args.preferences_schedules),
        BEDTIME_CARD,
        PREFERENCES_HEIGHT,
        PREFERENCES_WIDTH,
        "03 schedules",
    ),
    W - MARGIN,
    None,
    height=PREFERENCES_HEIGHT,
    max_width=PREFERENCES_WIDTH,
    align_right=True,
)
save(third, "03-flexible-schedules.png")

# 04: Make accessibility a first-class product benefit.
fourth = background((64, 133, 221), (77, 114, 190))
add_text(
    fourth,
    "Notice it\nyour way.",
    "Choose sound, a persistent visual badge, or both. Optional notifications are always silent.",
)
pill(fourth, "Sound", 180, 1140, 260, accent=(93, 169, 235))
pill(
    fourth,
    "Visual badge",
    180,
    1248,
    360,
    accent=(166, 158, 248),
    selected=True,
)
pill(fourth, "Both", 180, 1356, 250, accent=(93, 183, 176))
add_window(
    fourth,
    args.popover_visual,
    W - MARGIN,
    220,
    height=1320,
    max_width=1280,
    align_right=True,
)
save(fourth, "04-accessible-nudges.png")

# 05: Highlight the one-night override without losing the surrounding app context.
fifth = background((121, 92, 213), (39, 130, 165))
add_text(
    fifth,
    "One night can\nbe different.",
    "Snooze, pause, or adjust tonight without disturbing the schedule you rely on.",
)
tonight_capture = Image.open(args.preferences_tonight)
add_window(
    fifth,
    card_inset(tonight_capture, TONIGHT_CARD, "05 tonight inset"),
    MARGIN,
    FLOOR - INSET_HEIGHT,
    height=INSET_HEIGHT,
    max_width=COPY_WIDTH,
    corner_radius=CARD_CORNER_RADIUS,
)
add_window(
    fifth,
    frame_preferences(
        tonight_capture, TONIGHT_CARD, PREFERENCES_HEIGHT, PREFERENCES_WIDTH, "05 tonight"
    ),
    W - MARGIN,
    None,
    height=PREFERENCES_HEIGHT,
    max_width=PREFERENCES_WIDTH,
    align_right=True,
)
save(fifth, "05-one-night-adjustment.png")

# 06: Close with the strongest trust claims.
sixth = background((55, 142, 199), (65, 167, 137))
add_text(
    sixth,
    "Private.\nYours.",
    "No ads, analytics, subscriptions, or data collection. Your schedule stays on your Mac.",
)
add_icon(sixth, 180, 1110, 300)
pill(sixth, "Local settings", 545, 1130, 360, accent=(92, 178, 171), selected=True)
pill(sixth, "Zero analytics", 545, 1238, 380, accent=(92, 158, 224), selected=True)
pill(sixth, "No account", 545, 1346, 330, accent=(151, 140, 240), selected=True)
add_window(
    sixth,
    frame_preferences(
        Image.open(args.preferences),
        TONIGHT_CARD,
        PREFERENCES_HEIGHT,
        PREFERENCES_WIDTH,
        "06 privacy",
    ),
    W - MARGIN,
    None,
    height=PREFERENCES_HEIGHT,
    max_width=PREFERENCES_WIDTH,
    align_right=True,
)
save(sixth, "06-free-and-private.png")
