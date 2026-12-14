#!/usr/bin/env python3
"""Generate 4-frame NB3 expression cutout strips and Shy glove separation layers.

Wave 1B Pilot (Sub-Techniques E, A, B):
- Sub-Technique E: Compact 4-frame eye/brow/mouth cutout strip per personality
  (rest, half_blink, closed_blink, nudge) via `gemini-api image -m gemini-nano-banana-3`
  with deterministic `--dry-run` synthetic fallback.
- Sub-Technique A: Enforces SpriteKit `maximumTextureHeight = 384` across all generated
  strips and layer textures, exporting synchronized WebGL (top-left) and SpriteKit
  (bottom-left) UV cell metadata JSON.
- Sub-Technique B: Generates Shy's inpainted behind-glove cheek/eye patch and separated
  foreground glove cutout layer with explicit draw-order and joint-binding metadata.

Safety: Never modifies committed rest-pose PNG/WebP assets or alpha mattes.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import subprocess
import tempfile
from typing import Any, Sequence

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT_DIR = Path("Artwork Sources/ExpressionAtlas")
DEFAULT_CLI_BIN = "gemini-api"
DEFAULT_MODEL = "gemini-nano-banana-3"
MAXIMUM_TEXTURE_HEIGHT = 384

PERSONALITIES: tuple[str, ...] = ("shy", "insistent", "zombie")
FRAME_ORDER: tuple[str, ...] = ("rest", "half_blink", "closed_blink", "nudge")

# Shared skeleton joint indices from Website/assets/avatar-rig/rig.js
HEAD_JOINT_INDEX = 16
SHY_FOREGROUND_GLOVE_JOINT_INDICES: tuple[int, ...] = (4, 8, 9, 10, 11, 18, 19, 20, 21)

LANCZOS = Image.Resampling.LANCZOS


@dataclass(frozen=True, slots=True)
class PersonalityAtlasSpec:
    personality: str
    canvas_size: tuple[int, int]
    head_box: tuple[int, int, int, int]
    face_source_box: tuple[int, int, int, int]
    palette_skin: tuple[int, int, int, int]
    palette_accent: tuple[int, int, int, int]
    behind_glove_box: tuple[int, int, int, int] | None = None
    foreground_glove_box: tuple[int, int, int, int] | None = None

    @property
    def has_shy_glove_layers(self) -> bool:
        return self.behind_glove_box is not None and self.foreground_glove_box is not None


PERSONALITY_SPECS: dict[str, PersonalityAtlasSpec] = {
    "shy": PersonalityAtlasSpec(
        personality="shy",
        canvas_size=(960, 1417),
        head_box=(435, 0, 710, 418),
        face_source_box=(452, 186, 652, 366),
        palette_skin=(239, 213, 198, 255),
        palette_accent=(158, 169, 255, 255),
        behind_glove_box=(420, 275, 520, 455),
        foreground_glove_box=(340, 280, 480, 460),
    ),
    "insistent": PersonalityAtlasSpec(
        personality="insistent",
        canvas_size=(960, 1210),
        head_box=(370, 0, 650, 315),
        face_source_box=(416, 142, 608, 302),
        palette_skin=(236, 204, 184, 255),
        palette_accent=(242, 179, 117, 255),
    ),
    "zombie": PersonalityAtlasSpec(
        personality="zombie",
        canvas_size=(960, 1301),
        head_box=(285, 0, 558, 391),
        face_source_box=(318, 174, 526, 350),
        palette_skin=(166, 209, 138, 255),
        palette_accent=(128, 198, 255, 255),
    ),
}


def box_dimensions(box: tuple[int, int, int, int]) -> tuple[int, int]:
    x0, y0, x1, y1 = box
    if x1 <= x0 or y1 <= y0:
        raise ValueError(f"Invalid bounding box {box}: expected x1 > x0 and y1 > y0")
    return (x1 - x0, y1 - y0)


def compute_clamped_size(
    raw_size: tuple[int, int],
    *,
    rows: int = 1,
    max_texture_height: int = MAXIMUM_TEXTURE_HEIGHT,
) -> tuple[int, int]:
    """Clamp per-cell (width, height) so `cell_height * rows <= max_texture_height`."""
    if rows < 1:
        raise ValueError(f"rows must be >= 1, got {rows}")
    if max_texture_height < rows:
        raise ValueError(
            f"max_texture_height ({max_texture_height}) must be >= rows ({rows})"
        )
    raw_w, raw_h = raw_size
    if raw_w < 1 or raw_h < 1:
        raise ValueError(f"raw_size must be positive, got {raw_size}")

    max_cell_height = max_texture_height // rows
    if raw_h <= max_cell_height:
        return (raw_w, raw_h)

    scale = max_cell_height / float(raw_h)
    clamped_h = max(1, min(max_cell_height, int(round(raw_h * scale))))
    clamped_w = max(1, int(round(raw_w * scale)))
    return (clamped_w, clamped_h)


def compute_normalized_source_rect(
    source_box: tuple[int, int, int, int],
    canvas_size: tuple[int, int],
) -> dict[str, float]:
    """Normalized source rectangle in both top-left and SpriteKit center-anchor space."""
    cw, ch = canvas_size
    x0, y0, x1, y1 = source_box
    w = (x1 - x0) / float(cw)
    h = (y1 - y0) / float(ch)
    return {
        "x": round(x0 / float(cw), 6),
        "yTopLeft": round(y0 / float(ch), 6),
        "yBottomLeft": round(1.0 - (y1 / float(ch)), 6),
        "width": round(w, 6),
        "height": round(h, 6),
        "centerOffsetX": round(((x0 + x1) * 0.5) / float(cw) - 0.5, 6),
        "centerOffsetY": round(0.5 - ((y0 + y1) * 0.5) / float(ch), 6),
    }


def compute_frame_uv_metadata(
    *,
    columns: int = 4,
    rows: int = 1,
    cell_size: tuple[int, int],
    frame_order: Sequence[str] = FRAME_ORDER,
) -> dict[str, dict[str, Any]]:
    """Compute exact pixel rects, WebGL top-left UVs, and SpriteKit bottom-left UV rects."""
    if columns < 1 or rows < 1 or columns * rows < len(frame_order):
        raise ValueError(
            f"Grid {columns}x{rows} cannot hold {len(frame_order)} expression frames"
        )
    cell_w, cell_h = cell_size
    atlas_w = cell_w * columns
    atlas_h = cell_h * rows

    frames_meta: dict[str, dict[str, Any]] = {}
    for index, name in enumerate(frame_order):
        col = index % columns
        row = index // columns
        px = col * cell_w
        py = row * cell_h

        u0 = px / float(atlas_w)
        v0 = py / float(atlas_h)
        u1 = (px + cell_w) / float(atlas_w)
        v1 = (py + cell_h) / float(atlas_h)
        u_scale = cell_w / float(atlas_w)
        v_scale = cell_h / float(atlas_h)

        frames_meta[name] = {
            "index": index,
            "column": col,
            "row": row,
            "pixelRect": [px, py, cell_w, cell_h],
            "uvTopLeft": {
                "u0": round(u0, 6),
                "v0": round(v0, 6),
                "u1": round(u1, 6),
                "v1": round(v1, 6),
                "uOffset": round(u0, 6),
                "vOffset": round(v0, 6),
                "uScale": round(u_scale, 6),
                "vScale": round(v_scale, 6),
            },
            "skTextureRect": {
                "x": round(u0, 6),
                "y": round(1.0 - v1, 6),
                "width": round(u_scale, 6),
                "height": round(v_scale, 6),
            },
        }
    return frames_meta


def pack_expression_strip(
    frames: Sequence[Image.Image],
    *,
    columns: int = 4,
    rows: int = 1,
    max_texture_height: int = MAXIMUM_TEXTURE_HEIGHT,
) -> Image.Image:
    """Pack 4 RGBA expression frames into a single atlas respecting `max_texture_height`."""
    if len(frames) != len(FRAME_ORDER):
        raise ValueError(f"Expected {len(FRAME_ORDER)} frames, got {len(frames)}")
    first_w, first_h = frames[0].size
    cell_w, cell_h = compute_clamped_size(
        (first_w, first_h), rows=rows, max_texture_height=max_texture_height
    )
    atlas_w = cell_w * columns
    atlas_h = cell_h * rows
    if atlas_h > max_texture_height:
        raise AssertionError(
            f"Packed atlas height {atlas_h} exceeds budget {max_texture_height}"
        )

    atlas = Image.new("RGBA", (atlas_w, atlas_h), (0, 0, 0, 0))
    for idx, frame in enumerate(frames):
        rgba = frame.convert("RGBA")
        if rgba.size != (cell_w, cell_h):
            rgba = rgba.resize((cell_w, cell_h), LANCZOS)
        col = idx % columns
        row = idx // columns
        atlas.paste(rgba, (col * cell_w, row * cell_h))
    return atlas


def assert_safe_output_path(target_path: Path, repo_root: Path = ROOT) -> None:
    """Guard against overwriting committed rest-pose PNGs, WebPs, or Xcode imagesets."""
    resolved = target_path.resolve()
    repo_resolved = repo_root.resolve()
    protected_dirs = (
        (repo_resolved / "Artwork Sources" / "Rendered").resolve(),
        (repo_resolved / "Artwork Sources" / "Characters").resolve(),
    )
    for pdir in protected_dirs:
        if resolved == pdir or pdir in resolved.parents:
            raise ValueError(f"Refusing to write into protected artwork directory: {resolved}")

    for name in PERSONALITIES:
        title = name.title()
        protected_files = (
            (repo_resolved / "Website" / "assets" / f"{name}-960.webp").resolve(),
            (repo_resolved / "Website" / "assets" / f"{name}-480.webp").resolve(),
            (
                repo_resolved
                / "Beddy Butler"
                / "Images.xcassets"
                / f"{title}Rig.imageset"
                / f"{title}Rig.png"
            ).resolve(),
        )
        if resolved in protected_files:
            raise ValueError(f"Refusing to overwrite committed rig artwork: {resolved}")


def build_gemini_cli_command(
    prompt: str,
    output_path: Path,
    *,
    reference_image: Path | None = None,
    aspect_ratio: str | None = None,
    cli_bin: str = DEFAULT_CLI_BIN,
    model: str = DEFAULT_MODEL,
) -> list[str]:
    """Construct the `gemini-api image -m gemini-nano-banana-3` CLI command."""
    cmd = [cli_bin, "image", prompt, "-m", model, "--output-mime-type", "image/png", "--out", str(output_path)]
    if aspect_ratio:
        cmd.extend(["--aspect-ratio", aspect_ratio])
    if reference_image is not None:
        cmd.extend(["-i", str(reference_image)])
    return cmd


def _reference_crop_for_box(
    repo_root: Path,
    personality: str,
    source_box: tuple[int, int, int, int],
) -> Image.Image | None:
    """Read-only crop from existing WebP/PNG character asset if present for live prompting."""
    candidates = (
        repo_root / "Artwork Sources" / "Rendered" / f"{personality}-paint-registered.png",
        repo_root / "Website" / "assets" / f"{personality}-960.webp",
    )
    for candidate in candidates:
        if candidate.is_file():
            with Image.open(candidate) as source:
                return source.convert("RGBA").crop(source_box)
    return None


def defringe_rgba(img: Image.Image, alpha_floor: int = 24) -> Image.Image:
    """Zero faint semi-transparent anti-aliasing dust (< alpha_floor) and outer 1px border bleed."""
    rgba = img.convert("RGBA")
    r, g, b, a = rgba.split()
    a_clean = a.point(lambda v: 0 if v < alpha_floor else v)
    w, h = rgba.size
    if w > 2 and h > 2:
        px = a_clean.load()
        for x in range(w):
            px[x, 0] = 0
            px[x, h - 1] = 0
        for y in range(h):
            px[0, y] = 0
            px[w - 1, y] = 0
    return Image.merge("RGBA", (r, g, b, a_clean))


def _invoke_live_gemini_image(
    prompt: str,
    target_size: tuple[int, int],
    *,
    reference_crop: Image.Image | None,
    aspect_ratio: str | None = None,
    cli_bin: str,
    model: str,
) -> Image.Image:
    """Call `gemini-api image -m gemini-nano-banana-3` and normalize dimensions."""
    with tempfile.TemporaryDirectory(prefix="nb3_atlas_") as tmp:
        tmp_dir = Path(tmp)
        ref_path: Path | None = None
        if reference_crop is not None:
            ref_path = tmp_dir / "reference.png"
            reference_crop.save(ref_path, format="PNG")
        out_path = tmp_dir / "generated.png"
        cmd = build_gemini_cli_command(
            prompt,
            out_path,
            reference_image=ref_path,
            aspect_ratio=aspect_ratio,
            cli_bin=cli_bin,
            model=model,
        )
        subprocess.run(cmd, check=True, capture_output=True, text=True)
        with Image.open(out_path) as generated:
            rgba = generated.convert("RGBA")
            if rgba.size != target_size:
                rgba = rgba.resize(target_size, LANCZOS)
            return defringe_rgba(rgba)


def synthesize_expression_frames(
    spec: PersonalityAtlasSpec,
    cell_size: tuple[int, int],
) -> list[Image.Image]:
    """Deterministic `--dry-run` RGBA expression cutout frames with feathered alpha mattes."""
    w, h = cell_size
    frames: list[Image.Image] = []
    ink = (26, 33, 52, 255)

    for state in FRAME_ORDER:
        img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        draw = ImageDraw.Draw(img)

        # Soft facial patch oval (feathered cutout region inside headBox)
        pad_x = max(6, int(w * 0.10))
        pad_y = max(6, int(h * 0.10))
        skin_alpha = 228 if state != "rest" else 220
        skin_fill = (*spec.palette_skin[:3], skin_alpha)
        draw.ellipse((pad_x, pad_y, w - pad_x, h - pad_y), fill=skin_fill)

        left_eye_x = int(w * 0.34)
        right_eye_x = int(w * 0.66)
        eye_y = int(h * 0.45)
        eye_rx = max(5, int(w * 0.085))
        eye_ry = max(4, int(h * 0.075))

        brow_offset = -max(6, int(h * 0.13))
        if state == "nudge":
            brow_offset -= max(2, int(h * 0.03))
        elif state == "closed_blink":
            brow_offset += max(1, int(h * 0.015))

        # Eyebrows
        for ex in (left_eye_x, right_eye_x):
            draw.line(
                (ex - eye_rx, eye_y + brow_offset, ex + eye_rx, eye_y + brow_offset - 2),
                fill=ink,
                width=max(2, h // 45),
            )

        # Eyes per frame state
        if state == "rest":
            for ex in (left_eye_x, right_eye_x):
                draw.ellipse(
                    (ex - eye_rx, eye_y - eye_ry, ex + eye_rx, eye_y + eye_ry),
                    fill=(250, 252, 255, 255),
                    outline=ink,
                    width=2,
                )
                pupil_r = max(2, eye_rx // 2)
                draw.ellipse(
                    (ex - pupil_r, eye_y - pupil_r, ex + pupil_r, eye_y + pupil_r),
                    fill=ink,
                )
        elif state == "half_blink":
            half_ry = max(2, eye_ry // 2)
            for ex in (left_eye_x, right_eye_x):
                draw.chord(
                    (ex - eye_rx, eye_y - half_ry, ex + eye_rx, eye_y + half_ry),
                    start=0,
                    end=180,
                    fill=(245, 248, 252, 255),
                    outline=ink,
                    width=2,
                )
        elif state == "closed_blink":
            for ex in (left_eye_x, right_eye_x):
                draw.arc(
                    (ex - eye_rx, eye_y - 3, ex + eye_rx, eye_y + max(4, eye_ry)),
                    start=15,
                    end=165,
                    fill=ink,
                    width=max(2, h // 40),
                )
        elif state == "nudge":
            for idx_eye, ex in enumerate((left_eye_x, right_eye_x)):
                scale = 1.15 if idx_eye == 1 else 0.9
                rx = max(3, int(eye_rx * scale))
                ry = max(3, int(eye_ry * scale))
                draw.ellipse(
                    (ex - rx, eye_y - ry, ex + rx, eye_y + ry),
                    fill=(252, 253, 255, 255),
                    outline=spec.palette_accent,
                    width=2,
                )
                pr = max(2, rx // 2)
                draw.ellipse((ex - pr, eye_y - pr, ex + pr, eye_y + pr), fill=ink)

        # Mouth state
        mouth_y = int(h * 0.72)
        mouth_rx = max(6, int(w * 0.12))
        if state == "nudge":
            draw.ellipse(
                (w // 2 - mouth_rx // 2, mouth_y - 5, w // 2 + mouth_rx // 2, mouth_y + 6),
                fill=(182, 96, 108, 245),
                outline=ink,
                width=2,
            )
        else:
            smile_drop = 6 if state == "rest" else 4
            draw.arc(
                (w // 2 - mouth_rx, mouth_y - 4, w // 2 + mouth_rx, mouth_y + smile_drop),
                start=15,
                end=165,
                fill=ink,
                width=2,
            )
        frames.append(img)
    return frames


def synthesize_shy_behind_glove_patch(
    spec: PersonalityAtlasSpec,
    target_size: tuple[int, int],
) -> Image.Image:
    """Synthetic `--dry-run` inpainted cheek/collar patch behind Shy's raised glove."""
    w, h = target_size
    patch = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(patch)
    margin_x = max(4, int(w * 0.08))
    margin_y = max(4, int(h * 0.06))
    draw.rounded_rectangle(
        (margin_x, margin_y, w - margin_x, h - margin_y),
        radius=max(8, min(w, h) // 4),
        fill=(*spec.palette_skin[:3], 235),
    )
    # Soft blush accent on inpainted lower cheek
    blush_box = (
        int(w * 0.25),
        int(h * 0.22),
        int(w * 0.78),
        int(h * 0.50),
    )
    draw.ellipse(blush_box, fill=(238, 172, 178, 165))
    return patch


def synthesize_shy_foreground_glove(
    spec: PersonalityAtlasSpec,
    target_size: tuple[int, int],
) -> Image.Image:
    """Synthetic `--dry-run` separated foreground white butler glove layer for Shy."""
    _ = spec
    w, h = target_size
    glove = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(glove)
    cuff_outline = (168, 182, 206, 255)
    glove_fill = (246, 249, 255, 252)

    # Palm body
    draw.ellipse(
        (int(w * 0.16), int(h * 0.34), int(w * 0.86), int(h * 0.92)),
        fill=glove_fill,
        outline=cuff_outline,
        width=2,
    )
    # Four articulated fingers matching Shy's raised glove silhouette
    finger_specs = (
        (0.18, 0.22, 0.34, 0.58),
        (0.32, 0.08, 0.49, 0.48),
        (0.48, 0.10, 0.65, 0.50),
        (0.64, 0.18, 0.81, 0.56),
    )
    for fx0, fy0, fx1, fy1 in finger_specs:
        draw.rounded_rectangle(
            (int(w * fx0), int(h * fy0), int(w * fx1), int(h * fy1)),
            radius=max(4, w // 18),
            fill=glove_fill,
            outline=cuff_outline,
            width=2,
        )
    return glove


def generate_personality_atlas(
    spec: PersonalityAtlasSpec,
    output_dir: Path,
    *,
    repo_root: Path = ROOT,
    columns: int = 4,
    rows: int = 1,
    max_texture_height: int = MAXIMUM_TEXTURE_HEIGHT,
    dry_run: bool = False,
    cli_bin: str = DEFAULT_CLI_BIN,
    model: str = DEFAULT_MODEL,
) -> dict[str, Any]:
    """Generate the 4-frame strip (and Shy glove separation layers) for one personality."""
    raw_cell_size = box_dimensions(spec.face_source_box)
    cell_size = compute_clamped_size(
        raw_cell_size, rows=rows, max_texture_height=max_texture_height
    )

    if dry_run:
        frames = synthesize_expression_frames(spec, cell_size)
        strip = pack_expression_strip(
            frames,
            columns=columns,
            rows=rows,
            max_texture_height=max_texture_height,
        )
    else:
        atlas_target_size = (cell_size[0] * columns, cell_size[1] * rows)
        ref_crop = _reference_crop_for_box(repo_root, spec.personality, spec.face_source_box)
        shy_mouth_note = (
            " Preserve the exact wide-open yawning mouth from the reference image across all 4 frames while animating only the eyes and eyebrows."
            if spec.personality == "shy"
            else ""
        )
        prompt = (
            f"Generate a transparent RGBA {columns}x{rows} horizontal expression cutout "
            f"sprite strip for the '{spec.personality}' Beddy Butler character face "
            f"(frames left-to-right: {', '.join(FRAME_ORDER)}). Keep exact registration "
            f"in frame 0 (rest) and clean transparent alpha-feathered cutout boundaries.{shy_mouth_note}"
        )
        strip = _invoke_live_gemini_image(
            prompt,
            atlas_target_size,
            reference_crop=ref_crop,
            aspect_ratio="4:1" if (columns == 4 and rows == 1) else None,
            cli_bin=cli_bin,
            model=model,
        )
        if strip.height > max_texture_height:
            strip = strip.resize(atlas_target_size, LANCZOS)

    if strip.height > max_texture_height:
        raise ValueError(
            f"{spec.personality} strip height {strip.height} exceeds {max_texture_height}"
        )

    output_dir.mkdir(parents=True, exist_ok=True)
    strip_filename = f"{spec.personality}-expression-strip.png"
    strip_path = output_dir / strip_filename
    assert_safe_output_path(strip_path, repo_root=repo_root)
    strip.save(strip_path, format="PNG", optimize=True)

    frames_meta = compute_frame_uv_metadata(
        columns=columns,
        rows=rows,
        cell_size=cell_size,
        frame_order=FRAME_ORDER,
    )

    shy_layers_meta: dict[str, Any] | None = None
    draw_order = ["base_mesh", "expression_strip"]

    if spec.has_shy_glove_layers:
        assert spec.behind_glove_box is not None
        assert spec.foreground_glove_box is not None

        patch_size = compute_clamped_size(
            box_dimensions(spec.behind_glove_box),
            rows=1,
            max_texture_height=max_texture_height,
        )
        glove_size = compute_clamped_size(
            box_dimensions(spec.foreground_glove_box),
            rows=1,
            max_texture_height=max_texture_height,
        )

        if dry_run:
            patch_img = synthesize_shy_behind_glove_patch(spec, patch_size)
            glove_img = synthesize_shy_foreground_glove(spec, glove_size)
        else:
            patch_ref = _reference_crop_for_box(
                repo_root, spec.personality, spec.behind_glove_box
            )
            patch_img = _invoke_live_gemini_image(
                "Inpaint Shy Butler's occluded lower cheek, collar, and skin behind the "
                "raised white glove with seamless lighting and transparent outer alpha.",
                patch_size,
                reference_crop=patch_ref,
                aspect_ratio="2:3",
                cli_bin=cli_bin,
                model=model,
            )
            glove_ref = _reference_crop_for_box(
                repo_root, spec.personality, spec.foreground_glove_box
            )
            glove_img = _invoke_live_gemini_image(
                "Isolate Shy Butler's raised foreground white glove and fingers on a "
                "clean transparent RGBA alpha matte without background face pixels.",
                glove_size,
                reference_crop=glove_ref,
                aspect_ratio="3:4",
                cli_bin=cli_bin,
                model=model,
            )

        patch_filename = f"{spec.personality}-behind-glove-patch.png"
        glove_filename = f"{spec.personality}-foreground-glove.png"
        patch_path = output_dir / patch_filename
        glove_path = output_dir / glove_filename
        assert_safe_output_path(patch_path, repo_root=repo_root)
        assert_safe_output_path(glove_path, repo_root=repo_root)

        if patch_img.height > max_texture_height or glove_img.height > max_texture_height:
            raise ValueError("Shy glove separation layer exceeded maximumTextureHeight")

        patch_img.save(patch_path, format="PNG", optimize=True)
        glove_img.save(glove_path, format="PNG", optimize=True)

        draw_order = [
            "base_mesh",
            "behind_glove_patch",
            "expression_strip",
            "foreground_glove",
        ]
        shy_layers_meta = {
            "behindGlovePatch": {
                "image": patch_filename,
                "sourceBox": list(spec.behind_glove_box),
                "normalizedSourceRect": compute_normalized_source_rect(
                    spec.behind_glove_box, spec.canvas_size
                ),
                "textureSize": [patch_img.width, patch_img.height],
                "zOrder": 1,
                "bindJoint": "head",
                "bindJointIndices": [HEAD_JOINT_INDEX],
            },
            "foregroundGlove": {
                "image": glove_filename,
                "sourceBox": list(spec.foreground_glove_box),
                "normalizedSourceRect": compute_normalized_source_rect(
                    spec.foreground_glove_box, spec.canvas_size
                ),
                "textureSize": [glove_img.width, glove_img.height],
                "zOrder": 3,
                "bindJoint": "raised wrist",
                "bindJointIndices": list(SHY_FOREGROUND_GLOVE_JOINT_INDICES),
            },
        }

    entry: dict[str, Any] = {
        "personality": spec.personality,
        "canvasSize": list(spec.canvas_size),
        "headBox": list(spec.head_box),
        "headJointIndex": HEAD_JOINT_INDEX,
        "faceSourceBox": list(spec.face_source_box),
        "normalizedFaceRect": compute_normalized_source_rect(
            spec.face_source_box, spec.canvas_size
        ),
        "stripImage": strip_filename,
        "atlasSize": [strip.width, strip.height],
        "cellSize": [cell_size[0], cell_size[1]],
        "columns": columns,
        "rows": rows,
        "expressionZOrder": 2 if spec.has_shy_glove_layers else 1,
        "drawOrder": draw_order,
        "restFrameIndex": 0,
        "frames": frames_meta,
        "shyLayers": shy_layers_meta,
    }

    per_personality_json = output_dir / f"{spec.personality}-expression-atlas.json"
    assert_safe_output_path(per_personality_json, repo_root=repo_root)
    per_personality_json.write_text(json.dumps(entry, indent=2) + "\n", encoding="utf-8")
    return entry


def generate_atlas_suite(
    output_dir: Path,
    *,
    repo_root: Path = ROOT,
    personalities: Sequence[str] = PERSONALITIES,
    columns: int = 4,
    rows: int = 1,
    max_texture_height: int = MAXIMUM_TEXTURE_HEIGHT,
    dry_run: bool = False,
    cli_bin: str = DEFAULT_CLI_BIN,
    model: str = DEFAULT_MODEL,
) -> dict[str, Any]:
    """Generate expression strips, Shy separation layers, and combined UV manifest JSON."""
    if max_texture_height > MAXIMUM_TEXTURE_HEIGHT:
        raise ValueError(
            f"SpriteKit maximumTextureHeight budget is {MAXIMUM_TEXTURE_HEIGHT}, "
            f"got {max_texture_height}"
        )

    entries: dict[str, Any] = {}
    for name in personalities:
        if name not in PERSONALITY_SPECS:
            raise ValueError(f"Unknown personality '{name}'. Expected one of {PERSONALITIES}")
        entries[name] = generate_personality_atlas(
            PERSONALITY_SPECS[name],
            output_dir,
            repo_root=repo_root,
            columns=columns,
            rows=rows,
            max_texture_height=max_texture_height,
            dry_run=dry_run,
            cli_bin=cli_bin,
            model=model,
        )

    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generator": "nb3_expression_atlas",
        "model": model,
        "dryRun": dry_run,
        "maximumTextureHeight": max_texture_height,
        "frameOrder": list(FRAME_ORDER),
        "personalities": entries,
    }
    manifest_path = output_dir / "nb3-expression-atlas.json"
    assert_safe_output_path(manifest_path, repo_root=repo_root)
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo",
        type=Path,
        default=ROOT,
        help="Path to Beddy Butler Revision repository root.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=None,
        help="Destination directory for generated strips and UV JSON metadata.",
    )
    parser.add_argument(
        "--personalities",
        nargs="+",
        choices=PERSONALITIES,
        default=list(PERSONALITIES),
        help="Subset of personalities to generate (default: shy insistent zombie).",
    )
    parser.add_argument(
        "--columns",
        type=int,
        default=4,
        help="Atlas grid columns (default: 4).",
    )
    parser.add_argument(
        "--rows",
        type=int,
        default=1,
        help="Atlas grid rows (default: 1).",
    )
    parser.add_argument(
        "--max-texture-height",
        type=int,
        default=MAXIMUM_TEXTURE_HEIGHT,
        help="Hard SpriteKit texture height ceiling (<= 384).",
    )
    parser.add_argument(
        "--cli-bin",
        default=DEFAULT_CLI_BIN,
        help="Gemini CLI executable (default: gemini-api).",
    )
    parser.add_argument(
        "--model",
        default=DEFAULT_MODEL,
        help="Image generation model (default: gemini-nano-banana-3).",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Synthesize deterministic RGBA expression strips locally without paid API calls.",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    output_dir = args.output_dir or (args.repo / DEFAULT_OUTPUT_DIR)
    generate_atlas_suite(
        output_dir=output_dir,
        repo_root=args.repo,
        personalities=tuple(args.personalities),
        columns=args.columns,
        rows=args.rows,
        max_texture_height=args.max_texture_height,
        dry_run=bool(args.dry_run),
        cli_bin=args.cli_bin,
        model=args.model,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
