import XCTest
@testable import HEX

final class IvritHebrewTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "anomaly.hex.tests.ivrit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testHebrewLanguageProperties() {
        let he = KeyboardLanguage.hebrew
        XCTAssertEqual(he.displayName, "עברית")
        XCTAssertEqual(he.shortName, "עברית")
        XCTAssertEqual(he.lettersKeyLabel, "אבג")
        XCTAssertEqual(he.inputModeLanguage, "he-IL")
        XCTAssertFalse(he.isLatin)
        XCTAssertEqual(he.letterRows.map(\.count), [8, 10, 9])
        XCTAssertEqual(he.letterRows.joined().count, 27)
        XCTAssertEqual(he.letterRows[0].joined(), "קראטוןםפ")
        XCTAssertEqual(he.letterRows[1].joined(), "שדגכעיחלךף")
        XCTAssertEqual(he.letterRows[2].joined(), "זסבהנמצתץ")
        XCTAssertEqual(he.symbolHolds["$"]?.contains("₪"), true)
    }

    func testHebrewLanguageIsGatedByLabSetting() {
        XCTAssertFalse(KeyboardLanguage.selectable(hebrewEnabled: false).contains(.hebrew))
        XCTAssertTrue(KeyboardLanguage.selectable(hebrewEnabled: true).contains(.hebrew))
        XCTAssertNil(KeyboardLanguage.matching("he-IL", hebrewEnabled: false))
        XCTAssertEqual(KeyboardLanguage.matching("he-IL", hebrewEnabled: true), .hebrew)
        XCTAssertEqual(KeyboardLanguage.matching("he", hebrewEnabled: true), .hebrew)
        XCTAssertEqual(KeyboardLanguage.matching("iw-IL", hebrewEnabled: true), .hebrew)

        let languageSettings = LanguageSettings(defaults: defaults)
        languageSettings.keyboardLanguages = [.english, .hebrew]
        XCTAssertEqual(languageSettings.keyboardLanguages, [.english])

        IvritHebrewSettings(defaults: defaults).isEnabled = true
        XCTAssertEqual(languageSettings.keyboardLanguages, [.english, .hebrew])
    }

    func testHebrewKeyboardLayoutRowsAndNoShift() {
        let layout = KeyboardLayout(
            width: 393,
            orientation: .portrait,
            layer: .letters,
            field: .text,
            showsGlobe: false,
            showsEmoji: true,
            language: .hebrew
        )
        let row0Letters = layout.keys.filter { $0.row == 0 && $0.character != nil }
        let row0Delete = layout.keys.filter { $0.row == 0 && $0.kind == .delete }
        let row1Letters = layout.keys.filter { $0.row == 1 && $0.character != nil }
        let row2Letters = layout.keys.filter { $0.row == 2 && $0.character != nil }
        let shifts = layout.keys.filter { $0.kind == .shift }

        XCTAssertEqual(row0Letters.count, 8)
        XCTAssertEqual(row0Delete.count, 1)
        XCTAssertGreaterThan(row0Delete[0].frame.minX, row0Letters.last!.frame.maxX)
        XCTAssertEqual(row1Letters.count, 10)
        XCTAssertEqual(row2Letters.count, 9)
        XCTAssertTrue(shifts.isEmpty)
    }

    func testDualLanguageEnglishHebrewSwitchingAndDictationActive() {
        let ivrit = IvritHebrewSettings(defaults: defaults)
        let languageSettings = LanguageSettings(defaults: defaults)
        languageSettings.keyboardLanguages = [.english, .hebrew]
        languageSettings.dictationFollowsKeyboard = true
        languageSettings.supportedDictationLanguages = ["en-US", "he-IL"]

        // Off: Hebrew never activates even if selected.
        XCTAssertFalse(IvritHebrewSettings.isHebrewActive(
            settings: languageSettings,
            defaults: defaults,
            preferred: ["he-IL"],
            osMajorVersion: 26
        ))

        ivrit.isEnabled = true
        languageSettings.currentKeyboardLanguage = .english
        let englishList = KeyboardLanguageList.resolve(
            chosen: languageSettings.keyboardLanguages,
            stored: languageSettings.currentKeyboardLanguage,
            automatic: .english
        )
        XCTAssertTrue(englishList.switches)
        XCTAssertEqual(englishList.current, .english)
        XCTAssertEqual(englishList.spaceLabel, "English")
        XCTAssertEqual(languageSettings.keyboardDictationLanguage(preferred: ["en-US"], osMajorVersion: 26), "en-US")
        XCTAssertFalse(IvritHebrewSettings.isHebrewActive(
            settings: languageSettings,
            defaults: defaults,
            preferred: ["en-US"],
            osMajorVersion: 26
        ))

        // Switch to Hebrew via space bar.
        languageSettings.currentKeyboardLanguage = englishList.switched(by: 1)
        let hebrewList = KeyboardLanguageList.resolve(
            chosen: languageSettings.keyboardLanguages,
            stored: languageSettings.currentKeyboardLanguage,
            automatic: .english
        )
        XCTAssertEqual(hebrewList.current, .hebrew)
        XCTAssertEqual(hebrewList.spaceLabel, "עברית")
        XCTAssertEqual(languageSettings.keyboardDictationLanguage(preferred: ["en-US"], osMajorVersion: 26), "he-IL")
        XCTAssertTrue(IvritHebrewSettings.isHebrewActive(
            settings: languageSettings,
            defaults: defaults,
            preferred: ["en-US"],
            osMajorVersion: 26
        ))
    }

    func testModelStoreInstalledCheck() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("ivrit-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        XCTAssertNil(IvritHebrewModelStore.installed(in: temp))

        let file = temp.appendingPathComponent(IvritHebrewModelStore.filename)
        XCTAssertTrue(fm.createFile(atPath: file.path, contents: Data("partial".utf8)))
        XCTAssertNil(IvritHebrewModelStore.installed(in: temp))

        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(IvritHebrewModelStore.expectedBytes))
        try handle.close()
        XCTAssertEqual(IvritHebrewModelStore.installed(in: temp), file)
    }

    func testHebrewHandsDictationToHexWithoutAskingForADownload() {
        IvritHebrewSettings(defaults: defaults).isEnabled = true
        LanguageSettings(defaults: defaults).chooseDictationLanguage("he-IL")
        func reason(installed: Bool, loads: Bool = true) -> KeyboardSelfDictation.Reason? {
            KeyboardSelfDictation(defaults: defaults).handoffReason(
                osMajorVersion: 26, hebrewLoads: loads, hebrewInstalled: installed, includeRecentHandoff: false
            )
        }
        XCTAssertEqual(reason(installed: false), .runsInHex)
        XCTAssertNil(reason(installed: true), "the keyboard dictates with its own model")
        XCTAssertEqual(reason(installed: true, loads: false), .runsInHex, "it didn't load in the keyboard")
        let block = KeyboardDictationBlock.resolve(route: .opensHex(.runsInHex), language: "he-IL", osMajorVersion: 26)
        XCTAssertEqual(block, .runsInHex(language: "he-IL"))
        XCTAssertEqual(block?.opensHex, true)
    }

    func testHebrewRunsRightToLeft() {
        XCTAssertTrue(KeyboardLanguage.hebrew.isRightToLeft)
        XCTAssertFalse(KeyboardLanguage.english.isRightToLeft)
        XCTAssertTrue(LiveWordsView.isRightToLeft("שלום world"))
        XCTAssertTrue(LiveWordsView.isRightToLeft("12, שלום"))
        XCTAssertFalse(LiveWordsView.isRightToLeft("hello שלום"))
        XCTAssertFalse(LiveWordsView.isRightToLeft(""))
    }

    @MainActor func testHebrewHasWordsForSwipeAndAutocorrect() throws {
        let model = try XCTUnwrap(TypingDecoderModel.bundled("he"))
        for word in ["שלום", "תודה", "אני", "מה", "בבית"] {
            XCTAssertNotNil(model.index(of: word), word)
        }
        let valid = try XCTUnwrap(HexWordList.bundled("he"))
        // Mirrored scans ("יותר" and "עם" read backwards) aren't offered, and a final form
        // before the end is no word at all.
        for word in ["רתוי", "םע"] {
            XCTAssertNil(model.index(of: word), word)
        }
        XCTAssertFalse(valid.contains("םע"))
        // Real words whose reversal is far commoner.
        for word in ["תיבה", "לכד", "תנחת", "אכה", "עבש"] {
            XCTAssertNotNil(model.index(of: word), word)
        }
    }

    func testKeyboardMemoryBudgetFollowsTheMeasuredIPhone() {
        let mb = KeyboardIvritHebrewBudget.megabyte
        // A real iPhone: 177 MB limit, 88–103 MB after load (74–89 MB free), 55 MB more to
        // transcribe a short sentence (95 to 150 MB on an iPhone 17).
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 95 * mb, available: 82 * mb, audioSeconds: 5))
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 103 * mb, available: 74 * mb, audioSeconds: 10))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 103 * mb, available: 70 * mb, audioSeconds: 1))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 95 * mb, available: 82 * mb, audioSeconds: 61))
        // Load: 113 MB free and a 174 MB limit (174 <= 177).
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsLoad(footprint: 61 * mb, available: 116 * mb))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsLoad(footprint: 69 * mb, available: 112 * mb))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsLoad(footprint: 60 * mb, available: 113 * mb))
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsLoad(footprint: 0, available: 0), "the simulator sets no limit")
    }

    /// A recording an earlier keyboard left is read in a new process before launch work loads
    /// the model: the read starts the load and waits for it.
    @MainActor
    func testALeftRecordingInANewProcessWaitsForTheModel() async throws {
        var loaded = false
        var loads = 0
        var task: Task<Void, Never>?
        var visible = false
        var hebrew = true
        func wait(refuses: Bool = false, fails: Bool = false, switches: Bool = false) async throws {
            try await KeyboardHebrewReadiness.wait(
                isHebrew: { hebrew },
                isVisible: { visible },
                isAvailable: { true },
                isLoaded: { loaded },
                loading: { task },
                load: {
                    loads += 1
                    guard !refuses else { return }
                    task = Task { @MainActor in
                        loaded = !fails
                        hebrew = !switches
                        task = nil
                    }
                },
                pause: { visible = true }
            )
        }
        try await wait()
        XCTAssertTrue(loaded)
        XCTAssertEqual(loads, 1)

        // Refused for memory, a load that ended without the model, or the keyboard switched to
        // another language while it loaded: one load, and the error that keeps the recording.
        for (refuses, fails, switches) in [(true, false, false), (false, true, false), (false, false, true)] {
            (loaded, loads, hebrew) = (false, 0, true)
            do {
                try await wait(refuses: refuses, fails: fails, switches: switches)
                XCTFail("no model")
            } catch is KeyboardHebrewReadiness.NotLoaded {}
            XCTAssertEqual(loads, 1)
        }

        // Hidden: nothing loads, until the read is given up on.
        (loaded, loads, visible) = (false, 0, false)
        let hidden = Task { @MainActor in
            try await KeyboardHebrewReadiness.wait(
                isHebrew: { true }, isVisible: { false }, isAvailable: { true }, isLoaded: { false },
                loading: { nil }, load: { loads += 1 }
            )
        }
        hidden.cancel()
        do {
            try await hidden.value
            XCTFail("cancelled")
        } catch is CancellationError {}
        XCTAssertEqual(loads, 0)
    }

    func testTheHebrewModelKeepsThe14LanguageModelOut() {
        IvritHebrewSettings(defaults: defaults).isEnabled = true
        CohereNanoSettings(defaults: defaults).isEnabled = true
        let languages = LanguageSettings(defaults: defaults)
        func keeps(_ language: String, engine: DictationEngine = .appleSpeech, installed: Bool = true) -> Bool {
            languages.chooseDictationLanguage(language)
            return DictationController.hebrewKeepsTheEngine(
                engine: engine,
                chosen: IvritHebrewTranscriber.chosenLanguage(
                    languageSettings: languages, defaults: defaults, availableMemory: 0, setAside: false
                ),
                installed: installed
            )
        }
        XCTAssertTrue(keeps("he-IL"))
        XCTAssertTrue(keeps("he-IL", engine: .ivritHebrew))
        XCTAssertFalse(keeps("he-IL", installed: false), "nothing to keep yet")
        XCTAssertFalse(keeps("en-US"))
    }

    /// A download that stopped keeps its `.partial` for the next try, and only a file of the
    /// pinned size and SHA-256 is installed.
    func testModelInstallResumesAndChecksTheFile() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ivrit-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let partial = IvritHebrewDownload.partialURL(in: root)
        let sha256 = "8d969eef6ecad3c29a3a629280e686cf0c3f5d5a86aff3ca12020c923adc6c92"
        func install(_ contents: String) async throws {
            try await IvritHebrewDownload.install(root: root, bytes: 6, sha256: sha256) { partial in
                try Data(contents.utf8).write(to: partial)
            }
        }
        do {
            try await IvritHebrewDownload.install(root: root, bytes: 6, sha256: sha256) { partial in
                try Data("abc".utf8).write(to: partial)
                throw URLError(.networkConnectionLost)
            }
            XCTFail("the download stopped")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: partial), Data("abc".utf8))
        do {
            try await install("123457")
            XCTFail("a wrong file installed")
        } catch {}
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        try await install("123456")
        let file = root.appendingPathComponent(IvritHebrewModelStore.folderName)
            .appendingPathComponent(IvritHebrewModelStore.filename)
        XCTAssertEqual(try Data(contentsOf: file), Data("123456".utf8))
    }

    @MainActor
    func testTurningOnTheHebrewKeyboardOnlyOffersItAndStartsTheDownload() {
        let network = SpeechModelDownloadNetwork(defaults: defaults, isUnmetered: true, watchesConnection: false)
        let holdOpen: IvritHebrewDownload.InstallRunner = { _, _ in
            try await Task.sleep(for: .seconds(30))
        }
        let download = IvritHebrewDownload(
            defaults: defaults,
            network: network,
            isInstalled: { false },
            freeBytes: { 4_000_000_000 },
            mayAutoDownloadInProcess: { true },
            install: holdOpen,
            remove: { 0 },
            removePartial: {}
        )
        defer { download.cancel() }
        let language = LanguageSettings(defaults: defaults)
        language.keyboardLanguages = [.french]
        language.dictationFollowsKeyboard = false
        IvritHebrewSettings(defaults: defaults).isEnabled = true
        download.switchTurnedOn()
        XCTAssertEqual(language.keyboardLanguages, [.french], "turning it on never edits the keyboard's languages")
        XCTAssertFalse(language.dictationFollowsKeyboard, "nor Dictation follows the keyboard")
        XCTAssertEqual(download.state, .downloading(received: 0, total: IvritHebrewModelStore.expectedBytes))
    }

    @MainActor
    func testTryAgainClearsTheKeyboardsHebrewBlockToo() {
        let keyboard = ParakeetLoadGuard(model: IvritHebrewSettings.keyboardLoadGuardModel, defaults: defaults)
        let app = ParakeetLoadGuard(model: IvritHebrewTranscriber.loadGuardModel, defaults: defaults)
        keyboard.setAside()
        app.setAside()
        XCTAssertTrue(keyboard.lastLoadWasInterrupted)
        let network = SpeechModelDownloadNetwork(defaults: defaults, isUnmetered: true, watchesConnection: false)
        let holdOpen: IvritHebrewDownload.InstallRunner = { _, _ in
            try await Task.sleep(for: .seconds(30))
        }
        let download = IvritHebrewDownload(
            defaults: defaults,
            network: network,
            isInstalled: { false },
            freeBytes: { 4_000_000_000 },
            mayAutoDownloadInProcess: { true },
            install: holdOpen,
            remove: { 0 },
            removePartial: {}
        )
        defer { download.cancel() }
        download.retry()
        XCTAssertFalse(keyboard.lastLoadWasInterrupted, "Try again forgets keyboardIvritHebrew")
        XCTAssertFalse(app.lastLoadWasInterrupted)
    }

    @MainActor
    func testHebrewSlursSwearsAndPrefixedFormsAreNeverSuggested() throws {
        let words = OffensiveWords.bundled("he")
        XCTAssertEqual(words.kind(of: "כושי"), .slur)
        XCTAssertEqual(words.kind(of: "מפגר"), .slur)
        XCTAssertEqual(words.kind(of: "זונה"), .swear)
        XCTAssertEqual(words.kind(of: "מניאק"), .swear)
        XCTAssertEqual(words.kind(of: "שרמוטה"), .swear)
        for word in ["הכושי", "הזונה", "בזונה", "לזונה", "בכושי", "שזונה", "השרמוטה"] {
            XCTAssertNotNil(words.kind(of: word), word)
            XCTAssertTrue(words.blocks(word, allowSwearing: false), word)
        }
        for word in ["הזונה", "בזונה", "לזונה", "שזונה", "השרמוטה"] {
            XCTAssertEqual(words.kind(of: word), .swear, word)
        }
        for word in ["הכושי", "בכושי"] {
            XCTAssertEqual(words.kind(of: word), .slur, word)
        }
        XCTAssertTrue(words.blocks("הכושי", allowSwearing: true), "a slur is never suggested")
        XCTAssertFalse(words.blocks("הזונה", allowSwearing: true), "a swear word with Suggest swear words on")
        XCTAssertNil(words.kind(of: "מזין"), "מ + זין is the ordinary word feed")
        XCTAssertNil(words.kind(of: "מזונות"), "מ + זונות is groceries")
        let model = try XCTUnwrap(TypingDecoderModel.bundled("he"))
        for word in ["זונה", "כושי", "מניאק"] {
            XCTAssertNotNil(model.index(of: word), word)
        }
        let list = try XCTUnwrap(HexWordList.bundled("he"))
        XCTAssertTrue(list.contains("שרמוטה"))
    }

    @MainActor
    func testHebrewWordsWithGereshGershayimAndApostropheAreNotAutocorrected() {
        XCTAssertEqual(AutocorrectEngine.currentToken(in: "צה״ל"), "צה״ל")
        XCTAssertEqual(AutocorrectEngine.currentToken(in: "ג'ינס"), "ג'ינס")
        XCTAssertEqual(AutocorrectEngine.currentToken(in: "ג’ינס"), "ג’ינס")
        let autocorrect = AutocorrectEngine(learnedWords: LearnedWordsStore(defaults: defaults))
        autocorrect.setLanguage(.hebrew, available: ["he_IL"])
        for word in ["צה״ל", "ג'ינס", "ג’ינס"] {
            XCTAssertNil(autocorrect.replacementOnSpace(
                beforeInput: word, field: .text, autocorrectionType: .default
            ), word)
            let slots = autocorrect.suggestions(beforeInput: word, field: .text, autocorrectionType: .default)
            XCTAssertFalse(slots.contains { $0.willAutoReplace }, word)
        }
    }
}
