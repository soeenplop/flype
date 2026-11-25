import XCTest

@testable import FlypeCore

final class EmojiSearchIndexTests: XCTestCase {
    private let index = EmojiSearchIndex(
        annotations: """
            😀\tgrinsendes Gesicht\tfroh|fröhlich|Gesicht|grinsen|lachen|Smiley
            😂\tGesicht mit Freudentränen\tFreude|Gesicht|lachen|Tränen
            💘\tHerz mit Pfeil\tAmor|Pfeil
            ❤️\trotes Herz\tHerz|Liebe
            🐶\tHundegesicht\tGesicht|Haustier|Hund
            🇩🇪\tFlagge: Deutschland\tFlagge
            """)

    func testFindsByKeywordPrefixIgnoringCaseAndAccents() {
        XCTAssertEqual(index.search("LIEBE"), ["❤️"])
        XCTAssertEqual(index.search("trane"), ["😂"])
        XCTAssertEqual(index.search("frohl"), ["😀"])
        XCTAssertEqual(index.search("deutsch"), ["🇩🇪"])
    }

    func testEveryWordOfTheQueryMustMatch() {
        XCTAssertEqual(index.search("lachen tränen"), ["😂"])
        XCTAssertEqual(index.search("hund lachen"), [])
    }

    func testExactAndLeadingMatchesComeFirst() {
        // ❤️ has "Herz" as a keyword, 💘 only a name starting with it, though it comes first on the pages.
        XCTAssertEqual(index.search("herz"), ["❤️", "💘"])
        XCTAssertEqual(index.search("gesicht"), ["😀", "😂", "🐶"])
        XCTAssertEqual(index.search("Gesicht mit"), ["😂"])
    }

    func testEmptyQueryFindsNothing() {
        XCTAssertEqual(index.search(""), [])
        XCTAssertEqual(index.search("  "), [])
    }
}
