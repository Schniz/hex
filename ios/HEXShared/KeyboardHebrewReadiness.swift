import Foundation

/// The wait before the keyboard's Hebrew model reads a recording that arrived before it loaded:
/// one an earlier keyboard left, or a short dictation right after the keyboard opened.
nonisolated enum KeyboardHebrewReadiness {
    /// The model can't load here now. The recording waits, and dictation goes to Hex
    /// (`KeyboardSelfDictation`).
    struct NotLoaded: HexDescribedError {
        var errorDescription: String? {
            String(localized: "Open Hex once to dictate \(SpeechModelUnavailable.interfaceName("he-IL"))")
        }
    }

    /// True once the model is loaded and the keyboard on screen; false when the dictation is no
    /// longer Hebrew's. Starts at most one load of its own, and waits for any under way, so it
    /// ends: with the model, `NotLoaded`, or the task's cancellation.
    @MainActor
    static func wait(
        isHebrew: () -> Bool,
        isVisible: () -> Bool,
        isAvailable: () -> Bool,
        isLoaded: () -> Bool,
        loading: () -> Task<Void, Never>?,
        load: () -> Void,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) async throws -> Bool {
        var started = false
        while true {
            try Task.checkCancellation()
            guard isHebrew() else { return false }
            guard isVisible() else {
                try await pause()
                continue
            }
            guard isAvailable() else { throw NotLoaded() }
            if isLoaded() { return true }
            if loading() == nil, !started {
                started = true
                load()
            }
            guard let task = loading() else { throw NotLoaded() }
            await task.value
        }
    }
}
