import Foundation
import Testing

@testable import SwarmbellCore

// SWARMBELL_BENCHMARK=1 swift test -c release --filter historySevenDayReportPerformance
// Keep this opt-in: it creates a temporary SQLite database with a realistic number
// of rows and measures wall time. No production database is opened.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SWARMBELL_BENCHMARK"] == "1"))
func historySevenDayReportPerformance() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("benchmark.sqlite")
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  try seedSevenDays(try HistoryDatabase(url: url))
  let store = try HistoryStore(url: url)
  let end = base.addingTimeInterval(7 * 86_400)
  var measurements = [Double]()
  for _ in 0..<3 {
    let start = ContinuousClock.now
    let report = try await store.report(from: base, to: end)
    let elapsed = start.duration(to: .now).components
    measurements.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
    #expect(report.sampleCount == 65_755)
    #expect(report.summary.observedSeconds == 338_400)
    #expect(report.summary.workingAgentSeconds == 1_015_200)
    #expect(report.summary.waitingAgentSeconds == 338_400)
    #expect(report.summary.peakActiveAgents == 4)
    #expect(report.timeSeries.first?.activeSubagents == 1)
    #expect(report.refreshLatency.p50Milliseconds == 52)
    #expect(report.refreshLatency.p95Milliseconds == 97)
    #expect(report.providerLatencies.count == 3)
    #expect(report.providerLatencies.allSatisfy { $0.latency.sampleCount == 65_755 })
    #expect(report.providerLatencies.allSatisfy { $0.latency.p95Milliseconds == 48.5 })
  }
  let median = measurements.sorted()[1]
  print(
    "Seven-day statistics, 65,755 refreshes, 94h, 3 sources: \(measurements) ms, median \(median) ms"
  )
  #expect(median < 1_000)
}

private func seedSevenDays(_ db: HistoryDatabase) throws {
  try db.execute("BEGIN")
  try db.execute(
    """
    CREATE TEMP TABLE fixture AS
    WITH RECURSIVE ticks(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM ticks WHERE i<65754)
    SELECT i,hex(randomblob(16)) AS id,1800000000+i*338400/65754 AS t,
           1800000000+(i+1)*338400/65754 AS stop FROM ticks
    """)
  try db.execute(
    """
    CREATE TEMP TABLE sources AS SELECT 'codex' AS h,2 AS work,0 AS wait,1 AS child
    UNION ALL SELECT 'claudeCode',0,1,0 UNION ALL SELECT 'cursor',1,0,0
    """)
  try db.execute(
    """
    INSERT INTO refresh_samples SELECT id,t,t,3+i%100,4,3,1,0,0 FROM fixture
    """)
  try db.execute(
    """
    INSERT INTO provider_samples
    SELECT id,h,(3+i%100)/2.0,'healthy',1,work+wait,work,wait,0 FROM fixture CROSS JOIN sources
    """)
  try db.execute(
    """
    INSERT INTO monitor_intervals_v3 SELECT t,stop,1,1,3,1,3 FROM fixture WHERE i<65754
    """)
  try db.execute(
    """
    INSERT INTO activity_intervals_v3
    SELECT t,stop,h,work,wait,1,1 FROM fixture CROSS JOIN sources WHERE i<65754
    """)
  try db.execute(
    """
    INSERT INTO role_intervals
    SELECT t,stop,h,child FROM fixture CROSS JOIN sources WHERE i<65754
    """)
  try db.execute(
    """
    INSERT INTO monitor_minutes_v3
    SELECT 1800000000+i*60,60,60,180,60,180,4 FROM fixture WHERE i<5640
    """)
  try db.execute(
    """
    INSERT INTO activity_minutes_v3
    SELECT minute,h,work*60,wait*60,60,60,work+wait FROM monitor_minutes_v3 CROSS JOIN sources
    """)
  try db.execute(
    """
    INSERT INTO role_minutes
    SELECT minute,h,child*60,60 FROM monitor_minutes_v3 CROSS JOIN sources
    """)
  try db.execute("COMMIT")
}
