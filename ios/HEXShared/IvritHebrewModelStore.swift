import Foundation
#if !os(macOS)
import os
#endif

/// Settings › Labs › Hebrew keyboard (`ivrit.ai`) model store: the GGUF desktop Hex downloads
/// (`IVRIT_WHISPER_ARTIFACT` in `src/transcription/artifacts.rs`); keep the two in step.
nonisolated enum IvritHebrewModelStore {
    static let repoID = "adolan/ivrit-whisper-large-v3-turbo-gguf"
    static let revision = "a12befaff80add995ac6a8fe10cbb7f38438c7b5"
    static let filename = "ivrit-whisper-large-v3-turbo-Q8_0.gguf"
    static let sha256 = "23756afa3d3c52cd3cb55e259c8373373eba6d19c3858a67531ba2772b7f272f"
    static let expectedBytes: Int64 = 886_381_536
    static let folderName = "ivrit-hebrew-v1"

    static var downloadURL: URL {
        URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(filename)")!
    }

    static var modelsRoot: URL { SpeechModelStore.root }

    static var directory: URL {
        modelsRoot.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Creates `root`, excluded from iCloud/iTunes backups.
    static func prepareRoot(_ root: URL = modelsRoot) throws {
        var folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// The model file, once all of it is there. The download checks its SHA-256 before
    /// moving it into place, so the size is enough here.
    static func installed(in directory: URL = directory) -> URL? {
        let file = directory.appendingPathComponent(filename)
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return size.map(Int64.init) == expectedBytes ? file : nil
    }

    static func isInstalled(in directory: URL = directory) -> Bool {
        installed(in: directory) != nil
    }

    // MARK: - Hardware Gates

    /// Memory required to load in `HEXMobile` (1.2 GiB). `available == 0` (simulator/unbounded) passes.
    static let appLoadMemory: UInt64 = 1_200 << 20
    static func currentAvailableMemory() -> UInt64 {
        #if os(macOS)
        return 0
        #else
        return UInt64(max(0, os_proc_available_memory()))
        #endif
    }

    static func hasRoomToLoadInApp(available: UInt64 = currentAvailableMemory()) -> Bool {
        available == 0 || available >= appLoadMemory
    }
}

/// How much memory the `ivrit.ai` model needs in the keyboard, measured in Hex's keyboard on
/// a real iPhone: the keyboard's limit is about 177 MB, the model's footprint after load is
/// 88–103 MB (74–89 MB free), and a transcription is estimated to need about 50 MB more
/// (measured on a Mac). Its weights are memory-mapped, so the load adds a smaller rise on top
/// of the keyboard's own footprint.
/// - `requiredLimit` is the worst loaded footprint plus the transcription's rise and a 16 MB
///   margin: 103 + 50 + 16 = 169 MB, which fits the 177 MB limit.
/// - `transcribeHeadroom` is the transcription's rise plus the margin: 66 MB, which fits the
///   74–89 MB measured free after a load.
/// - `loadHeadroom` is the load's rise (42 MB, as Parakeet's measured load window), the
///   transcription's rise and the margin: 108 MB free before loading. At 177 MB that is the
///   116–131 MB free the measurements imply before a load, minus headroom.
/// Short of this goes to Hex, as Parakeet's `KeyboardParakeetBudget` does. `available` 0 is a
/// process iOS sets no limit for (the simulator): it may.
nonisolated enum KeyboardIvritHebrewBudget {
    static let megabyte = 1_048_576
    static let loadedFootprint = 103 * megabyte
    static let loadRise = 42 * megabyte
    static let transcriptionRise = 50 * megabyte
    static let margin = 16 * megabyte
    /// What a second of 16 kHz audio costs while transcribing (16 kHz Float32 is 64 KB/s,
    /// counted at 128 KB/s for working headroom, as Parakeet's budget).
    static let audioCostPerSecond = megabyte / 8
    /// The longest recording the keyboard transcribes: 60 s.
    static let longestAudio: TimeInterval = 60

    static var requiredLimit: Int { loadedFootprint + transcriptionRise + margin }
    static var loadHeadroom: Int { loadRise + transcriptionRise + margin }
    static var transcribeHeadroom: Int { transcriptionRise + margin }

    static func transcribeHeadroom(audioSeconds: Double) -> Int {
        transcribeHeadroom + Int(max(0, audioSeconds) * Double(audioCostPerSecond))
    }

    /// Whether a keyboard with `footprint` and `available` (bytes) may load the model.
    static func allowsLoad(footprint: Int, available: Int) -> Bool {
        guard available > 0 else { return true }
        return footprint + available >= requiredLimit && available >= loadHeadroom
    }

    /// Whether the model may transcribe `audioSeconds` of audio now: no longer than
    /// `longestAudio`, and (where iOS sets a limit) the room it needs left.
    static func allowsTranscription(footprint: Int, available: Int, audioSeconds: Double) -> Bool {
        guard audioSeconds <= longestAudio else { return false }
        guard available > 0 else { return true }
        return footprint + available >= requiredLimit && available >= transcribeHeadroom(audioSeconds: audioSeconds)
    }
}

/// Settings › Labs › Hebrew keyboard (`ivrit.ai`) preferences in the shared App Group so both
/// `HEXMobile` and `HEXKeyboard` read them. **OFF by default.**
nonisolated struct IvritHebrewSettings {
    static let enabledKey = "experiments.hebrewIvrit"
    static let launchArgument = "--experiment-hebrew-ivrit"

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.defaults = defaults
    }

    /// The keyboard extension's guard key (`KeyboardIvritHebrew.loadGuardModel`): Hex's Try
    /// again forgets it too.
    static let keyboardLoadGuardModel = "keyboardIvritHebrew"

    /// Opt-in Labs switch — always `false` until turned on by the user.
    var isEnabled: Bool {
        get { defaults?.bool(forKey: Self.enabledKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.enabledKey) }
    }

    /// Convenience static check matching `KoreanKeyboardExperiment.isEnabled`.
    static var isEnabled: Bool {
        isEnabled(in: KeyboardBridge.sharedDefaults)
    }

    static func isEnabled(in defaults: UserDefaults?) -> Bool {
        defaults?.bool(forKey: enabledKey) ?? false
    }

    /// Explicitly set to `false` (as opposed to unreadable App Group before first unlock).
    var isTurnedOff: Bool {
        defaults?.object(forKey: Self.enabledKey) as? Bool == false
    }

    /// True for Hebrew BCP 47 identifiers (`he`, `he-IL`, legacy `iw`, `iw-IL`).
    static func isHebrewIdentifier(_ identifier: String?) -> Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        let code = identifier
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first?
            .lowercased()
        return code == "he" || code == "iw"
    }

    /// True ONLY when the Labs Hebrew switch is ON and the active dictation language is Hebrew.
    /// When the keyboard is switched to English, this returns `false` so Hex uses its normal
    /// English engine.
    static func isHebrewActive(
        settings: LanguageSettings = LanguageSettings(),
        defaults: UserDefaults? = nil,
        preferred: [String] = Locale.preferredLanguages,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> Bool {
        let enabled = defaults.map { Self.isEnabled(in: $0) } ?? Self.isEnabled
        guard enabled else { return false }
        let wanted = settings.dictationLanguage
            ?? settings.keyboardDictationLanguage(preferred: preferred, osMajorVersion: osMajorVersion)
            ?? preferred.first
        return isHebrewIdentifier(wanted)
    }

    func applyLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        if arguments.contains(Self.launchArgument) {
            isEnabled = true
        }
    }
}
