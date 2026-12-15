import Foundation
import XCTest

@testable import Swarmbell

final class OfflineReportTests: XCTestCase {
  func testImportAndExportOnlyAggregateFields() throws {
    let example = OfflineReport.example()
    let bytes = try example.encoded()
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    json["sessions"] = [["title": "private task", "path": "/private/project"]]
    json["waitReasons"] = ["private question"]
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try JSONSerialization.data(withJSONObject: json).write(to: url)
    let imported = try OfflineReport.read(url)
    XCTAssertEqual(try imported.encoded(), bytes)
    XCTAssertEqual(imported.weekdays.count, 7)
  }

  func testRejectsIncompleteOrInconsistentWeeks() throws {
    let bytes = try OfflineReport.example().encoded()
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    var days = try XCTUnwrap(json["weekdays"] as? [[String: Any]])
    days[0]["workingAgentSeconds"] = 0
    json["weekdays"] = days
    XCTAssertThrowsError(try OfflineReport.decode(JSONSerialization.data(withJSONObject: json)))
    json["weekdays"] = Array(days.dropFirst())
    XCTAssertThrowsError(try OfflineReport.decode(JSONSerialization.data(withJSONObject: json)))
  }

  func testRejectsExternalURLsAndOversizedReports() {
    XCTAssertThrowsError(try OfflineReport.read(URL(string: "https://example.org/report")!))
    XCTAssertThrowsError(try OfflineReport.decode(Data(count: 4 * 1024 * 1024 + 1))) { error in
      guard case OfflineReport.ReadError.tooLarge = error else {
        return XCTFail("The size check must run before parsing.")
      }
    }
  }
}
