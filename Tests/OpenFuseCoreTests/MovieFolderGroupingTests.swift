import XCTest
@testable import OpenFuseData

final class MovieFolderGroupingTests: XCTestCase {
    func testTMDBDetailsParsesMovieInfoAndCredits() {
        let json = """
        {
          "title": "盗梦空间", "release_date": "2010-07-16", "overview": "梦境简介",
          "runtime": 148, "vote_average": 8.4, "vote_count": 35000,
          "genres": [{"id": 878, "name": "科幻"}, {"id": 28, "name": "动作"}],
          "external_ids": {"imdb_id": "tt1375666"},
          "credits": {
            "crew": [
              {"name": "Assistant Person", "job": "Assistant Director", "department": "Directing"},
              {"name": "Other Crew", "job": "Producer", "department": "Production"},
              {"name": "Christopher Nolan", "job": "Director", "department": "Directing", "profile_path": "/nolan.jpg"}
            ],
            "cast": [
              {"name": "Joseph Gordon-Levitt", "character": "Arthur", "order": 2, "profile_path": null},
              {"name": "Leonardo DiCaprio", "character": "Cobb", "order": 1, "profile_path": "/leo.jpg"}
            ]
          }
        }
        """.data(using: .utf8)!
        let client = TMDBClient(
            apiKey: "test",
            imageBaseURL: URL(string: "https://image.example/w500")!
        )
        let details = client.parseDetails(data: json, kind: .movie, id: 27205)
        XCTAssertEqual(details?.releaseDate, "2010-07-16")
        XCTAssertEqual(details?.runtimeMinutes, 148)
        XCTAssertEqual(details?.genres, ["科幻", "动作"])
        XCTAssertEqual(details?.people.map(\.name), ["Christopher Nolan", "Leonardo DiCaprio", "Joseph Gordon-Levitt"])
        XCTAssertEqual(details?.people.map(\.role), ["导演", "Cobb", "Arthur"])
        XCTAssertEqual(details?.people.first?.profileURL, "https://image.example/w500/nolan.jpg")
        XCTAssertNil(details?.people.last?.profileURL)
    }

    func testWorkMetadataDecodesCacheWithoutNewOptionalFields() throws {
        let json = """
        {"kind":"movie","title":"旧缓存","seasonNumbers":[],"externalRatings":[]}
        """.data(using: .utf8)!
        let work = try JSONDecoder().decode(DirectoryWorkMetadata.self, from: json)
        XCTAssertEqual(work.title, "旧缓存")
        XCTAssertNil(work.runtimeMinutes)
        XCTAssertNil(work.genres)
        XCTAssertNil(work.people)
    }

    func testGroupingSeparatesVersionsFromMixedMovies() {
        let v1 = video("Inception.2010.1080p.BluRay.mkv", path: "Movies/Inception/a.mkv")
        let v2 = video("Inception.2010.2160p.WEB-DL.mkv", path: "Movies/Inception/b.mkv")
        let other = video("Interstellar.2014.mkv", path: "Movies/Inception/c.mkv")
        let inception = work("盗梦空间", year: 2010)
        let versions = DirectoryMetadata(
            work: inception, episodes: [], sourceLabel: "TMDB", updatedAt: Date(),
            movieWorks: [v1.path: inception, v2.path: inception]
        )
        XCTAssertTrue(MovieFolderGrouping.isSingleMovie(versions, videos: [v1, v2]))

        let mixed = DirectoryMetadata(
            work: inception, episodes: [], sourceLabel: "TMDB", updatedAt: Date(),
            movieWorks: [v1.path: inception, other.path: work("星际穿越", year: 2014)]
        )
        XCTAssertFalse(MovieFolderGrouping.isSingleMovie(mixed, videos: [v1, other]))
        // Cache still holds a removed second version; current folder has one video.
        XCTAssertTrue(MovieFolderGrouping.isSingleMovie(mixed, videos: [v1]))

        let dune1984 = work("沙丘", year: 1984)
        let dune2021 = work("沙丘", year: 2021)
        let d1 = video("Dune.1984.1080p.mkv", path: "Movies/Dune/a.mkv")
        let d2 = video("Dune.2021.2160p.mkv", path: "Movies/Dune/b.mkv")
        let remake = DirectoryMetadata(
            work: dune1984, episodes: [], sourceLabel: "TMDB", updatedAt: Date(),
            movieWorks: [d1.path: dune1984, d2.path: dune2021]
        )
        XCTAssertFalse(MovieFolderGrouping.isSingleMovie(remake, videos: [d1, d2]))
        XCTAssertEqual(MovieFolderGrouping.distinctMovieCount(remake, videos: [d1, d2]), 2)
        // One version matched TMDB (localized title), the other fell back offline.
        var matched = inception
        matched.imdbID = "tt1375666"
        let partial = DirectoryMetadata(
            work: matched, episodes: [], sourceLabel: "TMDB", updatedAt: Date(),
            movieWorks: [v1.path: matched, v2.path: work("Inception", year: 2010)]
        )
        XCTAssertTrue(MovieFolderGrouping.isSingleMovie(partial, videos: [v1, v2]))

        XCTAssertEqual(MovieFolderGrouping.versionTitle(for: v1), "1080p · BluRay")
        XCTAssertEqual(MovieFolderGrouping.versionTitle(for: v2), "2160p · WEB-DL")
    }

    private func work(_ title: String, year: Int) -> DirectoryWorkMetadata {
        DirectoryWorkMetadata(
            kind: .movie, title: title, year: year, overview: nil, posterURL: nil,
            backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
            externalRatings: [], seasonNumbers: []
        )
    }

    private func video(_ name: String, path: String) -> RemoteEntry {
        RemoteEntry(path: path, name: name, url: URL(fileURLWithPath: "/" + path), isDirectory: false)
    }
}
