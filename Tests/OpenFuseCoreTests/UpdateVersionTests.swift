import XCTest
@testable import OpenFuseCore

final class UpdateVersionTests: XCTestCase {
    func testComparisonMatchesGitHubTagFormat() {
        let cases: [(latest: String, current: String, expected: Bool)] = [
            ("v0.13.0", "0.12.3", true),
            ("0.13.0", "0.12.9", true),
            ("v1.10.0", "1.9.9", true),
            ("v1.1.0", "1.1.0", false),
            ("1.1", "1.1.0", false),
            ("1.1.9", "1.2.0", false),
            ("v0.13.0-beta.1", "0.12.3", true),
        ]
        for item in cases {
            XCTAssertEqual(
                VersionNumber.isNewer(latestTag: item.latest, than: item.current),
                item.expected,
                "\(item.latest) vs \(item.current)"
            )
        }
    }

    func testInvalidVersionsReturnNil() {
        XCTAssertNil(VersionNumber.isNewer(latestTag: "not-a-version", than: "0.12.3"))
        XCTAssertNil(VersionNumber.isNewer(latestTag: "v0.13.0", than: ""))
        XCTAssertNil(VersionNumber("1.2.3.4.5"))
        XCTAssertEqual(VersionNumber(" V0.13.0 ")?.displayString, "0.13.0")
    }
}
