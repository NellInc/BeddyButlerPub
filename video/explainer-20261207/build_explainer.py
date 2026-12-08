#!/usr/bin/env python3
"""Process-isolated multi-core 1080p30 builder for the Beddy Butler Explainer.

Compiles render_explainer.swift (`swiftc -O`), renders inspection stills and the
WebP hero poster, and spawns N independent single-threaded OS worker processes
(`--pipe --shard k N`), multiplexing exact 1920x1080 BGRA frames in strict order
into ffmpeg.

Process isolation guarantees each CoreGraphics/CoreText context runs strictly
single-threaded in its own OS address space, completely eliminating the macOS
CoreGraphics concurrent-thread path/edge cache glitch bug.
"""
import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

W, H = 1920, 1080
FRAME_BYTES = W * H * 4
FFMPEG = "/opt/homebrew/bin/ffmpeg"
SCRATCH_DEFAULT = "/Users/nellwatson/.gemini/antigravity/brain/e4995f93-0121-4caf-a481-e82f976e2af1/scratch/beddy-explainer"


def read_exact(stream, n: int) -> bytearray:
    buf = bytearray(n)
    mv = memoryview(buf)
    got = 0
    while got < n:
        chunk = stream.readinto(mv[got:])
        if not chunk:
            raise RuntimeError(f"Worker pipe closed early after {got}/{n} bytes")
        got += chunk
    return buf


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--stills-only", action="store_true")
    ap.add_argument("--scratch", default=SCRATCH_DEFAULT)
    ap.add_argument("--out-mp4", default="")
    ap.add_argument("--out-poster", default="")
    args = ap.parse_args()

    here = pathlib.Path(__file__).resolve().parent
    repo = here.parents[1]
    scratch = pathlib.Path(args.scratch)
    swift_src = here / "render_explainer.swift"
    chapters_path = here / "chapters.json"
    chapters = json.loads(chapters_path.read_text(encoding="utf-8"))
    total_frames = int(chapters["total_frames"])
    duration_s = float(chapters["duration"])

    mix_wav = scratch / "final-audio.wav"
    vtt_src = repo / "Website" / "assets" / "beddy-butler-explainer.vtt"
    out_mp4 = pathlib.Path(args.out_mp4) if args.out_mp4 else (repo / "Website" / "assets" / "beddy-butler-explainer.mp4")
    out_poster_webp = pathlib.Path(args.out_poster) if args.out_poster else (repo / "Website" / "assets" / "beddy-butler-explainer-poster.webp")
    stills_dir = scratch / "stills"
    stills_dir.mkdir(parents=True, exist_ok=True)
    poster_png = scratch / "poster.png"

    tmpdir = pathlib.Path(tempfile.mkdtemp(prefix="beddy-explainer-"))
    bin_path = tmpdir / "render_explainer"
    try:
        print("Compiling render_explainer.swift (-O)...", file=sys.stderr, flush=True)
        subprocess.run(["swiftc", "-O", str(swift_src), "-o", str(bin_path)], check=True)

        print(f"Rendering stills & poster PNG into {stills_dir}...", file=sys.stderr, flush=True)
        subprocess.run(
            [
                str(bin_path),
                "--stills",
                "--repo", str(repo),
                "--scratch", str(scratch),
                "--out", str(stills_dir),
                "--poster", str(poster_png),
            ],
            check=True,
        )

        # Convert hero poster PNG to crisp 1920x1080 WebP using cwebp
        subprocess.run(
            [
                "/opt/homebrew/bin/cwebp", "-quiet", "-q", "88", "-m", "6",
                str(poster_png), "-o", str(out_poster_webp),
            ],
            check=True,
        )
        print(
            f"Wrote poster: {out_poster_webp} ({out_poster_webp.stat().st_size / 1024:.1f} KB)",
            file=sys.stderr,
            flush=True,
        )

        if args.stills_only:
            return

        workers = max(1, min(6, args.workers))
        print(
            f"Launching {workers} isolated single-threaded renderer processes "
            f"({total_frames} frames / {duration_s:.3f}s) -> {out_mp4}",
            file=sys.stderr,
            flush=True,
        )
        shards = [
            subprocess.Popen(
                [
                    str(bin_path),
                    "--pipe",
                    "--shard", str(k), str(workers),
                    "--repo", str(repo),
                    "--scratch", str(scratch),
                ],
                stdout=subprocess.PIPE,
                bufsize=FRAME_BYTES * 2,
            )
            for k in range(workers)
        ]

        tmp_mp4 = scratch / f"build-tmp-{os.getpid()}.mp4"
        ff_cmd = [
            FFMPEG, "-hide_banner", "-v", "error", "-y",
            "-f", "rawvideo", "-pix_fmt", "bgra", "-s", f"{W}x{H}", "-r", "30", "-i", "-",
            "-i", str(mix_wav),
            "-i", str(vtt_src),
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:s:0",
            "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-maxrate", "3400k", "-bufsize", "6800k",
            "-x264-params", "aq-mode=3:aq-strength=1.1:deblock=-1,-1", "-profile:v", "high", "-level", "4.1", "-pix_fmt", "yuv420p", "-g", "150",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            "-c:a", "aac", "-b:a", "160k", "-ar", "48000",
            "-c:s", "mov_text", "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=English",
            "-metadata", "title=Beddy Butler: Your Gracious Last Call for the Evening",
            "-t", f"{duration_s:.3f}", "-movflags", "+faststart",
            str(tmp_mp4),
        ]
        ff = subprocess.Popen(ff_cmd, stdin=subprocess.PIPE, bufsize=FRAME_BYTES * 2)

        try:
            for f in range(total_frames):
                slot = f % workers
                frame_buf = read_exact(shards[slot].stdout, FRAME_BYTES)
                ff.stdin.write(frame_buf)
                if (f + 1) % 300 == 0 or f + 1 == total_frames:
                    pct = (f + 1) * 100.0 / total_frames
                    print(f"Encoded {f + 1}/{total_frames} frames ({pct:.1f}%)", file=sys.stderr, flush=True)
        finally:
            if ff.stdin:
                ff.stdin.close()

        rc_ff = ff.wait()
        if rc_ff != 0:
            tmp_mp4.unlink(missing_ok=True)
            raise RuntimeError(f"ffmpeg exited with code {rc_ff}")
        for k, sp in enumerate(shards):
            rc = sp.wait()
            if rc != 0:
                tmp_mp4.unlink(missing_ok=True)
                raise RuntimeError(f"Shard {k} exited with code {rc}")

        os.replace(tmp_mp4, out_mp4)
        size_mb = out_mp4.stat().st_size / 1e6
        print(f"Done: {out_mp4} ({size_mb:.2f} MB)", file=sys.stderr, flush=True)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


if __name__ == "__main__":
    main()
