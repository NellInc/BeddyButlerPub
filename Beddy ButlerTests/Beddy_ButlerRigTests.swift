import SpriteKit
import UniformTypeIdentifiers
import XCTest

@testable import Beddy_Butler

@MainActor
private final class LiveFrameProbe: NSObject, @preconcurrency SKSceneDelegate {
    var timestamps: [Double] = []
    func didFinishUpdate(for scene: SKScene) { timestamps.append(CACurrentMediaTime()) }
}

final class Beddy_ButlerRigTests: XCTestCase {
    @MainActor
    func testFullFigureScaleAndGroundLineIgnoreTransparentMargins() throws {
        let scene = ButlerMotionScene()
        for size in [CGSize(width: 240, height: 400), CGSize(width: 144, height: 172)] {
            scene.size = size
            var heights: [CGFloat] = []
            var soles: [CGFloat] = []
            for personality in ButlerPersonality.allCases {
                scene.configure(personality: personality, motionEnabled: false, contentMode: .fit, intensity: 1)
                let sprite = try XCTUnwrap(scene.children.first as? SKSpriteNode)
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(sprite.texture).cgImage())
                let rows = (0..<bitmap.pixelsHigh).filter { row in
                    (0..<bitmap.pixelsWide).contains { col in
                        (bitmap.colorAt(x: col, y: row)?.alphaComponent ?? 0) > 0.19
                    }
                }
                let top = try XCTUnwrap(rows.first)
                let bottom = try XCTUnwrap(rows.last) + 1
                let step = sprite.size.height / CGFloat(bitmap.pixelsHigh)
                heights.append(CGFloat(bottom - top) * step)
                soles.append(sprite.frame.maxY - CGFloat(bottom) * step)
            }
            XCTAssertLessThan(try XCTUnwrap(heights.max()) - XCTUnwrap(heights.min()), 2)
            XCTAssertLessThan(try XCTUnwrap(soles.max()) - XCTUnwrap(soles.min()), 2)
        }
    }

    @MainActor
    func testZombieTrouserSeamNeverFoldsBackAcrossItself() throws {
        let motion = try XCTUnwrap(ButlerArticulatedMotion.load(.zombie))
        for i in 0..<motion.positions.count {
            let index = i % motion.vertexCount
            let point = motion.sourcePositions[index]
            guard point.y < 0.34, point.x > 0.6, point.x < 0.85 else { continue }
            XCTAssertGreaterThan(motion.positions[i + 1].x, motion.positions[i].x)
        }
    }

    @MainActor
    func testPortraitBlinksOnStationaryMeshAndRestoresOriginal() throws {
        for personality in ButlerPersonality.allCases {
            let scene = ButlerMotionScene()
            scene.configure(personality: personality, motionEnabled: true, contentMode: .fit, intensity: 1)
            let sprite = try XCTUnwrap(scene.children.first as? SKSpriteNode)
            let original = try XCTUnwrap(sprite.texture)
            let shader = try XCTUnwrap(sprite.shader)
            let act = try XCTUnwrap(shader.uniformNamed("u_act"))
            let view = SKView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            var seen = Set<Int>()
            scene.playingVoice = { personality }
            for tick in 1...360 {
                scene.applyPose(at: Double(tick) / 60)
                let lid = act.vectorFloat4Value.x
                seen.insert(lid > 0.74 ? 2 : (lid > 0.12 ? 1 : 0))
            }
            XCTAssertEqual(seen, [0, 1, 2])
            XCTAssertGreaterThan(act.vectorFloat4Value.y, 0.99)
            scene.playingVoice = { nil }
            scene.applyPose(at: 0)
            XCTAssertEqual(act.vectorFloat4Value.y, 0)
            // Same body pose, lighting and eyes, only lid closure changes.
            func readback(_ lid: Float) throws -> Data {
                act.vectorFloat4Value = SIMD4(lid, 0, 0, 0)
                let image = try XCTUnwrap(view.texture(from: sprite)).cgImage()
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                if let folder = ProcessInfo.processInfo.environment["BEDDY_PORTRAIT_PROOF_DIR"] {
                    try data.write(
                        to: URL(fileURLWithPath: folder).appendingPathComponent("\(personality.rawValue)-\(lid).png"))
                }
                return data
            }
            let open = try readback(0)
            let closed = try readback(1)
            XCTAssertNotEqual(open, closed, "Lid motion must change real rendered pixels")
            scene.configure(personality: personality, motionEnabled: true, contentMode: .fit, intensity: 0)
            XCTAssertNil(sprite.shader)
            XCTAssertNil(sprite.warpGeometry)
            XCTAssertTrue(sprite.texture === original)
            scene.configure(personality: personality, motionEnabled: false, contentMode: .fit, intensity: 1)
            XCTAssertNil(sprite.shader)
            XCTAssertTrue(sprite.texture === original)
        }
    }

    @MainActor
    func testZombieTwoEyesAndGrin() throws {
        let scene = ButlerMotionScene()
        scene.configure(personality: .zombie, motionEnabled: true, contentMode: .fit, intensity: 1)
        let node = try XCTUnwrap(scene.children.first as? SKSpriteNode)
        let shader = try XCTUnwrap(node.shader)
        let act = try XCTUnwrap(shader.uniformNamed("u_act"))
        let extra = try XCTUnwrap(shader.uniformNamed("u_zombie"))
        for speaking in [false, true] {
            scene.playingVoice = { speaking ? .zombie : nil }
            var closed = false
            var reopened = false
            for tick in 1...900 {
                let frame = (speaking ? 900 : 0) + tick
                scene.applyPose(at: Double(frame) / 60)
                let face = act.vectorFloat4Value.x
                let stalk = extra.vectorFloat2Value.x
                XCTAssertEqual(face, stalk, "Zombie eyelids diverged at frame \(frame)")
                if face > 0.74 { closed = true }
                if closed && face < 0.12 { reopened = true }
                if speaking && tick == 18 { XCTAssertEqual(extra.vectorFloat2Value.y, 1) }
            }
            XCTAssertTrue(reopened, "Expected a complete blink (speaking: \(speaking))")
        }
        scene.playingVoice = { nil }
        scene.applyPose(at: 0)
        XCTAssertEqual(extra.vectorFloat2Value, .zero)

        // Hold the lighting and mesh fixed. Verify the two lids and grin independently.
        let view = SKView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        func render(_ name: String, _ face: Float, _ stalk: Float, _ grin: Float) throws -> Data {
            act.vectorFloat4Value = SIMD4(face, 0, 0, 0)
            extra.vectorFloat2Value = SIMD2(stalk, grin)
            let image = try XCTUnwrap(view.texture(from: node)).cgImage()
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            if let dir = ProcessInfo.processInfo.environment["BEDDY_PORTRAIT_PROOF_DIR"] {
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("zombie-\(name).png"))
            }
            return data
        }
        let rest = try render("rest", 0, 0, 0)
        let face = try render("face", 1, 0, 0)
        let stalk = try render("stalk", 0, 1, 0)
        let half = try render("half", 0.5, 0.5, 0)
        let closed = try render("closed", 1, 1, 0)
        let grin = try render("grin", 0, 0, 1)
        let both = try render("both", 1, 1, 1)
        XCTAssertEqual(Set([rest, face, stalk, half, closed, grin, both]).count, 7)
    }

    @MainActor
    func testLiveAnimationTimingCapture() async throws {
        guard let directory = ProcessInfo.processInfo.environment["BEDDY_MOTION_PROOF_DIR"] else {
            throw XCTSkip("Opt-in live window timing capture requires BEDDY_MOTION_PROOF_DIR")
        }
        let output = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: NSRect(x: 180, y: 180, width: 720, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Beddy Butler animation timing review"
        window.isReleasedWhenClosed = false
        var views: [ButlerMotionSKView] = []
        var probes: [LiveFrameProbe] = []
        for (i, personality) in ButlerPersonality.allCases.enumerated() {
            let view = ButlerMotionSKView(frame: NSRect(x: i * 240, y: 0, width: 240, height: 400))
            window.contentView!.addSubview(view)
            views.append(view)
            let probe = LiveFrameProbe()
            probes.append(probe)
            view.configure(
                personality: personality, motionEnabled: true, isVisible: true,
                contentMode: .fit, intensity: 1)
        }
        if ProcessInfo.processInfo.environment["BEDDY_BUTLER_RIG_CAPTURE"] == "1" {
            // Capture mode keeps the live SpriteKit views updating even when occluded.
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        defer {
            for view in views { view.stopRendering() }
            window.close()
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        for (view, probe) in zip(views, probes) {
            try XCTUnwrap(view.scene).delegate = probe
            probe.timestamps = []
        }
        for sample in 0..<4 {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            for (i, view) in views.enumerated() {
                let texture = try XCTUnwrap(view.texture(from: try XCTUnwrap(view.scene)))
                let bitmap = NSBitmapImageRep(cgImage: texture.cgImage())
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(
                        to: output.appendingPathComponent(
                            "native-\(ButlerPersonality.allCases[i].rawValue)-\(sample).png"))
            }
        }
        // Measure separately: texture readback and PNG encoding deliberately stall the render thread.
        for probe in probes { probe.timestamps = [] }
        try await Task.sleep(nanoseconds: 12_000_000_000)
        var results: [[String: Any]] = []
        for (i, probe) in probes.enumerated() {
            let intervals = zip(probe.timestamps.dropFirst(), probe.timestamps).map { ($0 - $1) * 1000 }.sorted()
            XCTAssertGreaterThan(intervals.count, 100, "Live renderer must actually update")
            guard !intervals.isEmpty else { continue }
            results.append([
                "avatar": ButlerPersonality.allCases[i].rawValue, "frames": intervals.count,
                "medianMs": intervals[intervals.count / 2], "p95Ms": intervals[Int(Double(intervals.count) * 0.95)],
                "maxMs": intervals.last!, "gapsOver50Ms": intervals.filter { $0 > 50 }.count,
            ])
        }
        try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("native-timing.json"))
        var singleResults: [[String: Any]] = []
        for (i, view) in views.enumerated() {
            for other in views { other.stopRendering() }
            view.configure(
                personality: ButlerPersonality.allCases[i], motionEnabled: true,
                isVisible: true, contentMode: .fit, intensity: 1)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try XCTUnwrap(view.scene).delegate = probes[i]
            probes[i].timestamps = []
            try await Task.sleep(nanoseconds: 12_000_000_000)
            let t = probes[i].timestamps
            let intervals = zip(t.dropFirst(), t).map { ($0 - $1) * 1000 }.sorted()
            XCTAssertGreaterThan(intervals.count, 100)
            guard !intervals.isEmpty else { continue }
            singleResults.append([
                "avatar": ButlerPersonality.allCases[i].rawValue, "frames": intervals.count,
                "medianMs": intervals[intervals.count / 2], "p95Ms": intervals[Int(Double(intervals.count) * 0.95)],
                "maxMs": intervals.last!, "gapsOver50Ms": intervals.filter { $0 > 50 }.count,
            ])
        }
        try JSONSerialization.data(withJSONObject: singleResults, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("native-single-timing.json"))
    }

    @MainActor
    func testArticulatedAssetsLoopAndRespectReducedMotion() throws {
        for personality in ButlerPersonality.allCases {
            let motion = try XCTUnwrap(ButlerArticulatedMotion.load(personality))
            // geometry(at:) interpolates the last frame back into frame 0, so the wrap step
            // must be no larger than an ordinary step or the loop visibly jumps.
            func frameDelta(_ a: Int, _ b: Int) -> Float {
                (0..<motion.vertexCount).map { i in
                    simd_length(
                        motion.positions[a * motion.vertexCount + i] - motion.positions[b * motion.vertexCount + i])
                }.max() ?? 0
            }
            let largestStep = (0..<(motion.frames - 1)).map { frameDelta($0, $0 + 1) }.max() ?? 0
            XCTAssertGreaterThan(largestStep, 0, "\(personality.title) motion must move")
            XCTAssertLessThanOrEqual(
                frameDelta(motion.frames - 1, 0), largestStep * 1.5, "\(personality.title) loop seam")
            let rest = motion.geometry(at: 2, intensity: 0)
            for i in 0..<rest.vertexCount {
                XCTAssertEqual(rest.destPosition(at: i), rest.sourcePosition(at: i))
            }
            let scene = ButlerMotionScene()
            scene.configure(personality: personality, motionEnabled: true, contentMode: .fit, intensity: 1)
            let sprite = try XCTUnwrap(scene.children.compactMap { $0 as? SKSpriteNode }.last)
            XCTAssertNotNil(sprite.warpGeometry)
            scene.configure(personality: personality, motionEnabled: false, contentMode: .fit, intensity: 1)
            XCTAssertNil(sprite.warpGeometry)
            scene.configure(personality: personality, motionEnabled: true, contentMode: .fit, intensity: 1)
            XCTAssertEqual(sprite.subdivisionLevels, 0)
            // Validate the live scene's interpolated mesh and native GPU output.
            scene.applyPose(at: 0)
            let first = try XCTUnwrap(sprite.warpGeometry as? SKWarpGeometryGrid)
            scene.applyPose(at: motion.duration * 0.43)
            let second = try XCTUnwrap(sprite.warpGeometry as? SKWarpGeometryGrid)
            XCTAssertTrue(
                (0..<first.vertexCount).contains {
                    first.destPosition(at: $0) != second.destPosition(at: $0)
                }, "Native poses must change")
            for sample in 0...120 {
                let pose = motion.geometry(at: motion.duration * Double(sample) / 120, intensity: 1)
                for i in 0..<pose.vertexCount {
                    let p = pose.destPosition(at: i)
                    XCTAssertTrue(p.x.isFinite && p.y.isFinite)
                }
            }
            let view = SKView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
            view.presentScene(scene)
            var renderedFrames: [Data] = []
            for (index, time) in [0.0, motion.duration * 0.43].enumerated() {
                scene.applyPose(at: time)
                let texture = try XCTUnwrap(view.texture(from: sprite))
                let bitmap = NSBitmapImageRep(cgImage: texture.cgImage())
                let pixels = try XCTUnwrap(bitmap.bitmapData)
                XCTAssertTrue(
                    (0..<(bitmap.bytesPerRow * bitmap.pixelsHigh)).contains { pixels[$0] != 0 }, "Blank native render")
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                renderedFrames.append(png)
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
                attachment.name = "beddy-native-\(personality.rawValue)-\(index).png"
                attachment.lifetime = .deleteOnSuccess
                add(attachment)
            }
            XCTAssertNotEqual(renderedFrames[0], renderedFrames[1], "Native poses must visibly change")
            view.presentScene(nil)
        }
        XCTAssertNil(ButlerArticulatedMotion(data: Data()))
        XCTAssertNil(ButlerArticulatedMotion(data: Data(repeating: 0, count: 32)))
    }

    func testRigidChoreographyIsClosedFiniteAndVisuallySafe() {
        for personality in ButlerPersonality.allCases {
            for sample in 0...120 {
                let phase = Float(sample) / 120
                let pose = ButlerRigidMotion.pose(for: personality, phase: phase)

                XCTAssertTrue(pose.translation.x.isFinite)
                XCTAssertTrue(pose.translation.y.isFinite)
                XCTAssertTrue(pose.rotation.isFinite)
                XCTAssertTrue(pose.scale.isFinite)
                XCTAssertTrue((-0.06...0.06).contains(pose.translation.x))
                XCTAssertTrue((-0.06...0.06).contains(pose.translation.y))
                XCTAssertLessThan(abs(pose.rotation), Float.pi / 18)
                XCTAssertTrue((0.94...1.06).contains(pose.scale))
            }

            // pose(phase:) wraps phase 1 back to 0, so compare against the end of the cycle.
            let start = ButlerRigidMotion.pose(for: personality, phase: 0)
            let end = ButlerRigidMotion.pose(for: personality, phase: 0.9999)
            XCTAssertEqual(start.translation.x, end.translation.x, accuracy: 0.001)
            XCTAssertEqual(start.translation.y, end.translation.y, accuracy: 0.001)
            XCTAssertEqual(start.rotation, end.rotation, accuracy: 0.001)
            XCTAssertEqual(start.scale, end.scale, accuracy: 0.001)
        }
    }

    func testEveryPersonalityNowHasClearlyVisibleMovement() {
        for personality in ButlerPersonality.allCases {
            let poses = (0...120).map { sample in
                ButlerRigidMotion.pose(
                    for: personality,
                    phase: Float(sample) / 120
                )
            }
            let maximumTranslation =
                poses.map { pose in
                    sqrt(
                        pose.translation.x * pose.translation.x
                            + pose.translation.y * pose.translation.y
                    )
                }.max() ?? 0
            let maximumRotation = poses.map { abs($0.rotation) }.max() ?? 0
            let maximumScaleChange = poses.map { abs($0.scale - 1) }.max() ?? 0

            XCTAssertGreaterThan(maximumTranslation, 0.014, personality.title)
            XCTAssertGreaterThan(maximumRotation, 0.03, personality.title)
            XCTAssertGreaterThan(maximumScaleChange, 0.006, personality.title)
        }
    }

    func testPersonalitiesHaveDistinctChoreography() {
        let phases: [Float] = [0.17, 0.43, 0.68, 0.89]
        let shy = phases.map { ButlerRigidMotion.pose(for: .shy, phase: $0) }
        let insistent = phases.map { ButlerRigidMotion.pose(for: .insistent, phase: $0) }
        let zombie = phases.map { ButlerRigidMotion.pose(for: .zombie, phase: $0) }

        XCTAssertNotEqual(shy, insistent)
        XCTAssertNotEqual(insistent, zombie)
        XCTAssertNotEqual(shy, zombie)
    }

    func testZeroIntensityIsTheReduceMotionIdentityPose() {
        for personality in ButlerPersonality.allCases {
            let pose = ButlerRigidMotion.pose(
                for: personality,
                phase: 0.37,
                intensity: 0
            )
            XCTAssertEqual(pose, .identity)
        }
    }

    @MainActor
    func testRendererUsesArticulatedMeshAndOriginalTexture() throws {
        let scene = ButlerMotionScene()
        scene.size = CGSize(width: 300, height: 400)

        for personality in ButlerPersonality.allCases {
            scene.configure(
                personality: personality,
                motionEnabled: true,
                contentMode: .fit,
                intensity: 1
            )
            scene.applyPose(at: ButlerRigidMotion.cycleDuration(for: personality) * 0.43)

            let sprite = try XCTUnwrap(
                scene.children.compactMap { $0 as? SKSpriteNode }.last,
                "Missing sprite for \(personality.title)"
            )
            XCTAssertNotNil(sprite.warpGeometry)
            XCTAssertEqual(sprite.xScale, sprite.yScale, accuracy: 0.000_01)
            let texture = try XCTUnwrap(sprite.texture)
            XCTAssertEqual(texture.filteringMode, .linear)
            XCTAssertLessThanOrEqual(
                texture.cgImage().height,
                ButlerMotionScene.maximumTextureHeight,
                "\(personality.title) should be prefiltered before SpriteKit minifies it"
            )
        }
    }

    @MainActor
    func testVisibilityPollingStopsWhenWindowClosesAndResumesOnReopen() async throws {
        let (window, view) = makeRigWindow(motionEnabled: true)
        defer {
            view.stopRendering()
            window.close()
        }
        try await waitForOnScreen(window)
        let pollingStarted = await waitUntil { view.isVisibilityPollingActive }
        XCTAssertTrue(pollingStarted)
        XCTAssertFalse(view.isPaused)

        window.close()
        XCTAssertFalse(view.isVisibilityPollingActive, "Closing must stop polling immediately")
        XCTAssertTrue(view.isPaused)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(view.isVisibilityPollingActive, "Polling must stay stopped while closed")
        XCTAssertTrue(view.isPaused, "Rendering must stay paused while closed")

        window.orderBack(nil)
        let pollingResumed = await waitUntil { view.isVisibilityPollingActive }
        XCTAssertTrue(pollingResumed, "Reopening must resume polling")
        let renderingResumed = await waitUntil { !view.isPaused }
        XCTAssertTrue(renderingResumed, "Reopening must resume the animated preview")
    }

    @MainActor
    func testReducedMotionPreviewRendersOnlyWhenItsInputsChange() async throws {
        let (window, view) = makeRigWindow(motionEnabled: false)
        defer {
            view.stopRendering()
            window.close()
        }
        try await waitForOnScreen(window)
        let pollingStarted = await waitUntil { view.isVisibilityPollingActive }
        XCTAssertTrue(pollingStarted)
        try await Task.sleep(nanoseconds: 600_000_000)
        let probe = LiveFrameProbe()
        try XCTUnwrap(view.scene).delegate = probe

        try await Task.sleep(nanoseconds: 1_600_000_000)
        XCTAssertLessThanOrEqual(probe.timestamps.count, 1, "An unchanged static preview must stay paused")
        XCTAssertTrue(view.isPaused)

        probe.timestamps = []
        view.configure(personality: .shy, motionEnabled: false, isVisible: true, contentMode: .fit, intensity: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(probe.timestamps.count, 0, "Reapplying the same inputs must not redraw")

        view.setFrameSize(NSSize(width: 200, height: 260))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThan(probe.timestamps.count, 0, "Resizing must redraw the static preview")
        XCTAssertTrue(view.isPaused)

        probe.timestamps = []
        view.configure(
            personality: .zombie, motionEnabled: false, isVisible: true, contentMode: .fit, intensity: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThan(probe.timestamps.count, 0, "Changing personality must redraw the static preview")
        XCTAssertTrue(view.isPaused)
    }

    @MainActor
    func testRapidAndOffViewportPersonalitySwitchesNeverStackFadingSprites() throws {
        // 1. 40x rapid burst on ButlerMotionScene never stacks >2 children and strips shaders/warps on outgoing sprites.
        let scene = ButlerMotionScene()
        scene.size = CGSize(width: 144, height: 172)
        let order: [ButlerPersonality] = [.shy, .insistent, .zombie]
        var peakChildren = 0
        for index in 0..<40 {
            let personality = order[index % order.count]
            scene.configure(personality: personality, motionEnabled: true, contentMode: .fit, intensity: 1)
            peakChildren = max(peakChildren, scene.children.count)
            XCTAssertLessThanOrEqual(scene.children.count, 2)
            let sprites = scene.children.compactMap { $0 as? SKSpriteNode }
            if sprites.count == 2 {
                // Outgoing sprite must have its shader and warpGeometry stripped immediately.
                XCTAssertNil(sprites[0].shader)
                XCTAssertNil(sprites[0].warpGeometry)
            }
        }
        XCTAssertLessThanOrEqual(peakChildren, 2)

        // 2. 15x off-viewport switches on ButlerMotionSKView replace immediately without stacking fading sprites.
        let (window, view) = makeRigWindow(motionEnabled: true)
        defer {
            view.stopRendering()
            window.close()
        }
        view.configure(personality: .shy, motionEnabled: true, isVisible: false, contentMode: .fit, intensity: 1)
        for index in 1...15 {
            view.configure(
                personality: order[index % order.count],
                motionEnabled: true,
                isVisible: false,
                contentMode: .fit,
                intensity: 1
            )
        }
        view.configure(personality: .zombie, motionEnabled: true, isVisible: true, contentMode: .fit, intensity: 1)
        let activeScene = try XCTUnwrap(view.scene)
        XCTAssertEqual(activeScene.children.count, 1)
        XCTAssertEqual(activeScene.children.first?.alpha ?? 0, 1, accuracy: 0.001)
    }

    @MainActor
    private func makeRigWindow(motionEnabled: Bool) -> (NSWindow, ButlerMotionSKView) {
        // Exercise real window visibility without taking focus or covering the user's work.
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let window = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: 320, height: 420)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.alphaValue = 0.01
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        let view = ButlerMotionSKView(frame: NSRect(x: 0, y: 0, width: 240, height: 320))
        window.contentView!.addSubview(view)
        view.configure(
            personality: .shy, motionEnabled: motionEnabled, isVisible: true, contentMode: .fit, intensity: 1)
        window.orderBack(nil)
        return (window, view)
    }

    @MainActor
    private func waitForOnScreen(_ window: NSWindow) async throws {
        guard await waitUntil({ window.occlusionState.contains(.visible) }) else {
            throw XCTSkip("Requires a visible window on a live display")
        }
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }
}
