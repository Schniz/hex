import CryptoKit
import Foundation
import Observation
import os
import SwiftUI

/// Observable download state for Settings › Labs › Hebrew dictation (`ivrit.ai`, `HEXMobile` only).
/// Downloads desktop Hex's GGUF from Hugging Face, at its pinned revision, into the App Group.
@MainActor
@Observable
final class IvritHebrewDownload {
    typealias InstallRunner = @Sendable (
        _ progress: @escaping @Sendable (Int64, Int64) -> Void,
        _ preparing: @escaping @Sendable () -> Void
    ) async throws -> Void

    static let shared = IvritHebrewDownload()
    static let removedByUserKey = "experiments.hebrewIvrit.removed"
    static let mobileDataKey = "experiments.hebrewIvrit.mobileData"

    enum State: Equatable {
        case idle
        case waitingForWiFi
        case downloading(received: Int64, total: Int64)
        case preparing
        case ready
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var revision = 0
    @ObservationIgnored var onInstalled: (@MainActor () -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var startedAutomatically = false
    @ObservationIgnored private var suppressedForSession = false
    @ObservationIgnored private var watching = false
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let network: SpeechModelDownloadNetwork
    @ObservationIgnored private let isInstalledCheck: () -> Bool
    @ObservationIgnored private let freeBytesCheck: () -> Int64?
    @ObservationIgnored private let mayAutoDownloadInProcess: () -> Bool
    @ObservationIgnored private let installRunner: InstallRunner
    @ObservationIgnored private let removeRunner: () -> Int64
    @ObservationIgnored private let removePartialRunner: () -> Void

    init(
        defaults: UserDefaults? = KeyboardBridge.sharedDefaults,
        network: SpeechModelDownloadNetwork = .shared,
        isInstalled: @escaping () -> Bool = { IvritHebrewModelStore.isInstalled() },
        freeBytes: @escaping () -> Int64? = { KeyboardParakeetDownload.freeBytes() },
        mayAutoDownloadInProcess: @escaping () -> Bool = {
            !ProcessInfo.processInfo.arguments.contains("--snap-state")
                && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        },
        install: @escaping InstallRunner = { onProgress, onPreparing in
            try await IvritHebrewDownload.downloadFromHuggingFace(
                progress: onProgress,
                preparing: onPreparing
            )
        },
        remove: @escaping () -> Int64 = { IvritHebrewDownload.removeFiles() },
        removePartial: @escaping () -> Void = { IvritHebrewDownload.removePartial() }
    ) {
        self.defaults = defaults
        self.network = network
        self.isInstalledCheck = isInstalled
        self.freeBytesCheck = freeBytes
        self.mayAutoDownloadInProcess = mayAutoDownloadInProcess
        self.installRunner = install
        self.removeRunner = remove
        self.removePartialRunner = removePartial
        if isInstalled() {
            state = .ready
        }
    }

    var isInstalled: Bool {
        _ = revision
        return isInstalledCheck()
    }

    var isRemovedByUser: Bool {
        defaults?.bool(forKey: Self.removedByUserKey) ?? false
    }

    private var allowsMobileData: Bool {
        get { defaults?.bool(forKey: Self.mobileDataKey) ?? false }
        set { defaults?.set(newValue, forKey: Self.mobileDataKey) }
    }

    var installedBytes: Int64 {
        _ = revision
        return KeyboardParakeetDownload.bytesOnDisk(IvritHebrewModelStore.directory)
    }

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    func fail(_ message: String) {
        guard task == nil else { return }
        state = .failed(message)
    }

    func settle() {
        guard task == nil else { return }
        state = isInstalled ? .ready : .idle
    }

    func startAutomaticallyIfNeeded() {
        guard mayAutoDownloadInProcess() else { return }
        if isInstalled {
            if case .failed = state { return }
            state = .ready
            return
        }
        guard IvritHebrewSettings(defaults: defaults).isEnabled,
              task == nil,
              !suppressedForSession,
              !isRemovedByUser else {
            return
        }
        if case .failed = state { return }
        watch()
        if allowsMobileData || network.isUnmetered == true {
            beginDownload(automatic: !allowsMobileData)
        } else {
            state = .waitingForWiFi
        }
    }

    /// User turned Labs › Hebrew dictation ON: enables dual-language English ↔ עברית keyboard
    /// switching and starts downloading the `ivrit.ai` model on Wi-Fi.
    func switchTurnedOn() {
        forgetLoadGuards()
        defaults?.removeObject(forKey: Self.removedByUserKey)
        suppressedForSession = false
        enableDualLanguageKeyboard()
        if case .failed = state { state = .idle }
        if isInstalled {
            state = .ready
            return
        }
        startAutomaticallyIfNeeded()
    }

    /// Ensures the keyboard includes `.hebrew` alongside `.english` (or existing languages) and
    /// switches dictation with the space bar so testing Hebrew dictation works out of the box.
    private func enableDualLanguageKeyboard() {
        let languageSettings = LanguageSettings(defaults: defaults)
        var chosen = languageSettings.keyboardLanguages
        if chosen.isEmpty {
            chosen = [.english, .hebrew]
        } else if !chosen.contains(.hebrew) {
            chosen.append(.hebrew)
        }
        languageSettings.keyboardLanguages = chosen
        languageSettings.dictationFollowsKeyboard = true
    }

    func switchTurnedOff() {
        suppressedForSession = true
        allowsMobileData = false
        stopTask()
        removePartialRunner()
        state = isInstalled ? .ready : .idle
        revision += 1
    }

    func start() {
        forgetLoadGuards()
        defaults?.removeObject(forKey: Self.removedByUserKey)
        suppressedForSession = false
        if isInstalled {
            state = .ready
            return
        }
        guard task == nil else { return }
        beginDownload(automatic: false)
    }

    func useMobileData() {
        allowsMobileData = true
        start()
    }

    func cancel() {
        suppressedForSession = true
        stopTask()
        state = isInstalled ? .ready : .idle
    }

    func retry() {
        forgetLoadGuards()
        defaults?.removeObject(forKey: Self.removedByUserKey)
        suppressedForSession = false
        if isInstalled {
            state = .ready
            return
        }
        beginDownload(automatic: false)
    }

    func remove() {
        stopTask()
        allowsMobileData = false
        defaults?.set(true, forKey: Self.removedByUserKey)
        forgetLoadGuards()
        _ = removeRunner()
        state = .idle
        revision += 1
    }

    private func beginDownload(automatic: Bool) {
        if let free = freeBytesCheck(), free < IvritHebrewModelStore.expectedBytes * 2 {
            state = .failed(String(localized: "Free up about 2 GB on this iPhone to download the Hebrew speech model."))
            return
        }
        stopTask()
        startedAutomatically = automatic
        runGeneration &+= 1
        let gen = runGeneration
        state = .downloading(received: 0, total: IvritHebrewModelStore.expectedBytes)

        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.installRunner(
                    { [weak self] received, total in
                        Task { @MainActor [weak self] in
                            guard let self, self.runGeneration == gen else { return }
                            self.state = .downloading(received: received, total: total)
                        }
                    },
                    { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.runGeneration == gen else { return }
                            self.state = .preparing
                        }
                    }
                )
                guard !Task.isCancelled, self.runGeneration == gen else { return }
                self.task = nil
                self.allowsMobileData = false
                self.state = .ready
                self.revision += 1
                self.onInstalled?()
            } catch is CancellationError {
                guard self.runGeneration == gen else { return }
                self.task = nil
                self.state = self.isInstalled ? .ready : .idle
            } catch {
                guard !Task.isCancelled, self.runGeneration == gen else { return }
                self.task = nil
                self.state = .failed(UserFacingError.message(for: error, context: .model))
                self.revision += 1
            }
        }
    }

    private func stopTask() {
        runGeneration &+= 1
        let running = task
        task = nil
        running?.cancel()
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        network.observe { [weak self] unmetered in
            guard let self else { return }
            if unmetered {
                if case .waitingForWiFi = self.state {
                    self.startAutomaticallyIfNeeded()
                }
            } else if self.startedAutomatically, self.task != nil, !self.allowsMobileData {
                self.stopTask()
                self.state = .waitingForWiFi
            }
        }
    }

    private func forgetLoadGuards() {
        let store = defaults ?? .standard
        ParakeetLoadGuard(model: IvritHebrewTranscriber.loadGuardModel, defaults: store).forget()
    }

    // MARK: - Hugging Face download

    nonisolated private static var stagingDirectory: URL {
        IvritHebrewModelStore.modelsRoot.appendingPathComponent("\(IvritHebrewModelStore.folderName).partial", isDirectory: true)
    }

    nonisolated static func removePartial() {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    nonisolated static func removeFiles() -> Int64 {
        let bytes = KeyboardParakeetDownload.bytesOnDisk(IvritHebrewModelStore.directory)
        removePartial()
        try? FileManager.default.removeItem(at: IvritHebrewModelStore.directory)
        return bytes
    }

    nonisolated private static func downloadFromHuggingFace(
        progress: @escaping @Sendable (Int64, Int64) -> Void,
        preparing: @escaping @Sendable () -> Void
    ) async throws {
        let fm = FileManager.default
        try IvritHebrewModelStore.prepareRoot()
        let staging = stagingDirectory
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let file = staging.appendingPathComponent(IvritHebrewModelStore.filename)
        let total = IvritHebrewModelStore.expectedBytes
        progress(0, total)
        try await fetch(IvritHebrewModelStore.downloadURL, to: file) { progress($0, total) }

        try Task.checkCancellation()
        preparing()
        guard try sha256(of: file) == IvritHebrewModelStore.sha256 else {
            throw URLError(.cannotDecodeContentData)
        }
        let target = IvritHebrewModelStore.directory
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
    }

    nonisolated private static func fetch(
        _ url: URL,
        to destination: URL,
        received: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let task = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let download = URLSession.shared.downloadTask(with: url) { temporary, response, error in
                    do {
                        if let error { throw error }
                        guard let temporary,
                              (response as? HTTPURLResponse)?.statusCode == 200 else {
                            throw URLError(.badServerResponse)
                        }
                        // The temporary file is gone once this returns.
                        try FileManager.default.moveItem(at: temporary, to: destination)
                        done.resume()
                    } catch {
                        done.resume(throwing: error)
                    }
                }
                task.withLock { $0 = download }
                download.resume()
                Task {
                    while download.state == .running {
                        received(download.countOfBytesReceived)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                if Task.isCancelled { download.cancel() }
            }
        } onCancel: {
            task.withLock { $0?.cancel() }
        }
    }

    nonisolated private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Inline status and action row under Settings › Labs › Hebrew dictation (`ivrit.ai`).
struct IvritHebrewStatus: View {
    let download: IvritHebrewDownload
    var onChanged: () -> Void = {}

    var body: some View {
        let installed = download.isInstalled
        let bytes = installed ? download.installedBytes : 0
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.line(state: download.state, installed: installed))
            .font(.footnote)
            .foregroundStyle(HexTheme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ivrit-hebrew-status")

            if case .downloading(let received, let total) = download.state {
                let share = total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0
                ProgressView(value: share)
                    .tint(HexTheme.textBase)
                    .accessibilityLabel(String(localized: "Download progress"))
                    .accessibilityValue("\(Int((share * 100).rounded()))%")
            }

            HStack(spacing: 12) {
                action(installed: installed, bytes: bytes)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HexTheme.textBase)
            .buttonStyle(MultilingualStatusButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func action(installed: Bool, bytes: Int64) -> some View {
        switch download.state {
        case .waitingForWiFi:
            Button("Use mobile data") {
                download.useMobileData()
            }
            .accessibilityLabel(String(localized: "Use mobile data to download the Hebrew speech model"))
            .accessibilityIdentifier("ivrit-hebrew-mobile-data")
        case .downloading:
            Button("Cancel") {
                download.cancel()
            }
            .accessibilityLabel(String(localized: "Cancel Hebrew speech model download"))
            .accessibilityIdentifier("ivrit-hebrew-cancel")
        case .preparing:
            EmptyView()
        case .failed:
            Button("Try again") {
                download.retry()
                onChanged()
            }
            .accessibilityLabel(String(localized: "Try getting the Hebrew speech model ready again"))
            .accessibilityIdentifier("ivrit-hebrew-try-again")
            if installed {
                removeButton(bytes: bytes)
            }
        case .ready where installed, .idle where installed:
            removeButton(bytes: bytes)
        case .ready, .idle:
            Button("Download") {
                download.start()
            }
            .accessibilityLabel(String(localized: "Download Hebrew speech model"))
            .accessibilityIdentifier("ivrit-hebrew-download")
        }
    }

    private func removeButton(bytes: Int64) -> some View {
        Button {
            download.remove()
            onChanged()
        } label: {
            if bytes > 0 {
                Text("Remove (\(KeyboardParakeetDownload.wholeMegabytes(bytes)))")
            } else {
                Text("Remove")
            }
        }
        .accessibilityLabel(String(localized: "Remove Hebrew speech model"))
        .accessibilityIdentifier("ivrit-hebrew-remove")
    }

    static func line(
        state: IvritHebrewDownload.State,
        installed: Bool,
        downloadBytes: Int64 = IvritHebrewModelStore.expectedBytes
    ) -> String {
        switch state {
        case .waitingForWiFi:
            return String(localized: "Waiting for Wi-Fi")
        case .downloading:
            return String(localized: "Downloading…")
        case .preparing:
            return String(localized: "Getting ready…")
        case .failed(let message):
            return message
        case .ready where installed, .idle where installed:
            return String(localized: "Ready in app")
        case .ready, .idle:
            return String(localized: "Not downloaded · \(KeyboardParakeetDownload.wholeMegabytes(downloadBytes))")
        }
    }
}
