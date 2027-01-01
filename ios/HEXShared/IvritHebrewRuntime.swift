import Foundation
import TranscribeCpp

/// The Hebrew model on transcribe.cpp, desktop Hex's runtime, reading the same GGUF file.
/// The weights are memory-mapped, so they don't count against the process's memory limit.
actor IvritHebrewRuntime {
    private let modelFile: URL
    private let backend: @MainActor @Sendable () -> Backend
    private var loaded: (backend: Backend, session: Session)?

    private init(modelFile: URL, backend: @escaping @MainActor @Sendable () -> Backend) {
        self.modelFile = modelFile
        self.backend = backend
    }

    /// `backend` is read before each dictation: iOS refuses GPU work in a backgrounded app.
    /// The keyboard keeps Metal and doesn't transcribe while hidden.
    static func load(
        from modelFile: URL,
        backend: @escaping @MainActor @Sendable () -> Backend = { .metal }
    ) async throws -> IvritHebrewRuntime {
        let runtime = IvritHebrewRuntime(modelFile: modelFile, backend: backend)
        try await runtime.load(on: backend())
        return runtime
    }

    func transcribe(audioURL: URL) async throws -> String {
        try Task.checkCancellation()
        let samples = try StreamingAudioResampler.loadMono16kHz(from: audioURL)
        let wanted = await backend()
        try load(on: wanted)
        let text = try run(samples)
        try Task.checkCancellation()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load(on backend: Backend) throws {
        if loaded?.backend == backend { return }
        // Freed first: two copies of the weights don't fit.
        loaded = nil
        var options = ModelOptions()
        options.backend = backend
        loaded = (backend, try Model(path: modelFile.path, options: options).session())
    }

    /// Synchronous so `Session`, which isn't Sendable, stays inside the actor.
    private func run(_ samples: [Float]) throws -> String {
        guard let session = loaded?.session else { throw CancellationError() }
        var options = RunOptions()
        // The fine-tune lost language detection, so it always runs with the Hebrew hint.
        options.language = "he"
        return try session.run(samples, options: options).text
    }
}
