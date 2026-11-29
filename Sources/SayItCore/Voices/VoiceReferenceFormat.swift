public enum VoiceReferenceFormat {
    public static func sampleRate(forModelType modelType: String) -> Double {
        switch modelType.lowercased() {
        case "fish_qwen3_omni", "fish_speech", "fish_drama3",
             "zonos3", "zonos3_mini",
             "ming_dense", "dense", "ming_tiny", "lingv3_tts",
             "supertonic", "supertonic_tts":
            44_100
        case "voxcpm2", "vox_cpm2":
            48_000
        default:
            24_000
        }
    }
}
