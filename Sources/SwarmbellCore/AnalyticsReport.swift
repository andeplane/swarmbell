import CSQLite
import Foundation

private struct AnalyticsAccumulator: Sendable {
  var observed = 0.0, work = 0.0, wait = 0.0, available = 0.0, healthy = 0.0, complete = 0.0
  var children = 0.0, roleCoverage = 0.0, coverage = 0.0
  var peak = 0, samples = 0, episodes = 0
  var mean: Double { observed > 0 ? (work + wait) / observed : 0 }
  mutating func add(_ other: Self, fraction: Double = 1) {
    observed += other.observed * fraction
    work += other.work * fraction
    wait += other.wait * fraction
    available += other.available * fraction
    healthy += other.healthy * fraction
    complete += other.complete * fraction
    children += other.children * fraction
    roleCoverage += other.roleCoverage * fraction
    coverage += other.coverage * fraction
    peak = max(peak, other.peak)
  }
}

/// Keep common ranges in memory for a single exact sort per distribution.
/// Very long custom reports fall back to SQLite's disk-backed ordering.
private struct LatencySamples {
  private var values = [Double]()
  private(set) var count = 0
  private var sum = 0.0
  private var maximum = 0.0

  mutating func record(_ duration: Double) {
    count += 1
    sum += duration
    maximum = max(maximum, duration)
    // 4 MiB of doubles per source covers a month at five-second intervals.
    if count <= 524_288 {
      values.append(duration)
    } else if !values.isEmpty {
      values = []
    }
  }

  mutating func summary(lookup: (Int) throws -> Double) throws -> LatencySummary {
    values.sort()
    func percentile(_ fraction: Double) throws -> Double {
      guard count > 0 else { return 0 }
      let rank = Int(ceil(Double(count) * fraction)) - 1
      return values.isEmpty ? try lookup(rank) : values[rank]
    }
    return .init(
      sampleCount: count, meanMilliseconds: count > 0 ? sum / Double(count) : 0,
      p50Milliseconds: try percentile(0.5), p95Milliseconds: try percentile(0.95),
      maxMilliseconds: maximum)
  }
}

private func consumeAnalyticsRange(
  start: Double, stop: Double, item: AnalyticsAccumulator,
  total: inout AnalyticsAccumulator, hours: inout [AnalyticsAccumulator],
  weekdays: inout [AnalyticsAccumulator],
  heatmap: inout [AnalyticsAccumulator], chart: inout [AnalyticsAccumulator], calendar: Calendar,
  begin: Double, width: Double
) {
  guard stop > start else { return }
  total.add(item)
  var position = start
  while position < stop {
    let minuteEnd = min(stop, (floor(position / 60) + 1) * 60)
    let fraction = (minuteEnd - position) / (stop - start)
    let date = Date(timeIntervalSince1970: (position + minuteEnd) / 2)
    let hour = calendar.component(.hour, from: date)
    let weekday = (calendar.component(.weekday, from: date) + 5) % 7
    hours[hour].add(item, fraction: fraction)
    weekdays[weekday].add(item, fraction: fraction)
    heatmap[weekday * 24 + hour].add(item, fraction: fraction)
    var chartPosition = position
    while chartPosition < minuteEnd {
      let slot = min(chart.count - 1, max(0, Int((chartPosition - begin) / width)))
      let chartEnd = min(minuteEnd, begin + Double(slot + 1) * width)
      if chartEnd <= chartPosition { break }
      chart[slot].add(item, fraction: (chartEnd - chartPosition) / (stop - start))
      chartPosition = chartEnd
    }
    position = minuteEnd
  }
}

extension HistoryStore {
  public func report(
    from: Date, to: Date, timeZone: TimeZone = TimeZone(identifier: "Europe/Oslo")!,
    harness: Harness? = nil
  ) throws -> AnalyticsReport {
    try Task.checkCancellation()
    let begin = from.timeIntervalSince1970
    let end = to.timeIntervalSince1970
    guard begin.isFinite, end.isFinite, end > begin else {
      throw SwarmbellError("History range must have a start before its end")
    }
    let requested = end - begin
    let width = max(60, ceil(requested / (720 * 60)) * 60)
    let count = min(721, Int(ceil(requested / width)))
    var chart = [AnalyticsAccumulator](repeating: .init(), count: count)
    var hours = [AnalyticsAccumulator](repeating: .init(), count: 24)
    var weekdays = [AnalyticsAccumulator](repeating: .init(), count: 7)
    var heatmap = [AnalyticsAccumulator](repeating: .init(), count: 168)
    var total = AnalyticsAccumulator()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let baseline = Self.baselineSources.count
    let interiorStart = ceil(begin / 60) * 60
    let interiorEnd = floor(end / 60) * 60
    let edges: [(Double, Double)]
    if interiorStart < interiorEnd {
      edges = [(begin, min(end, interiorStart)), (max(begin, interiorEnd), end)].filter {
        $0.1 > $0.0
      }
    } else {
      edges = [(begin, end)]
    }
    let sql: String
    var values: [SQLValue] = [.number(interiorStart), .number(interiorEnd)]
    if let harness {
      sql =
        """
        SELECT a.minute,a.available_seconds,a.healthy_seconds,a.working_seconds,a.waiting_seconds,
               a.available_seconds,a.peak_active,s.active_seconds,s.observed_seconds,a.available_seconds
        FROM activity_minutes_v3 a LEFT JOIN role_minutes s USING(minute,harness)
        WHERE a.minute>=? AND a.minute<? AND a.harness=? ORDER BY a.minute
        """
      values.append(.text(harness.rawValue))
    } else {
      // Keep raw provider-seconds for role completeness. Availability is the time-
      // weighted fraction of configured providers available in each interval. Any
      // provider-seconds outside the scoped rollup came from the baseline three.
      sql =
        """
        SELECT m.minute,m.observed_seconds,m.complete_seconds,m.working_seconds,m.waiting_seconds,
               m.source_available_seconds,m.peak_active,SUM(s.active_seconds),SUM(s.observed_seconds),
               COALESCE(c.coverage_seconds,0)
                 + (m.source_available_seconds-COALESCE(c.source_seconds,0))/\(baseline).0
        FROM monitor_minutes_v3 m LEFT JOIN role_minutes s USING(minute)
        LEFT JOIN scoped_coverage_minutes c USING(minute)
        WHERE m.minute>=? AND m.minute<? GROUP BY m.minute ORDER BY m.minute
        """
    }
    try database.rows(sql, values) { statement in
      try Task.checkCancellation()
      let minute = sqlite3_column_double(statement, 0)
      let item = AnalyticsAccumulator(
        observed: sqlite3_column_double(statement, 1),
        work: sqlite3_column_double(statement, 3), wait: sqlite3_column_double(statement, 4),
        available: sqlite3_column_double(statement, 5),
        complete: sqlite3_column_double(statement, 2),
        children: sqlite3_column_double(statement, 7),
        roleCoverage: sqlite3_column_double(statement, 8),
        coverage: sqlite3_column_double(statement, 9),
        peak: Int(sqlite3_column_int(statement, 6)))
      consumeAnalyticsRange(
        start: minute, stop: minute + 60, item: item, total: &total, hours: &hours,
        weekdays: &weekdays, heatmap: &heatmap, chart: &chart, calendar: calendar, begin: begin,
        width: width)
    }
    for (edgeStart, edgeEnd) in edges {
      let edgeSQL: String
      var edgeValues: [SQLValue] = [.number(edgeStart - 15), .number(edgeStart), .number(edgeEnd)]
      if let harness {
        edgeSQL =
          """
          SELECT a.start_at,a.end_at,a.available,a.healthy,a.working_count,a.waiting_count,
                 a.available,a.working_count+a.waiting_count,s.active_count,s.active_count IS NOT NULL,a.available
          FROM activity_intervals_v3 a LEFT JOIN role_intervals s USING(start_at,end_at,harness)
          WHERE a.start_at>=? AND a.end_at>? AND a.start_at<? AND a.harness=?
          """
        edgeValues.append(.text(harness.rawValue))
      } else {
        // Each interval has one activity row per expected source, including outages.
        edgeSQL =
          """
          SELECT m.start_at,m.end_at,m.observed,m.complete,m.working_count,m.waiting_count,
                 m.available_count,m.working_count+m.waiting_count,SUM(s.active_count),COUNT(s.harness),
                 1.0*m.available_count/MAX(\(baseline),(SELECT COUNT(*) FROM activity_intervals_v3 a
                   WHERE a.start_at=m.start_at AND a.end_at=m.end_at))
          FROM monitor_intervals_v3 m LEFT JOIN role_intervals s USING(start_at,end_at)
          WHERE m.start_at>=? AND m.end_at>? AND m.start_at<? GROUP BY m.start_at
          """
      }
      try database.rows(edgeSQL, edgeValues) { statement in
        let start = max(edgeStart, sqlite3_column_double(statement, 0))
        let stop = min(edgeEnd, sqlite3_column_double(statement, 1))
        let seconds = max(0, stop - start)
        let item = AnalyticsAccumulator(
          observed: sqlite3_column_double(statement, 2) * seconds,
          work: sqlite3_column_double(statement, 4) * seconds,
          wait: sqlite3_column_double(statement, 5) * seconds,
          available: sqlite3_column_double(statement, 6) * seconds,
          complete: sqlite3_column_double(statement, 3) * seconds,
          children: sqlite3_column_double(statement, 8) * seconds,
          roleCoverage: sqlite3_column_double(statement, 9) * seconds,
          coverage: sqlite3_column_double(statement, 10) * seconds,
          peak: Int(sqlite3_column_int(statement, 7)))
        consumeAnalyticsRange(
          start: start, stop: stop, item: item, total: &total, hours: &hours,
          weekdays: &weekdays, heatmap: &heatmap, chart: &chart, calendar: calendar, begin: begin,
          width: width)
      }
    }
    let sampleFilter =
      "r.observed_at>=? AND r.observed_at<?" + (harness == nil ? "" : " AND p.harness=?")
    let metric = harness == nil ? "r.active" : "p.active"
    var sampleValues: [SQLValue] = [.number(begin), .number(end)]
    if let harness { sampleValues.append(.text(harness.rawValue)) }
    var refreshDurations = LatencySamples()
    var sourceDurations: [Harness: LatencySamples] = [:]
    var measuredSources = Set<Harness>()
    var peak = 0
    var lastTimestamp: Double?
    // The old report joined every refresh to provider samples independently for
    // each source's mean and percentiles. One ordered scan also supplies the chart.
    // observed_at is unique, but a refresh can have any number of provider rows.
    try database.rows(
      """
      SELECT r.observed_at,r.duration_ms,\(metric),p.harness,p.duration_ms
      FROM refresh_samples r LEFT JOIN provider_samples p ON p.sample_id=r.id
      WHERE \(sampleFilter) ORDER BY r.observed_at
      """, sampleValues
    ) { statement in
      let timestamp = sqlite3_column_double(statement, 0)
      if timestamp != lastTimestamp {
        if refreshDurations.count.isMultiple(of: 1_024) { try Task.checkCancellation() }
        lastTimestamp = timestamp
        refreshDurations.record(sqlite3_column_double(statement, 1))
        let active = Int(sqlite3_column_int(statement, 2))
        peak = max(peak, active)
        let index = Int((timestamp - begin) / width)
        if chart.indices.contains(index) {
          chart[index].samples += 1
          chart[index].peak = max(chart[index].peak, active)
        }
      }
      guard let source = Harness(rawValue: Self.string(statement, 3)) else { return }
      measuredSources.insert(source)
      if sqlite3_column_type(statement, 4) != SQLITE_NULL {
        sourceDurations[source, default: .init()].record(sqlite3_column_double(statement, 4))
      }
    }
    let sampleCount = refreshDurations.count
    var byHarness: [Harness: AnalyticsAccumulator] = [:]
    try database.rows(
      "SELECT minute,harness,working_seconds,waiting_seconds,available_seconds,healthy_seconds,peak_active FROM activity_minutes_v3 WHERE minute>=? AND minute<?",
      [.number(interiorStart), .number(interiorEnd)]
    ) { statement in
      try Task.checkCancellation()
      guard let source = Harness(rawValue: Self.string(statement, 1)),
        harness == nil || harness == source
      else { return }
      let item = AnalyticsAccumulator(
        observed: sqlite3_column_double(statement, 4), work: sqlite3_column_double(statement, 2),
        wait: sqlite3_column_double(statement, 3), available: sqlite3_column_double(statement, 4),
        healthy: sqlite3_column_double(statement, 5), peak: Int(sqlite3_column_int(statement, 6)))
      var accumulator = byHarness[source] ?? .init()
      accumulator.add(item)
      byHarness[source] = accumulator
    }
    for (edgeStart, edgeEnd) in edges {
      try database.rows(
        "SELECT start_at,end_at,harness,working_count,waiting_count,available,healthy FROM activity_intervals_v3 WHERE start_at>=? AND end_at>? AND start_at<?",
        [.number(edgeStart - 15), .number(edgeStart), .number(edgeEnd)]
      ) { statement in
        guard let source = Harness(rawValue: Self.string(statement, 2)),
          harness == nil || source == harness
        else { return }
        let seconds = max(
          0,
          min(edgeEnd, sqlite3_column_double(statement, 1))
            - max(edgeStart, sqlite3_column_double(statement, 0)))
        let item = AnalyticsAccumulator(
          observed: sqlite3_column_double(statement, 5) * seconds,
          work: sqlite3_column_double(statement, 3) * seconds,
          wait: sqlite3_column_double(statement, 4) * seconds,
          available: sqlite3_column_double(statement, 5) * seconds,
          healthy: sqlite3_column_double(statement, 6) * seconds,
          peak: Int(sqlite3_column_int(statement, 3) + sqlite3_column_int(statement, 4)))
        var accumulator = byHarness[source] ?? .init()
        accumulator.add(item)
        byHarness[source] = accumulator
      }
    }
    var reasons: [String: (Int, Double)] = [:]
    var episodeCount = 0
    var waitTotal = 0.0
    var waitCount = 0
    let episodeFilter = "started_at>=? AND started_at<?" + (harness == nil ? "" : " AND harness=?")
    try database.rows(
      "SELECT harness,reason,started_at FROM attention_episodes_v3 WHERE \(episodeFilter)",
      sampleValues
    ) { statement in
      if episodeCount.isMultiple(of: 1_024) { try Task.checkCancellation() }
      guard let source = Harness(rawValue: Self.string(statement, 0)) else { return }
      let reason = Self.string(statement, 1)
      let date = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
      let hour = calendar.component(.hour, from: date)
      let weekday = (calendar.component(.weekday, from: date) + 5) % 7
      hours[hour].episodes += 1
      weekdays[weekday].episodes += 1
      heatmap[weekday * 24 + hour].episodes += 1
      var sourceStats = byHarness[source] ?? .init()
      sourceStats.episodes += 1
      byHarness[source] = sourceStats
      let prior = reasons[reason] ?? (0, 0)
      reasons[reason] = (prior.0 + 1, prior.1)
      episodeCount += 1
    }
    var reasonValues: [SQLValue] = [.number(interiorStart), .number(interiorEnd)]
    var reasonFilter = "minute>=? AND minute<?"
    if let harness {
      reasonFilter += " AND harness=?"
      reasonValues.append(.text(harness.rawValue))
    }
    try database.rows(
      "SELECT minute,reason,waiting_seconds FROM reason_minutes_v3 WHERE \(reasonFilter)",
      reasonValues
    ) { statement in
      let reason = Self.string(statement, 1)
      let prior = reasons[Self.string(statement, 1)] ?? (0, 0)
      reasons[reason] = (prior.0, prior.1 + sqlite3_column_double(statement, 2))
    }
    for (edgeStart, edgeEnd) in edges {
      var edgeValues: [SQLValue] = [.number(edgeStart - 15), .number(edgeStart), .number(edgeEnd)]
      let filter =
        "start_at>=? AND end_at>? AND start_at<?" + (harness == nil ? "" : " AND harness=?")
      if let harness { edgeValues.append(.text(harness.rawValue)) }
      try database.rows(
        "SELECT start_at,end_at,reason,waiting_count FROM reason_intervals_v3 WHERE \(filter)",
        edgeValues
      ) { statement in
        let seconds = max(
          0,
          min(edgeEnd, sqlite3_column_double(statement, 1))
            - max(edgeStart, sqlite3_column_double(statement, 0)))
        let reason = Self.string(statement, 2)
        let prior = reasons[reason] ?? (0, 0)
        reasons[reason] = (prior.0, prior.1 + seconds * sqlite3_column_double(statement, 3))
      }
    }
    let resolvedFilter =
      "ended_at>=? AND ended_at<? AND left_censored=0 AND right_censored=0"
      + (harness == nil ? "" : " AND harness=?")
    try database.rows(
      "SELECT COUNT(*),COALESCE(SUM(observed_wait_seconds),0) FROM attention_episodes_v3 WHERE \(resolvedFilter)",
      sampleValues
    ) { statement in
      waitCount = Int(sqlite3_column_int64(statement, 0))
      waitTotal = sqlite3_column_double(statement, 1)
    }
    var waitP95: Double?
    if waitCount > 0 {
      try database.rows(
        "SELECT observed_wait_seconds FROM attention_episodes_v3 WHERE \(resolvedFilter) ORDER BY observed_wait_seconds LIMIT 1 OFFSET ?",
        sampleValues + [.integer(max(0, Int(ceil(Double(waitCount) * 0.95)) - 1))]
      ) { statement in waitP95 = sqlite3_column_double(statement, 0) }
    }
    var completions = 0
    try database.rows(
      "SELECT COUNT(*) FROM attention_episodes_v3 WHERE ended_at>=? AND ended_at<? AND right_censored=0"
        + (harness == nil ? "" : " AND harness=?"), sampleValues
    ) {
      completions = Int(sqlite3_column_int64($0, 0))
    }
    try Task.checkCancellation()
    let sources = Harness.allCases.filter { measuredSources.contains($0) || byHarness[$0] != nil }
    let latency = try refreshDurations.summary { offset in
      try latencyAtOffset(offset, from: begin, to: end, harness: harness, refresh: true)
    }
    let providerLatencies = try sources.map { source in
      try Task.checkCancellation()
      let summary = try sourceDurations[source, default: .init()].summary { offset in
        try latencyAtOffset(offset, from: begin, to: end, harness: source, refresh: false)
      }
      return ProviderLatencySummary(harness: source, latency: summary)
    }
    var segment = 0
    var gap = true
    let points = chart.enumerated().map { index, item -> AnalyticsPoint in
      if item.observed > 0 && gap { segment += 1 }
      gap = item.observed <= 0
      // A bucket can straddle the upgrade or include observations from an older CLI.
      // Only publish a split if every available provider-second has a role measurement.
      let rolesKnown = item.observed > 0 && abs(item.roleCoverage - item.available) < 0.000001
      let length = min(width, end - (begin + Double(index) * width))
      return .init(
        timestamp: from.addingTimeInterval(Double(index) * width),
        active: item.observed > 0 ? item.mean : nil,
        activeSubagents: rolesKnown ? item.children / item.observed : nil,
        bucketEnd: from.addingTimeInterval(Double(index) * width + length),
        working: item.observed > 0 ? item.work / item.observed : nil,
        needsYou: item.observed > 0 ? item.wait / item.observed : nil,
        peakActive: item.peak, observedSeconds: item.observed,
        sourceAvailabilityFraction: min(1, item.coverage / length),
        sampleCount: item.samples, segment: segment)
    }
    func bucket(_ pair: (Int, AnalyticsAccumulator), weekday: Bool) -> AnalyticsBucket {
      let (index, item) = pair
      let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
      return .init(
        index: weekday ? index + 1 : index,
        label: weekday ? labels[index] : String(format: "%02d", index),
        workingAgentSeconds: item.work, waitingAgentSeconds: item.wait,
        observedSeconds: item.observed,
        meanActiveAgents: item.mean, peakActiveAgents: item.peak, attentionEpisodes: item.episodes)
    }
    let availability = min(1, total.coverage / requested)
    var insights: [String] = []
    var trustedStart: Double?
    try database.rows("SELECT value FROM history_metadata WHERE key='statistics_v3_started_at'") {
      statement in
      if let bytes = sqlite3_column_blob(statement, 0) {
        trustedStart = try JSONDecoder().decode(
          Double.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
      }
    }
    if let trustedStart, begin < trustedStart {
      var earlierSamples = 0
      try database.rows(
        "SELECT COUNT(*) FROM refresh_samples WHERE observed_at>=? AND observed_at<?",
        [.number(begin), .number(min(end, trustedStart))]
      ) { earlierSamples = Int(sqlite3_column_int64($0, 0)) }
      if earlierSamples > 0 {
        insights.append(
          "Earlier prototype duration and attention estimates were excluded. Their raw refresh counts and latency measurements are preserved; trusted activity history starts with the corrected collector."
        )
      }
    }
    if trustedStart == nil && sampleCount > 0 {
      insights.append(
        "Earlier prototype activity estimates are excluded. Trusted activity statistics will start when the corrected collector records new observations; raw refresh and latency history is retained."
      )
    }
    if sampleCount == 0 {
      insights.append(
        "No refresh measurements in this range yet. Leave Swarmbell running to build history.")
    }
    if total.observed > 0 && total.work + total.wait > 0 {
      let waiting = total.wait / (total.work + total.wait)
      insights.append(
        String(
          format: "%.0f%% of observed active agent-time was spent waiting for you.", waiting * 100))
    }
    if total.complete < requested * 0.95 {
      insights.append(
        "Source coverage is incomplete. Missing periods are excluded from activity averages, not counted as zero."
      )
    }
    if let worst = providerLatencies.filter({ $0.latency.sampleCount > 0 }).max(by: {
      $0.latency.p95Milliseconds < $1.latency.p95Milliseconds
    }) {
      insights.append(
        String(
          format: "Slowest source at p95: %@ (%.0f ms).", worst.harness.rawValue,
          worst.latency.p95Milliseconds))
    }
    insights.append(
      "Durations use adjacent observations no more than 15 seconds apart. Range edges use exact interval clipping; interior minute rollups keep long reports efficient. Wait duration is an observed estimate, not a precise response timer."
    )
    insights.append(
      "Wait averages include only episodes whose start and resolution were both observed. Already-waiting sessions and outages have censored duration estimates."
    )
    return .init(
      from: from, to: to, generatedAt: Date(), timeZoneID: timeZone.identifier,
      sampleCount: sampleCount,
      summary: .init(
        observedSeconds: total.observed, requestedSeconds: requested,
        workingAgentSeconds: total.work,
        waitingAgentSeconds: total.wait, meanActiveAgents: total.mean,
        sourceAvailabilityFraction: availability,
        completeCoverageFraction: min(1, total.complete / requested),
        peakActiveAgents: max(peak, total.peak),
        attentionEpisodes: episodeCount, completedEpisodes: completions,
        meanObservedWaitSeconds: waitCount > 0 ? waitTotal / Double(waitCount) : nil,
        p95ObservedWaitSeconds: waitP95),
      timeSeries: points, hourly: hours.enumerated().map { bucket($0, weekday: false) },
      weekdays: weekdays.enumerated().map { bucket($0, weekday: true) },
      weekdayHours: heatmap.enumerated().map { index, item in
        .init(
          weekday: index / 24 + 1, hour: index % 24,
          observedSeconds: item.observed, workingAgentSeconds: item.work,
          waitingAgentSeconds: item.wait, meanActiveAgents: item.mean)
      },
      harnesses: sources.map { source in
        let item = byHarness[source] ?? .init()
        return .init(
          harness: source, workingAgentSeconds: item.work, waitingAgentSeconds: item.wait,
          availableSeconds: item.available, healthySeconds: item.healthy,
          meanActiveAgents: item.mean,
          peakActiveAgents: item.peak, attentionEpisodes: item.episodes)
      },
      attentionReasons: reasons.map {
        .init(reason: $0.key, episodes: $0.value.0, waitingAgentSeconds: $0.value.1)
      }
      .sorted { $0.waitingAgentSeconds > $1.waitingAgentSeconds },
      refreshLatency: latency, providerLatencies: providerLatencies, insights: insights)
  }

  private func latencyAtOffset(
    _ offset: Int, from: Double, to: Double, harness: Harness?, refresh: Bool
  ) throws -> Double {
    let table =
      harness == nil
      ? "refresh_samples r" : "refresh_samples r JOIN provider_samples p ON p.sample_id=r.id"
    let field = refresh ? "r.duration_ms" : "p.duration_ms"
    let filter =
      "r.observed_at>=? AND r.observed_at<? AND \(field) IS NOT NULL"
      + (harness == nil ? "" : " AND p.harness=?")
    var values: [SQLValue] = [.number(from), .number(to)]
    if let harness { values.append(.text(harness.rawValue)) }
    var result = 0.0
    try database.rows(
      "SELECT \(field) FROM \(table) WHERE \(filter) ORDER BY \(field) LIMIT 1 OFFSET ?",
      values + [.integer(offset)]
    ) { result = sqlite3_column_double($0, 0) }
    return result
  }
}
