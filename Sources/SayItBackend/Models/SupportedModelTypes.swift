import Foundation


enum SupportedModelTypes {
    private static let aliases: [Set<String>] = [
        ["breeze_tts", "breeze"],
        ["moss_tts_nano"],
        ["moss_tts", "moss_tts_delay", "moss_tts_local"],
        ["echo_tts", "echo"],
        ["irodori_tts", "irodori"],
        ["qwen3_tts"],
        ["qwen3", "qwen"],
        ["fish_speech", "fish_qwen3_omni"],
        ["fish_drama3"],
        [
            "llama_tts", "llama3_tts", "llama3", "llama", "orpheus",
            "orpheus_tts"
        ],
        ["csm", "sesame"],
        ["soprano_tts", "soprano"],
        ["pocket_tts"],
        ["phonon", "gradium_phonon_tts"],
        ["chatterbox", "chatterbox_tts", "chatterbox_turbo"],
        ["kitten_tts", "kitten"],
        ["kokoro", "kokoro_tts"],
        ["omnivoice"],
        ["indextts", "index_tts"],
        ["zonos3", "zonos3_mini"],
        ["voxcpm2", "vox_cpm2"],
        ["ming_dense", "dense"],
        ["ming_tiny", "lingv3_tts"],
        ["supertonic", "supertonic_tts"],
        ["vibevoice_streaming"],
        ["vibevoice"],
        ["voxtral_tts"],
        ["higgs_audio_v3", "higgs_multimodal_qwen3"],
        ["underdog_woof"]
    ]

    static let all = Set(aliases.flatMap { $0 })

    static func loaderType(for modelType: String) -> String {
        switch modelType.lowercased() {
        case "gradium_phonon_tts":
            "phonon"
        case "dense":
            "ming_dense"
        case "lingv3_tts":
            "ming_tiny"
        case "higgs_multimodal_qwen3":
            "higgs_audio_v3"
        case "supertonic_tts":
            "supertonic"
        default:
            modelType.lowercased()
        }
    }

    static func areCompatible(_ catalogType: String, _ declaredType: String) -> Bool {
        let catalogType = catalogType.lowercased()
        let declaredType = declaredType.lowercased()
        return aliases.contains {
            $0.contains(catalogType) && $0.contains(declaredType)
        }
    }
}
