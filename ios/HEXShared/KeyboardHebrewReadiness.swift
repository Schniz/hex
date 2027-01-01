import Foundation

/// The wait before the keyboard's Hebrew model reads a recording that arrived before it loaded:
/// one an earlier keyboard left, or a short dictation right after the keyboard opened.
nonisolated enum KeyboardHebrewReadiness {
    /// The model can't load here now. The recording waits, and dictation goes to Hex
    /// (`KeyboardSelfDictation`).
    struct NotLoaded: HexDescribedError {
        var errorDescription: String? {
            String(localized: "Recording kept. Open Hex to dictate עברית.")
        }
    }

    /// Returns once the model is loaded and the keyboard on screen. Starts at most one load of
    /// its own, and waits for any under way, so it ends: with the model, `NotLoaded` (also when
    /// the keyboard leaves Hebrew meanwhile), or the task's cancellation.
    @MainActor
    static func wait(
        isHebrew: () -> Bool,
        isVisible: () -> Bool,
        isAvailable: () -> Bool,
        isLoaded: () -> Bool,
        loading: () -> Task<Void, Never>?,
        load: () -> Void,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) async throws {
        var started = false
        while true {
            try Task.checkCancellation()
            guard isHebrew() else { throw NotLoaded() }
            guard isVisible() else {
                try await pause()
                continue
            }
            guard isAvailable() else { throw NotLoaded() }
            if isLoaded() { return }
            if loading() == nil, !started {
                started = true
                load()
            }
            guard let task = loading() else { throw NotLoaded() }
            await task.value
        }
    }
}
