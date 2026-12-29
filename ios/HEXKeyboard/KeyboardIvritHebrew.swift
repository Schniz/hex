import Foundation
import TranscribeCpp

/// Hebrew in the keyboard (Settings › Labs › Hebrew keyboard): the keyboard records as for
/// every language and transcribes with the GGUF Hex downloaded, on the GPU.
@MainActor
final class KeyboardIvritHebrew {
    static let shared = KeyboardIvritHebrew()

    private struct Loaded {
        let directory: URL
        let runtime: IvritHebrewRuntime
        let seconds: Double
        let cold: Bool
        let at: Date
    }

    nonisolated static let loadGuardModel = IvritHebrewSettings.keyboardLoadGuardModel
    static let engineName = "ivrit.ai Hebrew (keyboard)"
    static let longestAudio: Double = KeyboardIvritHebrewBudget.longestAudio
    static let loadPatience: TimeInterval = 180
    static let reloadAfterWarning: TimeInterval = 300
    static let compilingLoad: TimeInterval = 5

    private var loaded: Loaded?
    private var loadTask: Task<Void, Never>?
    private var setAside = false
    private var notedLaunch = false
    private var memoryWarnedAt: Date?
    private var isTranscribing = false
    private var releasesAfterTranscription = false
    /// The keyboard is on screen: Metal work may run (iOS refuses it in a backgrounded app).
    private var isKeyboardVisible = false

    var isLoading: Bool { loadTask != nil }

    /// Called as the keyboard appears or hides, so a transcription that starts after it gates
    /// CPU work instead of Metal, as Hex's own transcriber does when backgrounded.
    func keyboardVisibilityChanged(_ visible: Bool) {
        isKeyboardVisible = visible
    }

    /// The backend for each load and dictation: Metal while the keyboard is up, CPU/Accelerate
    /// once it is hidden (the runtime swaps the session when this changes).
    private static func backend() -> @MainActor @Sendable () -> Backend {
        { KeyboardIvritHebrew.shared.isKeyboardVisible ? .metal : .cpuAccel }
    }

    nonisolated static func loadGuard(
        defaults: UserDefaults = KeyboardBridge.sharedDefaults ?? .standard
    ) -> ParakeetLoadGuard {
        ParakeetLoadGuard(model: loadGuardModel, defaults: defaults)
    }

    /// True whenever the `ivrit.ai` Hebrew model is eligible to take over keyboard dictation so
    /// `KeyboardParakeet` / `KeyboardCohereNano` do not load alongside it.
    nonisolated static func wantsTakeover() -> Bool {
        choice() != nil
    }

    nonisolated static func choice() -> URL? {
        guard IvritHebrewSettings.isHebrewActive(),
              !loadGuard().lastLoadWasInterrupted else {
            return nil
        }
        return IvritHebrewModelStore.installed()
    }

    func warmUp(memoryWarned: Bool = false) {
        if !notedLaunch {
            notedLaunch = true
            Self.loadGuard().noteLaunch()
        }
        guard let modelFolder = Self.choice() else {
            releaseIfUnused()
            return
        }
        if loaded?.directory == modelFolder { return }
        guard loadTask == nil, !setAside else { return }
        if memoryWarned || memoryWarnedAt.map({ Date().timeIntervalSince($0) < Self.reloadAfterWarning }) == true {
            Self.stage("not loaded after a memory warning")
            return
        }
        let memory = KeyboardParakeet.memory()
        guard KeyboardIvritHebrewBudget.allowsLoad(footprint: memory.footprint, available: memory.available) else {
            Self.stage("not loaded, short of memory")
            KeyboardProbeLog.shared.write("ivrit-hebrew: not loaded, short of memory \(memory)")
            return
        }
        if loaded != nil {
            release(reason: "file changed")
        }

        Self.stage("loading")
        let started = Date()

        loadTask = Task { [weak self] in
            let loads = Self.loadGuard()
            loads.begin()
            var finishedOK = false
            defer { loads.end(loaded: finishedOK) }

            do {
                let runtime = try await IvritHebrewRuntime.load(from: modelFolder, backend: Self.backend())
                guard let self, !Task.isCancelled,
                      self.memoryWarnedAt.map({ $0 < started }) ?? true else {
                    return
                }
                self.loadTask = nil
                let seconds = Date().timeIntervalSince(started)
                finishedOK = true
                let cold = seconds >= Self.compilingLoad
                self.loaded = Loaded(
                    directory: modelFolder,
                    runtime: runtime,
                    seconds: seconds,
                    cold: cold,
                    at: Date()
                )
                Self.stage("loaded")
                let finalMem = KeyboardParakeet.memory()
                KeyboardProbeLog.shared.write(
                    "ivrit-hebrew: loaded in \(String(format: "%.1f", seconds)) s (\(cold ? "cold" : "warm")) \(finalMem)"
                )
            } catch is CancellationError {
                self?.loadTask = nil
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loadTask = nil
                self.setAside = true
                Self.stage("load failed: \(error)")
                KeyboardProbeLog.shared.write("ivrit-hebrew: didn't load: \(error) \(KeyboardParakeet.memory())")
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.loadPatience))
            guard let self, self.loadTask != nil, self.loaded == nil else { return }
            KeyboardProbeLog.shared.write("ivrit-hebrew: still loading after \(Int(Self.loadPatience)) s")
        }
    }

    func transcribe(_ url: URL, audioSeconds: Double) async -> KeyboardParakeet.Transcript? {
        guard let modelFolder = Self.choice() else { return nil }
        let before = KeyboardParakeet.memory()
        func fallback(_ reason: String) -> KeyboardParakeet.Transcript? {
            KeyboardProbeLog.shared.write(
                "ivrit-hebrew: dictation fallback (\(reason)) audio=\(String(format: "%.1f", audioSeconds)) s \(before)"
            )
            return nil
        }
        guard let loaded, loaded.directory == modelFolder else {
            return fallback(loadTask != nil ? "still loading" : "not loaded")
        }
        guard !isTranscribing else { return fallback("another transcription running") }
        guard audioSeconds <= Self.longestAudio else {
            return fallback("longer than \(Int(Self.longestAudio)) s")
        }
        guard KeyboardIvritHebrewBudget.allowsTranscription(
            footprint: before.footprint, available: before.available, audioSeconds: audioSeconds
        ) else {
            return fallback("short of memory for \(String(format: "%.0f", audioSeconds)) s of audio")
        }
        isTranscribing = true
        let guardRun = Self.loadGuard()
        guardRun.beginTranscription()
        var ran = false
        Self.stage("transcribing")
        defer {
            guardRun.endTranscription(worked: ran)
            isTranscribing = false
            if releasesAfterTranscription {
                releasesAfterTranscription = false
                release(reason: "memory warning")
            }
        }
        let sampler = FootprintPeak()
        sampler.start()
        let started = Date()
        do {
            let text = try await loaded.runtime.transcribe(audioURL: url)
            ran = true
            let seconds = Date().timeIntervalSince(started)
            let peak = sampler.stop()
            Self.stage("transcribed, peak \(Int(KeyboardParakeet.mb(peak))) MB")
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return fallback("heard nothing") }
            let after = KeyboardParakeet.memory()
            KeyboardProbeLog.shared.write(String(
                format: "ivrit-hebrew: dictation engine=%@ limit=%.0f MB footprint before=%.1f MB peak=%.1f MB available=%.1f MB load=%.1f s (%@, %.0f s ago) transcribe=%.2f s audio=%.1f s neural=%.0f MB",
                Self.engineName,
                KeyboardParakeet.mb(before.footprint + before.available),
                KeyboardParakeet.mb(before.footprint),
                KeyboardParakeet.mb(peak),
                KeyboardParakeet.mb(after.available),
                loaded.seconds,
                loaded.cold ? "cold" : "warm",
                Date().timeIntervalSince(loaded.at),
                seconds,
                audioSeconds,
                KeyboardParakeet.mb(after.neural)
            ))
            return KeyboardParakeet.Transcript(
                text: trimmed,
                language: SpeechLanguage(locale: Locale(identifier: "he-IL"), module: .dictation),
                engine: Self.engineName
            )
        } catch {
            _ = sampler.stop()
            Self.stage("failed: \(error)")
            return fallback("failed: \(error)")
        }
    }

    func handleMemoryWarning() {
        memoryWarnedAt = Date()
        if let inFlight = loadTask {
            loadTask = nil
            inFlight.cancel()
            Self.stage("load cancelled for a memory warning")
            KeyboardProbeLog.shared.write("ivrit-hebrew: load cancelled for a memory warning \(KeyboardParakeet.memory())")
        }
        guard loaded != nil else { return }
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "memory warning")
        }
    }

    func releaseIfUnused() {
        if !IvritHebrewSettings().isEnabled {
            setAside = false
        }
        if let inFlight = loadTask {
            loadTask = nil
            inFlight.cancel()
        }
        guard loaded != nil else { return }
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "disabled or language changed")
        }
    }

    private func release(reason: String) {
        guard loaded != nil else { return }
        loaded = nil
        KeyboardProbeLog.shared.write("ivrit-hebrew: released (\(reason)) \(KeyboardParakeet.memory())")
    }

    /// The last steps with the keyboard's memory, kept in the App Group to read off a device
    /// after iOS kills the keyboard.
    nonisolated static func stage(_ name: String) {
        let memory = KeyboardParakeet.memory()
        let line = String(
            format: "%@ %@ footprint=%.0f available=%.0f MB",
            Date().formatted(.iso8601), name,
            KeyboardParakeet.mb(memory.footprint), KeyboardParakeet.mb(memory.available)
        )
        let defaults = KeyboardBridge.sharedDefaults
        let lines = (defaults?.stringArray(forKey: "hebrew.keyboard.stages") ?? []) + [line]
        defaults?.set(Array(lines.suffix(40)), forKey: "hebrew.keyboard.stages")
        KeyboardProbeLog.shared.write("ivrit-hebrew: \(line)")
    }
}
