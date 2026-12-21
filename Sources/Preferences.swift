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
    case high, hz90, adaptive, standard, demand
    func target(limit: Int, active: Bool = true, moving: Bool = true,
                constrained: Bool = false) -> Int {
        guard active, limit > 0, self != .demand else { return 0 }
        if (self == .adaptive || constrained) && !moving { return 0 }
        return min(limit, constrained || self == .standard ? 60 : (self == .hz90 ? 90 : 120))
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

enum ConfirmationKind: String, CaseIterable, Identifiable, Sendable {
    case general, rewind, cut, jump, warp, title, exit, memory, save, load, overwrite, delete
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "一般操作"
        case .rewind: return "回到开头"
        case .cut: return "略过当前段落"
        case .jump: return "跳到下一段"
        case .warp: return "跳到选项"
        case .title: return "返回标题"
        case .exit: return "结束本次游戏"
        case .memory: return "退出回想"
        case .save: return "写入新存档"
        case .load: return "读取存档"
        case .overwrite: return "覆盖存档"
        case .delete: return "删除存档"
        }
    }
}

enum DialogueFont: String, Codable, CaseIterable, Identifiable, Sendable {
    case song, hei, rounded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .song: return "宋体"
        case .hei: return "黑体"
        case .rounded: return "圆体"
        }
    }
}

struct Preferences: Codable, Equatable {
    var subtitles: SubtitleLanguage = .zh
    var voice: VoiceLanguage = .ja
    var perSpeaker: [String: VoiceLanguage] = [:]
    private var pitchOffsets: [String: Double] = [:]
    var actorGains: [String:Double]?
    var volume: Double = 0.86
    // Optional persisted fields allow in-place upgrades from earlier profiles.
    private var gameSwitches: [String:Bool]?
    private var gameValues: [String:Double]?
    private var face: DialogueFont?
    private var decisions: [String:Int]?
    private var confirmations: [String:Bool]?
    var font: DialogueFont {
        get { face ?? .song }
        set { face = newValue }
    }
    subscript(option key: String, default fallback: Bool) -> Bool {
        get { gameSwitches?[key] ?? fallback }
        set {
            if gameSwitches == nil { gameSwitches = [:] }
            gameSwitches?[key] = newValue
        }
    }
    private subscript(value key: String, default fallback: Double, range bounds: ClosedRange<Double>) -> Double {
        get { (gameValues?[key] ?? fallback).clamped(to:bounds) }
        set {
            if gameValues == nil { gameValues = [:] }
            gameValues?[key] = newValue.clamped(to:bounds)
        }
    }
    var stopOnTurn: Bool {
        get { self[option:"stopOnTurn",default:true] }
        set { self[option:"stopOnTurn",default:true] = newValue }
    }
    var hideDuringSpeech: Bool {
        get { self[option:"hideDuringSpeech",default:false] }
        set { self[option:"hideDuringSpeech",default:false] = newValue }
    }
    var singleClick: Bool {
        get { self[option:"singleClick",default:true] }
        set { self[option:"singleClick",default:true] = newValue }
    }
    var bold: Bool {
        get { self[option:"bold",default:false] }
        set { self[option:"bold",default:false] = newValue }
    }
    var highlightChoices: Bool {
        get { self[option:"choiceColor",default:true] }
        set { self[option:"choiceColor",default:true] = newValue }
    }
    var previewInserts: Bool {
        get { self[option:"preview",default:true] }
        set { self[option:"preview",default:true] = newValue }
    }
    var pinCommandBar: Bool {
        get { self[option:"pin",default:true] }
        set { self[option:"pin",default:true] = newValue }
    }
    var fullscreen: Bool {
        get { self[option:"fullscreen",default:true] }
        set { self[option:"fullscreen",default:true] = newValue }
    }
    var buttonsOpacity: Double {
        get { self[value:marginText ? "marginControls":"overlayControls",default:1,range:0.15...1] }
        set { self[value:marginText ? "marginControls":"overlayControls",default:1,range:0.15...1] = newValue }
    }
    var frameOpacity: Double {
        get { self[value:marginText ? "marginFrame":"overlayFrame",default:opacity,range:0...1] }
        set { self[value:marginText ? "marginFrame":"overlayFrame",default:opacity,range:0...1] = newValue }
    }
    var femaleVolume: Double {
        get { self[value:"female",default:1,range:0...1] }
        set { self[value:"female",default:1,range:0...1] = newValue }
    }
    var maleVolume: Double {
        get { self[value:"male",default:1,range:0...1] }
        set { self[value:"male",default:1,range:0...1] = newValue }
    }
    var otherVolume: Double {
        get { self[value:"others",default:1,range:0...1] }
        set { self[value:"others",default:1,range:0...1] = newValue }
    }
    var typeDelay: Double {
        get { self[value:"textMS",default:5,range:0...100] }
        set { self[value:"textMS",default:5,range:0...100] = newValue }
    }
    var autoWait: Double {
        get { self[value:"autoMS",default:1000,range:500...8500] }
        set { self[value:"autoMS",default:1000,range:500...8500] = newValue }
    }
    var insertWait: Double {
        get { self[value:"insertMS",default:1000,range:500...2000] }
        set { self[value:"insertMS",default:1000,range:500...2000] = newValue }
    }
    func confirm(_ kind: ConfirmationKind) -> Bool {
        confirmations?[kind.rawValue] ?? true
    }
    mutating func setConfirm(_ kind: ConfirmationKind, _ state: Bool) {
        if confirmations == nil { confirmations = [:] }
        confirmations?[kind.rawValue] = state
    }
    func choice(_ group: String) -> Int { decisions?[group] ?? -1 }
    mutating func choose(_ group: String, _ item: Int) {
        if decisions == nil { decisions = [:] }
        decisions?[group] = item < 0 ? nil : item
    }
    var playbackRate: Double { speed.clamped(to:0.5...2) }
    var rateLabel: String {
        let percent = Int((playbackRate*100).rounded())
        if percent % 100 == 0 { return "\(percent/100)×" }
        return String(format:percent % 10 == 0 ? "%.1f×":"%.2f×",playbackRate)
    }
    static let rates: [Double] = [0.5,0.75,1,1.25,1.5,1.75,2]
    mutating func cycleSpeed() {
        speed = Self.rates.first(where:{ $0 > playbackRate+0.001 }) ?? 0.5
    }
    func groupGain(_ channel: Int?) -> Double {
        guard let channel else { return 1 }
        return channel >= 12 ? maleVolume : femaleVolume * (channel == 0 ? otherVolume : 1)
    }

    func gain(for speaker:String) -> Double {
        (actorGains?[speaker] ?? 1).clamped(to:0 ... 1)
    }

    func effectiveVolume(_ speaker:String, channel:Int? = nil) -> Double {
        volume.clamped(to:0 ... 1) * gain(for:speaker) * groupGain(channel)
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
        let duration = autoWait / 1000 + Double(text.count) * (0.120 + typeDelay/1000)
        return (duration / playbackRate).clamped(to:0.45...60)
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
