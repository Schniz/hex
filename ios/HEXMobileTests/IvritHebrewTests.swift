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
        XCTAssertEqual(
            KeyboardSelfDictation(defaults: defaults).handoffReason(osMajorVersion: 26, includeRecentHandoff: false),
            .runsInHex,
            "no model in the test's App Group"
        )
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
}

extension IvritHebrewTests {
    @MainActor func testHebrewHasWordsForSwipeAndAutocorrect() throws {
        let model = try XCTUnwrap(TypingDecoderModel.bundled("he"))
        for word in ["שלום", "תודה", "אני", "מה", "בבית"] {
            XCTAssertNotNil(model.index(of: word), word)
        }
        XCTAssertNotNil(HexWordList.bundled("he"))
    }
}

extension FullKeyboardEngineTests {
    func testSwipingHebrewWritesHebrewWords() throws {
        let (field, plane) = try swipeKeyboard(language: .hebrew)
        for word in ["שלום", "תודה", "רבה"] { swipe(word, on: plane) }
        XCTAssertEqual(field.text, "שלום תודה רבה")
    }
}

extension FullKeyboardEngineTests {
    /// Apple's Hebrew checker rejects prefixed words such as "בבית", so our own list must keep them.
    func testTypedHebrewWordsAreNotAutocorrectedAway() throws {
        let (field, plane) = try swipeKeyboard(language: .hebrew)
        let words = ["בבית", "וכשהלכתי", "שלום", "מהעבודה", "לחברים", "שבדקתי"]
        for word in words {
            for letter in word { tap(.character(String(letter)), on: plane) }
            tap(.space, on: plane)
        }
        XCTAssertEqual(field.text, words.joined(separator: " ") + " ")
    }
}

extension IvritHebrewTests {
    func testKeyboardMemoryBudgetFollowsTheMeasuredIPhone() {
        let mb = KeyboardIvritHebrewBudget.megabyte
        // A real iPhone: 177 MB limit, 88–103 MB after load (74–89 MB free), ~50 MB more to
        // transcribe. 60 s of audio at 74 MB free passes: 66 MB headroom + 7.5 MB of audio.
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 103 * mb, available: 74 * mb, audioSeconds: 60))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 103 * mb, available: 73 * mb, audioSeconds: 60))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsTranscription(footprint: 103 * mb, available: 74 * mb, audioSeconds: 61))
        // Load: 108 MB free and a 169 MB limit (169 <= 177).
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsLoad(footprint: 69 * mb, available: 108 * mb))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsLoad(footprint: 69 * mb, available: 107 * mb))
        XCTAssertFalse(KeyboardIvritHebrewBudget.allowsLoad(footprint: 70 * mb, available: 98 * mb))
        XCTAssertTrue(KeyboardIvritHebrewBudget.allowsLoad(footprint: 0, available: 0), "the simulator sets no limit")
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
