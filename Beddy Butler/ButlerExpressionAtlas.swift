import AppKit
import Foundation
import SpriteKit

/// Canonical 4-frame expression states shared across Python generator, WebGL overlay, and SpriteKit.
enum ButlerExpressionFrameKind: String, CaseIterable, Codable, Sendable {
    case rest = "rest"
    case halfBlink = "half_blink"
    case closedBlink = "closed_blink"
    case nudge = "nudge"
}

enum ButlerExpressionAtlasError: Error, Equatable, Sendable {
    case maximumTextureHeightExceeded(found: Int, limit: Int)
    case invalidAtlasDimensions([Int])
    case missingRequiredFrame(ButlerExpressionFrameKind)
    case invalidRestFrameIndex(Int)
    case invalidNormalizedUVRect(ButlerExpressionFrameKind)
    case personalityNotFound(String)
}

/// Top-left normalized UV coordinates exported for parity with WebGL (`mesh-renderer.js`).
struct ButlerExpressionUVTopLeft: Codable, Equatable, Sendable {
    let u0: CGFloat
    let v0: CGFloat
    let u1: CGFloat
    let v1: CGFloat
    let uOffset: CGFloat
    let vOffset: CGFloat
    let uScale: CGFloat
    let vScale: CGFloat
}

/// Bottom-left normalized sub-texture coordinates ready for `SKTexture(rect:in:)`.
struct ButlerExpressionSKRect: Codable, Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat

    var isValidUnitRect: Bool {
        let eps: CGFloat = 0.0001
        return x >= -eps
            && y >= -eps
            && width > 0
            && height > 0
            && (x + width) <= (1 + eps)
            && (y + height) <= (1 + eps)
    }
}

/// Source cutout rectangle normalized against the personality's full rig canvas.
struct ButlerNormalizedSourceRect: Codable, Equatable, Sendable {
    let x: CGFloat
    let yTopLeft: CGFloat
    let yBottomLeft: CGFloat
    let width: CGFloat
    let height: CGFloat
    let centerOffsetX: CGFloat
    let centerOffsetY: CGFloat
}

struct ButlerExpressionFrameDescriptor: Codable, Equatable, Sendable {
    let index: Int
    let column: Int
    let row: Int
    let pixelRect: [Int]
    let uvTopLeft: ButlerExpressionUVTopLeft
    let skTextureRect: ButlerExpressionSKRect
}

struct ButlerShyLayerDescriptor: Codable, Equatable, Sendable {
    let image: String
    let sourceBox: [Int]
    let normalizedSourceRect: ButlerNormalizedSourceRect
    let textureSize: [Int]
    let zOrder: Int
    let bindJoint: String
    let bindJointIndices: [Int]
}

struct ButlerShyLayers: Codable, Equatable, Sendable {
    let behindGlovePatch: ButlerShyLayerDescriptor
    let foregroundGlove: ButlerShyLayerDescriptor
}

struct ButlerPersonalityExpressionMetadata: Codable, Equatable, Sendable {
    let personality: String
    let canvasSize: [Int]
    let headBox: [Int]
    let headJointIndex: Int
    let faceSourceBox: [Int]
    let normalizedFaceRect: ButlerNormalizedSourceRect
    let stripImage: String
    let atlasSize: [Int]
    let cellSize: [Int]
    let columns: Int
    let rows: Int
    let expressionZOrder: Int
    let drawOrder: [String]
    let restFrameIndex: Int
    let frames: [String: ButlerExpressionFrameDescriptor]
    let shyLayers: ButlerShyLayers?

    func validate(maximumTextureHeight: Int = ButlerMotionScene.maximumTextureHeight) throws {
        guard atlasSize.count == 2, atlasSize[0] > 0, atlasSize[1] > 0 else {
            throw ButlerExpressionAtlasError.invalidAtlasDimensions(atlasSize)
        }
        if atlasSize[1] > maximumTextureHeight {
            throw ButlerExpressionAtlasError.maximumTextureHeightExceeded(
                found: atlasSize[1],
                limit: maximumTextureHeight
            )
        }
        if restFrameIndex != 0 {
            throw ButlerExpressionAtlasError.invalidRestFrameIndex(restFrameIndex)
        }
        for kind in ButlerExpressionFrameKind.allCases {
            guard let frame = frames[kind.rawValue] else {
                throw ButlerExpressionAtlasError.missingRequiredFrame(kind)
            }
            if kind == .rest && frame.index != 0 {
                throw ButlerExpressionAtlasError.invalidRestFrameIndex(frame.index)
            }
            if !frame.skTextureRect.isValidUnitRect {
                throw ButlerExpressionAtlasError.invalidNormalizedUVRect(kind)
            }
        }
        if let shyLayers {
            for size in [shyLayers.behindGlovePatch.textureSize, shyLayers.foregroundGlove.textureSize] {
                guard size.count == 2, size[0] > 0, size[1] > 0 else {
                    throw ButlerExpressionAtlasError.invalidAtlasDimensions(size)
                }
                if size[1] > maximumTextureHeight {
                    throw ButlerExpressionAtlasError.maximumTextureHeightExceeded(
                        found: size[1],
                        limit: maximumTextureHeight
                    )
                }
            }
        }
    }
}

/// Top-level manifest decoded from `nb3-expression-atlas.json`.
struct ButlerExpressionAtlasManifest: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let generator: String
    let model: String
    let dryRun: Bool?
    let maximumTextureHeight: Int
    let frameOrder: [String]
    let personalities: [String: ButlerPersonalityExpressionMetadata]

    static func decode(
        from data: Data,
        maximumTextureHeight: Int = ButlerMotionScene.maximumTextureHeight
    ) throws -> Self {
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        if manifest.maximumTextureHeight > maximumTextureHeight {
            throw ButlerExpressionAtlasError.maximumTextureHeightExceeded(
                found: manifest.maximumTextureHeight,
                limit: maximumTextureHeight
            )
        }
        for entry in manifest.personalities.values {
            try entry.validate(maximumTextureHeight: maximumTextureHeight)
        }
        return manifest
    }

    static func load(
        from url: URL,
        maximumTextureHeight: Int = ButlerMotionScene.maximumTextureHeight
    ) throws -> Self {
        let data = try Data(contentsOf: url)
        return try decode(from: data, maximumTextureHeight: maximumTextureHeight)
    }

    func metadata(for personality: ButlerPersonality) throws -> ButlerPersonalityExpressionMetadata {
        guard let entry = personalities[personality.rawValue] else {
            throw ButlerExpressionAtlasError.personalityNotFound(personality.rawValue)
        }
        return entry
    }
}

/// VANCE's actor-seeded breath, asymmetric v7 lids and damped head response.
/// Only the visible scene advances this clock, independently of the body loop.
struct ButlerPerformance {
    let personality: ButlerPersonality
    private let seed: Double
    private var remaining: Double
    private var lastBucket: Int?
    private var previousBreath = 0.0
    private var blinking: Double?
    private var amplitude = 1.0
    private var speechTime = 0.0
    private var grin = 0.0
    private var position = SIMD2<Double>.zero
    private var velocity = SIMD2<Double>.zero
    private var voice = 0.0

    init(_ personality: ButlerPersonality) {
        self.personality = personality
        seed = Double(personality.rawValue.utf8.reduce(0) { $0 + Int($1) } % 97) * 0.13
        remaining = 1.65 + (seed * 13.7).truncatingRemainder(dividingBy: 1.95)
    }

    mutating func step(time: Double, delta: Double, speaking: Bool) -> (
        act: SIMD4<Float>, pose: SIMD2<Float>, zombie: SIMD2<Float>
    ) {
        let dt = min(0.05, max(0, delta))
        let t = time + seed * 1.73205
        let phase = t * 1.16 + 0.32 * sin(t * 0.39) + 0.21 * sin(t * 0.17)
        let breath = 0.76 * sin(phase) + 0.12 * sin(2 * phase) + 0.12 * sin(t * 0.31)
        let bucket = Int(floor(t * 0.36 + 0.22 * sin(t * 0.19 + seed)))
        let hash = sin(Double(bucket) * 23.17 + seed * 41.3) * 43_758.5453
        let u = hash - floor(hash)
        let shifted = lastBucket != nil && lastBucket != bucket
        let inhale = breath > 0.42 && previousBreath <= 0.42
        lastBucket = bucket
        previousBreath = breath
        let timing: (Double, Double, Double, Double) =
            switch personality {
            case .shy: (0.082, 0.038, 0.175, 4.4)
            case .insistent: (0.058, 0.018, 0.125, 4.7)
            case .zombie: (0.068, 0.026, 0.146, speaking ? 3.85 : 3.35)
            }
        let (close, hold, open, interval) = timing
        let duration = close + hold + open
        var lid = 0.0
        if let elapsed = blinking {
            let age = elapsed + dt
            let progress = max(0, min(1, age / close, (duration - age) / open))
            lid = amplitude * progress * progress * (3 - 2 * progress)
            blinking = age < duration ? age : nil
        } else {
            remaining -= dt
            if remaining <= 0 || (shifted && remaining < 2.4 && u < 0.56)
                || (inhale && remaining < 2.2 && u < 0.48)
            {
                amplitude = remaining > 0 && !shifted ? 0.88 : 1
                blinking = 0
                remaining = shifted && u < 0.08 ? 0.34 + u * 1.2 : interval + u * 2.15 - 0.65
            }
        }
        if personality == .zombie {
            speechTime = speaking ? (speechTime + dt).truncatingRemainder(dividingBy: 3.2) : 0
            let smiling = speaking && speechTime < 0.7
            grin = min(1, max(0, grin + (smiling ? 8 : -8) * dt))
        }
        voice += ((speaking ? 1.0 : 0.0) - voice) * (1 - exp(-dt * 12))
        let accent = voice * (0.50 + 0.35 * sin(t * 2.4) + 0.15 * sin(t * 3.9 + 0.7))
        let target =
            SIMD2(0.28 * sin(t * 0.26 + 0.5) + 0.10 * sin(t * 0.53), 0.17 * breath + 0.16 * accent)
            * (0.62 + 0.38 * voice)
        velocity += ((target - position) * 16 - velocity * 8.2) * dt
        position += velocity * dt
        return (
            SIMD4(Float(lid), Float(voice), Float(breath), Float(accent)), SIMD2<Float>(position),
            SIMD2(personality == .zombie ? Float(lid) : 0, Float(grin * grin * (3 - 2 * grin)))
        )
    }
}

/// The scene attaches this shader to the original texture only while motionEnabled.
/// Both maps and strips use the same 384 px height ceiling as the body rig.
@MainActor
final class ButlerPortrait {
    private struct MapDescriptor: Decodable {
        let map: String
        let mapSize: [Int]
    }

    private static var cache: [ButlerPersonality: (SKTexture, SKTexture)] = [:]
    private let act = SKUniform(name: "u_act", vectorFloat4: .zero)
    private let pose = SKUniform(name: "u_pose", vectorFloat4: .zero)
    private let zombie = SKUniform(name: "u_zombie", vectorFloat2: .zero)
    private let role: Float
    private var performance: ButlerPerformance
    private var previousTime: Double?
    let shader: SKShader

    init?(personality: ButlerPersonality) {
        guard
            let url = Bundle.main.url(forResource: "ButlerPortrait", withExtension: "fsh"),
            let source = try? String(contentsOf: url, encoding: .utf8),
            let (strip, maps) = Self.textures(for: personality)
        else { return nil }
        performance = ButlerPerformance(personality)
        role = personality == .shy ? 0 : (personality == .insistent ? 1 : 2)
        shader = SKShader(
            source: "vec2 portraitUV(vec2 p) { return vec2(p.x, 1.0 - p.y); }\n" + source,
            uniforms: [
                SKUniform(name: "u_strip", texture: strip), SKUniform(name: "u_maps", texture: maps), act, pose, zombie,
            ]
        )
    }

    private static func textures(for personality: ButlerPersonality) -> (SKTexture, SKTexture)? {
        if let pair = cache[personality] { return pair }
        let key = personality.rawValue
        guard
            let root = Bundle.main.resourceURL?.appendingPathComponent("expression-atlas"),
            let manifest = try? ButlerExpressionAtlasManifest.load(
                from: root.appendingPathComponent("nb3-expression-atlas.json")),
            manifest.schemaVersion == 1, manifest.dryRun == false,
            manifest.frameOrder == ButlerExpressionFrameKind.allCases.map(\.rawValue),
            let entry = try? manifest.metadata(for: personality), entry.personality == key,
            entry.columns == 4, entry.rows == 1, entry.stripImage == "\(key)-expression-strip.png",
            let data = try? Data(contentsOf: root.appendingPathComponent("portraits.json")),
            let maps = try? JSONDecoder().decode([String: MapDescriptor].self, from: data),
            let map = maps[key], map.map == "\(key)-pvmap.png",
            let strip = texture(root.appendingPathComponent(entry.stripImage), expected: entry.atlasSize),
            let surface = texture(root.appendingPathComponent(map.map), expected: map.mapSize)
        else { return nil }
        cache[personality] = (strip, surface)
        return (strip, surface)
    }

    private static func texture(_ url: URL, expected: [Int]) -> SKTexture? {
        guard let image = NSImage(contentsOf: url),
            let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            expected == [bitmap.width, bitmap.height], bitmap.height <= ButlerMotionScene.maximumTextureHeight
        else { return nil }
        let result = SKTexture(cgImage: bitmap)
        result.filteringMode = .linear
        return result
    }

    func reset() {
        guard previousTime != nil else { return }
        performance = ButlerPerformance(performance.personality)
        previousTime = nil
    }

    func update(time: Double, speaking: Bool, intensity: Float) {
        if let previousTime, time < previousTime { reset() }
        let frame = performance.step(time: time, delta: time - (previousTime ?? time), speaking: speaking)
        previousTime = time
        act.vectorFloat4Value = frame.act
        zombie.vectorFloat2Value = frame.zombie
        pose.vectorFloat4Value = SIMD4(frame.pose.x, frame.pose.y, min(1, intensity), role)
    }
}
