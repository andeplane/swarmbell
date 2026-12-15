import Foundation

enum SessionTimestamp {
  // On older Foundation versions, adding .time(...) to .iso8601 selects
  // only the time component. Start with a full date, time and zone instead.
  private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  static func parse(_ timestamp: String) -> Date? {
    (try? fractional.parse(timestamp)) ?? (try? Date(timestamp, strategy: .iso8601))
  }
}
