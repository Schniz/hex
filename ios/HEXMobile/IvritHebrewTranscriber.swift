import Foundation
import UIKit

/// Settings › Labs › Hebrew dictation (`ivrit.ai`) transcriber inside `HEXMobile`.
/// Backed by `IvritHebrewRuntime` running
/// desktop Hex's GGUF from the shared App Group folder.
actor IvritHebrewTranscriber: LocalTranscribing {
    enum TranscriberError: HexDescribedError {
        case notPrepared
        case emptyTranscript
        case notEnoughMemory
        case notDownloaded

        var errorDescription: String? {
            switch self {
            case .notPrepared:
                String(localized: "The Hebrew speech model isn't ready.")
            case .emptyTranscript:
                String(localized: "No speech heard.")
            case .notEnoughMemory:
                String(localized: "Not enough memory for the Hebrew speech model.")
            case .notDownloaded:
                String(localized: "The Hebrew speech model isn't downloaded yet.")
            }
        }
    }

    static let name = DictationEngine.ivritHebrew.displayName
    nonisolated static var setAsideMessage: String {
        String(localized: "Hex closed while getting the Hebrew speech model ready, likely short of memory.")
    }
    static let loadGuardModel = "ivritHebrew"
    static let compileRecordKey = "ivritHebrew.compiledForSystem"

    nonisolated static let loadMemory: UInt64 = IvritHebrewModelStore.appLoadMemory

    nonisolated static func hasRoomToLoad(available: UInt64) -> Bool {
        IvritHebrewModelStore.hasRoomToLoadInApp(available: available)
    }

    nonisolated let engine: DictationEngine = .ivritHebrew
    let languageIdentifier: String = "he-IL"
    private var runtime: IvritHebrewRuntime?

    init() {}

    var languageName: String {
        SpeechLanguagePicker.displayName(for: languageIdentifier)
    }

    /// Returns `"he-IL"` when the Labs Hebrew switch is ON, the current dictation language is
    /// Hebrew, the load guard has not set the model aside, and enough memory is available.
    nonisolated static func chosenLanguage(
        languageSettings: LanguageSettings = LanguageSettings(),
        defaults: UserDefaults? = nil,
        availableMemory: UInt64 = IvritHebrewModelStore.currentAvailableMemory(),
        setAside: Bool = ParakeetLoadGuard(model: loadGuardModel).lastLoadWasInterrupted
    ) -> String? {
        guard IvritHebrewSettings.isHebrewActive(settings: languageSettings, defaults: defaults),
              !setAside,
              hasRoomToLoad(available: availableMemory) else {
            return nil
        }
        return "he-IL"
    }

    nonisolated static var isCompiled: Bool {
        ParakeetCompileRecord(key: compileRecordKey).isCurrent
    }

    func prepare(
        progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void
    ) async throws {
        guard runtime == nil else { return }
        guard let modelFile = IvritHebrewModelStore.installed() else {
            throw TranscriberError.notDownloaded
        }

        let compiled = ParakeetCompileRecord(key: Self.compileRecordKey)
        let progress = ParakeetProgressFeed(
            ParakeetPreparationProgress(downloads: false, compiledBefore: compiled.isCurrent),
            emit: progressHandler
        )
        let ticker = Task {
            while !Task.isCancelled {
                progress.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { ticker.cancel() }

        let loads = ParakeetLoadGuard(model: Self.loadGuardModel)
        guard Self.hasRoomToLoad(available: IvritHebrewModelStore.currentAvailableMemory()) else {
            loads.setAside()
            throw TranscriberError.notEnoughMemory
        }
        loads.begin()
        var loaded = false
        defer { loads.end(loaded: loaded) }

        progress.update { $0.startLoading(at: Date.now.timeIntervalSinceReferenceDate) }
        let created = try await IvritHebrewRuntime.load(from: modelFile) {
            UIApplication.shared.applicationState == .background ? .cpuAccel : .metal
        }
        try Task.checkCancellation()

        runtime = created
        loaded = true
        compiled.markCurrent()
        progress.update { $0.finish() }
    }

    func transcribe(_ audioURL: URL) async throws -> String {
        guard let runtime else {
            throw TranscriberError.notPrepared
        }
        let text = try await runtime.transcribe(audioURL: audioURL)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriberError.emptyTranscript
        }
        return trimmed
    }
}

extension IvritHebrewTranscriber.TranscriberError: NoSpeechError {
    var meansNoSpeech: Bool { self == .emptyTranscript }
}
