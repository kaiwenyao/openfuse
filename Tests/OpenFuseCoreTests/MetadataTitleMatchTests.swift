import XCTest
@testable import OpenFuseData

final class MetadataTitleMatchTests: XCTestCase {
    private let wrongFirst = TMDBMatch(
        id: 268, title: "请以你的名字呼唤我", year: 2017,
        overview: nil, posterPath: nil, originalTitle: "Call Me by Your Name"
    )
    private let kimiNoNaWa = TMDBMatch(
        id: 372058, title: "你的名字。", year: 2016,
        overview: nil, posterPath: nil, originalTitle: "君の名は。"
    )

    func testTMDBRejectsCallMeByYourNameForKimiNoNaWaWithoutYear() {
        let match = TMDBClient.bestAutoMatch(
            query: "你的名字", year: nil, candidates: [wrongFirst, kimiNoNaWa]
        )
        XCTAssertEqual(match?.id, kimiNoNaWa.id)
    }

    func testTMDBRejectsCallMeByYourNameForKimiNoNaWaWithYear() {
        let match = TMDBClient.bestAutoMatch(
            query: "你的名字", year: 2016, candidates: [wrongFirst, kimiNoNaWa]
        )
        XCTAssertEqual(match?.id, kimiNoNaWa.id)
    }

    func testTMDBMatchesByOriginalTitleAndStrippedDisambiguationSuffix() {
        let withSuffix = TMDBMatch(
            id: 372058, title: "你的名字。(2016年电影)", year: 2016,
            overview: nil, posterPath: nil, originalTitle: "君の名は。"
        )
        XCTAssertEqual(
            TMDBClient.bestAutoMatch(query: "你的名字", year: nil, candidates: [wrongFirst, withSuffix])?.id,
            372058
        )
        let englishQuery = TMDBClient.bestAutoMatch(
            query: "Call Me by Your Name", year: 2017, candidates: [kimiNoNaWa, wrongFirst]
        )
        XCTAssertEqual(englishQuery?.id, wrongFirst.id)
        XCTAssertEqual(
            TMDBClient.bestAutoMatch(query: "君の名は", year: nil, candidates: [wrongFirst, kimiNoNaWa])?.id,
            kimiNoNaWa.id
        )
    }

    func testTMDBReturnsNilRatherThanWrongTitleWhenNoCandidateMatches() {
        XCTAssertNil(TMDBClient.bestAutoMatch(query: "你的名字", year: nil, candidates: [wrongFirst]))
    }

    func testWikipediaShortTitleDoesNotMatchSubstringInLongerTitleOrExtract() {
        XCTAssertFalse(PublicMetadataService.wikipediaTitleMatches(
            query: "你的名字",
            title: "请以你的名字呼唤我",
            extract: "《请以你的名字呼唤我》是一部2017年电影，讲述少年之间的故事，你的名字是我的名字。"
        ))
        XCTAssertFalse(PublicMetadataService.wikipediaTitleMatches(
            query: "你的名字 2016 电影",
            title: "请以你的名字呼唤我 (2017年电影)",
            extract: "男主角后来听到你的名字这首歌。"
        ))
    }

    func testWikipediaAcceptsExactTitleIgnoringPunctuationAndDisambiguation() {
        XCTAssertTrue(PublicMetadataService.wikipediaTitleMatches(
            query: "你的名字", title: "你的名字。(2016年电影)", extract: nil
        ))
        XCTAssertTrue(PublicMetadataService.wikipediaTitleMatches(
            query: "你的名字 2016 film", title: "你的名字。", extract: nil
        ))
    }

    func testWikipediaLongQueryStillAllowsPrefixTitle() {
        XCTAssertTrue(PublicMetadataService.wikipediaTitleMatches(
            query: "Everything Everywhere All at Once", title: "Everything Everywhere All at Once (film)", extract: nil
        ))
    }
}
