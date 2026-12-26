import Foundation

/// This flag is set by the private product builder only. Never infer a
/// bundled voice from an arbitrary file or an editable preference.
enum EmbeddedSpeech {
    static let required = Bundle.main.object(forInfoDictionaryKey:"SpeechEmbeddedModelRequired") as? Bool == true
    static let actor = "@narrator.zh.v1"
    // Only a newer signed build changes this revision and its pinned digest.
    // The speaker identity remains stable, but old model output is not reused.
    static let revision = 3
    static let digest = "2c6be0400cdd5fb2c230dd2a47a914f37e2d51da0eaa59421b611d8701e019f0"
    static let key = "embedded.narrator.\(revision)." + digest
    static var reference:URL? {
        Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a")
            ?? Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a",subdirectory:"Content")
    }
}

