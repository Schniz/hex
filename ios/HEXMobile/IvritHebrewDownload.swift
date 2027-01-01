import Foundation
import Observation
import SwiftUI

/// Observable download state for Settings › Labs › Hebrew keyboard (`ivrit.ai`, `HEXMobile` only).
/// Downloads desktop Hex's GGUF from Hugging Face, at its pinned revision, into the App Group.
@MainActor
@Observable
final class IvritHebrewDownload {
    typealias InstallRunner = @Sendable (
        _ progress: @escaping @Sendable (Int64, Int64) -> Void,
        _ preparing: @escaping @Sendable () -> Void
    ) async throws -> Void

    static let shared = IvritHebrewDownload()
    static let removedByUserKey = "experiments.hebrewKeyboard.removed"
    static let mobileDataKey = "experiments.hebrewKeyboard.mobileData"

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
            try await IvritHebrewDownload.install(
                fetch: { partial in
                    try await ResumableDownload.fetch(
                        IvritHebrewModelStore.downloadURL,
                        to: partial,
                        bytes: IvritHebrewModelStore.expectedBytes,
                        progress: onProgress
                    )
                },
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

    /// User turned Labs › Hebrew keyboard ON: offers עברית under Settings › Keyboard ›
    /// Languages and starts downloading the `ivrit.ai` model on Wi-Fi. It never edits the
    /// user's keyboard languages or dictation settings itself, as Korean keyboard doesn't.
    func switchTurnedOn() {
        forgetLoadGuards()
        defaults?.removeObject(forKey: Self.removedByUserKey)
        suppressedForSession = false
        if case .failed = state { state = .idle }
        if isInstalled {
            state = .ready
            return
        }
        startAutomaticallyIfNeeded()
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
        allowsMobileData = false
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
        if let free = freeBytesCheck(), free < Self.freeSpaceNeeded {
            let needed = KeyboardParakeetDownload.format(Self.freeSpaceNeeded)
            state = .failed(String(localized: "Free up \(needed) to download the Hebrew speech model."))
            return
        }
        stopTask()
        startedAutomatically = automatic
        runGeneration &+= 1
        let gen = runGeneration
        let install = installRunner
        state = .downloading(received: 0, total: IvritHebrewModelStore.expectedBytes)
        let onProgress: @Sendable (Int64, Int64) -> Void = { [weak self] received, total in
            Task { @MainActor [weak self] in
                guard let self, self.task != nil, self.runGeneration == gen, self.state != .preparing else { return }
                self.state = .downloading(received: received, total: total)
            }
        }
        let onPreparing: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.task != nil, self.runGeneration == gen else { return }
                self.state = .preparing
            }
        }

        task = Task.detached(priority: .utility) { [weak self] in
            do {
                try await install(onProgress, onPreparing)
                guard !Task.isCancelled else { return }
                await self?.finish(.ready, generation: gen)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                print("Hebrew speech model: install stopped: \(error)")
                var isNetworkError = error is URLError
                if case ResumableDownload.Failure.badStatus = error {
                    isNetworkError = true
                }
                let message = isNetworkError
                    ? String(localized: "The Hebrew speech model didn't download. Check your connection and try again.")
                    : String(localized: "The Hebrew speech model couldn't be prepared. Try again.")
                await self?.finish(.failed(message), generation: gen)
            }
        }
    }

    private func finish(_ next: State, generation: Int) {
        guard generation == runGeneration else { return }
        task = nil
        state = next
        revision += 1
        if next == .ready {
            allowsMobileData = false
            onInstalled?()
        }
    }

    private func stopTask() {
        runGeneration &+= 1
        let running = task
        task = nil
        running?.cancel()
    }

    private func watch() {
        network.watch()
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
        ParakeetLoadGuard(model: IvritHebrewSettings.keyboardLoadGuardModel, defaults: store).forget()
    }

    // MARK: - Hugging Face download

    /// The download's size and a margin: it moves into place, never copied.
    nonisolated static let freeSpaceNeeded: Int64 = 1_000_000_000

    nonisolated static func partialURL(in root: URL = IvritHebrewModelStore.modelsRoot) -> URL {
        root.appendingPathComponent("\(IvritHebrewModelStore.filename).partial", isDirectory: false)
    }

    nonisolated static func removePartial() {
        try? FileManager.default.removeItem(at: partialURL())
    }

    nonisolated static func removeFiles() -> Int64 {
        let bytes = KeyboardParakeetDownload.bytesOnDisk(IvritHebrewModelStore.directory)
        removePartial()
        try? FileManager.default.removeItem(at: IvritHebrewModelStore.directory)
        return bytes
    }

    /// Downloads into a resumable `.partial`, and moves it into place once its size and
    /// SHA-256 match.
    nonisolated static func install(
        root: URL = IvritHebrewModelStore.modelsRoot,
        bytes: Int64 = IvritHebrewModelStore.expectedBytes,
        sha256: String = IvritHebrewModelStore.sha256,
        fetch: (URL) async throws -> Void,
        preparing: () -> Void = {}
    ) async throws {
        let fm = FileManager.default
        try CohereNanoModelStore.prepareRoot(root)
        let partial = partialURL(in: root)
        if let size = CleanupV3ModelStore.fileSize(of: partial), size > bytes {
            try? fm.removeItem(at: partial)
        }
        try await fetch(partial)
        try Task.checkCancellation()
        preparing()
        guard CleanupV3ModelStore.fileSize(of: partial) == bytes,
              try CleanupV3ModelStore.sha256(of: partial) == sha256 else {
            try? fm.removeItem(at: partial)
            throw URLError(.cannotDecodeContentData)
        }
        try Task.checkCancellation()
        let target = root.appendingPathComponent(IvritHebrewModelStore.folderName, isDirectory: true)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.moveItem(at: partial, to: target.appendingPathComponent(IvritHebrewModelStore.filename))
    }
}

/// Inline status and action row under Settings › Labs › Hebrew keyboard (`ivrit.ai`).
struct IvritHebrewStatus: View {
    let download: IvritHebrewDownload
    var onChanged: () -> Void = {}

    var body: some View {
        let installed = download.isInstalled
        let bytes = installed ? download.installedBytes : 0
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.line(state: download.state, installed: installed, dictatesHebrew: Self.dictatesHebrew))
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

    /// Dictation is Hebrew now, or will be once the keyboard is switched to עברית.
    static var dictatesHebrew: Bool {
        let languages = LanguageSettings()
        return IvritHebrewSettings.isHebrewActive(settings: languages)
            || (languages.dictationFollowsKeyboard && languages.keyboardLanguages.count > 1
                && languages.keyboardLanguages.contains(.hebrew))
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
        dictatesHebrew: Bool = true,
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
            return dictatesHebrew
                ? String(localized: "Ready in app")
                : String(localized: "Ready. Add עברית in Keyboard › Languages and turn on Switch dictation too.")
        case .ready, .idle:
            return String(localized: "Not downloaded · \(KeyboardParakeetDownload.wholeMegabytes(downloadBytes))")
        }
    }
}
