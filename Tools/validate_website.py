#!/usr/bin/env python3
"""Deterministic local integrity checks for the static Beddy Butler website."""

from __future__ import annotations

from datetime import datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlparse
import json
import re
import shutil
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "Website"
# GitHub Pages cannot send headers, so every public page carries this policy.
CONTENT_SECURITY_POLICY = (
    "default-src 'self'; script-src 'self'; style-src 'self'; "
    "img-src 'self' data:; media-src 'self'; frame-src 'self'; connect-src 'none'; "
    "object-src 'none'; base-uri 'none'; form-action 'none'"
)
# Non-executable script types that CSP does not govern.
DATA_SCRIPT_TYPES = {"application/ld+json", "application/json"}
SHIPPED_EXPLAINER_MP4 = SITE / "assets" / "beddy-butler-explainer.mp4"
SKIP_SCAN_DIRS = {"node_modules", "vendor", "_backups", "archive"}
SMELL_EYEBROW_CLASSES = {
    "eyebrow",
    "kicker",
    "section-kicker",
    "overline",
    "section-label",
}
SMELL_TELEMETRY_CLASSES = {
    "animate-pulse",
    "animate-ping",
    "pulse-dot",
    "status-dot",
}
SMELL_PALETTE_CLASSES = {"aurora", "indigo-500", "violet-500"}
SMELL_UI_EMOJIS = "🚀✨💡🔥🎯⚡📊"
SMELL_TELEMETRY_TEXT_RE = re.compile(
    r"\b(?:system online|live telemetry)\b", re.IGNORECASE
)
SMELL_HYPE_COPY_RE = re.compile(
    r"\b(?:supercharge|unleash|revolutioni[sz]e|cutting-edge|next-generation)\b"
    r"|it['’]s not just a\b",
    re.IGNORECASE,
)
SMELL_STACK_LEAK_RE = re.compile(
    r"\b(?:built with (?:react|vite|hugo|next\.js|tailwind|svelte)"
    r"|100% client-side webassembly)\b",
    re.IGNORECASE,
)
SMELL_CSS_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    (
        "decorative eyebrow/kicker selector",
        re.compile(
            r"\.(?:eyebrow|kicker|section-kicker|overline|section-label)(?![a-zA-Z0-9_-])"
        ),
    ),
    (
        "pulsing status/telemetry selector",
        re.compile(
            r"\.(?:animate-pulse|animate-ping|pulse-dot|status-dot)(?![a-zA-Z0-9_-])"
        ),
    ),
    (
        "generic purple/indigo/aurora palette smell",
        re.compile(
            r"#(?:6366f1|8b5cf6|7c3aed)(?![0-9a-fA-F])"
            r"|\.(?:aurora|indigo-500|violet-500)(?![a-zA-Z0-9_-])"
            r"|\b(?:FloatingOrbs|MorphBlob)\b",
            re.IGNORECASE,
        ),
    ),
]
VTT_CUE_RE = re.compile(
    r"(?:(\d{1,2}):)?(\d{2}):(\d{2}\.\d{3})\s*-->\s*"
    r"(?:(\d{1,2}):)?(\d{2}):(\d{2}\.\d{3})"
)
VIDEO_CODECS = {"h264", "hevc", "av1", "vp9"}
AUDIO_CODECS = {"aac", "opus"}


class PageParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.links: list[str] = []
        self.resources: list[str] = []
        self.images: list[tuple[str, str | None]] = []
        self.ids: list[str] = []
        self.title_depth = 0
        self.title = ""
        self.h1_count = 0
        self.main_count = 0
        self.has_skip_link = False
        self.canonical: str | None = None
        self.has_description = False
        self.has_viewport = False
        self.has_language = False
        self.csp: list[str] = []
        self.inline_scripts = 0
        self.inline_styles = 0
        self.data_script_depth = 0
        self.current_data_script: list[str] = []
        self.data_scripts: list[str] = []
        self.class_tokens: set[str] = set()
        self.ui_control_depth = 0
        self.ui_control_texts: list[str] = []
        self._non_visible_depth = 0
        self.visible_text_parts: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        values = dict(attrs)
        if values.get("class"):
            self.class_tokens.update((values["class"] or "").split())
        if tag in {"h1", "h2", "h3", "h4", "button", "nav"}:
            self.ui_control_depth += 1
        if tag in {"script", "style"}:
            self._non_visible_depth += 1
        if tag == "html":
            self.has_language = bool(values.get("lang"))
        if tag == "a" and values.get("href"):
            self.links.append(values["href"] or "")
            if "skip-link" in (values.get("class") or "").split() and values.get("href") == "#main":
                self.has_skip_link = True
        if tag == "link" and values.get("href"):
            self.resources.append(values["href"] or "")
            if values.get("rel") == "canonical":
                self.canonical = values["href"]
        if tag in {"script", "source", "audio", "video", "track", "iframe"} and values.get("src"):
            self.resources.append(values["src"] or "")
        if tag == "video" and values.get("poster"):
            self.resources.append(values["poster"] or "")
        if tag == "script" and not values.get("src"):
            script_type = (values.get("type") or "").strip().lower()
            if script_type in DATA_SCRIPT_TYPES:
                self.data_script_depth += 1
                self.current_data_script = []
            else:
                self.inline_scripts += 1
        if (
            tag == "meta"
            and (values.get("http-equiv") or "").lower() == "content-security-policy"
        ):
            self.csp.append(values.get("content") or "")
        if any(name.startswith("on") for name in values):
            self.inline_scripts += 1
        if tag == "style" or "style" in values:
            self.inline_styles += 1
        if tag == "source" and values.get("srcset"):
            self.resources.extend(
                candidate.strip().split()[0]
                for candidate in (values["srcset"] or "").split(",")
                if candidate.strip()
            )
        if tag == "img" and values.get("src"):
            self.images.append((values["src"] or "", values.get("alt")))
            if values.get("srcset"):
                self.resources.extend(
                    candidate.strip().split()[0]
                    for candidate in (values["srcset"] or "").split(",")
                    if candidate.strip()
                )
        if values.get("id"):
            self.ids.append(values["id"] or "")
        if tag == "meta" and values.get("property") == "og:image":
            og_image = values.get("content") or ""
            if og_image.startswith("https://www.beddybutler.com/"):
                self.resources.append(og_image.removeprefix("https://www.beddybutler.com"))
        if tag == "meta" and values.get("name") == "description":
            self.has_description = bool(values.get("content"))
        if tag == "meta" and values.get("name") == "viewport":
            self.has_viewport = True
        if tag == "title":
            self.title_depth += 1
        if tag == "h1":
            self.h1_count += 1
        if tag == "main":
            self.main_count += 1

    def handle_endtag(self, tag: str) -> None:
        if tag in {"h1", "h2", "h3", "h4", "button", "nav"}:
            self.ui_control_depth = max(0, self.ui_control_depth - 1)
        if tag in {"script", "style"}:
            self._non_visible_depth = max(0, self._non_visible_depth - 1)
        if tag == "title":
            self.title_depth = max(0, self.title_depth - 1)
        elif tag == "script" and self.data_script_depth:
            self.data_script_depth -= 1
            self.data_scripts.append("".join(self.current_data_script))
            self.current_data_script = []

    def handle_data(self, data: str) -> None:
        if self.title_depth:
            self.title += data
        if self.data_script_depth:
            self.current_data_script.append(data)
        if not self._non_visible_depth:
            if self.ui_control_depth:
                self.ui_control_texts.append(data)
            self.visible_text_parts.append(data)


def local_target(
    url: str, containing_page: Path = SITE / "index.html"
) -> tuple[Path | None, str]:
    if url.startswith(("https://", "http://", "mailto:", "tel:")):
        return None, ""
    parsed = urlparse(url)
    path = parsed.path
    if not path:
        return containing_page, parsed.fragment
    target = (
        SITE / path.lstrip("/")
        if path.startswith("/")
        else containing_page.parent / path
    )
    if path.endswith("/"):
        target /= "index.html"
    return target.resolve(), parsed.fragment


def is_inside_site(target: Path) -> bool:
    return target.is_relative_to(SITE.resolve())


def last_commit_date(path: Path) -> str | None:
    """Date of the last change to path (today if uncommitted), or None without full git history."""
    try:
        shallow = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--is-shallow-repository"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
        if shallow != "false":
            return None
        if subprocess.run(
            ["git", "-C", str(ROOT), "status", "--porcelain", "--", str(path)],
            capture_output=True, text=True, check=True,
        ).stdout.strip():
            return datetime.now().date().isoformat()  # uncommitted, so today at the earliest
        date = subprocess.run(
            ["git", "-C", str(ROOT), "log", "-1", "--format=%as", "--", str(path)],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None
    return date or None


def stale_sitemap_dates(sitemap: ET.ElementTree, namespace: dict[str, str]) -> list[str]:
    errors: list[str] = []
    for url in sitemap.findall("sitemap:url", namespace):
        location = (url.findtext("sitemap:loc", "", namespace) or "").strip()
        lastmod = (url.findtext("sitemap:lastmod", "", namespace) or "").strip()
        page, _ = local_target(urlparse(location).path or "/")
        if page is None or not lastmod:
            continue
        committed = last_commit_date(page)
        if committed and lastmod < committed:
            errors.append(
                f"sitemap.xml: lastmod {lastmod} for {location} is older than "
                f"its last change on {committed}"
            )
    return errors


def mp4_top_level_boxes(path: Path) -> list[tuple[str, int, int]]:
    """Return ordered top-level (type, offset, size) ISO BMFF boxes in pure Python."""
    boxes: list[tuple[str, int, int]] = []
    file_size = path.stat().st_size
    with path.open("rb") as handle:
        offset = 0
        while offset + 8 <= file_size:
            handle.seek(offset)
            header = handle.read(8)
            if len(header) < 8:
                break
            box_size, box_type = struct.unpack(">I4s", header)
            if box_size == 1:
                ext = handle.read(8)
                if len(ext) < 8:
                    break
                box_size = struct.unpack(">Q", ext)[0]
            elif box_size == 0:
                box_size = file_size - offset
            boxes.append((box_type.decode("latin1"), offset, box_size))
            if box_size < 8:
                break
            offset += box_size
    return boxes


def mp4_mvhd_duration(path: Path, moov_offset: int, moov_size: int) -> float | None:
    """Read MP4 container duration from moov/mvhd as a pure-Python fallback."""
    moov_end = moov_offset + moov_size
    with path.open("rb") as handle:
        offset = moov_offset + 8
        while offset + 8 <= moov_end:
            handle.seek(offset)
            header = handle.read(8)
            if len(header) < 8:
                break
            box_size, box_type = struct.unpack(">I4s", header)
            header_len = 8
            if box_size == 1:
                ext = handle.read(8)
                if len(ext) < 8:
                    break
                box_size = struct.unpack(">Q", ext)[0]
                header_len = 16
            elif box_size == 0:
                box_size = moov_end - offset
            if box_type == b"mvhd":
                payload = handle.read(min(box_size - header_len, 32))
                if len(payload) >= 20 and payload[0] == 0:
                    timescale, duration = struct.unpack(">II", payload[12:20])
                    return duration / timescale if timescale else None
                if len(payload) >= 32 and payload[0] == 1:
                    timescale, duration = struct.unpack(">IQ", payload[20:32])
                    return duration / timescale if timescale else None
                return None
            if box_size < 8:
                break
            offset += box_size
    return None


def vtt_last_cue_end(path: Path) -> float | None:
    """Return the final cue end timestamp in seconds from a WebVTT file."""
    last_end: float | None = None
    for match in VTT_CUE_RE.finditer(path.read_text(encoding="utf-8")):
        hours = int(match.group(4) or 0)
        minutes = int(match.group(5))
        seconds = float(match.group(6))
        end_seconds = hours * 3600 + minutes * 60 + seconds
        if last_end is None or end_seconds > last_end:
            last_end = end_seconds
    return last_end


def validate_explainer_media() -> list[str]:
    """Verify shipped MP4 faststart layout, A/V streams, and VTT duration parity."""
    errors: list[str] = []
    if not SHIPPED_EXPLAINER_MP4.is_file():
        errors.append(
            f"Missing shipped explainer video: {SHIPPED_EXPLAINER_MP4.relative_to(ROOT)}"
        )

    mp4_files = sorted(
        path
        for path in SITE.rglob("*.mp4")
        if not (SKIP_SCAN_DIRS & set(path.relative_to(SITE).parts))
    )
    ffprobe_bin = shutil.which("ffprobe")

    for mp4_path in mp4_files:
        rel = mp4_path.relative_to(ROOT)
        if mp4_path.stat().st_size == 0:
            errors.append(f"{rel}: MP4 file is empty")
            continue

        boxes = mp4_top_level_boxes(mp4_path)
        box_types = [box_type for box_type, _, _ in boxes]
        if "moov" not in box_types or "mdat" not in box_types:
            errors.append(
                f"{rel}: MP4 is missing required moov/mdat atoms (found {box_types})"
            )
            continue
        if box_types.index("moov") > box_types.index("mdat"):
            errors.append(
                f"{rel}: MP4 is not faststart-optimised (moov must appear before mdat; "
                f"found {box_types})"
            )

        moov_entry = next(entry for entry in boxes if entry[0] == "moov")
        container_dur = mp4_mvhd_duration(mp4_path, moov_entry[1], moov_entry[2])

        vtt_path = mp4_path.with_suffix(".vtt")
        last_vtt_end: float | None = None
        if vtt_path.is_file():
            last_vtt_end = vtt_last_cue_end(vtt_path)
            if last_vtt_end is None:
                errors.append(
                    f"{vtt_path.relative_to(ROOT)}: WebVTT contains no valid cue timestamps"
                )
            # The home page prints the narration too. Sound cues such as [Soft music] are captions only.
            spoken = re.sub(
                r"(?m)^(?:WEBVTT|\d+|\[.*\]|.*-->.*)$", "", vtt_path.read_text(encoding="utf-8")
            ).split()
            page = (SITE / "index.html").read_text(encoding="utf-8")
            printed = re.search(r'explainer-transcript-copy">(.*?)</div>', page, re.S)
            if printed is None or re.sub(r"<[^>]+>", " ", printed.group(1)).split() != spoken:
                errors.append(
                    f"{vtt_path.relative_to(ROOT)}: captions differ from the transcript on the home page"
                )

        if ffprobe_bin:
            proc = subprocess.run(
                [
                    ffprobe_bin,
                    "-v",
                    "error",
                    "-show_entries",
                    "format=duration:stream=codec_type,codec_name,duration",
                    "-of",
                    "json",
                    str(mp4_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                errors.append(
                    f"{rel}: ffprobe failed ({proc.stderr.strip() or proc.returncode})"
                )
            else:
                probe = json.loads(proc.stdout or "{}")
                streams = probe.get("streams", [])
                fmt_dur_raw = (probe.get("format") or {}).get("duration")
                if fmt_dur_raw is not None:
                    container_dur = float(fmt_dur_raw)

                video_streams = [s for s in streams if s.get("codec_type") == "video"]
                audio_streams = [s for s in streams if s.get("codec_type") == "audio"]
                if not video_streams:
                    errors.append(f"{rel}: MP4 is missing a video stream")
                else:
                    vcodec = (video_streams[0].get("codec_name") or "").lower()
                    if vcodec not in VIDEO_CODECS:
                        errors.append(
                            f"{rel}: unexpected video codec {vcodec!r} "
                            f"(expected one of {sorted(VIDEO_CODECS)})"
                        )
                if not audio_streams:
                    errors.append(f"{rel}: MP4 is missing an audio stream")
                else:
                    acodec = (audio_streams[0].get("codec_name") or "").lower()
                    if acodec not in AUDIO_CODECS:
                        errors.append(
                            f"{rel}: unexpected audio codec {acodec!r} "
                            f"(expected one of {sorted(AUDIO_CODECS)})"
                        )

                if video_streams and audio_streams:
                    vdur_raw = video_streams[0].get("duration") or fmt_dur_raw
                    adur_raw = audio_streams[0].get("duration") or fmt_dur_raw
                    if vdur_raw is not None and adur_raw is not None:
                        vdur = float(vdur_raw)
                        adur = float(adur_raw)
                        if vdur <= 0 or adur <= 0:
                            errors.append(
                                f"{rel}: non-positive stream duration "
                                f"(video={vdur:.2f}s, audio={adur:.2f}s)"
                            )
                        elif abs(vdur - adur) > 3.5:
                            errors.append(
                                f"{rel}: video/audio duration mismatch "
                                f"(video={vdur:.2f}s, audio={adur:.2f}s, diff={abs(vdur - adur):.2f}s > 3.5s)"
                            )

        if last_vtt_end is not None and container_dur is not None:
            if container_dur < last_vtt_end - 0.5:
                errors.append(
                    f"{rel}: MP4 duration ({container_dur:.2f}s) is shorter than "
                    f"final VTT cue end ({last_vtt_end:.2f}s)"
                )
            elif container_dur - last_vtt_end > 20.0:
                errors.append(
                    f"{rel}: MP4 duration ({container_dur:.2f}s) diverges from "
                    f"final VTT cue end ({last_vtt_end:.2f}s) by {container_dur - last_vtt_end:.2f}s"
                )

    return errors


def validate_llm_ui_smells(parsed_pages: dict[Path, PageParser]) -> list[str]:
    """Reject high-confidence LLM UI smells across shipped Website HTML and CSS."""
    errors: list[str] = []
    for page, parser in sorted(parsed_pages.items()):
        if SKIP_SCAN_DIRS & set(page.relative_to(SITE).parts):
            continue
        rel = page.relative_to(ROOT)

        bad_eyebrows = sorted(parser.class_tokens & SMELL_EYEBROW_CLASSES)
        if bad_eyebrows:
            errors.append(
                f"{rel}: LLM UI smell (decorative eyebrow/kicker class: {bad_eyebrows})"
            )
        bad_telemetry = sorted(parser.class_tokens & SMELL_TELEMETRY_CLASSES)
        if bad_telemetry:
            errors.append(
                f"{rel}: LLM UI smell (pulsing status/telemetry class: {bad_telemetry})"
            )
        bad_palette = sorted(parser.class_tokens & SMELL_PALETTE_CLASSES)
        if bad_palette:
            errors.append(
                f"{rel}: LLM UI smell (generic purple/indigo/aurora class: {bad_palette})"
            )

        ui_emojis = sorted(
            {
                ch
                for text in parser.ui_control_texts
                for ch in text
                if ch in SMELL_UI_EMOJIS
            }
        )
        if ui_emojis:
            errors.append(
                f"{rel}: LLM UI smell (decorative emoji in heading/button/nav: {ui_emojis})"
            )

        visible_text = " ".join(parser.visible_text_parts)
        for label, pattern in (
            ("static telemetry badge copy", SMELL_TELEMETRY_TEXT_RE),
            ("stack/framework leakage copy", SMELL_STACK_LEAK_RE),
            ("performative startup hype copy", SMELL_HYPE_COPY_RE),
        ):
            match = pattern.search(visible_text)
            if match:
                errors.append(
                    f"{rel}: LLM UI smell ({label}: {match.group(0)!r})"
                )

    for css_path in sorted(SITE.rglob("*.css")):
        if SKIP_SCAN_DIRS & set(css_path.relative_to(SITE).parts):
            continue
        rel = css_path.relative_to(ROOT)
        css_text = css_path.read_text(encoding="utf-8")
        for label, pattern in SMELL_CSS_PATTERNS:
            match = pattern.search(css_text)
            if match:
                errors.append(f"{rel}: LLM UI smell ({label}: {match.group(0)!r})")

    return errors


def portrait_assets(rig: Path) -> set[Path]:
    """Follow the manifest graph, including bake inputs. Unknown files still fail."""
    from bake_portraits import digest, web_data

    folder = rig / "expression-atlas"
    master = folder / "nb3-expression-atlas.json"
    packed = folder / "portraits.json"
    used = {master, packed}
    atlas = json.loads(master.read_text())
    maps = json.loads(packed.read_text())
    entries = atlas["personalities"]
    if (atlas.get("dryRun") is not False or atlas["schemaVersion"] != 1
            or atlas["frameOrder"] != ["rest", "half_blink", "closed_blink", "nudge"]
            or set(entries) != {"shy", "insistent", "zombie"} or set(maps) != set(entries)):
        raise ValueError("expected three production four-frame portraits")
    for name, entry in entries.items():
        detail = folder / f"{name}-expression-atlas.json"
        if json.loads(detail.read_text()) != entry or entry["personality"] != name:
            raise ValueError(f"{name} atlas metadata differs from the shared manifest")
        used.add(detail)
        strip = folder / f"{name}-expression-strip.png"
        texture = folder / f"{name}-pvmap.png"
        record = maps[name]
        if (entry["stripImage"] != strip.name or record["map"] != texture.name
                or entry["columns"] != 4 or entry["rows"] != 1
                or entry["atlasSize"] != [4 * entry["cellSize"][0], entry["cellSize"][1]]):
            raise ValueError(f"{name} registration mismatch")
        inputs = [strip, rig.parent / f"{name}-960.webp"]
        if name == "shy":
            for key, filename in (("behindGlovePatch", "shy-behind-glove-patch.png"),
                                  ("foregroundGlove", "shy-foreground-glove.png")):
                if entry["shyLayers"][key]["image"] != filename:
                    raise ValueError("wrong Shy occlusion map")
                inputs.append(folder / filename)
        for path, size in ((texture, record["mapSize"]), (strip, entry["atlasSize"])):
            with path.open("rb") as f:
                header = f.read(24)
            if (header[:8] != b"\x89PNG\r\n\x1a\n" or list(struct.unpack(">II", header[16:])) != size
                    or not 0 < size[1] <= 384):
                raise ValueError(f"unexpected texture size: {path.name}")
        if any(not is_inside_site(path.resolve()) for path in [*inputs, texture]):
            raise ValueError("portrait resource escapes Website")
        if (record["sha256"] != digest(texture) or
                record["inputs"] != {p.relative_to(ROOT).as_posix(): digest(p) for p in inputs}):
            raise ValueError(f"{name} portrait bake is stale")
        used.update([texture, *inputs])
    if (rig / "portrait-data.js").read_text() != web_data(entries, maps):
        raise ValueError("WebGL and SpriteKit portrait sources differ; run Tools/bake_portraits.py")
    return used


def main() -> int:
    errors: list[str] = []
    expected_hidden_files = {
        Path(".nojekyll"),
        Path(".well-known/security.txt"),
    }
    actual_hidden_files = {
        path.relative_to(SITE)
        for path in SITE.rglob("*")
        if path.is_file()
        and any(part.startswith(".") for part in path.relative_to(SITE).parts)
    }
    if actual_hidden_files != expected_hidden_files:
        errors.append(
            "Hidden website files differ from the deployment allowlist. "
            f"Expected {sorted(map(str, expected_hidden_files))}; "
            f"found {sorted(map(str, actual_hidden_files))}"
        )

    security_path = SITE / ".well-known" / "security.txt"
    if security_path.is_file():
        security_fields = dict(
            line.split(":", 1)
            for line in security_path.read_text(encoding="utf-8").splitlines()
            if ":" in line
        )
        if not security_fields.get("Contact", "").strip().startswith("https://"):
            errors.append("security.txt: Contact must be an HTTPS URL")
        if security_fields.get("Canonical", "").strip() != (
            "https://www.beddybutler.com/.well-known/security.txt"
        ):
            errors.append("security.txt: Canonical URL is incorrect")
        try:
            expires = datetime.fromisoformat(
                security_fields.get("Expires", "").strip().replace("Z", "+00:00")
            )
            if expires <= datetime.now(timezone.utc):
                errors.append("security.txt: Expires must be in the future")
        except ValueError:
            errors.append("security.txt: Expires must be an ISO 8601 timestamp")

    pages = sorted(SITE.rglob("*.html"))
    if not pages:
        errors.append("No HTML pages found")

    # Internal rendering documents still receive full local link/asset checks,
    # but are not public landing pages with SEO and primary navigation.
    internal_pages = {(SITE / "assets/avatar-rig/embed.html").resolve()}
    parsed_pages: dict[Path, PageParser] = {}
    referenced_assets: set[Path] = set()
    for page in pages:
        parser = PageParser()
        parser.feed(page.read_text(encoding="utf-8"))
        parsed_pages[page.resolve()] = parser

    for page in pages:
        parser = parsed_pages[page.resolve()]
        rel = page.relative_to(ROOT)

        if not parser.has_language:
            errors.append(f"{rel}: missing document language")
        if not parser.has_viewport:
            errors.append(f"{rel}: missing viewport metadata")
        if page.resolve() not in internal_pages and page.name != "404.html" and not parser.has_description:
            errors.append(f"{rel}: missing meta description")
        if not parser.title.strip():
            errors.append(f"{rel}: missing title")
        if parser.h1_count != 1:
            errors.append(f"{rel}: expected exactly one h1, found {parser.h1_count}")
        if page.resolve() not in internal_pages:
            if parser.main_count != 1 or "main" not in parser.ids:
                errors.append(f"{rel}: expected exactly one <main id=\"main\"> landmark")
            if not parser.has_skip_link:
                errors.append(f"{rel}: missing <a class=\"skip-link\" href=\"#main\">")
        for index, payload in enumerate(parser.data_scripts, start=1):
            try:
                json.loads(payload)
            except json.JSONDecodeError as exc:
                errors.append(f"{rel}: invalid JSON data script #{index}: {exc}")
        if page.resolve() not in internal_pages and page.name != "404.html":
            site_relative = page.relative_to(SITE)
            if site_relative == Path("index.html"):
                expected_canonical = "https://www.beddybutler.com/"
            else:
                expected_canonical = (
                    "https://www.beddybutler.com/"
                    + site_relative.parent.as_posix()
                    + "/"
                )
            if parser.canonical != expected_canonical:
                errors.append(
                    f"{rel}: expected canonical {expected_canonical}, found {parser.canonical!r}"
                )
        if parser.csp != [CONTENT_SECURITY_POLICY]:
            errors.append(
                f"{rel}: expected exactly one Content-Security-Policy meta tag "
                f"with the site policy, found {parser.csp!r}"
            )
        if parser.inline_scripts:
            errors.append(
                f"{rel}: {parser.inline_scripts} inline executable script(s) "
                "would be blocked by the Content-Security-Policy"
            )
        if parser.inline_styles:
            errors.append(
                f"{rel}: {parser.inline_styles} inline style element(s) or attribute(s) "
                "would be blocked by the Content-Security-Policy"
            )
        duplicates = sorted(
            {value for value in parser.ids if parser.ids.count(value) > 1}
        )
        if duplicates:
            errors.append(f"{rel}: duplicate IDs {duplicates}")

        for src, alt in parser.images:
            if alt is None:
                errors.append(f"{rel}: image {src} has no alt attribute")
            target, _ = local_target(src, page)
            if target is not None and not is_inside_site(target):
                errors.append(f"{rel}: image path escapes Website: {src}")
                continue
            if target is not None and not target.exists():
                errors.append(f"{rel}: missing image {src}")
            elif target is not None:
                referenced_assets.add(target)

        for resource in parser.resources:
            target, _ = local_target(resource, page)
            if target is not None and not is_inside_site(target):
                errors.append(f"{rel}: resource path escapes Website: {resource}")
                continue
            if target is not None and not target.exists():
                errors.append(f"{rel}: missing resource {resource}")
            elif target is not None:
                referenced_assets.add(target)

        for href in parser.links:
            target, fragment = local_target(href, page)
            if target is not None and not is_inside_site(target):
                errors.append(f"{rel}: link path escapes Website: {href}")
                continue
            if target is not None and not target.exists():
                errors.append(f"{rel}: broken local link {href}")
                continue
            if target is not None:
                referenced_assets.add(target)
            if target is not None and fragment and target.suffix == ".html":
                target_parser = parsed_pages.get(target.resolve())
                if target_parser is None or fragment not in target_parser.ids:
                    errors.append(f"{rel}: missing fragment target {href}")

    manifest = json.loads((SITE / "site.webmanifest").read_text(encoding="utf-8"))
    for icon in manifest.get("icons", []):
        target, _ = local_target(icon["src"])
        if target is None or not is_inside_site(target) or not target.exists():
            errors.append(f"site.webmanifest: missing icon {icon['src']}")
        else:
            referenced_assets.add(target)

    sample_manifest_path = SITE / "assets" / "sample-manifest.json"
    if sample_manifest_path.is_file():
        referenced_assets.add(sample_manifest_path.resolve())
        for entry in json.loads(sample_manifest_path.read_text(encoding="utf-8")):
            asset_path = (SITE / entry["asset"]).resolve()
            if asset_path.exists():
                referenced_assets.add(asset_path)

    assets_dir = (SITE / "assets").resolve()
    avatar_rig_dir = (assets_dir / "avatar-rig").resolve()
    try:
        referenced_assets.update(portrait_assets(avatar_rig_dir))
    except (KeyError, ValueError, OSError, TypeError, IndexError, struct.error) as exc:
        errors.append(f"Portrait assets: {exc}")
    for asset in sorted(assets_dir.iterdir()):
        if asset.is_dir():
            if asset.resolve() != avatar_rig_dir:
                errors.append(f"Unexpected asset directory: {asset.relative_to(ROOT)}")
            continue
        if asset.resolve() not in referenced_assets:
            errors.append(f"Unreferenced website asset: {asset.relative_to(ROOT)}")
    for asset in sorted(avatar_rig_dir.rglob("*")):
        if (
            asset.is_file()
            and asset.resolve() not in referenced_assets
            and asset.resolve() not in internal_pages
        ):
            errors.append(f"Unreferenced avatar-rig asset: {asset.relative_to(ROOT)}")

    sitemap = ET.parse(SITE / "sitemap.xml")
    namespace = {"sitemap": "http://www.sitemaps.org/schemas/sitemap/0.9"}
    sitemap_locations = {
        element.text.strip()
        for element in sitemap.findall("sitemap:url/sitemap:loc", namespace)
        if element.text
    }
    canonical_pages = {
        parser.canonical
        for path, parser in parsed_pages.items()
        if path.name != "404.html" and parser.canonical
    }
    if sitemap_locations != canonical_pages:
        errors.append(
            "sitemap.xml URLs differ from canonical HTML pages. "
            f"Missing {sorted(canonical_pages - sitemap_locations)}; "
            f"extra {sorted(sitemap_locations - canonical_pages)}"
        )
    errors.extend(stale_sitemap_dates(sitemap, namespace))

    llms_path = SITE / "llms.txt"
    if not llms_path.is_file():
        errors.append("llms.txt: missing file")
    else:
        llms_text = llms_path.read_text(encoding="utf-8")
        missing_llms_urls = sorted(
            url for url in canonical_pages if url and f"({url})" not in llms_text
        )
        if missing_llms_urls:
            errors.append(f"llms.txt: missing canonical URLs {missing_llms_urls}")

    required_primary_links = {
        "/accessibility/",
        "/privacy/",
        "/support/",
    }
    for path, parser in parsed_pages.items():
        if path in internal_pages or path.name == "404.html":
            continue
        site_relative = path.relative_to(SITE)
        current_route = (
            "/"
            if site_relative == Path("index.html")
            else f"/{site_relative.parent.as_posix()}/"
        )
        missing_primary_links = sorted(
            required_primary_links - {current_route} - set(parser.links)
        )
        if missing_primary_links:
            errors.append(
                f"{path.relative_to(ROOT)}: missing primary links {missing_primary_links}"
            )

    cname = (SITE / "CNAME").read_text(encoding="utf-8").strip()
    if cname != "www.beddybutler.com":
        errors.append(f"CNAME: expected www.beddybutler.com, found {cname!r}")

    errors.extend(validate_explainer_media())
    errors.extend(validate_llm_ui_smells(parsed_pages))

    if errors:
        print("\n".join(f"ERROR: {error}" for error in errors), file=sys.stderr)
        return 1

    print(
        f"Website validation passed: {len(pages)} pages, all local links and assets resolved"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
