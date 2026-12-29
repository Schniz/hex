import Foundation
#if !os(macOS)
import os
#endif

/// Settings › Labs › Hebrew dictation (`ivrit.ai`) model store: the GGUF desktop Hex downloads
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

/// Settings › Labs › Hebrew dictation (`ivrit.ai`) preferences in the shared App Group so both
/// `HEXMobile` and `HEXKeyboard` read them. **OFF by default.**
nonisolated struct IvritHebrewSettings {
    static let enabledKey = "experiments.hebrewIvrit"
    static let launchArgument = "--experiment-hebrew-ivrit"

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.defaults = defaults
    }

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
