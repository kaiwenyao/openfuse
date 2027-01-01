import XCTest
@testable import OpenFuseData

final class WebDAVURLInputTests: XCTestCase {
    func testAddsSchemeWhenMissing() {
        XCTAssertEqual(WebDAVURLInput.normalized(" ol.example.com/dav "), "https://ol.example.com/dav")
        XCTAssertEqual(WebDAVURLInput.normalized("192.168.1.20:8096"), "http://192.168.1.20:8096")
        XCTAssertEqual(WebDAVURLInput.normalized("localhost:5244/dav"), "http://localhost:5244/dav")
        XCTAssertEqual(WebDAVURLInput.normalized("http://example.com/dav"), "http://example.com/dav")
        XCTAssertEqual(WebDAVURLInput.normalized("https://example.com/dav/"), "https://example.com/dav/")
    }

    func testCanonicalBaseURLMakesSourceIDStable() throws {
        let a = URL(string: "https://ol.example.com/dav/")!
        let b = URL(string: "https://ol.example.com/dav")!
        XCTAssertEqual(WebDAVURLInput.canonicalBaseURL(a), WebDAVURLInput.canonicalBaseURL(b))
        let s1 = WebDAVSource(name: "a", baseURL: WebDAVURLInput.canonicalBaseURL(a), username: "admin")
        let s2 = WebDAVSource(name: "a", baseURL: WebDAVURLInput.canonicalBaseURL(b), username: "admin")
        XCTAssertEqual(s1.id, s2.id)
        let root1 = WebDAVURLInput.canonicalBaseURL(URL(string: "https://example.com")!)
        let root2 = WebDAVURLInput.canonicalBaseURL(URL(string: "https://example.com/")!)
        XCTAssertEqual(root1, root2)
    }
}
