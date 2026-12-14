# Beddy Butler Explainer (2026-12-07)

Procedural 1080p 30 fps CoreGraphics/CoreText explainer video for [beddybutler.com](https://www.beddybutler.com/), built to match the nocturnal glass design system and painted character artwork of Beddy Butler 2.0.

## Outputs

- `Website/assets/beddy-butler-explainer.mp4`: 1920x1080, 30 fps, H.264 High@4.1 (`-crf 18`, `aq-mode=3:aq-strength=1.1:deblock=-1,-1`, Rec.709 VUI + MP4 `colr`, yuv420p, `-movflags +faststart+write_colr`), AAC 48 kHz 160 kbps stereo, embedded `mov_text` English subtitle track.
- `Website/assets/beddy-butler-explainer.vtt`: Audio-bound WebVTT captions aligned via `openai/whisper-1` measured word timestamps reconciled with `narration.txt`.
- `Website/assets/beddy-butler-explainer-poster.webp`: 1920x1080 WebP hero poster frame.

## CoreGraphics Glitch Prevention

macOS CoreGraphics shares internal path/stroke edge-cache state across concurrent `CGContext` threads inside a single process, which causes intermittent edge corruption along rounded-rectangle cards and borders when rendered via `DispatchQueue.concurrentPerform`.

This pipeline avoids that defect by construction:

1. `render_explainer.swift` runs strictly single-threaded per OS process (`--pipe --shard k N`).
2. `build_explainer.py` parallelizes safely across separate OS worker processes and multiplexes raw BGRA frames in strict order into `ffmpeg`.
3. Static sky gradients and radial atmospheric glows are pre-rendered once into a base buffer (`bgBasePtr`) and glow sprites; starlight bokeh sprites fade smoothly near left/right screen borders (`smoothstep` over 120 px); scene transitions dip cleanly through the nocturnal backdrop without double-exposing adjacent headlines or card borders.

## Prerequisites

- `ffmpeg`, `ffprobe`, and `cwebp` available on `PATH`, plus Xcode's `swiftc`.
- Working scratch directory defaults to `build/explainer-scratch` (override with `BEDDY_EXPLAINER_SCRATCH` or `--scratch`).
- Place the following TrueType font files in `<scratch>/fonts/` before rendering frames:
  - `SpaceGrotesk-Bold.ttf`, `SpaceGrotesk-Medium.ttf`
  - `Inter-Regular.ttf`, `Inter-Medium.ttf`, `Inter-SemiBold.ttf`
  - `JetBrainsMono-Regular.ttf`, `JetBrainsMono-Medium.ttf`
- Audio synthesis (`pipeline.py`) reads the OpenRouter key from `OPENROUTER_API_KEY` or the generic macOS Keychain item `("openrouter", "api-key")`.

## Rebuilding

```sh
python3 video/explainer-20261207/pipeline.py all
python3 video/explainer-20261207/build_explainer.py --workers 4
```
