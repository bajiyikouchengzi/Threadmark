import AppKit
import XCTest
@testable import Threadmark

final class LibraryTests: XCTestCase {
    func testFilterAndStorageCountsKeepProjectsSeparate() throws {
        let input = """
        [
          {"id":"a","cwd":"/a/demo","byteSize":1000000,"isFavorite":true},
          {"id":"b","cwd":"/b/demo","byteSize":1000001,"isArchived":true},
          {"id":"codex:c","cwd":"/a/demo","provider":"codex","byteSize":30,"isFavorite":true},
          {"id":"antigravity:d","provider":"antigravity","byteSize":10}
        ]
        """
        let records = try JSONDecoder().decode([SessionRecord].self, from: Data(input.utf8))
        let summary = LibrarySummary(sessions: records)
        XCTAssertEqual(summary.filters[.all], 4)
        XCTAssertEqual(summary.filters[.active], 3)
        XCTAssertEqual(summary.filters[.archived], 1)
        XCTAssertEqual(summary.filters[.favorites], 2)
        XCTAssertEqual(summary.filters[.large], 1)
        XCTAssertEqual(summary.projects.map(\.name), ["demo", "demo"])
        XCTAssertEqual(summary.projectCounts, ["/a/demo": 2, "/b/demo": 1])
        XCTAssertEqual(summary.providers, [.claude: 2, .codex: 1, .antigravity: 1])
        XCTAssertEqual(summary.sizes[.claude], 2_000_001)
        XCTAssertEqual(summary.totalBytes, 2_000_041)
    }

    @MainActor
    func testProviderArtworkAndLicenseAreBundled() {
        for provider in SessionProvider.allCases {
            XCTAssertNotNil(NSImage(named: provider.assetName), provider.label)
        }
        XCTAssertNotNil(Bundle.main.url(forResource: "LobeIcons-LICENSE", withExtension: "txt"))
    }
}
