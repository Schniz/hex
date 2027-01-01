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
    /// A load that was cancelled and may still hold its memory.
    private var cancelledLoad: Task<Void, Never>?
    private var setAside = false
    private var shortOfMemory = false
    private var notedLaunch = false
    private var memoryWarnedAt: Date?
    private var isTranscribing = false
    private var releasesAfterTranscription = false
    private var isKeyboardVisible = false

    var isLoading: Bool { loadTask != nil }
    /// The model can't load here, so a Hebrew dictation goes to Hex (`KeyboardSelfDictation`)
    /// and a recording left behind waits.
    var cannotLoad: Bool { setAside || shortOfMemory || Self.choice() == nil }

    /// A hidden keyboard transcribes nothing: iOS limits its GPU work, and the CPU's memory
    /// is unmeasured here. A dictation waits for the keyboard, its recording kept.
    func keyboardVisibilityChanged(_ visible: Bool) {
        isKeyboardVisible = visible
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
            shortOfMemory = true
            KeyboardProbeLog.shared.write("ivrit-hebrew: not loaded after a memory warning \(KeyboardParakeet.memory())")
            return
        }
        release(reason: "file changed")

        let started = Date()
        let cancelled = cancelledLoad
        loadTask = Task { [weak self] in
            // The other models' memory, and a cancelled load's, comes back first.
            await cancelled?.value
            await KeyboardParakeet.shared.waitUntilUnloaded()
            await KeyboardCohereNano.shared.waitUntilUnloaded()
            guard let self, !Task.isCancelled else { return }
            let memory = KeyboardParakeet.memory()
            guard KeyboardIvritHebrewBudget.allowsLoad(footprint: memory.footprint, available: memory.available) else {
                self.loadTask = nil
                self.shortOfMemory = true
                KeyboardProbeLog.shared.write("ivrit-hebrew: not loaded, short of memory \(memory)")
                return
            }
            self.shortOfMemory = false
            KeyboardProbeLog.shared.write("ivrit-hebrew: loading \(memory)")
            let loads = Self.loadGuard()
            loads.begin()
            var finishedOK = false
            defer { loads.end(loaded: finishedOK) }

            do {
                let runtime = try await IvritHebrewRuntime.load(from: modelFolder)
                guard !Task.isCancelled else { return }
                self.loadTask = nil
                guard self.memoryWarnedAt.map({ $0 < started }) ?? true else { return }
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
                let finalMem = KeyboardParakeet.memory()
                KeyboardProbeLog.shared.write(
                    "ivrit-hebrew: loaded in \(String(format: "%.1f", seconds)) s (\(cold ? "cold" : "warm")) \(finalMem)"
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.loadTask = nil
                self.setAside = true
                KeyboardProbeLog.shared.write("ivrit-hebrew: didn't load: \(error) \(KeyboardParakeet.memory())")
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.loadPatience))
            guard let self, self.loadTask != nil, self.loaded == nil else { return }
            KeyboardProbeLog.shared.write("ivrit-hebrew: still loading after \(Int(Self.loadPatience)) s")
        }
    }

    private func cancelLoad() -> Bool {
        guard let inFlight = loadTask else { return false }
        loadTask = nil
        inFlight.cancel()
        cancelledLoad = inFlight
        return true
    }

    /// Nil where another engine reads the recording instead; throws
    /// `KeyboardHebrewReadiness.NotLoaded` where only this model should and it can't load.
    func transcribe(_ url: URL, audioSeconds: Double) async throws -> KeyboardParakeet.Transcript? {
        let ready = try await KeyboardHebrewReadiness.wait(
            isHebrew: { IvritHebrewSettings.isHebrewActive() },
            isVisible: { isKeyboardVisible },
            isAvailable: { Self.choice() != nil },
            isLoaded: { loaded != nil && loaded?.directory == Self.choice() },
            loading: { loadTask },
            load: { warmUp() }
        )
        guard ready, let loaded else { return nil }
        let before = KeyboardParakeet.memory()
        func fallback(_ reason: String) -> KeyboardParakeet.Transcript? {
            KeyboardProbeLog.shared.write(
                "ivrit-hebrew: dictation fallback (\(reason)) audio=\(String(format: "%.1f", audioSeconds)) s \(before)"
            )
            return nil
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
            return fallback("failed: \(error)")
        }
    }

    func handleMemoryWarning() {
        memoryWarnedAt = Date()
        if cancelLoad() {
            shortOfMemory = true
            KeyboardProbeLog.shared.write("ivrit-hebrew: load cancelled for a memory warning \(KeyboardParakeet.memory())")
        }
        guard loaded != nil else { return }
        shortOfMemory = true
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "memory warning")
        }
    }

    func releaseIfUnused() {
        if !IvritHebrewSettings().isEnabled {
            setAside = false
            shortOfMemory = false
        }
        _ = cancelLoad()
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
}
