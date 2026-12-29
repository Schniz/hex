import Foundation

/// Notes a speech-model load or transcription that ended with the process itself. iOS ends an
/// app or keyboard extension that passes its memory limit while Core ML compiles a model, or
/// while a transcription runs, and a launch that loaded or transcribed again at once would end
/// the same way every time. After two interrupted operations of the same kind in a row on one
/// build (or an operation that found too little memory), the model is set aside for a day and
/// only for this build, so Hex picks another engine instead. A successful load clears load
/// strikes but never transcription strikes: a crash loop in transcription survived every
/// successful load before. An app update starts the count again: iOS ends the old build for
/// it, mid-load or not.
nonisolated struct ParakeetLoadGuard {
    static let message = String(localized: "Hex closed while loading the speech model. Close other apps, then tap Set up.")
    /// How long a set-aside load stays set aside.
    static let setAsideDuration: TimeInterval = 24 * 60 * 60

    private let loadingKey: String
    private let transcribingKey: String
    private let interruptionsKey: String
    private let transcriptionInterruptionsKey: String
    /// The build that last counted or began a load, so another build's strikes don't carry over.
    private let countBuildKey: String
    private let setAsideAtKey: String
    private let setAsideBuildKey: String
    /// The lasting flag older builds kept; read only to forget it.
    private let legacyInterruptedKey: String
    private let defaults: UserDefaults
    private let build: String
    private let now: () -> Date

    /// `model` names the keys: "parakeet" for V2, "parakeetUltra" for Ultra,
    /// "cohereNano" for the app's 14-language model, "keyboardCohereNano" for the keyboard's.
    init(
        model: String = "parakeet",
        defaults: UserDefaults = .standard,
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        now: @escaping () -> Date = Date.init
    ) {
        loadingKey = "\(model).loadStartedAt"
        transcribingKey = "\(model).transcriptionStartedAt"
        interruptionsKey = "\(model).loadInterruptions"
        transcriptionInterruptionsKey = "\(model).transcriptionInterruptions"
        countBuildKey = "\(model).loadCountBuild"
        setAsideAtKey = "\(model).setAsideAt"
        setAsideBuildKey = "\(model).setAsideBuild"
        legacyInterruptedKey = "\(model).loadInterrupted"
        self.defaults = defaults
        self.build = build
        self.now = now
    }

    /// Once per launch: a load or transcription still marked as running belonged to a process
    /// that ended. The second of the same kind in a row sets the model aside.
    func noteLaunch() {
        if defaults.object(forKey: legacyInterruptedKey) != nil {
            // An older build's lasting flag: the load gets another try.
            defaults.removeObject(forKey: legacyInterruptedKey)
        }
        if defaults.string(forKey: countBuildKey) != build {
            // An update (or the first launch of a build that keeps this): what an older build
            // counted, a load or transcription iOS ended to install this one included, is no
            // evidence here.
            for key in [loadingKey, transcribingKey, interruptionsKey, transcriptionInterruptionsKey] {
                defaults.removeObject(forKey: key)
            }
            defaults.set(build, forKey: countBuildKey)
            return
        }
        var interrupted = false
        if defaults.object(forKey: loadingKey) != nil {
            defaults.removeObject(forKey: loadingKey)
            let interruptions = defaults.integer(forKey: interruptionsKey) + 1
            defaults.set(interruptions, forKey: interruptionsKey)
            if interruptions >= 2 { interrupted = true }
        }
        if defaults.object(forKey: transcribingKey) != nil {
            defaults.removeObject(forKey: transcribingKey)
            let interruptions = defaults.integer(forKey: transcriptionInterruptionsKey) + 1
            defaults.set(interruptions, forKey: transcriptionInterruptionsKey)
            if interruptions >= 2 { interrupted = true }
        }
        if interrupted { setAside() }
    }

    /// Set aside now: two loads or two transcriptions in a row ended the process, or one found
    /// too little memory, within the last day and on this build.
    var lastLoadWasInterrupted: Bool {
        guard let at = defaults.object(forKey: setAsideAtKey) as? Double,
              defaults.string(forKey: setAsideBuildKey) == build else { return false }
        return now().timeIntervalSince1970 - at < Self.setAsideDuration
    }

    /// A load begins.
    func begin() {
        defaults.set(now().timeIntervalSince1970, forKey: loadingKey)
        defaults.set(build, forKey: countBuildKey)
    }

    /// A transcription begins. Kept apart from `begin()` so a crash in one does not hide the
    /// other's strikes.
    func beginTranscription() {
        defaults.set(now().timeIntervalSince1970, forKey: transcribingKey)
        defaults.set(build, forKey: countBuildKey)
    }

    /// Too little memory left to load: set aside for a day so Hex picks another engine.
    func setAside() {
        defaults.set(now().timeIntervalSince1970, forKey: setAsideAtKey)
        defaults.set(build, forKey: setAsideBuildKey)
    }

    /// A load that returned, loaded or not; only a loaded one clears the load's own strikes.
    func end(loaded: Bool) {
        defaults.removeObject(forKey: loadingKey)
        if loaded {
            defaults.removeObject(forKey: interruptionsKey)
            // A successful load clears a set-aside load, but never repeated transcription
            // crashes: those must outlast every successful load or the loop never ends.
            if defaults.integer(forKey: transcriptionInterruptionsKey) < 2 {
                defaults.removeObject(forKey: setAsideAtKey)
                defaults.removeObject(forKey: setAsideBuildKey)
            }
        }
    }

    /// A transcription that returned, worked or not; only a working one clears transcription
    /// strikes (and a past set-aside of a single strike).
    func endTranscription(worked: Bool) {
        defaults.removeObject(forKey: transcribingKey)
        if worked {
            defaults.removeObject(forKey: transcriptionInterruptionsKey)
            if defaults.integer(forKey: interruptionsKey) < 2 {
                defaults.removeObject(forKey: setAsideAtKey)
                defaults.removeObject(forKey: setAsideBuildKey)
            }
        }
    }

    /// Forgets interrupted loads, for a person who asks to try again.
    func forget() {
        for key in [loadingKey, transcribingKey, interruptionsKey, transcriptionInterruptionsKey,
                    countBuildKey, setAsideAtKey, setAsideBuildKey, legacyInterruptedKey] {
            defaults.removeObject(forKey: key)
        }
    }
}
