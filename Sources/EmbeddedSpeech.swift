import Foundation

/// This flag is set by the private product builder only. Never infer a
/// bundled voice from an arbitrary file or an editable preference.
enum EmbeddedSpeech {
    static let required = Bundle.main.object(forInfoDictionaryKey:"SpeechEmbeddedModelRequired") as? Bool == true
    static let actor = "@narrator.zh.v1"
    static let revision = 1
    static let digest = "2859556807d29d42ad341d1a2abcd4e525afa1235bba9048f04a6fe0d363516a"
    static let key = "embedded.narrator.\(revision)." + digest
    static var reference:URL? {
        Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a")
            ?? Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a",subdirectory:"Content")
    }
}

