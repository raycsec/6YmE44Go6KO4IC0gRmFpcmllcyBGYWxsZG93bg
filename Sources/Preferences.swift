import Foundation

enum SubtitleLanguage: String, Codable, CaseIterable, Identifiable {
    case zh, ja, both
    var id: String { rawValue }
    var label: String {
        switch self {
        case .zh: return "简体中文"
        case .ja: return "日文"
        case .both: return "双语"
        }
    }
}

enum VoiceLanguage: String, Codable, CaseIterable, Identifiable {
    case ja, zh
    var id: String { rawValue }
    var label: String { self == .ja ? "日语原声" : "中文配音" }
    var short: String { self == .ja ? "日" : "中" }
}

/// Process-wide values set in iOS Settings. They are never stored in a title's
/// preferences, included in a save, or reset by the in-game defaults command.
enum DisplayPace: String, CaseIterable, Sendable {
    case high, adaptive, standard, demand
    func target(limit: Int, active: Bool = true, moving: Bool = true,
                constrained: Bool = false) -> Int {
        guard active, limit > 0, self != .demand else { return 0 }
        if (self == .adaptive || constrained) && !moving { return 0 }
        return min(limit, constrained || self == .standard ? 60 : 120)
    }
}

enum DisplayResolution: String, CaseIterable, Sendable {
    case screen, source, p720, p1080, p1440
    var heightLimit: Int? {
        switch self {
        case .screen, .source: return nil
        case .p720: return 720
        case .p1080: return 1080
        case .p1440: return 1440
        }
    }
}

/// Mirrors the three native MTLFXSpatialScalerColorProcessingMode cases.
enum SpatialColor: String, CaseIterable, Sendable {
    case perceptual, linear, hdr
}

struct RendererOptions: Equatable, Sendable {
    let pace: DisplayPace
    let resolution: DisplayResolution
    let metalFX: Bool
    let spatialColor: SpatialColor
    let hdrDisplay: Bool
    let appleHUD: Bool
    let counter: Bool
    let prefetch: Bool

    init(defaults: UserDefaults = .standard) {
        pace = DisplayPace(rawValue: defaults.string(forKey: "RendererCadence") ?? "") ?? .high
        resolution = DisplayResolution(rawValue: defaults.string(forKey: "RendererResolution") ?? "") ?? .screen
        metalFX = defaults.bool(forKey: "RendererMetalFX")
        hdrDisplay = defaults.bool(forKey:"RendererHDRDisplay")
        spatialColor = SpatialColor(rawValue:defaults.string(forKey:"RendererColorMode") ?? "") ?? .perceptual
        appleHUD = defaults.bool(forKey: "MetalHUDForceEnabled")
        counter = defaults.bool(forKey: "RendererFrameCounter")
        prefetch = (defaults.object(forKey: "RendererPreload") as? Bool) ?? true
    }
}

struct Preferences: Codable, Equatable {
    var subtitles: SubtitleLanguage = .zh
    var voice: VoiceLanguage = .ja
    var perSpeaker: [String: VoiceLanguage] = [:]
    private var pitchOffsets: [String: Double] = [:]
    var actorGains: [String:Double]?
    var volume: Double = 0.86

    func gain(for speaker:String) -> Double {
        (actorGains?[speaker] ?? 1).clamped(to:0 ... 1)
    }

    func effectiveVolume(_ speaker:String) -> Double {
        volume.clamped(to:0 ... 1) * gain(for:speaker)
    }

    mutating func setGain(_ gain:Double, speaker:String) {
        var gains = actorGains ?? [:]
        if gain >= 1 { gains.removeValue(forKey:speaker) }
        else { gains[speaker] = max(0,gain) }
        actorGains = gains
    }
    static func defaults(for mix: InitialMix?) -> Preferences {
        var p = Preferences()
        if let mix, mix.valid {
            p.volume=mix.speech
            p.effectVolume=mix.effects
            p.musicVolume=mix.music
        }
        return p
    }
    var musicVolume: Double = 0.3
    var effectVolume: Double = 0.55
    var textSize: Double = 20
    var speed: Double = 1
    var opacity: Double = 0.89
    var haptics = true
    var swipes = true
    var doubleTapAuto = false
    var holdSkip = true
    var reducedMotion = false
    var skipUnread = false
    var useMarginText: Bool? = nil
    var marginText: Bool { useMarginText ?? true }
    var toggles: [Int: Bool] = [:]

    func initialFlags(_ settings: [ScriptSetting]?) -> [Int: Int] {
        var values: [Int: Int] = [:]
        for option in settings ?? [] {
            values[option.flag] = (toggles[option.flag] ?? option.enabled) ? 1 : 0
        }
        return values
    }

    func language(for speaker: String) -> VoiceLanguage {
        perSpeaker[speaker] ?? voice
    }

    func pitch(for speaker: String, language: VoiceLanguage) -> Double {
        pitchOffsets[language.rawValue + ":" + speaker, default: 0].clamped(to: -4 ... 4)
    }

    mutating func setPitch(_ value: Double, speaker: String, language: VoiceLanguage) {
        let key = language.rawValue + ":" + speaker
        let semitones = (value.clamped(to: -4 ... 4) * 10).rounded() / 10
        if semitones == 0 { pitchOffsets.removeValue(forKey: key) }
        else { pitchOffsets[key] = semitones }
    }

    func seconds(for text: String) -> TimeInterval {
        let duration = 0.85 + Double(text.count) * 0.129
        return min(max(duration / speed.clamped(to: 0.5 ... 2), 1.25), 35)
    }

    mutating func sanitize(hasJapanese: Bool) {
        if !hasJapanese { subtitles = .zh }
        volume = volume.clamped(to: 0 ... 1)
        musicVolume = musicVolume.clamped(to: 0 ... 1)
        effectVolume = effectVolume.clamped(to: 0 ... 1)
        textSize = textSize.clamped(to: 16 ... 32)
        speed = speed.clamped(to: 0.5 ... 2)
        opacity = opacity.clamped(to: 0.6 ... 1)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
