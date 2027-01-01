import XCTest
@testable import HEX

extension FullKeyboardEngineTests {
    func testSwipingHebrewWritesHebrewWords() throws {
        let (field, plane) = try swipeKeyboard(language: .hebrew)
        for word in ["שלום", "תודה", "רבה"] { swipe(word, on: plane) }
        XCTAssertEqual(field.text, "שלום תודה רבה")
    }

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
