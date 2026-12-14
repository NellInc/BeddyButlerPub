import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// ============================================================================
// Beddy Butler Explainer Film — Procedural 1080p 30fps CoreGraphics / CoreText
// Strictly single-threaded per OS process (multi-process sharding via
// --pipe --shard k N) so macOS CoreGraphics path/edge caches never race.
// ============================================================================

let W: Int = 1920
let H: Int = 1080
let FPS: Double = 30.0
let TOTAL_FRAMES: Int = 6049 // 201.633s exact match to final-audio.wav
let TOTAL_DUR: Double = Double(TOTAL_FRAMES) / FPS

// Measured Chapter Timestamps (from video/explainer-20261207/chapters.json)
let T01_START = 0.000;   let T01_END = 25.130
let T02_START = 25.130;  let T02_END = 45.160
let T03_START = 45.160;  let T03_END = 88.190
let T04_START = 88.190;  let T04_END = 113.800
let T05_START = 113.800; let T05_END = 141.190
let T06_START = 141.190; let T06_END = 174.910
let T07_START = 174.910; let T07_END = 191.200
let T08_START = 191.200; let T08_END = TOTAL_DUR

// MARK: - Math & Easing

@inline(__always) func clamp01(_ x: Double) -> Double {
    x < 0 ? 0 : (x > 1 ? 1 : x)
}

@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}

@inline(__always) func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = clamp01((x - edge0) / max(1e-6, edge1 - edge0))
    return t * t * (3.0 - 2.0 * t)
}

@inline(__always) func easeOutCubic(_ x: Double) -> Double {
    let t = clamp01(x)
    let inv = 1.0 - t
    return 1.0 - inv * inv * inv
}

@inline(__always) func ramp(_ t: Double, _ start: Double, _ dur: Double) -> Double {
    easeOutCubic((t - start) / max(1e-4, dur))
}

@inline(__always) func sceneAlpha(_ t: Double, _ start: Double, _ end: Double, fadeIn: Double = 0.56, fadeOut: Double = 0.48) -> Double {
    // Clean non-overlapping dip-through-backdrop transitions so adjacent chapters never double-expose
    let aIn = start <= 0.01 ? smoothstep(0.0, 0.85, t) : smoothstep(start + 0.06, start + 0.06 + fadeIn, t)
    let aOut = end >= TOTAL_DUR - 0.4
        ? (1.0 - smoothstep(TOTAL_DUR - 1.35, TOTAL_DUR - 0.12, t))
        : (1.0 - smoothstep(end - fadeOut - 0.06, end - 0.06, t))
    return clamp01(aIn * aOut)
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

struct RGBA {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) {
        self.r = CGFloat(r); self.g = CGFloat(g); self.b = CGFloat(b); self.a = CGFloat(a)
    }

    init(hex: UInt32, a: Double = 1.0) {
        self.r = CGFloat((hex >> 16) & 0xFF) / 255.0
        self.g = CGFloat((hex >> 8) & 0xFF) / 255.0
        self.b = CGFloat(hex & 0xFF) / 255.0
        self.a = CGFloat(a)
    }

    func withAlpha(_ alpha: Double) -> RGBA {
        RGBA(Double(r), Double(g), Double(b), alpha)
    }

    var cgColor: CGColor {
        CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
    }
}

// Canonical Beddy Butler Nocturnal Glass Palette (DESIGN_SYSTEM.md)
let C_NIGHT_DEEP   = RGBA(hex: 0x030916)
let C_NIGHT        = RGBA(hex: 0x061126)
let C_NIGHT_LIFTED = RGBA(hex: 0x07152C)
let C_INK          = RGBA(hex: 0xF6F9FF)
let C_MUTED        = RGBA(hex: 0xAEBBD0)
let C_FAINT        = RGBA(hex: 0x8A9DB9)
let C_BLUE         = RGBA(hex: 0x80C6FF)
let C_BLUE_BRIGHT  = RGBA(hex: 0xA9DDFF)
let C_VIOLET       = RGBA(hex: 0x9EA9FF)
let C_WARM         = RGBA(hex: 0xF2B375)
let C_ZOMBIE       = RGBA(hex: 0xA6D18A)
let C_SUCCESS      = RGBA(hex: 0xA6E2BE)
let C_GLASS_TOP    = RGBA(hex: 0x112445, a: 0.90)
let C_GLASS_BOT    = RGBA(hex: 0x081326, a: 0.96)
let C_LINE         = RGBA(1.0, 1.0, 1.0, 0.13)
let C_LINE_STRONG  = RGBA(1.0, 1.0, 1.0, 0.22)

// MARK: - Sub-Pixel Bilinear Premultiplied BGRA Sprite Blitter
// Eliminates CoreGraphics CGContext.draw(img, in:) integer-pixel origin snapping
// so slowly undulating icons, characters, and bokeh particles glide with zero stepping.

struct SubpixelSprite {
    let w: Int      // includes 1px transparent padding on all 4 sides
    let h: Int
    let drawW: Int  // logical content width
    let drawH: Int  // logical content height
    let pixels: [UInt8] // top-left row-major premultiplied BGRA
}

func makeSubpixelSprite(_ img: CGImage, targetW: Int, targetH: Int, cornerRadius: Double = 0) -> SubpixelSprite {
    let pw = targetW + 2
    let ph = targetH + 2
    var buf = [UInt8](repeating: 0, count: pw * ph * 4)
    let c = CGContext(
        data: &buf, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    c.setAllowsAntialiasing(true); c.setShouldAntialias(true)
    c.interpolationQuality = .high
    let dstRect = CGRect(x: 1, y: 1, width: targetW, height: targetH)
    if cornerRadius > 0 {
        c.addPath(CGPath(roundedRect: dstRect, cornerWidth: CGFloat(cornerRadius), cornerHeight: CGFloat(cornerRadius), transform: nil))
        c.clip()
    }
    // Unflipped CGContext draws upright into top-left row-major bitmap memory
    c.draw(img, in: dstRect)
    return SubpixelSprite(w: pw, h: ph, drawW: targetW, drawH: targetH, pixels: buf)
}

func makeFittedSubpixelSprite(_ img: CGImage, boxW: Double, boxH: Double) -> SubpixelSprite {
    let iw = Double(img.width)
    let ih = Double(img.height)
    let scale = min(boxW / max(1.0, iw), boxH / max(1.0, ih))
    let dw = max(1, Int(round(iw * scale)))
    let dh = max(1, Int(round(ih * scale)))
    return makeSubpixelSprite(img, targetW: dw, targetH: dh, cornerRadius: 0)
}

func blitSubpixel(_ ctx: CGContext, sprite: SubpixelSprite, x: Double, y: Double, alpha: Double = 1.0) {
    let aMul = clamp01(alpha)
    guard aMul > 0.004, let rawDst = ctx.data else { return }
    let dst = rawDst.assumingMemoryBound(to: UInt8.self)
    let sw = sprite.w
    let sh = sprite.h
    let minDX = max(0, Int(floor(x)) - 1)
    let maxDX = min(W - 1, Int(ceil(x)) + sw - 1)
    let minDY = max(0, Int(floor(y)) - 1)
    let maxDY = min(H - 1, Int(ceil(y)) + sh - 1)
    guard minDX <= maxDX && minDY <= maxDY else { return }

    sprite.pixels.withUnsafeBufferPointer { sp in
        guard let spBase = sp.baseAddress else { return }
        for dy in minDY...maxDY {
            let srcY = Double(dy) - y + 1.0
            let sy = Int(floor(srcY))
            if sy < 0 || sy >= sh - 1 { continue }
            let fy = srcY - Double(sy)
            let omfy = 1.0 - fy
            let iy0 = sy * sw
            let iy1 = (sy + 1) * sw
            let dstRow = dy * W
            for dx in minDX...maxDX {
                let srcX = Double(dx) - x + 1.0
                let sx = Int(floor(srcX))
                if sx < 0 || sx >= sw - 1 { continue }
                let fx = srcX - Double(sx)
                let omfx = 1.0 - fx
                let w00 = omfx * omfy
                let w10 = fx * omfy
                let w01 = omfx * fy
                let w11 = fx * fy
                let i00 = (iy0 + sx) * 4
                let i10 = i00 + 4
                let i01 = (iy1 + sx) * 4
                let i11 = i01 + 4
                let a = (Double(spBase[i00 + 3]) * w00 + Double(spBase[i10 + 3]) * w10
                       + Double(spBase[i01 + 3]) * w01 + Double(spBase[i11 + 3]) * w11) * aMul
                if a < 0.3 { continue }
                let b = (Double(spBase[i00 + 0]) * w00 + Double(spBase[i10 + 0]) * w10
                       + Double(spBase[i01 + 0]) * w01 + Double(spBase[i11 + 0]) * w11) * aMul
                let g = (Double(spBase[i00 + 1]) * w00 + Double(spBase[i10 + 1]) * w10
                       + Double(spBase[i01 + 1]) * w01 + Double(spBase[i11 + 1]) * w11) * aMul
                let r = (Double(spBase[i00 + 2]) * w00 + Double(spBase[i10 + 2]) * w10
                       + Double(spBase[i01 + 2]) * w01 + Double(spBase[i11 + 2]) * w11) * aMul
                let invA = 1.0 - (a / 255.0)
                let di = (dstRow + dx) * 4
                let nb = b + Double(dst[di + 0]) * invA + 0.5
                let ng = g + Double(dst[di + 1]) * invA + 0.5
                let nr = r + Double(dst[di + 2]) * invA + 0.5
                let na = a + Double(dst[di + 3]) * invA + 0.5
                dst[di + 0] = UInt8(nb >= 255.0 ? 255 : (nb <= 0.0 ? 0 : Int(nb)))
                dst[di + 1] = UInt8(ng >= 255.0 ? 255 : (ng <= 0.0 ? 0 : Int(ng)))
                dst[di + 2] = UInt8(nr >= 255.0 ? 255 : (nr <= 0.0 ? 0 : Int(nr)))
                dst[di + 3] = UInt8(na >= 255.0 ? 255 : (na <= 0.0 ? 0 : Int(na)))
            }
        }
    }
}

func blitBokehSubpixel(_ ctx: CGContext, sprite: SubpixelSprite, cx: Double, cy: Double, radius: Double, alpha: Double) {
    let aMul = clamp01(alpha)
    guard aMul > 0.004, radius > 0.5, let rawDst = ctx.data else { return }
    let dst = rawDst.assumingMemoryBound(to: UInt8.self)
    let x0 = cx - radius
    let y0 = cy - radius
    let diam = radius * 2.0
    let sw = sprite.w
    let sh = sprite.h
    let scaleX = Double(sprite.drawW) / diam
    let scaleY = Double(sprite.drawH) / diam
    let minDX = max(0, Int(floor(x0)) - 1)
    let maxDX = min(W - 1, Int(ceil(cx + radius)) + 1)
    let minDY = max(0, Int(floor(y0)) - 1)
    let maxDY = min(H - 1, Int(ceil(cy + radius)) + 1)
    guard minDX <= maxDX && minDY <= maxDY else { return }

    sprite.pixels.withUnsafeBufferPointer { sp in
        guard let spBase = sp.baseAddress else { return }
        for dy in minDY...maxDY {
            let srcY = (Double(dy) - y0) * scaleY + 1.0
            let sy = Int(floor(srcY))
            if sy < 0 || sy >= sh - 1 { continue }
            let fy = srcY - Double(sy)
            let omfy = 1.0 - fy
            let iy0 = sy * sw
            let iy1 = (sy + 1) * sw
            let dstRow = dy * W
            for dx in minDX...maxDX {
                let srcX = (Double(dx) - x0) * scaleX + 1.0
                let sx = Int(floor(srcX))
                if sx < 0 || sx >= sw - 1 { continue }
                let fx = srcX - Double(sx)
                let omfx = 1.0 - fx
                let w00 = omfx * omfy
                let w10 = fx * omfy
                let w01 = omfx * fy
                let w11 = fx * fy
                let i00 = (iy0 + sx) * 4
                let i10 = i00 + 4
                let i01 = (iy1 + sx) * 4
                let i11 = i01 + 4
                let a = (Double(spBase[i00 + 3]) * w00 + Double(spBase[i10 + 3]) * w10
                       + Double(spBase[i01 + 3]) * w01 + Double(spBase[i11 + 3]) * w11) * aMul
                if a < 0.3 { continue }
                let b = (Double(spBase[i00 + 0]) * w00 + Double(spBase[i10 + 0]) * w10
                       + Double(spBase[i01 + 0]) * w01 + Double(spBase[i11 + 0]) * w11) * aMul
                let g = (Double(spBase[i00 + 1]) * w00 + Double(spBase[i10 + 1]) * w10
                       + Double(spBase[i01 + 1]) * w01 + Double(spBase[i11 + 1]) * w11) * aMul
                let r = (Double(spBase[i00 + 2]) * w00 + Double(spBase[i10 + 2]) * w10
                       + Double(spBase[i01 + 2]) * w01 + Double(spBase[i11 + 2]) * w11) * aMul
                let invA = 1.0 - (a / 255.0)
                let di = (dstRow + dx) * 4
                let nb = b + Double(dst[di + 0]) * invA + 0.5
                let ng = g + Double(dst[di + 1]) * invA + 0.5
                let nr = r + Double(dst[di + 2]) * invA + 0.5
                let na = a + Double(dst[di + 3]) * invA + 0.5
                dst[di + 0] = UInt8(nb >= 255.0 ? 255 : (nb <= 0.0 ? 0 : Int(nb)))
                dst[di + 1] = UInt8(ng >= 255.0 ? 255 : (ng <= 0.0 ? 0 : Int(ng)))
                dst[di + 2] = UInt8(nr >= 255.0 ? 255 : (nr <= 0.0 ? 0 : Int(nr)))
                dst[di + 3] = UInt8(na >= 255.0 ? 255 : (na <= 0.0 ? 0 : Int(na)))
            }
        }
    }
}

// MARK: - Assets & Pre-rendered Sprites

final class Assets {
    var displayBold: CGFont!
    var displayMed: CGFont!
    var bodyReg: CGFont!
    var bodyMed: CGFont!
    var bodySemi: CGFont!
    var monoReg: CGFont!
    var monoMed: CGFont!

    // Painted canonical masters + native App Store UI captures
    var appIcon: CGImage?
    var shyImg: CGImage?
    var insistentImg: CGImage?
    var zombieImg: CGImage?

    // Pre-scaled sub-pixel sprites (zero per-frame 4K resampling, zero integer snapping)
    var appIconHeroSpr: SubpixelSprite?
    var appIconCloseSpr: SubpixelSprite?
    var shySideSpr: SubpixelSprite?
    var shyCardSpr: SubpixelSprite?
    var insistentCardSpr: SubpixelSprite?
    var zombieCardSpr: SubpixelSprite?

    var shotTonight: CGImage?
    var shotPersonalities: CGImage?
    var shotSchedules: CGImage?
    var shotAccessible: CGImage?
    var shotOneNight: CGImage?
    var shotPrivate: CGImage?

    // Pre-rendered static background buffer + glow/star sprites (eliminates per-frame radial gradient thrash)
    var bgBasePtr: UnsafeMutableRawPointer!
    var glowBlue: CGImage!
    var glowViolet: CGImage!
    var glowWarm: CGImage!
    var glowZombie: CGImage!
    var starSharp: CGImage!
    var starMid: CGImage!
    var starBokeh: CGImage!
    var starWarm: CGImage!
    var starSharpSpr: SubpixelSprite!
    var starMidSpr: SubpixelSprite!
    var starBokehSpr: SubpixelSprite!
    var starWarmSpr: SubpixelSprite!

    init(repoDir: String, scratchDir: String) {
        let fDir = scratchDir + "/fonts/"
        displayBold = loadFont(fDir + "SpaceGrotesk-Bold.ttf")
        displayMed  = loadFont(fDir + "SpaceGrotesk-Medium.ttf")
        bodyReg     = loadFont(fDir + "Inter-Regular.ttf")
        bodyMed     = loadFont(fDir + "Inter-Medium.ttf")
        bodySemi    = loadFont(fDir + "Inter-SemiBold.ttf")
        monoReg     = loadFont(fDir + "JetBrainsMono-Regular.ttf")
        monoMed     = loadFont(fDir + "JetBrainsMono-Medium.ttf")

        let artDir = repoDir + "/Artwork Sources/Rendered/"
        appIcon      = loadImage(artDir + "beddy-butler-painted-icon.png")
        shyImg       = loadImage(artDir + "shy-paint-registered.png")
        insistentImg = loadImage(artDir + "insistent-paint-registered.png")
        zombieImg    = loadImage(artDir + "zombie-paint-registered.png")

        if let ic = appIcon {
            appIconHeroSpr  = makeSubpixelSprite(ic, targetW: 536, targetH: 536, cornerRadius: 98)
            appIconCloseSpr = makeSubpixelSprite(ic, targetW: 256, targetH: 256, cornerRadius: 56)
        }
        if let s = shyImg {
            shySideSpr = makeFittedSubpixelSprite(s, boxW: 230, boxH: 455)
            shyCardSpr = makeFittedSubpixelSprite(s, boxW: 468, boxH: 326)
        }
        if let ins = insistentImg {
            insistentCardSpr = makeFittedSubpixelSprite(ins, boxW: 468, boxH: 326)
        }
        if let z = zombieImg {
            zombieCardSpr = makeFittedSubpixelSprite(z, boxW: 468, boxH: 326)
        }

        let sDir = repoDir + "/AppStore/Screenshots/"
        // Crop strictly inside each native macOS window bezel (right edge <= 2694/2880 = 0.9354)
        // so zero pixels of the outer App Store marketing canvas or orbit arc leak into showcase frames.
        shotTonight       = cropRightPanel(loadImage(sDir + "01-gentler-evenings.png"), xFrac: 0.5031, yFrac: 0.1256, wFrac: 0.4323, hFrac: 0.7267)
        shotPersonalities = cropRightPanel(loadImage(sDir + "02-progressive-personalities.png"), xFrac: 0.4882, yFrac: 0.1189, wFrac: 0.4472, hFrac: 0.7617)
        shotSchedules     = cropRightPanel(loadImage(sDir + "03-flexible-schedules.png"), xFrac: 0.4882, yFrac: 0.1211, wFrac: 0.4472, hFrac: 0.7572)
        shotAccessible    = cropRightPanel(loadImage(sDir + "04-accessible-nudges.png"), xFrac: 0.5628, yFrac: 0.1256, wFrac: 0.3726, hFrac: 0.7267)
        shotOneNight      = cropRightPanel(loadImage(sDir + "05-one-night-adjustment.png"), xFrac: 0.4882, yFrac: 0.0617, wFrac: 0.4472, hFrac: 0.8767)
        shotPrivate       = cropRightPanel(loadImage(sDir + "06-free-and-private.png"), xFrac: 0.4882, yFrac: 0.1117, wFrac: 0.4472, hFrac: 0.7767)

        glowBlue   = makeGlowOrbImage(size: 160, color: C_BLUE)
        glowViolet = makeGlowOrbImage(size: 160, color: C_VIOLET)
        glowWarm   = makeGlowOrbImage(size: 160, color: C_WARM)
        glowZombie = makeGlowOrbImage(size: 160, color: C_ZOMBIE)

        starSharp  = makeBokehSprite(size: 28, r: 0.76, g: 0.90, b: 1.00, sharpness: 0.92)
        starMid    = makeBokehSprite(size: 40, r: 0.50, g: 0.78, b: 1.00, sharpness: 0.50)
        starBokeh  = makeBokehSprite(size: 56, r: 0.42, g: 0.56, b: 0.94, sharpness: 0.22)
        starWarm   = makeBokehSprite(size: 36, r: 0.95, g: 0.74, b: 0.48, sharpness: 0.78)

        starSharpSpr = makeSubpixelSprite(starSharp, targetW: 28, targetH: 28)
        starMidSpr   = makeSubpixelSprite(starMid,   targetW: 40, targetH: 40)
        starBokehSpr = makeSubpixelSprite(starBokeh, targetW: 56, targetH: 56)
        starWarmSpr  = makeSubpixelSprite(starWarm,  targetW: 36, targetH: 36)

        bgBasePtr  = makeBgBaseBuffer()
    }

    deinit {
        bgBasePtr?.deallocate()
    }

    private func loadFont(_ path: String) -> CGFont {
        guard let provider = CGDataProvider(filename: path),
              let font = CGFont(provider) else {
            fatalError("Failed to load font: \(path)")
        }
        return font
    }

    private func loadImage(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
            fputs("Warning: missing image \(path)\n", stderr)
            return nil
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private func cropRightPanel(_ img: CGImage?, xFrac: Double, yFrac: Double, wFrac: Double, hFrac: Double) -> CGImage? {
        guard let img = img else { return nil }
        let iw = Double(img.width)
        let ih = Double(img.height)
        let r = CGRect(
            x: floor(iw * xFrac),
            y: floor(ih * yFrac),
            width: floor(iw * wFrac),
            height: floor(ih * hFrac)
        )
        return img.cropping(to: r) ?? img
    }

    func ctFont(_ cgFont: CGFont, size: Double) -> CTFont {
        CTFontCreateWithGraphicsFont(cgFont, CGFloat(size), nil, nil)
    }

    private func makeGlowOrbImage(size: Int, color: RGBA) -> CGImage {
        let c = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        let half = CGFloat(size) * 0.5
        let grad = CGGradient(colorsSpace: colorSpace, colors: [
            color.withAlpha(1.0).cgColor,
            color.withAlpha(0.32).cgColor,
            color.withAlpha(0.0).cgColor
        ] as CFArray, locations: [0.0, 0.44, 1.0])!
        c.drawRadialGradient(grad, startCenter: CGPoint(x: half, y: half), startRadius: 0,
                             endCenter: CGPoint(x: half, y: half), endRadius: half, options: [])
        return c.makeImage()!
    }

    private func makeBokehSprite(size: Int, r: Double, g: Double, b: Double, sharpness: Double) -> CGImage {
        let c = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        let half = CGFloat(size) * 0.5
        let colors: [CGColor]
        let locs: [CGFloat]
        if sharpness > 0.7 {
            colors = [RGBA(0.97, 0.99, 1.0, 0.98).cgColor, RGBA(r, g, b, 0.80).cgColor, RGBA(r, g, b, 0.14).cgColor, RGBA(r, g, b, 0.0).cgColor]
            locs = [0.0, 0.24, 0.56, 1.0]
        } else if sharpness > 0.35 {
            colors = [RGBA(r, g, b, 0.62).cgColor, RGBA(r, g, b, 0.24).cgColor, RGBA(r, g, b, 0.04).cgColor, RGBA(r, g, b, 0.0).cgColor]
            locs = [0.0, 0.42, 0.78, 1.0]
        } else {
            colors = [RGBA(r, g, b, 0.32).cgColor, RGBA(r, g, b, 0.14).cgColor, RGBA(r, g, b, 0.03).cgColor, RGBA(r, g, b, 0.0).cgColor]
            locs = [0.0, 0.56, 0.84, 1.0]
        }
        let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locs)!
        c.drawRadialGradient(grad, startCenter: CGPoint(x: half, y: half), startRadius: 0,
                             endCenter: CGPoint(x: half, y: half), endRadius: half, options: [])
        return c.makeImage()!
    }

    private func makeBgBaseBuffer() -> UnsafeMutableRawPointer {
        let byteCount = W * H * 4
        let ptr = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        let c = CGContext(
            data: ptr, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        // Top-down vertical nocturnal sky gradient matching styles.css
        let bgGrad = CGGradient(colorsSpace: colorSpace, colors: [
            RGBA(hex: 0x07152C).cgColor,
            RGBA(hex: 0x061126).cgColor,
            RGBA(hex: 0x030916).cgColor
        ] as CFArray, locations: [0.0, 0.45, 1.0])!
        c.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: CGFloat(H)), end: CGPoint(x: 0, y: 0), options: [])

        // Subtle atmospheric moonlit & twilight indigo pools (baked statically)
        let moonPool = CGGradient(colorsSpace: colorSpace, colors: [
            RGBA(0.17, 0.45, 0.77, 0.24).cgColor,
            RGBA(0.17, 0.45, 0.77, 0.0).cgColor
        ] as CFArray, locations: [0.0, 1.0])!
        c.drawRadialGradient(moonPool,
                             startCenter: CGPoint(x: Double(W) * 0.78, y: Double(H) * 0.94), startRadius: 0,
                             endCenter: CGPoint(x: Double(W) * 0.78, y: Double(H) * 0.94), endRadius: 680, options: [])

        let violetPool = CGGradient(colorsSpace: colorSpace, colors: [
            RGBA(0.33, 0.20, 0.57, 0.14).cgColor,
            RGBA(0.33, 0.20, 0.57, 0.0).cgColor
        ] as CFArray, locations: [0.0, 1.0])!
        c.drawRadialGradient(violetPool,
                             startCenter: CGPoint(x: Double(W) * 0.08, y: Double(H) * 0.62), startRadius: 0,
                             endCenter: CGPoint(x: Double(W) * 0.08, y: Double(H) * 0.62), endRadius: 620, options: [])

        let vig = CGGradient(colorsSpace: colorSpace, colors: [
            RGBA(0, 0, 0, 0.0).cgColor,
            RGBA(hex: 0x020610, a: 0.44).cgColor
        ] as CFArray, locations: [0.60, 1.0])!
        c.drawRadialGradient(vig,
                             startCenter: CGPoint(x: Double(W) * 0.5, y: Double(H) * 0.5), startRadius: 380,
                             endCenter: CGPoint(x: Double(W) * 0.5, y: Double(H) * 0.5), endRadius: 1220, options: [.drawsAfterEndLocation])
        return ptr
    }
}

// MARK: - CoreGraphics / CoreText Helpers (Top-Left Coordinate System)

func drawText(_ ctx: CGContext, _ text: String, x: Double, y: Double, font: CTFont, color: RGBA,
              tracking: Double = 0, align: Int = 0) -> Double {
    let attrs: [CFString: Any] = [
        kCTFontAttributeName: font,
        kCTForegroundColorAttributeName: color.cgColor,
        kCTKernAttributeName: NSNumber(value: tracking)
    ]
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!)
    let w = Double(CTLineGetBoundsWithOptions(line, []).width)
    var drawX = x
    if align == 1 { drawX -= w * 0.5 }
    else if align == 2 { drawX -= w }
    let ascent = Double(CTFontGetAscent(font))

    ctx.saveGState()
    ctx.translateBy(x: CGFloat(drawX), y: CGFloat(y + ascent))
    ctx.scaleBy(x: 1, y: -1)
    ctx.textMatrix = .identity
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
    return w
}

func drawWrappedText(_ ctx: CGContext, _ text: String, x: Double, y: Double, width: Double,
                     font: CTFont, color: RGBA, lineHeight: Double, tracking: Double = 0, align: Int = 0) -> Double {
    let paragraphs = text.components(separatedBy: "\n")
    var lines: [String] = []
    for para in paragraphs {
        let words = para.split(separator: " ").map(String.init)
        var current = ""
        for w in words {
            let candidate = current.isEmpty ? w : current + " " + w
            let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTKernAttributeName: NSNumber(value: tracking)]
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, candidate as CFString, attrs as CFDictionary)!)
            if Double(CTLineGetBoundsWithOptions(line, []).width) > width && !current.isEmpty {
                lines.append(current)
                current = w
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { lines.append(current) }
    }
    for (i, ln) in lines.enumerated() {
        _ = drawText(ctx, ln, x: x, y: y + Double(i) * lineHeight, font: font, color: color, tracking: tracking, align: align)
    }
    return y + Double(lines.count) * lineHeight
}

func drawSpriteGlow(_ ctx: CGContext, img: CGImage, cx: Double, cy: Double, radius: Double, alpha: Double) {
    guard alpha > 0.004 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    let r = CGRect(x: cx - radius, y: cy - radius, width: radius * 2.0, height: radius * 2.0)
    ctx.translateBy(x: r.minX, y: r.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
    ctx.restoreGState()
}

func drawImageTopLeft(_ ctx: CGContext, _ img: CGImage, rect: CGRect, cornerRadius: Double = 0, alpha: Double = 1.0) {
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    if cornerRadius > 0 {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: CGFloat(cornerRadius), cornerHeight: CGFloat(cornerRadius), transform: nil))
        ctx.clip()
    }
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}

func drawImageAspectFitTransparent(_ ctx: CGContext, _ img: CGImage, rect: CGRect, alpha: Double = 1.0, alignBottom: Bool = false) {
    let iw = Double(img.width)
    let ih = Double(img.height)
    guard iw > 0 && ih > 0 else { return }
    let rw = Double(rect.width)
    let rh = Double(rect.height)
    let scale = min(rw / iw, rh / ih)
    let dw = iw * scale
    let dh = ih * scale
    let dx = Double(rect.minX) + (rw - dw) * 0.5
    let dy = alignBottom ? (Double(rect.maxY) - dh) : (Double(rect.minY) + (rh - dh) * 0.5)
    drawImageTopLeft(ctx, img, rect: CGRect(x: dx, y: dy, width: dw, height: dh), alpha: alpha)
}

func drawImageAspectFitCard(_ ctx: CGContext, _ img: CGImage, rect: CGRect, cornerRadius: Double = 14, alpha: Double = 1.0, bg: RGBA = RGBA(hex: 0x061022)) {
    let iw = Double(img.width)
    let ih = Double(img.height)
    guard iw > 0 && ih > 0 else { return }
    let rw = Double(rect.width)
    let rh = Double(rect.height)
    let scale = min(rw / iw, rh / ih)
    let dw = iw * scale
    let dh = ih * scale
    let dx = Double(rect.minX) + (rw - dw) * 0.5
    let dy = Double(rect.minY) + (rh - dh) * 0.5

    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    if cornerRadius > 0 {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: CGFloat(cornerRadius), cornerHeight: CGFloat(cornerRadius), transform: nil))
        ctx.clip()
    } else {
        ctx.clip(to: rect)
    }
    ctx.setFillColor(bg.cgColor)
    ctx.fill(rect)
    ctx.translateBy(x: CGFloat(dx), y: CGFloat(dy + dh))
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: dw, height: dh))
    ctx.restoreGState()
}

func roundedRectPath(_ rect: CGRect, radius: Double) -> CGPath {
    let r = min(radius, Double(min(rect.width, rect.height)) * 0.5)
    return CGPath(roundedRect: rect, cornerWidth: CGFloat(r), cornerHeight: CGFloat(r), transform: nil)
}

func fillRoundedRect(_ ctx: CGContext, _ rect: CGRect, radius: Double, fill: RGBA,
                     stroke: RGBA? = nil, lineWidth: Double = 1.0) {
    let path = roundedRectPath(rect, radius: radius)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setFillColor(fill.cgColor)
    ctx.fillPath()
    if let st = stroke {
        ctx.addPath(path)
        ctx.setStrokeColor(st.cgColor)
        ctx.setLineWidth(CGFloat(lineWidth))
        ctx.strokePath()
    }
    ctx.restoreGState()
}

func drawGlassCard(_ ctx: CGContext, rect: CGRect, radius: Double = 22, alpha: Double = 1.0,
                   accentBorder: RGBA = C_LINE_STRONG, tintTop: RGBA? = nil) {
    guard alpha > 0.005 else { return }
    let ir = rect
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    let path = roundedRectPath(ir, radius: radius)

    // Soft deterministic multi-layer ambient shadow (no CGShadow blur buffer artifacts)
    let s1 = ir.insetBy(dx: -10, dy: -8).offsetBy(dx: 0, dy: 12)
    ctx.addPath(roundedRectPath(s1, radius: radius + 10))
    ctx.setFillColor(RGBA(0, 0, 0, 0.22).cgColor)
    ctx.fillPath()
    let s2 = ir.insetBy(dx: -4, dy: -3).offsetBy(dx: 0, dy: 6)
    ctx.addPath(roundedRectPath(s2, radius: radius + 4))
    ctx.setFillColor(RGBA(0, 0, 0, 0.32).cgColor)
    ctx.fillPath()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let topC = tintTop ?? C_GLASS_TOP
    let botC = C_GLASS_BOT
    let grad = CGGradient(colorsSpace: colorSpace, colors: [topC.cgColor, botC.cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: ir.minX, y: ir.minY), end: CGPoint(x: ir.maxX, y: ir.maxY), options: [])

    // Subtle top moonlit rim sheen
    let sheen = CGGradient(colorsSpace: colorSpace, colors: [
        accentBorder.withAlpha(0.0).cgColor,
        accentBorder.withAlpha(0.55).cgColor,
        accentBorder.withAlpha(0.0).cgColor
    ] as CFArray, locations: [0.0, 0.5, 1.0])!
    ctx.saveGState()
    ctx.clip(to: CGRect(x: ir.minX, y: ir.minY, width: ir.width, height: 2.0))
    ctx.drawLinearGradient(sheen, start: CGPoint(x: ir.minX, y: ir.minY), end: CGPoint(x: ir.maxX, y: ir.minY), options: [])
    ctx.restoreGState()
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setStrokeColor(accentBorder.cgColor)
    ctx.setLineWidth(1.25)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawPill(_ ctx: CGContext, text: String, x: Double, y: Double, font: CTFont,
              color: RGBA, bg: RGBA, border: RGBA, padX: Double = 16, padY: Double = 8, alpha: Double = 1.0, dotColor: RGBA? = nil) -> Double {
    let attrs: [CFString: Any] = [kCTFontAttributeName: font]
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!)
    let tw = Double(CTLineGetBoundsWithOptions(line, []).width)
    let th = Double(CTFontGetAscent(font) + CTFontGetDescent(font))
    let dotExtra = dotColor != nil ? 16.0 : 0.0
    let rect = CGRect(x: x, y: y, width: tw + padX * 2 + dotExtra, height: th + padY * 2)
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    fillRoundedRect(ctx, rect, radius: Double(rect.height) * 0.5, fill: bg, stroke: border, lineWidth: 1.2)
    if let dc = dotColor {
        ctx.setFillColor(dc.cgColor)
        ctx.fillEllipse(in: CGRect(x: x + padX, y: y + Double(rect.height) * 0.5 - 3.5, width: 7, height: 7))
    }
    _ = drawText(ctx, text, x: x + padX + dotExtra, y: y + padY - 1, font: font, color: color)
    ctx.restoreGState()
    return Double(rect.width)
}

func drawCrescentMoon(_ ctx: CGContext, cx: Double, cy: Double, radius: Double, color: RGBA, alpha: Double = 1.0) {
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    ctx.translateBy(x: CGFloat(cx), y: CGFloat(cy))
    let p = CGMutablePath()
    let r = CGFloat(radius)
    p.addArc(center: .zero, radius: r, startAngle: CGFloat(0.28 * Double.pi), endAngle: CGFloat(1.72 * Double.pi), clockwise: false)
    p.addArc(center: CGPoint(x: r * 0.42, y: -r * 0.08), radius: r * 0.76, startAngle: CGFloat(1.56 * Double.pi), endAngle: CGFloat(0.44 * Double.pi), clockwise: true)
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(color.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

func drawShowcaseFrame(_ ctx: CGContext, img: CGImage?, rect: CGRect, title: String, badge: String? = nil,
                       assets: Assets, alpha: Double, accent: RGBA = C_BLUE) {
    guard alpha > 0.008 else { return }
    drawGlassCard(ctx, rect: rect, radius: 24, alpha: alpha, accentBorder: accent.withAlpha(0.32))
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    let barH: Double = 40
    let dx = Double(rect.minX) + 20
    let dy = Double(rect.minY) + 20
    let dotCols = [RGBA(hex: 0xFF6B6B, a: 0.45), RGBA(hex: 0xF2B375, a: 0.45), RGBA(hex: 0xA6E2BE, a: 0.45)]
    for i in 0..<3 {
        ctx.setFillColor(dotCols[i].cgColor)
        ctx.fillEllipse(in: CGRect(x: dx + Double(i) * 16, y: dy - 4.5, width: 9, height: 9))
    }
    _ = drawText(ctx, title, x: Double(rect.minX) + 80, y: Double(rect.minY) + 12,
                 font: assets.ctFont(assets.bodyMed, size: 13.5), color: C_MUTED)
    if let badge = badge, !badge.isEmpty {
        _ = drawText(ctx, badge, x: Double(rect.maxX) - 20, y: Double(rect.minY) + 12,
                     font: assets.ctFont(assets.bodyMed, size: 13), color: accent, align: 2)
    }

    ctx.setStrokeColor(C_LINE.cgColor)
    ctx.setLineWidth(1.0)
    ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + CGFloat(barH)))
    ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + CGFloat(barH)))
    ctx.strokePath()

    let imgRect = CGRect(x: rect.minX + 8, y: rect.minY + CGFloat(barH) + 6, width: rect.width - 16, height: rect.height - CGFloat(barH) - 14)
    if let image = img {
        drawImageAspectFitCard(ctx, image, rect: imgRect, cornerRadius: 16, alpha: 1.0, bg: RGBA(hex: 0x071326))
    }
    ctx.restoreGState()
}

func drawGradientRule(_ ctx: CGContext, x: Double, y: Double, width: Double, left: RGBA = C_BLUE, right: RGBA = C_BLUE_BRIGHT, alpha: Double = 1.0) {
    guard alpha > 0.005 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp01(alpha)))
    let grad = CGGradient(colorsSpace: colorSpace, colors: [left.cgColor, right.cgColor] as CFArray, locations: [0, 1])!
    ctx.clip(to: CGRect(x: x, y: y, width: width, height: 3.0))
    ctx.drawLinearGradient(grad, start: CGPoint(x: x, y: y), end: CGPoint(x: x + width, y: y), options: [])
    ctx.restoreGState()
}

// MARK: - Continuous Midnight Starlight & 3D Silk-Ribbon Backdrop

final class NocturnalBackdrop {
    let cols = 52
    let rows = 26
    var px: [Double]
    var py: [Double]
    var pa: [Double]
    var pr: [Double]

    // Deterministic gentle night-sky stars
    struct Star { let x: Double; let y: Double; let r: Double; let phase: Double; let speed: Double; let warm: Bool }
    var stars: [Star] = []

    init() {
        let n = cols * rows
        px = [Double](repeating: 0, count: n)
        py = [Double](repeating: 0, count: n)
        pa = [Double](repeating: 0, count: n)
        pr = [Double](repeating: 0, count: n)

        // LCG deterministic stars across upper sky
        var seed: UInt64 = 0xBEDD7B07
        for _ in 0..<64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let fx = Double((seed >> 16) & 0xFFFF) / 65535.0
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let fy = Double((seed >> 16) & 0xFFFF) / 65535.0
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let fr = Double((seed >> 16) & 0xFFFF) / 65535.0
            let sx = 90.0 + fx * (Double(W) - 180.0)
            let sy = 50.0 + fy * (Double(H) * 0.62)
            stars.append(Star(x: sx, y: sy, r: 1.2 + fr * 2.1, phase: fx * 6.28, speed: 0.7 + fy * 1.1, warm: fr > 0.82))
        }
    }

    func draw(_ ctx: CGContext, t: Double, assets: Assets) {
        // Fast byte-exact copy of pre-rendered nocturnal sky & vignette
        if let dst = ctx.data {
            memcpy(dst, assets.bgBasePtr, W * H * 4)
        }

        // Twinkling night sky stars
        for st in stars {
            let tw = 0.30 + 0.55 * (0.5 + 0.5 * sin(t * st.speed + st.phase))
            let col = st.warm ? C_WARM.withAlpha(tw * 0.85) : C_BLUE_BRIGHT.withAlpha(tw * 0.85)
            ctx.setFillColor(col.cgColor)
            ctx.fillEllipse(in: CGRect(x: st.x - st.r, y: st.y - st.r, width: st.r * 2.0, height: st.r * 2.0))
        }

        // Calm nocturnal 3D silk-ribbon wave in lower background
        let cx = Double(W) * 0.50
        let cy = Double(H) * 0.62
        let fov = 1100.0
        let pitch = 0.34
        let prominence = (t < 22.0 || t > 170.0) ? 1.0 : 0.58

        for r in 0..<rows {
            let v = Double(r) / Double(rows - 1)
            let zBase = 2.2 + v * 9.8
            for c in 0..<cols {
                let idx = r * cols + c
                let u = (Double(c) / Double(cols - 1) - 0.5) * 2.0
                let xW = u * 11.4
                let wave = sin(xW * 0.52 + t * 0.42 + v * 3.4) * 0.44
                         + cos(xW * 0.28 - t * 0.30 + v * 2.2) * 0.30
                let yW = 1.85 + wave
                let yRot = yW * cos(pitch) - zBase * sin(pitch) * 0.12
                let zRot = zBase + yW * sin(pitch) * 0.15
                let s = fov / (zRot * 3.85)
                px[idx] = cx + xW * s
                py[idx] = cy + yRot * s * 0.84
                pa[idx] = sin(v * Double.pi) * (1.0 - abs(u) * 0.46) * prominence
                pr[idx] = max(1.8, (1.0 - v * 0.60) * 6.8)
            }
        }

        // Delicate moonlit silk contour lines
        ctx.saveGState()
        ctx.setLineWidth(0.95)
        for r in stride(from: 2, to: rows - 1, by: 3) {
            let rowAlpha = sin(Double(r) / Double(rows - 1) * Double.pi) * 0.115 * prominence
            ctx.setStrokeColor(C_BLUE.withAlpha(rowAlpha).cgColor)
            let base = r * cols
            ctx.move(to: CGPoint(x: px[base], y: py[base]))
            for c in 1..<cols {
                ctx.addLine(to: CGPoint(x: px[base + c], y: py[base + c]))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Luminous starlight bokeh nodes with smooth horizontal edge falloff and sub-pixel bilinear blitting
        for r in 0..<rows {
            for c in 0..<cols {
                let idx = r * cols + c
                let x = px[idx]; let y = py[idx]
                if x < -40 || x > Double(W) + 40 || y < -40 || y > Double(H) + 40 { continue }
                let edgeFade = smoothstep(0.0, 120.0, x) * smoothstep(Double(W), Double(W) - 120.0, x)
                let a = pa[idx] * edgeFade * 0.92
                if a < 0.035 { continue }
                let isWarm = ((c * 13 + r * 19) % 17 == 0)
                let spr = isWarm ? assets.starWarmSpr! : (r < 10 ? assets.starSharpSpr! : (r < 20 ? assets.starMidSpr! : assets.starBokehSpr!))
                let sz = pr[idx] * (isWarm ? 1.35 : 1.0)
                blitBokehSubpixel(ctx, sprite: spr, cx: x, cy: y, radius: sz, alpha: a)
            }
        }
    }
}

// MARK: - Subtle Persistent Frame Chrome

func drawChrome(_ ctx: CGContext, t: Double, assets: Assets, showProgressBar: Bool = true) {
    // Minimal top-left brand whisper (quiet after opening)
    let brandA = t < 20.0 ? smoothstep(0.4, 1.4, t) * 0.75 : (t > T08_START - 1.2 ? (1.0 - smoothstep(T08_START - 1.2, T08_START, t)) * 0.65 : 0.65)
    if brandA > 0.02 {
        ctx.saveGState()
        ctx.setAlpha(CGFloat(brandA))
        drawCrescentMoon(ctx, cx: 92, cy: 52, radius: 11, color: C_BLUE_BRIGHT)
        _ = drawText(ctx, "Beddy Butler", x: 112, y: 42, font: assets.ctFont(assets.displayMed, size: 16), color: C_MUTED, tracking: -0.2)
        ctx.restoreGState()
    }

    if showProgressBar {
        // Minimalist bottom progress hairline (flush at very bottom, well clear of captions)
        let prog = clamp01(t / TOTAL_DUR)
        ctx.setFillColor(RGBA(1, 1, 1, 0.07).cgColor)
        ctx.fill(CGRect(x: 0, y: Double(H) - 4.0, width: Double(W), height: 4.0))
        drawGradientRule(ctx, x: 0, y: Double(H) - 4.0, width: Double(W) * prog, left: C_BLUE, right: C_BLUE_BRIGHT, alpha: 0.75)
    }
}

// MARK: - Chapter 01: Opening Film Title & 2016 -> 2026 Revival (0.00 - 25.13s)
// Intentionally distinct from the website Hero directly above the player:
// opens with a centered nocturnal title sequence, live macOS menu bar preview,
// three-butler ensemble framing, and the 2016 -> 2026 decade revival arc.

func renderScene01(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T01_START, T01_END)
    guard a > 0.005 else { return }

    let lt = t - T01_START
    let cx = Double(W) * 0.5

    // Centered film title (distinct from website hero copy)
    let p1 = ramp(lt, 0.6, 1.0)
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p1))
    _ = drawText(
        ctx, "Ten years later, the Butler returns.",
        x: cx, y: 120 + (1 - p1) * 16,
        font: assets.ctFont(assets.displayBold, size: 64), color: C_INK, tracking: -1.5, align: 1
    )
    ctx.restoreGState()

    let p2 = ramp(lt, 1.8, 0.9)
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p2))
    _ = drawText(
        ctx, "Helping night owls end the evening with grace, lovingly rebuilt for today's Macs.",
        x: cx, y: 204 + (1 - p2) * 10,
        font: assets.ctFont(assets.bodyReg, size: 24), color: C_MUTED, align: 1
    )
    ctx.restoreGState()

    // Centerpiece showcase stage: Shy, Insistent, Zombie flanking the live Tonight UI preview
    let pStage = ramp(lt, 1.4, 1.0)
    let stageRect = CGRect(x: 156, y: 282 + (1 - pStage) * 16, width: 1608, height: 430)
    drawGlassCard(ctx, rect: stageRect, radius: 28, alpha: a * pStage, accentBorder: C_BLUE.withAlpha(0.26), tintTop: RGBA(hex: 0x0E1F3D, a: 0.86))

    // Subtle atmospheric glows behind the three characters
    drawSpriteGlow(ctx, img: assets.glowBlue,   cx: 380,  cy: 510, radius: 190, alpha: a * pStage * 0.22)
    drawSpriteGlow(ctx, img: assets.glowViolet, cx: 700,  cy: 510, radius: 190, alpha: a * pStage * 0.18)
    drawSpriteGlow(ctx, img: assets.glowZombie, cx: 1020, cy: 510, radius: 190, alpha: a * pStage * 0.20)

    // Three painted butlers swaying smoothly on the left-center stage
    let ensemble: [(SubpixelSprite?, Double, String, RGBA)] = [
        (assets.shyCardSpr,       380,  "Shy",       C_BLUE_BRIGHT),
        (assets.insistentCardSpr, 700,  "Insistent", C_VIOLET),
        (assets.zombieCardSpr,    1020, "Zombie",    C_ZOMBIE)
    ]
    for (idx, item) in ensemble.enumerated() {
        let pe = ramp(lt, 1.8 + Double(idx) * 0.45, 0.9)
        guard pe > 0.01, let spr = item.0 else { continue }
        let sway = sin(t * (1.35 + Double(idx) * 0.18) + Double(idx) * 1.4) * 4.5
        let sx = item.1 - Double(spr.drawW) * 0.5
        let sy = Double(stageRect.minY) + 356.0 - Double(spr.drawH) + sway
        blitSubpixel(ctx, sprite: spr, x: sx, y: sy, alpha: a * pe)
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pe))
        _ = drawText(ctx, item.2, x: item.1, y: Double(stageRect.minY) + 372.0,
                     font: assets.ctFont(assets.bodySemi, size: 17), color: item.3, align: 1)
        ctx.restoreGState()
    }

    // Vertical hairline divider inside showcase stage
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * pStage))
    ctx.setStrokeColor(C_LINE.cgColor); ctx.setLineWidth(1.0)
    ctx.move(to: CGPoint(x: 1206, y: stageRect.minY + 34))
    ctx.addLine(to: CGPoint(x: 1206, y: stageRect.maxY - 34))
    ctx.strokePath()
    ctx.restoreGState()

    // Right side of showcase: real Tonight UI card snapshot
    let pUi = ramp(lt, 2.4, 0.95)
    if pUi > 0.01, let tonightImg = assets.shotTonight {
        let uiRect = CGRect(x: 1246, y: Double(stageRect.minY) + 26 + (1 - pUi) * 10, width: 480, height: 378)
        drawImageAspectFitCard(ctx, tonightImg, rect: uiRect, cornerRadius: 18, alpha: a * pUi, bg: RGBA(hex: 0x071326))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pUi))
        ctx.addPath(roundedRectPath(uiRect, radius: 18))
        ctx.setStrokeColor(C_BLUE.withAlpha(0.28).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Bottom horizontal 2016 -> 2026 decade revival bar (syncs at lt ~ 9.5s)
    let p3 = ramp(lt, 9.2, 1.0)
    if p3 > 0.01 {
        let cardRect = CGRect(x: 156, y: 746 + (1 - p3) * 14, width: 1608, height: 146)
        drawGlassCard(ctx, rect: cardRect, radius: 22, alpha: a * p3, accentBorder: C_BLUE.withAlpha(0.28))

        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p3))
        _ = drawText(ctx, "2016", x: 196, y: Double(cardRect.minY) + 28, font: assets.ctFont(assets.displayBold, size: 34), color: C_MUTED, tracking: -0.5)
        _ = drawText(ctx, "2026", x: 1018, y: Double(cardRect.minY) + 28, font: assets.ctFont(assets.displayBold, size: 34), color: C_BLUE_BRIGHT, tracking: -0.5, align: 2)

        let barX = 304.0
        let barW = 610.0
        let barY = Double(cardRect.minY) + 49
        fillRoundedRect(ctx, CGRect(x: barX, y: barY, width: barW, height: 6), radius: 3, fill: RGBA(1, 1, 1, 0.10))
        let fillFrac = ramp(lt, 10.0, 2.8)
        if fillFrac > 0.01 {
            drawGradientRule(ctx, x: barX, y: barY + 1.5, width: barW * fillFrac, left: C_BLUE, right: C_BLUE_BRIGHT, alpha: 1.0)
            let beadX = barX + barW * fillFrac
            drawSpriteGlow(ctx, img: assets.glowBlue, cx: beadX, cy: barY + 3, radius: 22, alpha: 0.65)
            ctx.setFillColor(C_INK.cgColor)
            ctx.fillEllipse(in: CGRect(x: beadX - 5, y: barY - 2, width: 10, height: 10))
        }
        _ = drawText(ctx, "Classic character & voices preserved, rebuilt cleanly for modern macOS", x: 196, y: Double(cardRect.minY) + 86, font: assets.ctFont(assets.bodyReg, size: 17.5), color: C_MUTED)

        // Three assurance chips aligned on right
        let chips = ["3 classic voices", "macOS 13+", "Private & free"]
        var cx2 = 1138.0
        let chipY = Double(cardRect.minY) + 52
        for (i, label) in chips.enumerated() {
            let ca = ramp(lt, 11.8 + Double(i) * 0.45, 0.6)
            let w = drawPill(ctx, text: label, x: cx2, y: chipY, font: assets.ctFont(assets.bodyMed, size: 15),
                             color: C_INK, bg: RGBA(1, 1, 1, 0.06), border: C_LINE_STRONG, padX: 16, padY: 9, alpha: ca)
            cx2 += w + 12
        }
        ctx.restoreGState()
    }
}

// MARK: - Chapter 02: Quietly in Your Menu Bar (25.13 - 45.16s)

func renderScene02(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T02_START, T02_END)
    guard a > 0.005 else { return }
    let lt = t - T02_START
    let leftX = 112.0

    let p1 = ramp(lt, 0.4, 0.85)
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p1))
    _ = drawWrappedText(ctx, "Always near.\nNever in the way.", x: leftX, y: 148 + (1 - p1) * 14, width: 660,
                        font: assets.ctFont(assets.displayBold, size: 60), color: C_INK, lineHeight: 68, tracking: -1.4)
    _ = drawWrappedText(ctx, "Beddy Butler stays out of sight in the macOS menu bar until your bedtime hour approaches.",
                        x: leftX, y: 304, width: 620, font: assets.ctFont(assets.bodyReg, size: 22), color: C_MUTED, lineHeight: 33)
    ctx.restoreGState()

    // Three staggered feature rows synced to left-click, quick actions, right-click
    let items: [(Double, String, String, RGBA)] = [
        (3.8, "Left click: Tonight card", "Next nudge time, active personality, schedule progress, and pause state in one compact glance.", C_BLUE),
        (9.0, "Immediate Tonight actions", "Hear a voice sample, snooze, pause for tonight, or wrap up the evening in one click.", C_VIOLET),
        (14.2, "Right click: full command menu", "Every command stays ready without adding a single Dock icon or desktop clutter.", C_SUCCESS)
    ]
    for (i, item) in items.enumerated() {
        let pi = ramp(lt, item.0, 0.85)
        if pi <= 0.01 { continue }
        let ry = 432.0 + Double(i) * 136.0 + (1 - pi) * 14
        let card = CGRect(x: leftX, y: ry, width: 660, height: 116)
        drawGlassCard(ctx, rect: card, radius: 18, alpha: a * pi, accentBorder: item.3.withAlpha(0.30))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pi))
        _ = drawText(ctx, item.1, x: leftX + 28, y: ry + 20, font: assets.ctFont(assets.bodySemi, size: 21), color: C_INK)
        _ = drawWrappedText(ctx, item.2, x: leftX + 28, y: ry + 52, width: 604, font: assets.ctFont(assets.bodyReg, size: 16), color: C_MUTED, lineHeight: 23)
        ctx.restoreGState()
    }

    // Right stage: animated macOS menu bar + real Tonight popover screenshot
    let pr = ramp(lt, 0.8, 0.95)
    let stageX = 860.0
    let stageW = 948.0

    // Simulated macOS menu bar strip
    let mbRect = CGRect(x: stageX, y: 122, width: stageW, height: 44)
    drawGlassCard(ctx, rect: mbRect, radius: 14, alpha: a * pr, accentBorder: C_LINE_STRONG, tintTop: RGBA(hex: 0x0D1B34, a: 0.94))
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * pr))
    ctx.setFillColor(C_INK.withAlpha(0.85).cgColor)
    ctx.fillEllipse(in: CGRect(x: stageX + 20, y: 138, width: 12, height: 12))
    _ = drawText(ctx, "Beddy Butler", x: stageX + 46, y: 135, font: assets.ctFont(assets.bodySemi, size: 14.5), color: C_INK)
    _ = drawText(ctx, "21:34", x: stageX + stageW - 22, y: 135, font: assets.ctFont(assets.monoMed, size: 14.5), color: C_INK, align: 2)
    // Highlighted moon menu bar item (steady macOS active highlight)
    let moonPill = CGRect(x: stageX + stageW - 140, y: 129, width: 52, height: 30)
    fillRoundedRect(ctx, moonPill, radius: 9, fill: C_BLUE.withAlpha(0.24), stroke: C_BLUE_BRIGHT.withAlpha(0.55), lineWidth: 1.2)
    drawCrescentMoon(ctx, cx: Double(moonPill.midX), cy: Double(moonPill.midY), radius: 8.5, color: C_BLUE_BRIGHT)
    ctx.restoreGState()

    // Real Tonight UI showcase below menu bar
    let winRect = CGRect(x: stageX + 200, y: 186 + (1 - pr) * 14, width: 748, height: 730)
    drawShowcaseFrame(ctx, img: assets.shotTonight, rect: winRect, title: "Beddy Butler · Tonight", assets: assets, alpha: a * pr, accent: C_BLUE)

    // Friendly Shy Butler character standing beside the popover (sub-pixel smooth bob)
    if let shySpr = assets.shySideSpr {
        let pc = ramp(lt, 2.2, 1.0)
        let bob = sin(t * 1.6) * 5.0
        drawSpriteGlow(ctx, img: assets.glowBlue, cx: stageX + 106, cy: 710, radius: 190, alpha: a * pc * 0.25)
        let sx = (stageX - 18.0) + (230.0 - Double(shySpr.drawW)) * 0.5
        let sy = (458.0 + bob) + (455.0 - Double(shySpr.drawH))
        blitSubpixel(ctx, sprite: shySpr, x: sx, y: sy, alpha: a * pc)
    }
}

// MARK: - Chapter 03: Three Personalities & Progressive Mode (45.16 - 88.19s)

func renderScene03(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T03_START, T03_END)
    guard a > 0.005 else { return }
    let lt = t - T03_START

    let p0 = ramp(lt, 0.3, 0.8)

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p0))
    _ = drawText(ctx, "How firmly may he insist?", x: 112, y: 116, font: assets.ctFont(assets.displayBold, size: 52), color: C_INK, tracking: -1.2)
    _ = drawText(ctx, "Shy, Insistent, Zombie, or Progressive mode that escalates automatically.", x: 1808, y: 138,
                 font: assets.ctFont(assets.bodyReg, size: 20), color: C_MUTED, align: 2)
    ctx.restoreGState()

    // Spotlight timeline synced to exact narration beats:
    // Shy: lt 4..10s, Insistent: lt 10..15s, Zombie: lt 15..22s, Progressive: lt 22..31s, Audio stats: lt 29..39s
    let sShy = smoothstep(3.5, 4.6, lt) * (1.0 - smoothstep(9.2, 10.2, lt)) + smoothstep(20.5, 22.0, lt) * 0.45
    let sIns = smoothstep(9.2, 10.4, lt) * (1.0 - smoothstep(14.0, 15.2, lt)) + smoothstep(22.2, 23.8, lt) * 0.60
    let sZom = smoothstep(14.2, 15.4, lt) * (1.0 - smoothstep(20.0, 21.2, lt)) + smoothstep(24.0, 25.8, lt) * 0.75

    struct PersonaSpec {
        let name: String
        let desc: String
        let accent: RGBA
        let glow: CGImage
        let spr: SubpixelSprite?
        let spot: Double
        let appearAt: Double
    }
    let specs = [
        PersonaSpec(name: "Shy", desc: "Soft, discreet, courteous encouragement for those who only need a quiet nudge.", accent: C_BLUE, glow: assets.glowBlue, spr: assets.shyCardSpr, spot: sShy, appearAt: 1.0),
        PersonaSpec(name: "Insistent", desc: "Clearer, firmer reminders when politeness alone is not getting through.", accent: C_VIOLET, glow: assets.glowViolet, spr: assets.insistentCardSpr, spot: sIns, appearAt: 1.5),
        PersonaSpec(name: "Zombie", desc: "A theatrical undead forewarning of how tomorrow feels when you stay up far too late.", accent: C_ZOMBIE, glow: assets.glowZombie, spr: assets.zombieCardSpr, spot: sZom, appearAt: 2.0)
    ]

    let cardW = 540.0
    let cardH = 528.0
    let gap = 38.0
    let startX = 112.0
    let cardY = 200.0

    for (i, sp) in specs.enumerated() {
        let pi = ramp(lt, sp.appearAt, 0.9)
        if pi <= 0.01 { continue }
        let cx = startX + Double(i) * (cardW + gap)
        let lift = clamp01(sp.spot) * 10.0
        let rect = CGRect(x: cx, y: cardY - lift + (1 - pi) * 16, width: cardW, height: cardH)

        let borderAlpha = 0.22 + clamp01(sp.spot) * 0.56
        drawGlassCard(ctx, rect: rect, radius: 26, alpha: a * pi, accentBorder: sp.accent.withAlpha(borderAlpha),
                      tintTop: sp.accent.withAlpha(0.08 + clamp01(sp.spot) * 0.08))

        // Character aura + gently breathing painted artwork
        let artRect = CGRect(x: cx + 36, y: Double(rect.minY) + 22, width: cardW - 72, height: 326)
        drawSpriteGlow(ctx, img: sp.glow, cx: Double(artRect.midX), cy: Double(artRect.midY) + 12, radius: 170 + clamp01(sp.spot) * 35, alpha: a * pi * (0.16 + clamp01(sp.spot) * 0.28))

        if let charSpr = sp.spr {
            let sway = sin(t * (1.45 + Double(i) * 0.22) + Double(i) * 1.7) * (3.5 + clamp01(sp.spot) * 3.0)
            let sx = Double(artRect.minX) + (Double(artRect.width) - Double(charSpr.drawW)) * 0.5
            let sy = Double(artRect.maxY) - Double(charSpr.drawH) + sway
            blitSubpixel(ctx, sprite: charSpr, x: sx, y: sy, alpha: a * pi)
        }

        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pi))
        _ = drawText(ctx, sp.name, x: cx + 30, y: Double(rect.minY) + 368, font: assets.ctFont(assets.displayBold, size: 34), color: C_INK, tracking: -0.6)
        _ = drawWrappedText(ctx, sp.desc, x: cx + 30, y: Double(rect.minY) + 418, width: cardW - 60, font: assets.ctFont(assets.bodyReg, size: 17), color: C_MUTED, lineHeight: 24)
        ctx.restoreGState()
    }

    // Bottom Progressive Mode & 91->86 Audio Stewardship bar
    let pProg = ramp(lt, 19.6, 0.9)
    if pProg > 0.01 {
        let barRect = CGRect(x: 112, y: 766 + (1 - pProg) * 14, width: 1696, height: 150)
        drawGlassCard(ctx, rect: barRect, radius: 22, alpha: a * pProg, accentBorder: C_BLUE.withAlpha(0.28))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pProg))

        // Left half: Progressive mode escalation
        _ = drawText(ctx, "Progressive mode · Resets each evening", x: 146, y: Double(barRect.minY) + 22, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_BLUE_BRIGHT)
        let escFill = ramp(lt, 20.5, 5.2)
        let segW = 240.0
        let segY = Double(barRect.minY) + 60
        let segColors = [C_BLUE, C_VIOLET, C_ZOMBIE]
        let segLabels = ["1. Shy", "2. Insistent", "3. Zombie"]
        for s in 0..<3 {
            let sx = 146.0 + Double(s) * (segW + 18.0)
            let localFill = clamp01(escFill * 3.0 - Double(s))
            fillRoundedRect(ctx, CGRect(x: sx, y: segY, width: segW, height: 12), radius: 6, fill: RGBA(1, 1, 1, 0.09))
            if localFill > 0.01 {
                fillRoundedRect(ctx, CGRect(x: sx, y: segY, width: segW * localFill, height: 12), radius: 6, fill: segColors[s])
            }
            _ = drawText(ctx, segLabels[s], x: sx, y: segY + 24, font: assets.ctFont(assets.bodyMed, size: 16), color: localFill > 0.2 ? C_INK : C_FAINT)
        }

        // Divider
        ctx.setStrokeColor(C_LINE.cgColor); ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: 960, y: barRect.minY + 24)); ctx.addLine(to: CGPoint(x: 960, y: barRect.maxY - 24)); ctx.strokePath()

        // Right half: Restored audio library metrics (syncs at lt ~ 26s)
        let pAud = ramp(lt, 26.2, 0.9)
        ctx.setAlpha(CGFloat(a * pProg * (0.35 + 0.65 * pAud)))
        _ = drawText(ctx, "Restored voice library", x: 998, y: Double(barRect.minY) + 22, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_WARM)
        let stats: [(String, String, RGBA)] = [
            ("91", "Original recordings", C_BLUE_BRIGHT),
            ("86", "Balanced voice clips", C_VIOLET),
            ("< 10s", "Brief Zombie nudges", C_ZOMBIE)
        ]
        for (idx, st) in stats.enumerated() {
            let sx = 998.0 + Double(idx) * 268.0
            _ = drawText(ctx, st.0, x: sx, y: Double(barRect.minY) + 54, font: assets.ctFont(assets.displayBold, size: 38), color: st.2, tracking: -0.8)
            _ = drawText(ctx, st.1, x: sx, y: Double(barRect.minY) + 102, font: assets.ctFont(assets.bodyReg, size: 15.5), color: C_MUTED)
        }
        ctx.restoreGState()
    }
}

// MARK: - Chapter 04: Flexible Schedules for Real Lives (88.19 - 113.80s)

func renderScene04(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T04_START, T04_END)
    guard a > 0.005 else { return }
    let lt = t - T04_START
    let leftX = 112.0

    let p0 = ramp(lt, 0.3, 0.8)

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p0))
    _ = drawWrappedText(ctx, "Your week does not have to fit a rigid template.", x: leftX, y: 122, width: 780,
                        font: assets.ctFont(assets.displayBold, size: 50), color: C_INK, lineHeight: 58, tracking: -1.1)
    ctx.restoreGState()

    // Widget 1: Dual named schedules weekday picker (lt 3.5s)
    let p1 = ramp(lt, 2.5, 0.9)
    if p1 > 0.01 {
        let card1 = CGRect(x: leftX, y: 278 + (1 - p1) * 14, width: 760, height: 176)
        drawGlassCard(ctx, rect: card1, radius: 20, alpha: a * p1, accentBorder: C_BLUE.withAlpha(0.28))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p1))
        _ = drawText(ctx, "Two independent named schedules", x: leftX + 28, y: Double(card1.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_BLUE_BRIGHT)
        let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        // Regular = M,T,W,T,Sun (blue); Observance = Fri (warm); Sat = off
        let dayKind = [1, 1, 1, 1, 2, 0, 1]
        for (i, d) in days.enumerated() {
            let dx = leftX + 28 + Double(i) * 101.0
            let dy = Double(card1.minY) + 60
            let k = dayKind[i]
            let fill = k == 1 ? C_BLUE.withAlpha(0.22) : (k == 2 ? C_WARM.withAlpha(0.24) : RGBA(1, 1, 1, 0.04))
            let stroke = k == 1 ? C_BLUE.withAlpha(0.65) : (k == 2 ? C_WARM.withAlpha(0.75) : C_LINE)
            let tc = k == 1 ? C_BLUE_BRIGHT : (k == 2 ? C_WARM : C_FAINT)
            fillRoundedRect(ctx, CGRect(x: dx, y: dy, width: 88, height: 54), radius: 14, fill: fill, stroke: stroke, lineWidth: 1.25)
            _ = drawText(ctx, d, x: dx + 44, y: dy + 17, font: assets.ctFont(assets.bodySemi, size: 17), color: tc, align: 1)
        }
        _ = drawPill(ctx, text: "Regular · 21:30 → 23:00", x: leftX + 28, y: Double(card1.minY) + 128, font: assets.ctFont(assets.monoReg, size: 12.5), color: C_BLUE_BRIGHT, bg: C_BLUE.withAlpha(0.10), border: C_BLUE.withAlpha(0.28), padX: 12, padY: 5, dotColor: C_BLUE)
        _ = drawPill(ctx, text: "Observance · 22:30 → 00:30", x: leftX + 284, y: Double(card1.minY) + 128, font: assets.ctFont(assets.monoReg, size: 12.5), color: C_WARM, bg: C_WARM.withAlpha(0.10), border: C_WARM.withAlpha(0.28), padX: 12, padY: 5, dotColor: C_WARM)
        ctx.restoreGState()
    }

    // Widget 2: Rotating shift cycle (lt 11.5s)
    let p2 = ramp(lt, 11.2, 0.9)
    if p2 > 0.01 {
        let card2 = CGRect(x: leftX, y: 476 + (1 - p2) * 14, width: 760, height: 170)
        drawGlassCard(ctx, rect: card2, radius: 20, alpha: a * p2, accentBorder: C_ZOMBIE.withAlpha(0.28))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p2))
        _ = drawText(ctx, "Rotating shift cycles from any anchor date", x: leftX + 28, y: Double(card2.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_ZOMBIE)
        let cycle = ["ON", "ON", "OFF", "OFF", "ON", "ON", "OFF"]
        let activeIdx = Int(floor((lt - 11.0) * 1.1)) % cycle.count
        for (i, label) in cycle.enumerated() {
            let bx = leftX + 28 + Double(i) * 101.0
            let by = Double(card2.minY) + 60
            let isOn = label == "ON"
            let isCur = i == max(0, activeIdx)
            let fill = isOn ? C_ZOMBIE.withAlpha(isCur ? 0.34 : 0.18) : RGBA(1, 1, 1, isCur ? 0.10 : 0.04)
            let stroke = isOn ? C_ZOMBIE.withAlpha(isCur ? 0.90 : 0.45) : (isCur ? C_LINE_STRONG : C_LINE)
            fillRoundedRect(ctx, CGRect(x: bx, y: by, width: 88, height: 50), radius: 13, fill: fill, stroke: stroke, lineWidth: isCur ? 1.8 : 1.1)
            _ = drawText(ctx, label, x: bx + 44, y: by + 15, font: assets.ctFont(assets.monoMed, size: 16), color: isOn ? C_ZOMBIE : C_FAINT, align: 1)
        }
        _ = drawText(ctx, "Follows working and rest nights forward and backward from your anchor date.", x: leftX + 28, y: Double(card2.minY) + 126, font: assets.ctFont(assets.bodyReg, size: 15.5), color: C_MUTED)
        ctx.restoreGState()
    }

    // Widget 3: Cross-midnight window & naturally varied nudges (lt 18s)
    let p3 = ramp(lt, 17.5, 0.9)
    if p3 > 0.01 {
        let card3 = CGRect(x: leftX, y: 668 + (1 - p3) * 14, width: 760, height: 186)
        drawGlassCard(ctx, rect: card3, radius: 20, alpha: a * p3, accentBorder: C_VIOLET.withAlpha(0.30))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p3))
        _ = drawText(ctx, "Cross-midnight windows with natural timing", x: leftX + 28, y: Double(card3.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_VIOLET)

        let tx0 = leftX + 34
        let tx1 = leftX + 726
        let ty = Double(card3.minY) + 90
        fillRoundedRect(ctx, CGRect(x: tx0, y: ty - 4, width: tx1 - tx0, height: 8), radius: 4, fill: RGBA(1, 1, 1, 0.09))
        let sweep = ramp(lt, 18.0, 4.0)
        drawGradientRule(ctx, x: tx0, y: ty - 1.5, width: (tx1 - tx0) * sweep, left: C_BLUE, right: C_BLUE_BRIGHT, alpha: 0.95)

        // Midnight marker
        let midX = tx0 + (tx1 - tx0) * 0.72
        ctx.setStrokeColor(C_WARM.withAlpha(0.65).cgColor); ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: midX, y: ty - 20)); ctx.addLine(to: CGPoint(x: midX, y: ty + 20)); ctx.strokePath()
        _ = drawText(ctx, "00:00", x: midX, y: ty - 38, font: assets.ctFont(assets.monoMed, size: 12.5), color: C_WARM, align: 1)

        // Organic irregularly spaced nudge dots (never robotic)
        let nudges = [0.06, 0.21, 0.41, 0.58, 0.81, 0.96]
        for (idx, frac) in nudges.enumerated() {
            if sweep < frac { continue }
            let nx = tx0 + (tx1 - tx0) * frac
            let col = idx < 2 ? C_BLUE_BRIGHT : (idx < 4 ? C_VIOLET : C_ZOMBIE)
            drawSpriteGlow(ctx, img: idx < 2 ? assets.glowBlue : (idx < 4 ? assets.glowViolet : assets.glowZombie), cx: nx, cy: ty, radius: 18, alpha: 0.55)
            ctx.setFillColor(col.cgColor)
            ctx.fillEllipse(in: CGRect(x: nx - 5.5, y: ty - 5.5, width: 11, height: 11))
        }
        _ = drawText(ctx, "22:30 Begin nudging", x: tx0, y: ty + 26, font: assets.ctFont(assets.monoReg, size: 13.5), color: C_MUTED)
        _ = drawText(ctx, "00:30 Bedtime next day", x: tx1, y: ty + 26, font: assets.ctFont(assets.monoReg, size: 13.5), color: C_BLUE_BRIGHT, align: 2)
        ctx.restoreGState()
    }

    // Right stage: authentic Preferences flexible schedules panel
    let pr = ramp(lt, 0.9, 1.0)
    drawShowcaseFrame(ctx, img: assets.shotSchedules, rect: CGRect(x: 944, y: 108 + (1 - pr) * 14, width: 864, height: 790),
                      title: "Beddy Butler · Schedules", assets: assets, alpha: a * pr, accent: C_WARM)
}

// MARK: - Chapter 05: One-Night Freedom & Time-Zone Resilience (113.80 - 141.19s)

func renderScene05(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T05_START, T05_END)
    guard a > 0.005 else { return }
    let lt = t - T05_START

    // Left stage: authentic One-Night Adjustment screenshot
    let pl = ramp(lt, 0.7, 0.95)
    drawShowcaseFrame(ctx, img: assets.shotOneNight, rect: CGRect(x: 112, y: 106 + (1 - pl) * 14, width: 796, height: 808),
                      title: "One-Night Adjustment", assets: assets, alpha: a * pl, accent: C_BLUE)

    // Right narrative column
    let rx = 972.0
    let rw = 836.0
    let p0 = ramp(lt, 0.3, 0.8)

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p0))
    _ = drawWrappedText(ctx, "When plans change, only tonight bends.", x: rx, y: 122, width: rw,
                        font: assets.ctFont(assets.displayBold, size: 52), color: C_INK, lineHeight: 60, tracking: -1.1)
    ctx.restoreGState()

    // Card 1: One-night override
    let p1 = ramp(lt, 2.0, 0.85)
    if p1 > 0.01 {
        let c1 = CGRect(x: rx, y: 274 + (1 - p1) * 14, width: rw, height: 158)
        drawGlassCard(ctx, rect: c1, radius: 20, alpha: a * p1, accentBorder: C_BLUE.withAlpha(0.32))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p1))
        _ = drawText(ctx, "One-night override", x: rx + 28, y: Double(c1.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_BLUE_BRIGHT)
        _ = drawText(ctx, "Tonight  22:30 → 00:30", x: rx + 28, y: Double(c1.minY) + 54, font: assets.ctFont(assets.displayBold, size: 30), color: C_INK)
        _ = drawText(ctx, "Takes priority even on an inactive night. Your regular routine resumes tomorrow.", x: rx + 28, y: Double(c1.minY) + 104, font: assets.ctFont(assets.bodyReg, size: 17), color: C_MUTED)
        ctx.restoreGState()
    }

    // Card 2: Snooze, Pause, Finish Tonight (lt ~ 9.5s)
    let p2 = ramp(lt, 9.2, 0.85)
    if p2 > 0.01 {
        let c2 = CGRect(x: rx, y: 454 + (1 - p2) * 14, width: rw, height: 174)
        drawGlassCard(ctx, rect: c2, radius: 20, alpha: a * p2, accentBorder: C_VIOLET.withAlpha(0.32))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p2))
        _ = drawText(ctx, "Remembered snooze and quick controls", x: rx + 28, y: Double(c2.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_VIOLET)

        let snoozes = ["10 min", "20 min", "30 min", "60 min"]
        let selIdx = min(3, max(0, Int(floor((lt - 9.4) * 1.0))))
        var sx = rx + 28
        for (i, label) in snoozes.enumerated() {
            let active = i == selIdx
            let w = drawPill(ctx, text: label, x: sx, y: Double(c2.minY) + 60, font: assets.ctFont(assets.bodyMed, size: 15),
                             color: active ? C_NIGHT_DEEP : C_INK,
                             bg: active ? C_BLUE_BRIGHT : RGBA(1, 1, 1, 0.06),
                             border: active ? C_BLUE_BRIGHT : C_LINE_STRONG, padX: 18, padY: 10)
            sx += w + 12
        }
        _ = drawPill(ctx, text: "Pause tonight", x: rx + 28, y: Double(c2.minY) + 118, font: assets.ctFont(assets.bodyMed, size: 15), color: C_MUTED, bg: RGBA(1, 1, 1, 0.05), border: C_LINE, padX: 16, padY: 7)
        _ = drawPill(ctx, text: "I'm heading to bed (Finish tonight)", x: rx + 180, y: Double(c2.minY) + 118, font: assets.ctFont(assets.bodySemi, size: 15), color: C_SUCCESS, bg: C_SUCCESS.withAlpha(0.12), border: C_SUCCESS.withAlpha(0.35), padX: 16, padY: 7)
        ctx.restoreGState()
    }

    // Card 3: Calendar-based travel / DST / Sleep-Wake (lt ~ 17.5s)
    let p3 = ramp(lt, 17.0, 0.85)
    if p3 > 0.01 {
        let c3 = CGRect(x: rx, y: 650 + (1 - p3) * 14, width: rw, height: 222)
        drawGlassCard(ctx, rect: c3, radius: 20, alpha: a * p3, accentBorder: C_SUCCESS.withAlpha(0.32))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p3))
        _ = drawText(ctx, "Automatic calendar recalculation", x: rx + 28, y: Double(c3.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_SUCCESS)

        // London -> Tokyo arc
        let lx = rx + 40; let tx = rx + rw - 40; let ay = Double(c3.minY) + 92
        _ = drawText(ctx, "London · GMT", x: lx, y: ay - 16, font: assets.ctFont(assets.displayBold, size: 28), color: C_INK)
        _ = drawText(ctx, "Tokyo · JST", x: tx, y: ay - 16, font: assets.ctFont(assets.displayBold, size: 28), color: C_BLUE_BRIGHT, align: 2)

        let arcProg = ramp(lt, 17.8, 3.2)
        let xStart = lx + 224; let xEnd = tx - 210
        ctx.setStrokeColor(C_LINE_STRONG.cgColor); ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: xStart, y: ay)); ctx.addLine(to: CGPoint(x: xEnd, y: ay)); ctx.strokePath()
        if arcProg > 0.01 {
            drawGradientRule(ctx, x: xStart, y: ay - 1.5, width: (xEnd - xStart) * arcProg, left: C_BLUE, right: C_SUCCESS, alpha: 1.0)
            let bx = xStart + (xEnd - xStart) * arcProg
            ctx.setFillColor(C_SUCCESS.cgColor)
            ctx.fillEllipse(in: CGRect(x: bx - 6, y: ay - 6, width: 12, height: 12))
        }

        // Four resilience chips
        let chips = ["Time zones", "Daylight saving", "Sleep & wake", "Clock changes"]
        var cx = rx + 28
        for (i, ch) in chips.enumerated() {
            let ca = ramp(lt, 18.6 + Double(i) * 0.45, 0.55)
            let w = drawPill(ctx, text: ch, x: cx, y: Double(c3.minY) + 148, font: assets.ctFont(assets.bodyMed, size: 14.5),
                             color: C_SUCCESS, bg: C_SUCCESS.withAlpha(0.10), border: C_SUCCESS.withAlpha(0.28), padX: 14, padY: 8, alpha: ca)
            cx += w + 12
        }
        ctx.restoreGState()
    }
}

// MARK: - Chapter 06: Accessible by Design (141.19 - 174.91s)

func renderScene06(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T06_START, T06_END)
    guard a > 0.005 else { return }
    let lt = t - T06_START
    let leftX = 112.0

    let p0 = ramp(lt, 0.3, 0.8)

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p0))
    _ = drawWrappedText(ctx, "Notice it your way, with or without sound.", x: leftX, y: 120, width: 840,
                        font: assets.ctFont(assets.displayBold, size: 52), color: C_INK, lineHeight: 60, tracking: -1.1)
    ctx.restoreGState()

    // Animated Accessibility Orbit card (inspired by Website/index.html)
    let pOrb = ramp(lt, 1.5, 0.95)
    let orbCard = CGRect(x: leftX, y: 274 + (1 - pOrb) * 14, width: 856, height: 344)
    drawGlassCard(ctx, rect: orbCard, radius: 24, alpha: a * pOrb, accentBorder: C_WARM.withAlpha(0.32))

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * pOrb))
    let ocx = Double(orbCard.minX) + 190
    let ocy = Double(orbCard.midY)

    // Concentric subtle orbit rings
    for r in [82.0, 126.0] {
        ctx.setStrokeColor(C_LINE.cgColor); ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: CGRect(x: ocx - r, y: ocy - r, width: r * 2, height: r * 2))
    }
    drawSpriteGlow(ctx, img: assets.glowWarm, cx: ocx, cy: ocy, radius: 130, alpha: 0.30)
    fillRoundedRect(ctx, CGRect(x: ocx - 56, y: ocy - 56, width: 112, height: 112), radius: 56, fill: RGBA(hex: 0x112445, a: 0.95), stroke: C_WARM.withAlpha(0.55), lineWidth: 1.5)
    drawCrescentMoon(ctx, cx: ocx - 4, cy: ocy + 2, radius: 24, color: C_BLUE_BRIGHT)

    // Persistent badge counter ticking 1 -> 2 -> 3
    let badgeNum = lt < 4.5 ? "1" : (lt < 7.8 ? "2" : "3")
    let bx = ocx + 38; let by = ocy - 44
    ctx.setFillColor(C_WARM.cgColor)
    ctx.fillEllipse(in: CGRect(x: bx - 22, y: by - 22, width: 44, height: 44))
    _ = drawText(ctx, badgeNum, x: bx, y: by - 14, font: assets.ctFont(assets.displayBold, size: 24), color: C_NIGHT_DEEP, align: 1)

    // Right side of orbit card: Sound / Visual Badge / Both + Silent notification preview
    let colX = Double(orbCard.minX) + 372
    _ = drawText(ctx, "Delivery modes", x: colX, y: Double(orbCard.minY) + 26, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_WARM)
    let modes: [(String, RGBA, Double)] = [("Sound", C_BLUE, 2.8), ("Visual badge", C_WARM, 4.4), ("Both", C_SUCCESS, 8.8)]
    var mx = colX
    for (idx, m) in modes.enumerated() {
        let active = (idx == 0 && lt >= 2.8 && lt < 4.4) || (idx == 1 && lt >= 4.4 && lt < 8.8) || (idx == 2 && lt >= 8.8)
        let w = drawPill(ctx, text: m.0, x: mx, y: Double(orbCard.minY) + 60, font: assets.ctFont(assets.bodySemi, size: 16),
                         color: active ? C_NIGHT_DEEP : C_INK,
                         bg: active ? m.1 : RGBA(1, 1, 1, 0.06),
                         border: active ? m.1 : C_LINE_STRONG, padX: 16, padY: 9)
        mx += w + 12
    }

    _ = drawWrappedText(ctx, "The persistent menu bar badge survives relaunches until you acknowledge it.", x: colX, y: Double(orbCard.minY) + 122, width: 452,
                        font: assets.ctFont(assets.bodyReg, size: 17), color: C_MUTED, lineHeight: 24)

    // Silent Notification Centre alert preview (lt ~ 10.5s)
    let pNotif = ramp(lt, 10.2, 0.85)
    if pNotif > 0.01 {
        let nr = CGRect(x: colX, y: Double(orbCard.minY) + 194 + (1 - pNotif) * 10, width: 454, height: 120)
        fillRoundedRect(ctx, nr, radius: 16, fill: RGBA(hex: 0x0B1A34, a: 0.94), stroke: C_LINE_STRONG, lineWidth: 1.1)
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pOrb * pNotif))
        _ = drawText(ctx, "Silent Notification Centre alert", x: colX + 18, y: Double(nr.minY) + 13, font: assets.ctFont(assets.bodySemi, size: 13.5), color: C_BLUE_BRIGHT)
        _ = drawText(ctx, "Time to wind down for the night", x: colX + 18, y: Double(nr.minY) + 36, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_INK)
        var ax = colX + 18
        for act in ["Acknowledge", "Snooze", "Pause"] {
            let w = drawPill(ctx, text: act, x: ax, y: Double(nr.minY) + 72, font: assets.ctFont(assets.bodyMed, size: 13.5), color: C_INK, bg: RGBA(1, 1, 1, 0.08), border: C_LINE_STRONG, padX: 13, padY: 5)
            ax += w + 8
        }
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // Built for every Mac user card (lt ~ 16.5s)
    let pNat = ramp(lt, 16.2, 0.85)
    if pNat > 0.01 {
        let natCard = CGRect(x: leftX, y: 646 + (1 - pNat) * 14, width: 856, height: 214)
        drawGlassCard(ctx, rect: natCard, radius: 22, alpha: a * pNat, accentBorder: C_BLUE.withAlpha(0.30))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pNat))
        _ = drawText(ctx, "Built for every Mac user", x: leftX + 28, y: Double(natCard.minY) + 20, font: assets.ctFont(assets.bodySemi, size: 16.5), color: C_BLUE_BRIGHT)
        let badges = ["Screen readers (VoiceOver)", "Full keyboard control", "Calmer motion & display", "Storybook-style animation"]
        var bx2 = leftX + 28
        var by2 = Double(natCard.minY) + 62
        for (i, b) in badges.enumerated() {
            let ba = ramp(lt, 16.8 + Double(i) * 1.8, 0.7)
            if i == 2 { bx2 = leftX + 28; by2 += 58 }
            let col = i == 3 ? C_VIOLET : C_BLUE_BRIGHT
            let w = drawPill(ctx, text: b, x: bx2, y: by2, font: assets.ctFont(assets.bodyMed, size: 16),
                             color: col, bg: col.withAlpha(0.11), border: col.withAlpha(0.32), padX: 18, padY: 10, alpha: ba)
            bx2 += w + 14
        }
        ctx.restoreGState()
    }

    // Right stage: real native persistent badge Tonight popover
    let pr = ramp(lt, 0.9, 0.95)
    drawShowcaseFrame(ctx, img: assets.shotAccessible, rect: CGRect(x: 1036, y: 106 + (1 - pr) * 14, width: 772, height: 792),
                      title: "Persistent Visual Nudge", badge: "2 waiting", assets: assets, alpha: a * pr, accent: C_WARM)
}

// MARK: - Chapter 07: Completely Free, Private & Sandboxed (174.91 - 191.20s)

func renderScene07(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T07_START, T07_END)
    guard a > 0.005 else { return }
    let lt = t - T07_START
    let leftX = 112.0

    let p0 = ramp(lt, 0.25, 0.75)

    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p0))
    _ = drawWrappedText(ctx, "Your bedtime is strictly your business.", x: leftX, y: 128, width: 780,
                        font: assets.ctFont(assets.displayBold, size: 56), color: C_INK, lineHeight: 64, tracking: -1.2)
    _ = drawWrappedText(ctx, "A small, self-contained Mac app that works completely offline.",
                        x: leftX, y: 276, width: 700, font: assets.ctFont(assets.bodyReg, size: 22), color: C_MUTED, lineHeight: 33)
    ctx.restoreGState()

    // 2x2 plain-English privacy assurance tiles synced to narration
    let guarantees: [(Double, String, String)] = [
        (3.2, "No account needed", "Open it and set your bedtime right away."),
        (4.8, "No ads or subscriptions", "Completely free, with nothing to unlock."),
        (6.0, "No tracking", "Your bedtime habits never leave your Mac."),
        (7.4, "Works 100% offline", "The app cannot even connect to the internet.")
    ]
    for (i, g) in guarantees.enumerated() {
        let pg = ramp(lt, g.0, 0.7)
        if pg <= 0.01 { continue }
        let col = i % 2
        let row = i / 2
        let gx = leftX + Double(col) * 392.0
        let gy = 388.0 + Double(row) * 158.0 + (1 - pg) * 12
        let r = CGRect(x: gx, y: gy, width: 372, height: 138)
        drawGlassCard(ctx, rect: r, radius: 20, alpha: a * pg, accentBorder: C_SUCCESS.withAlpha(0.32))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * pg))
        _ = drawText(ctx, g.1, x: gx + 24, y: gy + 24, font: assets.ctFont(assets.bodySemi, size: 21), color: C_INK)
        _ = drawWrappedText(ctx, g.2, x: gx + 24, y: gy + 62, width: 324, font: assets.ctFont(assets.bodyReg, size: 16), color: C_MUTED, lineHeight: 23)
        ctx.restoreGState()
    }

    // Reassuring plain-English privacy footer summary
    let ps = ramp(lt, 10.6, 0.85)
    if ps > 0.01 {
        let lineY = 728.0 + (1 - ps) * 10
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * ps))
        ctx.setStrokeColor(C_LINE_STRONG.cgColor); ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: leftX, y: lineY)); ctx.addLine(to: CGPoint(x: leftX + 764, y: lineY)); ctx.strokePath()
        _ = drawText(ctx, "Private by design  ·  Apple built-in safeguards  ·  Completely free", x: leftX, y: lineY + 24,
                     font: assets.ctFont(assets.bodySemi, size: 17), color: C_BLUE_BRIGHT)
        ctx.restoreGState()
    }

    // Right stage: authentic Free & Private screenshot
    let pr = ramp(lt, 0.7, 0.9)
    drawShowcaseFrame(ctx, img: assets.shotPrivate, rect: CGRect(x: 952, y: 106 + (1 - pr) * 14, width: 856, height: 792),
                      title: "Beddy Butler · Privacy", assets: assets, alpha: a * pr, accent: C_SUCCESS)
}

// MARK: - Chapter 08: Serene Closing & Invitation (191.20 - 201.633s)

func renderScene08(_ ctx: CGContext, t: Double, assets: Assets) {
    let a = sceneAlpha(t, T08_START, T08_END, fadeIn: 0.65, fadeOut: 1.1)
    guard a > 0.005 else { return }
    let lt = t - T08_START

    let cx = Double(W) * 0.5
    let p0 = ramp(lt, 0.25, 0.9)
    let floatY = sin(t * 1.1) * 5.0

    // Luminous halo & painted icon
    drawSpriteGlow(ctx, img: assets.glowBlue, cx: cx, cy: 300 + floatY, radius: 320, alpha: a * p0 * 0.28)

    let iconSize = 256.0
    let iconX = cx - iconSize * 0.5
    let iconY = 154.0 + floatY + (1 - p0) * 14
    let iconRect = CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize)
    drawGlassCard(ctx, rect: iconRect.insetBy(dx: -8, dy: -8), radius: 64, alpha: a * p0, accentBorder: C_BLUE_BRIGHT.withAlpha(0.40))
    if let iconSpr = assets.appIconCloseSpr {
        blitSubpixel(ctx, sprite: iconSpr, x: iconX, y: iconY, alpha: a * p0)
    }

    let p1 = ramp(lt, 0.9, 0.9)
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p1))
    _ = drawText(ctx, "Put tomorrow's you to bed.", x: cx, y: 462 + (1 - p1) * 12,
                 font: assets.ctFont(assets.displayBold, size: 70), color: C_INK, tracking: -1.6, align: 1)
    _ = drawText(ctx, "Revamped for modern macOS, and completely free.", x: cx, y: 556,
                 font: assets.ctFont(assets.bodyReg, size: 25), color: C_MUTED, align: 1)
    ctx.restoreGState()

    // Destination pills
    let p2 = ramp(lt, 2.4, 0.85)
    if p2 > 0.01 {
        let pillY = 636.0 + (1 - p2) * 10
        let w1 = 316.0; let w2 = 304.0; let gap = 24.0
        let leftStart = cx - (w1 + w2 + gap) * 0.5

        let b1 = CGRect(x: leftStart, y: pillY, width: w1, height: 64)
        fillRoundedRect(ctx, b1, radius: 18, fill: C_INK.withAlpha(a * p2), stroke: C_BLUE_BRIGHT.withAlpha(a * p2), lineWidth: 1.0)
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p2))
        _ = drawText(ctx, "Free on the Mac App Store", x: Double(b1.midX), y: pillY + 21, font: assets.ctFont(assets.bodySemi, size: 20), color: C_NIGHT_DEEP, align: 1)
        ctx.restoreGState()

        let b2 = CGRect(x: leftStart + w1 + gap, y: pillY, width: w2, height: 64)
        drawGlassCard(ctx, rect: b2, radius: 18, alpha: a * p2, accentBorder: C_BLUE_BRIGHT.withAlpha(0.45))
        ctx.saveGState(); ctx.setAlpha(CGFloat(a * p2))
        _ = drawText(ctx, "beddybutler.com", x: Double(b2.midX), y: pillY + 21, font: assets.ctFont(assets.monoMed, size: 21), color: C_BLUE_BRIGHT, tracking: 0.6, align: 1)
        ctx.restoreGState()
    }

    // Credits line (exact canonical credits from README & Website)
    let p3 = ramp(lt, 3.8, 0.9)
    ctx.saveGState(); ctx.setAlpha(CGFloat(a * p3 * 0.85))
    ctx.setStrokeColor(C_LINE_STRONG.cgColor); ctx.setLineWidth(1.0)
    ctx.move(to: CGPoint(x: cx - 180, y: 760)); ctx.addLine(to: CGPoint(x: cx + 180, y: 760)); ctx.strokePath()
    _ = drawText(ctx, "Design and engineering by Nell Watson and David Garces  ·  QA by Filip Alimpić",
                 x: cx, y: 786, font: assets.ctFont(assets.bodyReg, size: 17.5), color: C_MUTED, align: 1)
    ctx.restoreGState()
}

// MARK: - Frame Entrypoint

func renderFrame(_ ctx: CGContext, frame: Int, backdrop: NocturnalBackdrop, assets: Assets, showProgressBar: Bool = true) {
    let t = Double(frame) / FPS

    ctx.saveGState()
    // Flip into top-left origin for crisp UI & typography layout
    ctx.translateBy(x: 0, y: CGFloat(H))
    ctx.scaleBy(x: 1, y: -1)

    backdrop.draw(ctx, t: t, assets: assets)

    if t <= T01_END + 0.05 { renderScene01(ctx, t: t, assets: assets) }
    else if t <= T02_END + 0.05 { renderScene02(ctx, t: t, assets: assets) }
    else if t <= T03_END + 0.05 { renderScene03(ctx, t: t, assets: assets) }
    else if t <= T04_END + 0.05 { renderScene04(ctx, t: t, assets: assets) }
    else if t <= T05_END + 0.05 { renderScene05(ctx, t: t, assets: assets) }
    else if t <= T06_END + 0.05 { renderScene06(ctx, t: t, assets: assets) }
    else if t <= T07_END + 0.05 { renderScene07(ctx, t: t, assets: assets) }
    else { renderScene08(ctx, t: t, assets: assets) }

    drawChrome(ctx, t: t, assets: assets, showProgressBar: showProgressBar)
    ctx.restoreGState()
}

func writePNG(_ ctx: CGContext, to path: String) {
    guard let img = ctx.makeImage() else { fatalError("Failed to make CGImage") }
    let url = URL(fileURLWithPath: path) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination: \(path)")
    }
    CGImageDestinationAddImage(dest, img, nil)
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to write PNG: \(path)")
    }
}

// MARK: - CLI Driver (Strictly Single-Threaded CoreGraphics Per Process)

var mode = "stills"
var repoDir = ""
var scratchDir = ""
var outDir = ""
var posterPath = ""
var rawOutPath = ""
var shardIndex = 0
var shardCount = 1
var rangeStart = 0
var rangeEnd = TOTAL_FRAMES

let argv = CommandLine.arguments
var argi = 1
while argi < argv.count {
    switch argv[argi] {
    case "--stills": mode = "stills"
    case "--pipe": mode = "pipe"
    case "--range":
        mode = "range"
        argi += 1; rangeStart = max(0, Int(argv[argi]) ?? 0)
        argi += 1; rangeEnd = min(TOTAL_FRAMES, Int(argv[argi]) ?? TOTAL_FRAMES)
    case "--raw-out": argi += 1; rawOutPath = argv[argi]
    case "--repo": argi += 1; repoDir = argv[argi]
    case "--scratch": argi += 1; scratchDir = argv[argi]
    case "--out": argi += 1; outDir = argv[argi]
    case "--poster": argi += 1; posterPath = argv[argi]
    case "--shard":
        argi += 1; shardIndex = Int(argv[argi]) ?? 0
        argi += 1; shardCount = max(1, Int(argv[argi]) ?? 1)
    default: break
    }
    argi += 1
}

let assets = Assets(repoDir: repoDir, scratchDir: scratchDir)
let backdrop = NocturnalBackdrop()

let bytesPerRow = W * 4
let byteCount = bytesPerRow * H
let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
defer { buffer.deallocate() }

let ctx = CGContext(
    data: buffer, width: W, height: H, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
)!
ctx.setAllowsAntialiasing(true); ctx.setShouldAntialias(true)
ctx.setAllowsFontSmoothing(true); ctx.setShouldSmoothFonts(true)
ctx.interpolationQuality = .high

if mode == "stills" {
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let samples: [(String, Double)] = [
        ("01-opening.png", 14.5),
        ("02-tonight.png", 42.5),
        ("03-personalities-shy.png", 51.5),
        ("03-personalities-prog.png", 80.5),
        ("04-schedules.png", 109.5),
        ("05-freedom.png", 136.5),
        ("06-accessibility.png", 169.5),
        ("07-privacy.png", 187.5),
        ("08-closing.png", 196.5),
        ("trans-02-03.png", 45.16)
    ]
    let t0 = Date()
    for (name, sec) in samples {
        let f = min(TOTAL_FRAMES - 1, max(0, Int(round(sec * FPS))))
        autoreleasepool { renderFrame(ctx, frame: f, backdrop: backdrop, assets: assets) }
        writePNG(ctx, to: outDir + "/" + name)
    }
    if !posterPath.isEmpty {
        // Use Scene 02 (macOS menu bar + live Tonight app UI + Shy Butler) as the website poster
        // so it visually previews the real app in action right under the Hero instead of repeating it.
        // Suppress the bottom playback progress hairline so the static 0:00 poster has no baked-in progress fill.
        let pf = Int(round(42.5 * FPS))
        autoreleasepool { renderFrame(ctx, frame: pf, backdrop: backdrop, assets: assets, showProgressBar: false) }
        writePNG(ctx, to: posterPath)
    }
    let dt = Date().timeIntervalSince(t0)
    fputs(String(format: "Rendered %d stills in %.2fs (%.1f ms/frame)\n", samples.count, dt, (dt / Double(samples.count)) * 1000.0), stderr)
} else if mode == "range" {
    let outFd: Int32
    if rawOutPath.isEmpty {
        outFd = FileHandle.standardOutput.fileDescriptor
    } else {
        outFd = open(rawOutPath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if outFd < 0 {
            fputs("Failed to open raw output file: \(rawOutPath)\n", stderr)
            exit(1)
        }
    }
    defer { if !rawOutPath.isEmpty { close(outFd) } }
    for f in rangeStart..<rangeEnd {
        autoreleasepool { renderFrame(ctx, frame: f, backdrop: backdrop, assets: assets) }
        var written = 0
        while written < byteCount {
            let n = write(outFd, buffer.advanced(by: written), byteCount - written)
            if n <= 0 {
                fputs("Write failed at frame \(f)\n", stderr)
                exit(1)
            }
            written += n
        }
    }
} else if mode == "pipe" {
    // Strictly single-threaded CoreGraphics rendering within this process.
    // Multi-core parallelism happens across isolated OS processes via --shard k N.
    let stdoutFd = FileHandle.standardOutput.fileDescriptor
    var f = shardIndex
    while f < TOTAL_FRAMES {
        autoreleasepool { renderFrame(ctx, frame: f, backdrop: backdrop, assets: assets) }
        var written = 0
        while written < byteCount {
            let n = write(stdoutFd, buffer.advanced(by: written), byteCount - written)
            if n <= 0 {
                fputs("Pipe closed early at frame \(f)\n", stderr)
                exit(1)
            }
            written += n
        }
        f += shardCount
    }
}
