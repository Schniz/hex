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
