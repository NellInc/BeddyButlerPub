import AVFoundation
import Foundation
import OSLog

enum ButlerPersonality: String, CaseIterable, Identifiable, Codable, Sendable {
    case shy
    case insistent
    case zombie

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shy: "Shy"
        case .insistent: "Insistent"
        case .zombie: "Zombie"
        }
    }

    var rigAssetName: String { "\(title)Rig" }
    var indefiniteArticle: String { self == .insistent ? "an" : "a" }
    var sampleLabel: String { "Hear \(indefiniteArticle) \(title) Sample" }

    var guidance: String {
        switch self {
        case .shy:
            "A discreet reminder from across the room."
        case .insistent:
            "A firmer prompt when subtle hints are too easy to ignore."
        case .zombie:
            "The theatrical last resort for determined night owls."
        }
    }

    func capped(at maximum: ButlerPersonality) -> ButlerPersonality {
        let order: [ButlerPersonality] = [.shy, .insistent, .zombie]
        return order[min(order.firstIndex(of: self) ?? 0, order.firstIndex(of: maximum) ?? 0)]
    }

    var escalated: ButlerPersonality {
        switch self {
        case .shy: .insistent
        case .insistent, .zombie: .zombie
        }
    }

    static func parse(storedValue: String?) -> ButlerPersonality? {
        guard let storedValue else { return nil }
        return Self.allCases.first {
            $0.rawValue.caseInsensitiveCompare(storedValue) == .orderedSame
                || $0.title.caseInsensitiveCompare(storedValue) == .orderedSame
        }
    }

    init(storedValue: String?, fallback: ButlerPersonality = .shy) {
        self = Self.parse(storedValue: storedValue) ?? fallback
    }
}

struct AudioLibrary {
    let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    func clips(for personality: ButlerPersonality) -> [URL] {
        let allClips = bundle.urls(forResourcesWithExtension: "mp3", subdirectory: nil) ?? []
        return Self.clips(for: personality, among: allClips)
    }

    static func clips(for personality: ButlerPersonality, among urls: [URL]) -> [URL] {
        urls
            .filter {
                $0.pathExtension.caseInsensitiveCompare("mp3") == .orderedSame
                    && $0.lastPathComponent.localizedCaseInsensitiveContains(personality.title)
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

struct AudioClipSelector {
    private var remaining: [ButlerPersonality: [URL]] = [:]
    private var lastSelected: [ButlerPersonality: URL] = [:]

    mutating func next(
        for personality: ButlerPersonality,
        from clips: [URL],
        shuffle: ([URL]) -> [URL] = { $0.shuffled() }
    ) -> URL? {
        guard !clips.isEmpty else { return nil }

        var queue = remaining[personality] ?? []
        let available = Set(clips)
        queue.removeAll { !available.contains($0) }

        if queue.isEmpty {
            queue = shuffle(clips)
            if queue.count > 1, queue.first == lastSelected[personality] {
                queue.swapAt(0, 1)
            }
        }

        let selected = queue.removeFirst()
        remaining[personality] = queue
        lastSelected[personality] = selected
        return selected
    }
}

enum AudioPlayerError: LocalizedError {
    case noClips(ButlerPersonality)
    case playbackRefused(URL)
    case playbackFailed(URL, Error)

    var errorDescription: String? {
        switch self {
        case .noClips(let personality):
            "No \(personality.title) voice clips were found in the app bundle."
        case .playbackRefused:
            "macOS could not start the voice clip."
        case .playbackFailed(_, let error):
            "Could not play the voice clip: \(error.localizedDescription)"
        }
    }
}

@MainActor
protocol AudioPlaying: AnyObject {
    var playingPersonality: ButlerPersonality? { get }
    @discardableResult
    func play(_ personality: ButlerPersonality, volume: Double) throws -> URL
    /// Smoothly updates the volume of any clip that is still playing.
    func updateVolume(_ volume: Double)
    /// Fades out and stops any clip that is still playing.
    func stop()
}

extension AudioPlaying {
    var playingPersonality: ButlerPersonality? { nil }
    func updateVolume(_ volume: Double) {}
}

@MainActor
final class AudioPlayer: AudioPlaying {
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "BeddyButler",
        category: "audio"
    )
    private let library: AudioLibrary
    private var cachedClips: [ButlerPersonality: [URL]] = [:]
    private var player: AVAudioPlayer?
    private var selectedVoice: ButlerPersonality?
    var playingPersonality: ButlerPersonality? {
        player?.isPlaying == true ? selectedVoice : nil
    }

    private var clipSelector = AudioClipSelector()
    private static let fadeOutDuration: TimeInterval = 0.2

    init(library: AudioLibrary = AudioLibrary()) {
        self.library = library
    }

    @discardableResult
    func play(_ personality: ButlerPersonality, volume: Double = 1) throws -> URL {
        let clips =
            cachedClips[personality]
            ?? {
                let discovered = library.clips(for: personality)
                if !discovered.isEmpty {
                    cachedClips[personality] = discovered
                }
                return discovered
            }()
        guard !clips.isEmpty else {
            throw AudioPlayerError.noClips(personality)
        }

        var failed: Set<URL> = []
        var lastError: Error?
        while failed.count < clips.count {
            let candidates = failed.isEmpty ? clips : clips.filter { !failed.contains($0) }
            guard let clip = clipSelector.next(for: personality, from: candidates) else {
                break
            }
            do {
                let nextPlayer = try AVAudioPlayer(contentsOf: clip)
                nextPlayer.volume = Self.amplitude(forSliderPosition: volume)
                guard nextPlayer.prepareToPlay(), nextPlayer.play() else {
                    throw AudioPlayerError.playbackRefused(clip)
                }
                let previous = player
                player = nextPlayer
                selectedVoice = personality
                if let previous, previous.isPlaying {
                    fadeOutAndStop(previous)
                }
                return clip
            } catch let error as AudioPlayerError {
                logger.error("Could not play \(clip.lastPathComponent, privacy: .public)")
                failed.insert(clip)
                lastError = error
            } catch {
                logger.error(
                    "Could not play \(clip.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                failed.insert(clip)
                lastError = AudioPlayerError.playbackFailed(clip, error)
            }
        }
        throw lastError ?? AudioPlayerError.noClips(personality)
    }

    func updateVolume(_ volume: Double) {
        guard let player, player.isPlaying else { return }
        player.setVolume(Self.amplitude(forSliderPosition: volume), fadeDuration: 0.05)
    }

    func stop() {
        guard let fading = player else { return }
        player = nil
        fadeOutAndStop(fading)
    }

    private func fadeOutAndStop(_ fading: AVAudioPlayer) {
        guard fading.isPlaying else { return }
        fading.setVolume(0, fadeDuration: Self.fadeOutDuration)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.fadeOutDuration))
            fading.stop()
        }
    }

    /// Maps the linear volume slider to a squared amplitude so quiet settings stay usable.
    static func amplitude(forSliderPosition volume: Double) -> Float {
        let finiteVolume = volume.isFinite ? volume : AppSettings.defaultVoiceVolume
        let position = min(max(finiteVolume, 0), 1)
        return Float(position * position)
    }
}
