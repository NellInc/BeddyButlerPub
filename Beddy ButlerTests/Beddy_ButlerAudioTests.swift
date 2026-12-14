import AVFoundation
import Foundation
import XCTest

@testable import Beddy_Butler

final class BeddyButlerAudioTests: XCTestCase {
    func testPersonalityMigratesCaseInsensitively() {
        XCTAssertEqual(ButlerPersonality(storedValue: "shy"), .shy)
        XCTAssertEqual(ButlerPersonality(storedValue: "INSISTENT"), .insistent)
        XCTAssertEqual(ButlerPersonality(storedValue: "Zombie"), .zombie)
        XCTAssertEqual(ButlerPersonality(storedValue: "unknown"), .shy)
    }

    func testPersonalityEscalationCapsAtZombie() {
        XCTAssertEqual(ButlerPersonality.shy.escalated, .insistent)
        XCTAssertEqual(ButlerPersonality.insistent.escalated, .zombie)
        XCTAssertEqual(ButlerPersonality.zombie.escalated, .zombie)
    }

    func testStablePersonalityIdentifiersRemainSeparateFromDisplayTitles() {
        XCTAssertEqual(ButlerPersonality.zombie.rawValue, "zombie")
        XCTAssertEqual(ButlerPersonality.zombie.title, "Zombie")
    }

    func testSampleLabelsUseTheCorrectIndefiniteArticle() {
        XCTAssertEqual(ButlerPersonality.shy.sampleLabel, "Hear a Shy Sample")
        XCTAssertEqual(ButlerPersonality.insistent.sampleLabel, "Hear an Insistent Sample")
        XCTAssertEqual(ButlerPersonality.zombie.sampleLabel, "Hear a Zombie Sample")
    }

    @MainActor
    func testVolumeSliderUsesASquaredAmplitudeCurve() {
        XCTAssertEqual(AudioPlayer.amplitude(forSliderPosition: 0), 0)
        XCTAssertEqual(AudioPlayer.amplitude(forSliderPosition: 0.5), 0.25, accuracy: 0.0001)
        XCTAssertEqual(AudioPlayer.amplitude(forSliderPosition: 1), 1)
        XCTAssertEqual(AudioPlayer.amplitude(forSliderPosition: 1.5), 1)
        XCTAssertEqual(AudioPlayer.amplitude(forSliderPosition: -1), 0)
        let fallback = AppSettings.defaultVoiceVolume
        XCTAssertEqual(
            AudioPlayer.amplitude(forSliderPosition: .nan),
            Float(fallback * fallback),
            accuracy: 0.0001
        )
    }

    func testClipSelectorUsesEveryClipBeforeRepeating() throws {
        let clips = [
            URL(fileURLWithPath: "/tmp/one.mp3"),
            URL(fileURLWithPath: "/tmp/two.mp3"),
            URL(fileURLWithPath: "/tmp/three.mp3"),
        ]
        var selector = AudioClipSelector()
        var selected: [URL] = []

        for _ in clips {
            selected.append(
                try XCTUnwrap(selector.next(for: .shy, from: clips, shuffle: { $0 }))
            )
        }

        XCTAssertEqual(Set(selected), Set(clips))
        XCTAssertNotEqual(
            selected.last,
            selector.next(for: .shy, from: clips, shuffle: { $0 })
        )
    }

    func testClipSelectorNeverRepeatsAcrossACycleBoundary() throws {
        let clips = [
            URL(fileURLWithPath: "/tmp/one.mp3"),
            URL(fileURLWithPath: "/tmp/two.mp3"),
            URL(fileURLWithPath: "/tmp/three.mp3"),
        ]
        var selector = AudioClipSelector()
        for expected in clips {
            XCTAssertEqual(selector.next(for: .shy, from: clips, shuffle: { $0 }), expected)
        }

        // The reshuffled cycle starts with the clip that just played, so it must be swapped back.
        let next = try XCTUnwrap(selector.next(for: .shy, from: clips, shuffle: { Array($0.reversed()) }))
        XCTAssertNotEqual(next, clips[2])
        XCTAssertEqual(next, clips[1])
    }

    func testClipSelectorHandlesEmptyAndSingleClipCatalogues() {
        var selector = AudioClipSelector()
        XCTAssertNil(selector.next(for: .shy, from: [], shuffle: { $0 }))

        let only = URL(fileURLWithPath: "/tmp/only.mp3")
        XCTAssertEqual(selector.next(for: .zombie, from: [only], shuffle: { $0 }), only)
        XCTAssertEqual(selector.next(for: .zombie, from: [only], shuffle: { $0 }), only)
    }

    func testLibraryCategorizesClipsByPersonality() {
        let clips = [
            URL(fileURLWithPath: "/tmp/Nell - Shy.01.mp3"),
            URL(fileURLWithPath: "/tmp/Nell - Insistent.01.mp3"),
            URL(fileURLWithPath: "/tmp/Nell - Zombie.01.mp3"),
            URL(fileURLWithPath: "/tmp/Nell - Shy.notes.txt"),
            URL(fileURLWithPath: "/tmp/readme.txt"),
        ]

        XCTAssertEqual(AudioLibrary.clips(for: .shy, among: clips).count, 1)
        XCTAssertEqual(AudioLibrary.clips(for: .insistent, among: clips).count, 1)
        XCTAssertEqual(AudioLibrary.clips(for: .zombie, among: clips).count, 1)
    }

    func testAllBundledVoiceSetsAreAvailable() {
        let library = AudioLibrary(bundle: .main)

        XCTAssertEqual(library.clips(for: .shy).count, 17)
        XCTAssertEqual(library.clips(for: .insistent).count, 19)
        XCTAssertEqual(library.clips(for: .zombie).count, 50)
    }

    func testBundledZombieClipsAreBriefAndDecodable() throws {
        let clips = AudioLibrary(bundle: .main).clips(for: .zombie)

        XCTAssertFalse(clips.isEmpty)
        for clip in clips {
            let player = try AVAudioPlayer(contentsOf: clip)
            XCTAssertLessThanOrEqual(
                player.duration,
                10,
                "\(clip.lastPathComponent) is too long for a bedtime nudge"
            )
        }
    }

    func testPersonalityFallbackSupportsCustomDefaultForMaximumCeiling() {
        XCTAssertEqual(ButlerPersonality(storedValue: "unknown", fallback: .zombie), .zombie)
        XCTAssertEqual(ButlerPersonality(storedValue: nil, fallback: .zombie), .zombie)
        XCTAssertEqual(ButlerPersonality(storedValue: "insistent", fallback: .zombie), .insistent)
        XCTAssertNil(ButlerPersonality.parse(storedValue: "unknown"))
        XCTAssertEqual(ButlerPersonality.parse(storedValue: "Zombie"), .zombie)
    }

    @MainActor
    func testAudioPlayerAutoSkipsCorruptClipToValidSiblingWithinSinglePlayCall() throws {
        let validSource = try XCTUnwrap(AudioLibrary(bundle: .main).clips(for: .shy).first)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeddyAudioSkipTests-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = tempRoot.appendingPathComponent("TestClips.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let validCopy = bundleURL.appendingPathComponent("Shy-Valid.mp3")
        let corruptCopy = bundleURL.appendingPathComponent("Shy-Corrupt.mp3")
        try FileManager.default.copyItem(at: validSource, to: validCopy)
        try Data("not a valid mp3 stream".utf8).write(to: corruptCopy)

        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let player = AudioPlayer(library: AudioLibrary(bundle: bundle))
        defer { player.stop() }

        for attempt in 0..<6 {
            let played = try player.play(.shy, volume: 0)
            XCTAssertEqual(
                played.lastPathComponent,
                "Shy-Valid.mp3",
                "Play attempt \(attempt) should auto-skip corrupt clip"
            )
        }

        // When every clip is corrupt, play() must try each clip once and throw cleanly.
        let allCorruptBundleURL = tempRoot.appendingPathComponent("AllCorrupt.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: allCorruptBundleURL, withIntermediateDirectories: true)
        try Data("bad 1".utf8).write(to: allCorruptBundleURL.appendingPathComponent("Shy-Bad1.mp3"))
        try Data("bad 2".utf8).write(to: allCorruptBundleURL.appendingPathComponent("Shy-Bad2.mp3"))

        let allCorruptBundle = try XCTUnwrap(Bundle(url: allCorruptBundleURL))
        let failingPlayer = AudioPlayer(library: AudioLibrary(bundle: allCorruptBundle))
        XCTAssertThrowsError(try failingPlayer.play(.shy, volume: 0)) { error in
            guard case AudioPlayerError.playbackFailed = error else {
                return XCTFail("Expected playbackFailed, got \(error)")
            }
        }
    }
}
