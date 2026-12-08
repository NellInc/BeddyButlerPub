#!/usr/bin/env python3
"""Deterministic local integrity checks for the static Beddy Butler website."""

from __future__ import annotations

from datetime import datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlparse
import json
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

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        values = dict(attrs)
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
    """Date of the last commit touching path, or None without full git history."""
    try:
        shallow = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--is-shallow-repository"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
        if shallow != "false":
            return None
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
                f"its last commit on {committed}"
            )
    return errors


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

    if errors:
        print("\n".join(f"ERROR: {error}" for error in errors), file=sys.stderr)
        return 1

    print(
        f"Website validation passed: {len(pages)} pages, all local links and assets resolved"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
