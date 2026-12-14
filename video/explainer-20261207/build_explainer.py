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
from concurrent.futures import ThreadPoolExecutor
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

W, H = 1920, 1080
FRAME_BYTES = W * H * 4
HERE = pathlib.Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
FFMPEG = shutil.which("ffmpeg") or "ffmpeg"
CWEBP = shutil.which("cwebp") or "cwebp"
SCRATCH_DEFAULT = os.environ.get("BEDDY_EXPLAINER_SCRATCH") or str(REPO_ROOT / "build" / "explainer-scratch")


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
    ap.add_argument("--skip-stills", action="store_true")
    ap.add_argument("--encoder", choices=("libx264", "videotoolbox"), default="libx264")
    ap.add_argument("--preset", default="veryfast")
    ap.add_argument("--gop-frames", type=int, default=150)
    ap.add_argument("--reuse-tail-from", default="")
    ap.add_argument("--reuse-tail-frame", type=int, default=0)
    ap.add_argument("--bin", default="")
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
    bin_path = pathlib.Path(args.bin) if args.bin else (tmpdir / "render_explainer")
    try:
        if not args.bin:
            print("Compiling render_explainer.swift (-O)...", file=sys.stderr, flush=True)
            subprocess.run(["swiftc", "-O", str(swift_src), "-o", str(bin_path)], check=True)

        if not args.skip_stills:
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
                    CWEBP, "-quiet", "-q", "88", "-m", "6",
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

        workers = max(1, min(8, args.workers))
        gop = max(30, args.gop_frames)
        render_until = total_frames
        tail_mp4 = None
        if args.reuse_tail_from and args.reuse_tail_frame > 0:
            if args.reuse_tail_frame % gop != 0:
                raise ValueError("--reuse-tail-frame must be a multiple of --gop-frames")
            render_until = min(total_frames, args.reuse_tail_frame)
        chunks = [(s, min(render_until, s + gop)) for s in range(0, render_until, gop)]
        print(
            f"Rendering {len(chunks)} closed-GOP chunks across {workers} isolated processes "
            f"({render_until}/{total_frames} frames, encoder={args.encoder}, preset={args.preset}) -> {out_mp4}",
            file=sys.stderr,
            flush=True,
        )

        tmp_vid = scratch / f"build-vid-{os.getpid()}.mp4"
        tmp_mp4 = scratch / f"build-tmp-{os.getpid()}.mp4"
        if args.encoder == "videotoolbox":
            video_args = [
                "-c:v", "h264_videotoolbox", "-b:v", "1100k", "-maxrate", "3400k", "-bufsize", "6800k",
                "-profile:v", "high", "-level", "4.1", "-pix_fmt", "nv12", "-g", str(gop),
                "-video_track_timescale", "15360",
                "-color_range", "tv", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            ]
        else:
            video_args = [
                "-c:v", "libx264", "-threads", "2", "-preset", args.preset, "-crf", "18", "-maxrate", "3400k", "-bufsize", "6800k",
                "-x264-params", "aq-mode=3:aq-strength=1.1:deblock=-1,-1:colorprim=bt709:transfer=bt709:colormatrix=bt709:fullrange=off",
                "-profile:v", "high", "-level", "4.1", "-pix_fmt", "yuv420p", "-g", str(gop),
                "-video_track_timescale", "15360",
                "-color_range", "tv", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            ]

        chunk_dir = tmpdir / "chunks"
        chunk_dir.mkdir(parents=True, exist_ok=True)
        completed = 0

        def render_chunk(idx_bounds: tuple[int, tuple[int, int]]) -> pathlib.Path:
            nonlocal completed
            idx, (f0, f1) = idx_bounds
            raw_path = chunk_dir / f"chunk-{idx:03d}.bgra"
            mp4_path = chunk_dir / f"chunk-{idx:03d}.mp4"
            try:
                subprocess.run(
                    [
                        str(bin_path),
                        "--range", str(f0), str(f1),
                        "--raw-out", str(raw_path),
                        "--repo", str(repo),
                        "--scratch", str(scratch),
                    ],
                    check=True,
                )
                subprocess.run(
                    [
                        FFMPEG, "-nostdin", "-hide_banner", "-v", "error", "-y",
                        "-f", "rawvideo", "-pix_fmt", "bgra", "-s", f"{W}x{H}", "-r", "30",
                        "-i", str(raw_path),
                        *video_args,
                        "-an", "-sn",
                        str(mp4_path),
                    ],
                    check=True,
                )
            finally:
                raw_path.unlink(missing_ok=True)
            completed += 1
            done_frames = min(total_frames, completed * gop)
            print(f"Encoded chunk {completed}/{len(chunks)} (~{done_frames}/{total_frames} frames)", file=sys.stderr, flush=True)
            return mp4_path

        with ThreadPoolExecutor(max_workers=workers) as pool:
            chunk_mp4s = list(pool.map(render_chunk, enumerate(chunks)))

        if args.reuse_tail_from and render_until < total_frames:
            tail_mp4 = chunk_dir / "tail.mp4"
            tail_start_s = render_until / 30.0
            subprocess.run(
                [
                    FFMPEG, "-nostdin", "-hide_banner", "-v", "error", "-y",
                    "-ss", f"{tail_start_s:.6f}",
                    "-i", str(args.reuse_tail_from),
                    "-c:v", "copy", "-an", "-sn",
                    str(tail_mp4),
                ],
                check=True,
            )
            chunk_mp4s.append(tail_mp4)

        concat_list = chunk_dir / "concat.txt"
        concat_list.write_text("".join(f"file '{p}'\n" for p in chunk_mp4s), encoding="utf-8")
        subprocess.run(
            [
                FFMPEG, "-nostdin", "-hide_banner", "-v", "error", "-y",
                "-f", "concat", "-safe", "0", "-i", str(concat_list),
                "-c:v", "copy", "-an", "-sn",
                str(tmp_vid),
            ],
            check=True,
        )

        # Stage 2: lossless stream-copy mux with AAC audio, mov_text captions, Rec.709 colr, and +faststart.
        mux_cmd = [
            FFMPEG, "-nostdin", "-hide_banner", "-v", "error", "-y",
            "-i", str(tmp_vid),
            "-i", str(mix_wav),
            "-i", str(vtt_src),
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:s:0",
            "-c:v", "copy",
            "-color_range", "tv", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            "-c:a", "aac", "-b:a", "160k", "-ar", "48000",
            "-c:s", "mov_text", "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=English", "-metadata:s:s:0", "handler_name=English",
            "-metadata", "title=Beddy Butler: Your Gracious Last Call for the Evening",
            "-t", f"{duration_s:.3f}", "-movflags", "+faststart+write_colr",
            str(tmp_mp4),
        ]
        try:
            subprocess.run(mux_cmd, check=True)
        finally:
            tmp_vid.unlink(missing_ok=True)

        os.replace(tmp_mp4, out_mp4)
        size_mb = out_mp4.stat().st_size / 1e6
        print(f"Done: {out_mp4} ({size_mb:.2f} MB)", file=sys.stderr, flush=True)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


if __name__ == "__main__":
    main()
