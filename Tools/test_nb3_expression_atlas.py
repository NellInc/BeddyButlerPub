#!/usr/bin/env python3
"""Unit and pytest suite for Wave 1B NB3 4-frame expression atlas and Shy glove layers."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

from PIL import Image

TOOLS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import nb3_expression_atlas as atlas  # noqa: E402


def boxes_intersect(a: list[int] | tuple[int, ...], b: list[int] | tuple[int, ...]) -> bool:
    return a[0] < b[2] and a[2] > b[0] and a[1] < b[3] and a[3] > b[1]


class NB3ExpressionAtlasTests(unittest.TestCase):
    def test_dry_run_cli_executes_without_paid_api_calls(self) -> None:
        with tempfile.TemporaryDirectory(prefix="nb3_test_cli_") as tmp:
            out_dir = Path(tmp) / "atlas_out"
            with mock.patch("subprocess.run") as mocked_run:
                mocked_run.side_effect = AssertionError(
                    "--dry-run must never invoke external paid Gemini CLI subprocesses"
                )
                rc = atlas.main(["--dry-run", "--output-dir", str(out_dir)])

            self.assertEqual(rc, 0)
            mocked_run.assert_not_called()

            manifest_path = out_dir / "nb3-expression-atlas.json"
            self.assertTrue(manifest_path.is_file())
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schemaVersion"], 1)
            self.assertEqual(manifest["model"], "gemini-nano-banana-3")
            self.assertTrue(manifest["dryRun"])
            self.assertEqual(manifest["maximumTextureHeight"], 384)
            self.assertEqual(
                manifest["frameOrder"],
                ["rest", "half_blink", "closed_blink", "nudge"],
            )

            for name in ("shy", "insistent", "zombie"):
                self.assertIn(name, manifest["personalities"])
                self.assertTrue((out_dir / f"{name}-expression-strip.png").is_file())
                self.assertTrue((out_dir / f"{name}-expression-atlas.json").is_file())

            self.assertTrue((out_dir / "shy-behind-glove-patch.png").is_file())
            self.assertTrue((out_dir / "shy-foreground-glove.png").is_file())

    def test_four_frame_atlas_packing_and_distinct_cells(self) -> None:
        with tempfile.TemporaryDirectory(prefix="nb3_test_pack_") as tmp:
            out_dir = Path(tmp)
            manifest = atlas.generate_atlas_suite(out_dir, dry_run=True)

            for name, entry in manifest["personalities"].items():
                self.assertEqual(entry["columns"], 4)
                self.assertEqual(entry["rows"], 1)
                self.assertEqual(entry["restFrameIndex"], 0)
                cell_w, cell_h = entry["cellSize"]
                atlas_w, atlas_h = entry["atlasSize"]
                self.assertEqual(atlas_w, cell_w * 4)
                self.assertEqual(atlas_h, cell_h)
                self.assertLessEqual(atlas_h, atlas.MAXIMUM_TEXTURE_HEIGHT)

                strip_path = out_dir / entry["stripImage"]
                with Image.open(strip_path) as strip:
                    self.assertEqual(strip.mode, "RGBA")
                    self.assertEqual(strip.size, (atlas_w, atlas_h))
                    self.assertLessEqual(strip.height, 384)

                    cell_bytes: dict[str, bytes] = {}
                    for frame_name in atlas.FRAME_ORDER:
                        fmeta = entry["frames"][frame_name]
                        px, py, pw, ph = fmeta["pixelRect"]
                        self.assertEqual((pw, ph), (cell_w, cell_h))
                        crop = strip.crop((px, py, px + pw, py + ph))
                        alpha_extrema = crop.getchannel("A").getextrema()
                        self.assertEqual(
                            alpha_extrema[0],
                            0,
                            f"{name}:{frame_name} should keep transparent cutout border",
                        )
                        self.assertGreater(
                            alpha_extrema[1],
                            0,
                            f"{name}:{frame_name} cell must contain opaque facial artwork",
                        )
                        cell_bytes[frame_name] = crop.tobytes()

                    # Verify all 4 expression states render distinct graphics in dry-run
                    self.assertEqual(
                        len(set(cell_bytes.values())),
                        4,
                        f"{name} 4-frame strip should contain 4 visually distinct expression states",
                    )

    def test_uv_rect_coordinates_horizontal_and_grid_layouts(self) -> None:
        # 1. Default 4x1 strip
        uv_4x1 = atlas.compute_frame_uv_metadata(
            columns=4,
            rows=1,
            cell_size=(200, 180),
        )
        self.assertEqual(list(uv_4x1.keys()), list(atlas.FRAME_ORDER))
        for idx, frame_name in enumerate(atlas.FRAME_ORDER):
            info = uv_4x1[frame_name]
            self.assertEqual(info["index"], idx)
            tl = info["uvTopLeft"]
            sk = info["skTextureRect"]
            self.assertAlmostEqual(tl["u0"], idx * 0.25)
            self.assertAlmostEqual(tl["u1"], (idx + 1) * 0.25)
            self.assertAlmostEqual(tl["v0"], 0.0)
            self.assertAlmostEqual(tl["v1"], 1.0)
            self.assertAlmostEqual(tl["uOffset"], idx * 0.25)
            self.assertAlmostEqual(tl["uScale"], 0.25)
            self.assertAlmostEqual(tl["vScale"], 1.0)

            self.assertAlmostEqual(sk["x"], idx * 0.25)
            self.assertAlmostEqual(sk["y"], 0.0)
            self.assertAlmostEqual(sk["width"], 0.25)
            self.assertAlmostEqual(sk["height"], 1.0)

        # 2. 2x2 grid verifying top-left WebGL V vs bottom-left SpriteKit Y flip
        uv_2x2 = atlas.compute_frame_uv_metadata(
            columns=2,
            rows=2,
            cell_size=(160, 150),
        )
        # Row 0 (top row): rest (col 0), half_blink (col 1) -> WebGL v in [0.0, 0.5], SK y = 0.5
        self.assertAlmostEqual(uv_2x2["rest"]["uvTopLeft"]["v0"], 0.0)
        self.assertAlmostEqual(uv_2x2["rest"]["uvTopLeft"]["v1"], 0.5)
        self.assertAlmostEqual(uv_2x2["rest"]["skTextureRect"]["y"], 0.5)
        self.assertAlmostEqual(uv_2x2["half_blink"]["skTextureRect"]["x"], 0.5)
        self.assertAlmostEqual(uv_2x2["half_blink"]["skTextureRect"]["y"], 0.5)

        # Row 1 (bottom row): closed_blink (col 0), nudge (col 1) -> WebGL v in [0.5, 1.0], SK y = 0.0
        self.assertAlmostEqual(uv_2x2["closed_blink"]["uvTopLeft"]["v0"], 0.5)
        self.assertAlmostEqual(uv_2x2["closed_blink"]["uvTopLeft"]["v1"], 1.0)
        self.assertAlmostEqual(uv_2x2["closed_blink"]["skTextureRect"]["y"], 0.0)
        self.assertAlmostEqual(uv_2x2["nudge"]["skTextureRect"]["x"], 0.5)
        self.assertAlmostEqual(uv_2x2["nudge"]["skTextureRect"]["y"], 0.0)

        total_area = sum(
            f["skTextureRect"]["width"] * f["skTextureRect"]["height"]
            for f in uv_2x2.values()
        )
        self.assertAlmostEqual(total_area, 1.0)

    def test_height_384_budget_clamping_and_validation(self) -> None:
        # Oversized single-row cell (620px tall -> clamped to <= 384px)
        w1, h1 = atlas.compute_clamped_size((310, 620), rows=1, max_texture_height=384)
        self.assertEqual(h1, 384)
        self.assertEqual(w1, 192)

        # Oversized 2-row cell (260px * 2 = 520px > 384px -> each cell clamped to <= 192px)
        w2, h2 = atlas.compute_clamped_size((240, 260), rows=2, max_texture_height=384)
        self.assertLessEqual(h2 * 2, 384)
        self.assertEqual(h2, 192)
        self.assertGreater(w2, 0)

        oversized_frames = [
            Image.new("RGBA", (300, 520), (200, 180, 170, 255)) for _ in range(4)
        ]
        packed_1row = atlas.pack_expression_strip(
            oversized_frames, columns=4, rows=1, max_texture_height=384
        )
        self.assertLessEqual(packed_1row.height, 384)

        packed_2row = atlas.pack_expression_strip(
            oversized_frames, columns=2, rows=2, max_texture_height=384
        )
        self.assertLessEqual(packed_2row.height, 384)

        with tempfile.TemporaryDirectory(prefix="nb3_test_budget_") as tmp:
            with self.assertRaises(ValueError):
                atlas.generate_atlas_suite(
                    Path(tmp),
                    max_texture_height=512,
                    dry_run=True,
                )

    def test_shy_foreground_glove_separation_metadata(self) -> None:
        with tempfile.TemporaryDirectory(prefix="nb3_test_shy_") as tmp:
            out_dir = Path(tmp)
            manifest = atlas.generate_atlas_suite(out_dir, dry_run=True)

            shy = manifest["personalities"]["shy"]
            self.assertEqual(
                shy["drawOrder"],
                [
                    "base_mesh",
                    "behind_glove_patch",
                    "expression_strip",
                    "foreground_glove",
                ],
            )
            self.assertEqual(shy["expressionZOrder"], 2)
            self.assertIsNotNone(shy["shyLayers"])

            patch = shy["shyLayers"]["behindGlovePatch"]
            glove = shy["shyLayers"]["foregroundGlove"]

            self.assertEqual(patch["zOrder"], 1)
            self.assertEqual(glove["zOrder"], 3)
            self.assertLess(patch["zOrder"], shy["expressionZOrder"])
            self.assertLess(shy["expressionZOrder"], glove["zOrder"])

            self.assertEqual(patch["bindJoint"], "head")
            self.assertEqual(patch["bindJointIndices"], [16])
            self.assertEqual(glove["bindJoint"], "raised wrist")
            self.assertEqual(
                glove["bindJointIndices"],
                [4, 8, 9, 10, 11, 18, 19, 20, 21],
            )

            # Foreground glove and behind-glove patch must overlap near Shy's lower cheek
            self.assertTrue(boxes_intersect(patch["sourceBox"], glove["sourceBox"]))
            self.assertTrue(boxes_intersect(shy["headBox"], glove["sourceBox"]))

            for layer in (patch, glove):
                layer_path = out_dir / layer["image"]
                self.assertTrue(layer_path.is_file())
                with Image.open(layer_path) as img:
                    self.assertEqual(img.mode, "RGBA")
                    self.assertEqual([img.width, img.height], layer["textureSize"])
                    self.assertLessEqual(img.height, 384)
                    self.assertGreater(img.getchannel("A").getextrema()[1], 0)

            for other in ("insistent", "zombie"):
                entry = manifest["personalities"][other]
                self.assertIsNone(entry["shyLayers"])
                self.assertEqual(entry["drawOrder"], ["base_mesh", "expression_strip"])
                self.assertEqual(entry["expressionZOrder"], 1)

    def test_gemini_cli_command_and_protected_artwork_guard(self) -> None:
        cmd = atlas.build_gemini_cli_command(
            "4-frame expression strip",
            Path("/tmp/out.png"),
            reference_image=Path("/tmp/ref.png"),
        )
        self.assertEqual(cmd[:5], ["gemini-api", "image", "4-frame expression strip", "-m", "gemini-nano-banana-3"])
        self.assertIn("--out", cmd)
        self.assertIn("--output-mime-type", cmd)
        self.assertIn("-i", cmd)

        protected_targets = [
            REPO_ROOT / "Artwork Sources" / "Rendered" / "shy-paint-registered.png",
            REPO_ROOT / "Website" / "assets" / "shy-960.webp",
            REPO_ROOT / "Website" / "assets" / "insistent-480.webp",
            REPO_ROOT
            / "Beddy Butler"
            / "Images.xcassets"
            / "ZombieRig.imageset"
            / "ZombieRig.png",
        ]
        for protected in protected_targets:
            with self.assertRaises(ValueError):
                atlas.assert_safe_output_path(protected, repo_root=REPO_ROOT)

    def test_web_and_swift_companion_deliverables_align_with_schema(self) -> None:
        web_module = (
            REPO_ROOT / "Website" / "assets" / "avatar-rig" / "nb3-expression-overlay.js"
        )
        swift_helper = REPO_ROOT / "Beddy Butler" / "ButlerExpressionAtlas.swift"
        self.assertTrue(web_module.is_file())
        self.assertTrue(swift_helper.is_file())

        web_src = web_module.read_text(encoding="utf-8")
        swift_src = swift_helper.read_text(encoding="utf-8")

        for token in ("rest", "half_blink", "closed_blink", "nudge", "384"):
            self.assertIn(token, web_src)
            self.assertIn(token, swift_src)

        self.assertIn("prefers-reduced-motion", web_src)
        self.assertIn("foreground_glove", web_src)
        self.assertIn("ButlerMotionScene.maximumTextureHeight", swift_src)
        self.assertIn("motionEnabled", swift_src)


if __name__ == "__main__":
    unittest.main()
