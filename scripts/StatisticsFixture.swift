// Used only by capture-statistics.sh. Nothing in this file is linked into the app.
import AppKit
import SwiftUI

private enum ExampleWeek {
  static let start = ISO8601DateFormatter().date(from: "2026-12-07T00:00:00+01:00")!
  static let end = start.addingTimeInterval(7 * 86400)
  static let zone = TimeZone(identifier: "Europe/Oslo")!

  // Tuesday's observed 15-minute buckets start at 06:00. The peak at 15:00
  // comprises five agents and nine subagents. At 18:00 all three need input.
  static let tuesday = [
    0, 0, 0, 0, 0, 1, 2, 2, 3, 5, 6, 4, 5, 7, 9, 8, 10, 8, 9, 6, 8, 9, 7, 5,
    4, 3, 3, 4, 5, 8, 9, 8, 10, 9, 11, 12, 14, 13, 11, 12, 10, 7, 8, 9, 7, 6, 4, 5,
    3, 4, 6, 6, 7, 10, 9, 8, 8, 6, 6, 4, 3, 3, 2, 2, 3, 2, 2, 1, 1, 1, 0, 0,
  ]
  static let tuesdayWaits = [
    14: 1, 15: 1, 19: 2, 20: 1, 24: 1, 25: 2, 26: 2, 27: 2, 28: 2, 29: 1, 34: 1,
    39: 1, 40: 1, 45: 2, 46: 3, 47: 3, 48: 3, 49: 2, 50: 1, 62: 1, 63: 1,
    64: 1, 65: 1, 67: 1, 68: 1, 69: 1,
  ]

  // Mean active agents per hour from 06:00. Midnight to 06:00 is observed zero.
  static let daytime: [[Int]] = [
    [0, 1, 4, 8, 8, 5, 4, 6, 8, 10, 8, 5, 4, 6, 9, 7, 2, 1],
    [],  // Tuesday uses the detailed sequence above.
    [1, 4, 7, 9, 11, 8, 3, 4, 8, 8, 6, 4, 2, 3, 6, 5, 3, 0],
    [0, 2, 6, 7, 9, 7, 5, 8, 10, 11, 8, 7, 6, 4, 6, 4, 3, 0],
    [0, 1, 4, 8, 7, 5, 2, 5, 9, 7, 6, 3, 2, 2, 1, 0, 0, 0],
    [0, 0, 0, 0, 2, 3, 4, 4, 3, 1, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 2, 2, 2, 4, 4, 4, 3, 2, 4, 2, 0, 0, 0],
  ]

  static func makePoints() -> [AnalyticsPoint] {
    var points: [AnalyticsPoint] = []
    for (day, hours) in daytime.enumerated() {
      let activity =
        day == 1
        ? tuesday
        : hours.flatMap { count -> [Int] in
          let n = min(1, count)
          return [count, count + n, count, count - n]
        }
      var waits = day == 1 ? tuesdayWaits : [:]
      if day != 1 {
        let count = [24, 39, 32, 28, 20, 8, 12][day]
        let busy = activity.indices.filter { activity[$0] > 0 }
        for i in 0..<count { waits[busy[i * busy.count / count]] = 1 }
      }
      for q in -24..<72 {
        let active = q < 0 ? 0 : activity[q]
        let waiting = waits[q] ?? 0
        let main = min(active, 5, (active + 2) / 3 + abs(q) % 2)
        let time = start.addingTimeInterval(Double(points.count * 900))
        points.append(
          .init(
            timestamp: time, active: Double(active), activeSubagents: Double(active - main),
            bucketEnd: time.addingTimeInterval(900), working: Double(active - waiting),
            needsYou: Double(waiting), peakActive: active, observedSeconds: 900,
            sourceAvailabilityFraction: 1, sampleCount: 180, segment: 1))
      }
    }
    return points
  }

  static func makeReport() -> AnalyticsReport {
    let points = makePoints()
    let samples = points.count * 180
    let duration = end.timeIntervalSince(start)
    func bucket(_ slots: [AnalyticsPoint], index: Int, label: String) -> AnalyticsBucket {
      let work = slots.reduce(0.0) { $0 + ($1.working ?? 0) * $1.observedSeconds }
      let wait = slots.reduce(0.0) { $0 + ($1.needsYou ?? 0) * $1.observedSeconds }
      let seconds = Double(slots.count * 900)
      return .init(
        index: index, label: label, workingAgentSeconds: work, waitingAgentSeconds: wait,
        observedSeconds: seconds, meanActiveAgents: (work + wait) / seconds,
        peakActiveAgents: slots.map(\.peakActive).max() ?? 0, attentionEpisodes: Int(wait / 900))
    }
    let total = bucket(points, index: 0, label: "Week")
    precondition(
      total.workingAgentSeconds == 459.0 * 3600.0 && total.waitingAgentSeconds == 40.75 * 3600)
    let hourly = (0..<24).map { hour in
      let slots = points.indices.filter { $0 / 4 % 24 == hour }.map { points[$0] }
      return bucket(slots, index: hour, label: String(format: "%02d", hour))
    }
    var weekdays: [AnalyticsBucket] = []
    var heatmap: [AnalyticsHeatmapCell] = []
    for (day, name) in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated() {
      let slots = Array(points[(day * 96)..<(day * 96 + 96)])
      weekdays.append(bucket(slots, index: day + 1, label: name))
      for hour in 0..<24 {
        let bin = bucket(Array(slots[(hour * 4)..<(hour * 4 + 4)]), index: hour, label: name)
        heatmap.append(
          .init(
            weekday: day + 1, hour: hour, observedSeconds: bin.observedSeconds,
            workingAgentSeconds: bin.workingAgentSeconds,
            waitingAgentSeconds: bin.waitingAgentSeconds,
            meanActiveAgents: bin.meanActiveAgents))
      }
    }
    func source(_ harness: Harness, work: Double, wait: Double, peak: Int) -> HarnessAnalytics {
      .init(
        harness: harness, workingAgentSeconds: work * 3600, waitingAgentSeconds: wait * 3600,
        availableSeconds: duration, healthySeconds: harness == .cursor ? 0 : duration,
        meanActiveAgents: (work + wait) / 168, peakActiveAgents: peak,
        attentionEpisodes: Int(wait * 4))
    }
    let sources = [
      source(.codex, work: 250, wait: 24.5, peak: 9),
      source(.claudeCode, work: 149, wait: 16.25, peak: 6),
      source(.cursor, work: 60, wait: 0, peak: 3),
    ]
    func latency(_ mean: Double) -> LatencySummary {
      .init(
        sampleCount: samples, meanMilliseconds: mean, p50Milliseconds: mean * 0.9,
        p95Milliseconds: mean * 2, maxMilliseconds: mean * 8)
    }
    return .init(
      from: start, to: end, generatedAt: end, timeZoneID: zone.identifier, sampleCount: samples,
      summary: .init(
        observedSeconds: duration, requestedSeconds: duration,
        workingAgentSeconds: total.workingAgentSeconds,
        waitingAgentSeconds: total.waitingAgentSeconds,
        meanActiveAgents: total.meanActiveAgents, sourceAvailabilityFraction: 1,
        completeCoverageFraction: 0,
        peakActiveAgents: total.peakActiveAgents, attentionEpisodes: total.attentionEpisodes,
        completedEpisodes: total.attentionEpisodes, meanObservedWaitSeconds: 900,
        p95ObservedWaitSeconds: 900),
      timeSeries: points, hourly: hourly, weekdays: weekdays, weekdayHours: heatmap,
      harnesses: sources,
      attentionReasons: [
        .init(reason: "Approval requested", episodes: 98, waitingAgentSeconds: 98.0 * 900.0),
        .init(reason: "Input needed", episodes: 65, waitingAgentSeconds: 65.0 * 900.0),
      ],
      refreshLatency: latency(84),
      providerLatencies: [
        .init(harness: .codex, latency: latency(74)),
        .init(harness: .claudeCode, latency: latency(38)),
        .init(harness: .cursor, latency: latency(4)),
      ],
      insights: [
        "8% of observed active agent-time was spent waiting for you.",
        "Source coverage is incomplete. Missing periods are excluded from activity averages, not counted as zero.",
        "Slowest source at p95: codex (148 ms).",
      ])
  }
}

@MainActor
final class AppModel: ObservableObject {
  @Published var dashboardRange = DashboardRange.week
  @Published var dashboardHarness: Harness?
  @Published var dashboardCustomFrom = ExampleWeek.start
  @Published var dashboardCustomTo = ExampleWeek.end
  let selectedReport: AnalyticsReport? = ExampleWeek.makeReport()
  let snapshot: MonitorSnapshot? = .init(
    generatedAt: ExampleWeek.end,
    counts: .init(active: 0, needsYou: 0, working: 0, uncertain: 0, incomplete: true),
    providers: [Harness.codex, .claudeCode, .cursor].map {
      .init(
        harness: $0, health: $0 == .cursor ? .partial : .healthy, message: "",
        checkedAt: ExampleWeek.end, observesAttention: $0 != .cursor)
    }, agents: [])
  let dashboardVisible = false
  let isLoadingAnalytics = false
  let reportKey = "fixture"
  let analyticsError: String? = nil
  let closeDashboardRequested: (() -> Void)? = nil
  let historyStore: UnavailableStore? = nil
  func refreshAnalytics(force: Bool = false) async {}
  struct UnavailableStore {
    func report(from: Date, to: Date, timeZone: TimeZone, harness: Harness?) async throws
      -> AnalyticsReport
    {
      fatalError("Fixture must never fetch history")
    }
  }
}

@MainActor
private func capture(_ page: DashboardPage, model: AppModel, dark: Bool, output: URL) throws {
  let rect = NSRect(x: 0, y: 0, width: 1120, height: 800)
  let root = DashboardView(model: model, initialPage: page)
    .frame(width: rect.width, height: rect.height)
    .environment(\.colorScheme, dark ? .dark : .light)
    .environment(\.displayScale, 2)
    .environment(\.timeZone, ExampleWeek.zone)
    .environment(\.locale, Locale(identifier: "en_GB"))
  let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
  window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  let view = NSHostingView(rootView: root)
  window.contentView = view
  window.display()
  RunLoop.main.run(until: Date().addingTimeInterval(0.6))
  view.layoutSubtreeIfNeeded()
  guard
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
  else { throw SwarmbellError("Cannot allocate statistics bitmap") }
  bitmap.size = rect.size
  view.cacheDisplay(in: view.bounds, to: bitmap)
  guard let data = bitmap.representation(using: .png, properties: [:]) else {
    throw SwarmbellError("Cannot encode statistics PNG")
  }
  let file = output.appendingPathComponent(page.rawValue + (dark ? "-dark" : "") + ".png")
  try data.write(to: file, options: .atomic)
  print(file.lastPathComponent, bitmap.pixelsWide, bitmap.pixelsHigh)
}

let application = NSApplication.shared
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let model = AppModel()
for page in DashboardPage.allCases {
  try capture(page, model: model, dark: false, output: output)
  if page == .overview || CommandLine.arguments.contains("--dark-all") {
    try capture(page, model: model, dark: true, output: output)
  }
}
