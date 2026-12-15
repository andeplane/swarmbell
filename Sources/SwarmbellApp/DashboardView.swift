import SwarmbellCore
import SwiftUI

enum DashboardRange: String, CaseIterable, Identifiable {
  case day, week, month, custom
  var id: String { rawValue }
  var days: Int { self == .day ? 1 : self == .week ? 7 : 30 }
  var label: String {
    switch self {
    case .day: "Last 24 hours"
    case .week: "Last 7 days"
    case .month: "Last 30 days"
    case .custom: "Custom dates"
    }
  }
}

enum DashboardPage: String, CaseIterable {
  case overview, activity, patterns, attention, sources
  var name: String {
    switch self {
    case .overview: "Overview"
    case .activity: "Agent activity"
    case .patterns: "Work patterns"
    case .attention: "Waiting on you"
    case .sources: "Sources"
    }
  }
  var icon: String {
    switch self {
    case .overview: "square.grid.2x2"
    case .activity: "chart.bar.xaxis"
    case .patterns: "calendar"
    case .attention: "clock"
    case .sources: "antenna.radiowaves.left.and.right"
    }
  }
}

@MainActor
struct DashboardView: View {
  @ObservedObject var model: AppModel
  @State private var page: DashboardPage
  @State private var histogramMode: DashboardHistogramMode = .duration
  @State private var comparePrevious = false
  @State private var previous: AnalyticsReport?
  @State private var comparing = false
  @Environment(\.colorScheme) private var scheme

  init(model: AppModel, initialPage: DashboardPage = .overview) {
    self.model = model
    _page = State(initialValue: initialPage)
  }

  private var report: AnalyticsReport? { model.selectedReport }
  private var timeZone: TimeZone {
    TimeZone(identifier: report?.timeZoneID ?? "Europe/Oslo") ?? .current
  }
  private var dark: Bool { scheme == .dark }
  private var rail: Color {
    dark ? Color(red: 0.115, green: 0.15, blue: 0.13) : Color(red: 0.916, green: 0.928, blue: 0.879)
  }
  private var paper: Color {
    dark ? Color(red: 0.087, green: 0.10, blue: 0.09) : Color(red: 1, green: 0.997, blue: 0.98)
  }
  private var accent: Color {
    dark ? Color(red: 0.68, green: 0.82, blue: 0.65) : Color(red: 0.22, green: 0.39, blue: 0.26)
  }
  private var honey: Color {
    dark ? Color(red: 0.98, green: 0.78, blue: 0.38) : Color(red: 0.57, green: 0.38, blue: 0.08)
  }

  var body: some View {
    HStack(spacing: 0) {
      sidebar.frame(width: 202).background(rail)
      Divider()
      VStack(spacing: 0) {
        header
        if model.dashboardRange == .custom {
          HStack(alignment: .bottom, spacing: 20) {
            customFromDate
            customToDate
            Text("Europe/Oslo").font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            Spacer(minLength: 0)
          }
          .environment(\.timeZone, TimeZone(identifier: "Europe/Oslo") ?? .current)
          .padding(.horizontal, 30).padding(.bottom, 16)
        }
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            if let message = model.snapshot?.historyError {
              Label(
                "Refresh history could not be saved. \(message)",
                systemImage: "externaldrive.badge.exclamationmark"
              )
              .foregroundStyle(honey).textSelection(.enabled)
            }
            if let message = model.analyticsError {
              Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(honey).textSelection(.enabled)
            }
            if let report, report.sampleCount > 0 {
              content(report)
            } else if report != nil {
              emptyHistory
            } else if model.analyticsError == nil {
              ProgressView("Loading statistics…").frame(maxWidth: .infinity, minHeight: 220)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 30).padding(.vertical, 26)
        }
        .id(page)
      }
      .background(paper)
    }
    .tint(accent)
    .frame(minWidth: 930, minHeight: 640)
    .task(id: model.dashboardVisible ? model.reportKey : nil) {
      guard model.dashboardVisible else { return }
      await model.refreshAnalytics()
    }
    .task(
      id: model.dashboardVisible && comparePrevious && page == .overview ? report?.generatedAt : nil
    ) {
      await refreshComparison()
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 9) {
        Image(systemName: "bell.badge").font(.system(size: 17, weight: .medium))
          .foregroundStyle(Color(red: 0.20, green: 0.19, blue: 0.10))
          .frame(width: 32, height: 32)
          .background(
            Color(red: 0.98, green: 0.80, blue: 0.34), in: RoundedRectangle(cornerRadius: 8))
        Text("Swarmbell").font(.system(size: 18, weight: .bold))
      }
      .padding(.leading, 8).padding(.top, 28).padding(.bottom, 38)
      Text("Statistics").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.bottom, 10)
      ForEach(DashboardPage.allCases, id: \.self) { item in
        Button {
          page = item
        } label: {
          HStack(spacing: 10) {
            Image(systemName: item.icon).frame(width: 18)
            Text(item.name).fontWeight(page == item ? .semibold : .regular)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 12).frame(height: 39)
          .background(
            page == item ? accent.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
        .padding(.bottom, 3)
      }
      Spacer()
      if let snapshot = model.snapshot {
        VStack(alignment: .leading, spacing: 9) {
          Text("Live across all tools").font(.subheadline.weight(.medium)).foregroundStyle(
            .secondary)
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(snapshot.estimatedSources.isEmpty ? "" : "≈")\(snapshot.counts.active)")
              .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
            Text("active").foregroundStyle(.secondary)
          }
          Text(snapshot.activeBreakdown).font(.caption.monospacedDigit()).fixedSize(
            horizontal: false, vertical: true)
          Text("\(snapshot.counts.needsYou) need you").foregroundStyle(honey).font(
            .subheadline.weight(.medium))
        }
        .padding(.horizontal, 10).padding(.bottom, 22)
      }
      Divider()
      Button {
        page = .sources
      } label: {
        Label(
          model.snapshot?.counts.incomplete == false ? "Sources online" : "Check coverage",
          systemImage: model.snapshot?.counts.incomplete == false
            ? "checkmark.circle" : "exclamationmark.circle"
        )
        .font(.subheadline.weight(.medium))
      }.buttonStyle(.plain).padding(.top, 19).padding(.leading, 8)
      Label("Stored on this Mac", systemImage: "lock")
        .foregroundStyle(.secondary).font(.caption)
        .padding(.top, 11).padding(.leading, 8).padding(.bottom, 25)
    }
    .padding(.horizontal, 14)
  }

  private var dateFormat: Date.FormatStyle {
    var format = Date.FormatStyle().month(.abbreviated).day()
    format.timeZone = timeZone
    return format
  }

  private var header: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 5) {
        Text(page.name).font(.system(size: 25, weight: .semibold))
        if let report {
          Text(
            "\(report.from.formatted(dateFormat)) – \(report.to.formatted(dateFormat)) · \(report.timeZoneID)"
          )
          .font(.subheadline).foregroundStyle(.secondary)
        } else {
          Text("Agent statistics").font(.subheadline).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      Picker("Harness", selection: $model.dashboardHarness) {
        Text("All harnesses").tag(Optional<Harness>.none)
        ForEach(Harness.allCases, id: \.rawValue) { harness in
          Text(harness.displayName).tag(Optional(harness))
        }
      }.labelsHidden().accessibilityLabel("Filter by harness").frame(width: 165)
      Picker("Period", selection: $model.dashboardRange) {
        ForEach(DashboardRange.allCases) { range in Text(range.label).tag(range) }
      }.labelsHidden().accessibilityLabel("Statistics period").frame(width: 135)
      Button {
        Task { await model.refreshAnalytics(force: true) }
      } label: {
        if model.isLoadingAnalytics {
          ProgressView().controlSize(.small).frame(width: 16, height: 16)
        } else {
          Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
        }
      }
      .disabled(model.isLoadingAnalytics).help("Refresh statistics").accessibilityLabel(
        "Refresh statistics")
    }.padding(.horizontal, 30).padding(.vertical, 24)
  }

  @ViewBuilder private func content(_ report: AnalyticsReport) -> some View {
    switch page {
    case .overview:
      summary(report)
      Divider()
      DashboardSection(
        title: "When your agents are active",
        detail: "Average number of agents and subagents by day and hour."
      ) {
        DashboardHeatmap(cells: report.weekdayHours)
      }
      overnight(report)
    case .activity:
      DashboardSection(
        title: "Concurrent sessions",
        detail:
          "Switch between the role breakdown and working or waiting status. Point to a time to inspect it."
      ) {
        if report.timeSeries.contains(where: { $0.active != nil }) {
          DashboardTimeSeries(points: report.timeSeries, timeZone: timeZone)
        } else {
          waitingForIntervals
        }
      }
      Divider()
      summaryMetricsCompact(report)
    case .patterns:
      histograms(report)
      overnight(report)
    case .attention:
      attention(report)
      Divider()
      DashboardHeatmap(cells: report.weekdayHours, waiting: true)
    case .sources:
      coverage
      sources(report)
      if !report.insights.isEmpty {
        ForEach(Array(report.insights.enumerated()), id: \.offset) { _, insight in
          Label(insight, systemImage: "lightbulb").fixedSize(horizontal: false, vertical: true)
        }
      }
      footer(report)
    }
  }

  private func overnight(_ report: AnalyticsReport) -> some View {
    let night = report.hourly.filter { (0..<6).contains($0.index) }
    let observed = night.reduce(0) { $0 + $1.observedSeconds }
    let working = night.reduce(0) { $0 + $1.workingAgentSeconds }
    let waiting = night.reduce(0) { $0 + $1.waitingAgentSeconds }
    return HStack(alignment: .top, spacing: 14) {
      Image(systemName: "moon.stars").font(.title2).foregroundStyle(accent)
      VStack(alignment: .leading, spacing: 7) {
        Text("Overnight · Midnight to 6 am").font(.headline)
        if observed > 0 {
          Text(
            "\(DashboardFormat.duration(working)) working · \(DashboardFormat.duration(waiting)) waiting · \(DashboardFormat.duration(observed)) observed"
          )
          .font(.body.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
          Text(
            working == 0 && waiting == 0
              ? "No activity in the observed hours. Try starting a test run before bed, then check the results here."
              : "Working and waiting time add up across concurrent agents. Only observed hours are included."
          )
          .font(.subheadline).foregroundStyle(.secondary).fixedSize(
            horizontal: false, vertical: true)
        } else {
          Text(
            "No overnight observations. Keep your Mac awake and Swarmbell running to record them."
          )
          .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
    }.padding(18).background(rail, in: RoundedRectangle(cornerRadius: 12))
  }

  private var customFromDate: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("From").font(.caption).foregroundStyle(.secondary)
      DatePicker("From", selection: $model.dashboardCustomFrom)
        .labelsHidden().accessibilityLabel("Range start")
    }.fixedSize(horizontal: true, vertical: false)
  }

  private var customToDate: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("To").font(.caption).foregroundStyle(.secondary)
      DatePicker("To", selection: $model.dashboardCustomTo)
        .labelsHidden().accessibilityLabel("Range end")
    }.fixedSize(horizontal: true, vertical: false)
  }

  private var coverage: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(
        systemName: model.snapshot?.counts.incomplete == false
          ? "checkmark.circle" : "exclamationmark.circle"
      )
      .foregroundStyle(model.snapshot?.counts.incomplete == false ? Color.green : .orange)
      .font(.title3)
      VStack(alignment: .leading, spacing: 4) {
        Text(coverageTitle).font(.subheadline.weight(.semibold))
          .fixedSize(horizontal: false, vertical: true)
        Text(
          "Offline and unobserved sources remain gaps. Idle is measured separately from working and waiting."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      if let snapshot = model.snapshot {
        Text(
          "\(snapshot.activeBreakdown) · \(snapshot.counts.needsYou) need you"
        )
        .font(.subheadline.monospacedDigit()).fixedSize(horizontal: true, vertical: false)
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
  }

  private var coverageTitle: String {
    guard let snapshot = model.snapshot else { return "Waiting for the first refresh" }
    if !snapshot.estimatedSources.isEmpty {
      return "Estimated activity from "
        + snapshot.estimatedSources.map(\.displayName).joined(separator: ", ")
    }
    let connected = snapshot.providers.filter { $0.health != .unavailable }.count
    return snapshot.counts.incomplete
      ? "Partial coverage · \(connected) of \(snapshot.providers.count) harnesses reporting"
      : "All harnesses reporting"
  }

  private func summaryMetricsCompact(_ report: AnalyticsReport) -> some View {
    HStack(alignment: .top, spacing: 18) { summaryMetrics(report) }
  }

  private func summary(_ report: AnalyticsReport) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      summaryMetricsCompact(report)
      Toggle("Compare with the previous period of the same length", isOn: $comparePrevious)
        .toggleStyle(.checkbox).font(.caption)
        .fixedSize(horizontal: false, vertical: true)
      if comparePrevious {
        if comparing {
          ProgressView("Loading previous period…").controlSize(.small)
        } else if let previous, previous.sampleCount > 1, previous.summary.observedSeconds > 0 {
          comparison(report, previous: previous)
        } else {
          Text("There are no usable observations in the previous period yet.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  @ViewBuilder private func summaryMetrics(_ report: AnalyticsReport) -> some View {
    DashboardMetric(
      label: "Average active",
      value: report.summary.observedSeconds > 0
        ? DashboardFormat.number(report.summary.meanActiveAgents) : "—",
      detail: "\(report.summary.peakActiveAgents) peak active"
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    DashboardMetric(
      label: "Working time",
      value: report.summary.observedSeconds > 0
        ? DashboardFormat.duration(report.summary.workingAgentSeconds) : "—",
      detail: "Concurrent time adds up", tint: accent
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    DashboardMetric(
      label: "Waiting on you",
      value: report.summary.observedSeconds > 0
        ? DashboardFormat.duration(report.summary.waitingAgentSeconds) : "—",
      detail: "\(report.summary.attentionEpisodes) requests for input", tint: honey
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    DashboardMetric(
      label: "Observed time", value: DashboardFormat.duration(report.summary.observedSeconds),
      detail:
        "\(DashboardFormat.percent(report.summary.requestedSeconds > 0 ? report.summary.observedSeconds / report.summary.requestedSeconds : 0)) of selected period"
    ).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func comparison(_ report: AnalyticsReport, previous: AnalyticsReport) -> some View {
    let delta = report.summary.meanActiveAgents - previous.summary.meanActiveAgents
    return Text(
      "Average active: \(delta >= 0 ? "+" : "")\(DashboardFormat.number(delta)) vs. previous period. Previous observed time: \(DashboardFormat.duration(previous.summary.observedSeconds)); compare coverage before interpreting a change."
    )
    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  private func histograms(_ report: AnalyticsReport) -> some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Text("When your agents work").font(.title3.weight(.semibold))
        Spacer()
        Picker("Histogram measure", selection: $histogramMode) {
          ForEach(DashboardHistogramMode.allCases) { mode in Text(mode.label).tag(mode) }
        }
        .labelsHidden()
        .accessibilityLabel("Histogram measure")
        .pickerStyle(.segmented).frame(width: 250)
        .fixedSize(horizontal: true, vertical: false)
      }
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: 30) {
          hourlyHistogram(report).frame(minWidth: 430)
          weekdayHistogram(report).frame(minWidth: 430)
        }
        VStack(alignment: .leading, spacing: 26) {
          hourlyHistogram(report)
          weekdayHistogram(report)
        }
      }
      Text(
        histogramMode == .duration
          ? "Green shows working time. Gold shows time waiting on you. Totals add up across agents."
          : "Duration-weighted averages make differently observed hours easier to compare. Empty positions have no observations."
      )
      .font(.caption).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func hourlyHistogram(_ report: AnalyticsReport) -> some View {
    DashboardSection(title: "Hour of day", detail: "All observed days in \(report.timeZoneID).") {
      DashboardHistogram(bins: report.hourly, mode: histogramMode, axis: "Hour")
    }
  }

  private func weekdayHistogram(_ report: AnalyticsReport) -> some View {
    DashboardSection(title: "Day of week", detail: "Monday to Sunday, across the selected period.")
    {
      DashboardHistogram(bins: report.weekdays, mode: histogramMode, axis: "Weekday")
    }
  }

  private func attention(_ report: AnalyticsReport) -> some View {
    DashboardSection(
      title: "Attention and interruptions",
      detail:
        "Time agents spent waiting for input. Gaps in coverage are excluded."
    ) {
      HStack(alignment: .top, spacing: 25) {
        DashboardMetric(
          label: "Attention episodes", value: report.summary.attentionEpisodes.formatted(),
          detail: "\(report.summary.completedEpisodes) observed transitions back from waiting")
        DashboardMetric(
          label: "Mean observed wait",
          value: report.summary.meanObservedWaitSeconds.map(DashboardFormat.duration) ?? "—",
          detail: "Uses observed wait intervals only")
        DashboardMetric(
          label: "95th percentile wait",
          value: report.summary.p95ObservedWaitSeconds.map(DashboardFormat.duration) ?? "—",
          detail: "Gaps do not extend a wait")
      }
      if report.attentionReasons.isEmpty {
        Text("No confirmed attention episodes in this period.").font(.subheadline).foregroundStyle(
          .secondary)
      } else {
        VStack(spacing: 0) {
          ForEach(report.attentionReasons) { reason in
            HStack {
              Text(reason.reason).lineLimit(2).layoutPriority(1)
              Spacer()
              Text("\(reason.episodes) episodes").foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
              Text(DashboardFormat.duration(reason.waitingAgentSeconds)).monospacedDigit().frame(
                width: 65, alignment: .trailing)
            }
            .font(.subheadline).padding(.vertical, 8)
            Divider()
          }
        }
      }
    }
  }

  private func sources(_ report: AnalyticsReport) -> some View {
    DashboardSection(
      title: "Sources and refreshes",
      detail: "Availability and latency help distinguish agent behavior from monitoring problems."
    ) {
      Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
        GridRow {
          Text("Harness")
          Text("Working")
          Text("Needs you")
          Text("Observed")
          Text("Refresh p95")
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        ForEach(report.harnesses) { source in
          GridRow {
            Text(source.harness.dashboardName).fontWeight(.medium)
            Text(
              source.availableSeconds > 0
                ? DashboardFormat.duration(source.workingAgentSeconds) : "—")
            Text(
              source.availableSeconds > 0
                ? DashboardFormat.duration(source.waitingAgentSeconds) : "—")
            Text(
              source.availableSeconds > 0
                ? DashboardFormat.duration(source.availableSeconds) : "Not observed")
            Text(
              report.providerLatencies.first(where: { $0.harness == source.harness })
                .map { DashboardFormat.milliseconds($0.latency.p95Milliseconds) } ?? "—")
          }
          .font(.subheadline.monospacedDigit())
        }
      }
      HStack(spacing: 24) {
        Text("Refresh mean \(DashboardFormat.milliseconds(report.refreshLatency.meanMilliseconds))")
        Text("p95 \(DashboardFormat.milliseconds(report.refreshLatency.p95Milliseconds))")
        Text("Max \(DashboardFormat.milliseconds(report.refreshLatency.maxMilliseconds))")
      }
      .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
  }

  private func footer(_ report: AnalyticsReport) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(
        "\(DashboardFormat.date(report.from, timeZone: timeZone, includeDate: true)) – \(DashboardFormat.date(report.to, timeZone: timeZone, includeDate: true)) · \(report.timeZoneID)"
      )
      Text(
        "\(report.sampleCount.formatted()) refreshes recorded on this Mac. Monitoring begins when Swarmbell runs."
      )
    }
    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var emptyHistory: some View {
    VStack(alignment: .leading, spacing: 13) {
      Image(systemName: "chart.xyaxis.line").font(.system(size: 34)).foregroundStyle(.secondary)
      Text("Your history starts here").font(.title2.weight(.semibold))
      Text(
        "Leave Swarmbell running. Every refresh becomes a local measurement, and these charts will fill with your actual activity."
      )
      .font(.body).foregroundStyle(.secondary).frame(maxWidth: 540, alignment: .leading)
      Text(
        "No sample history is generated. Missing hours and unavailable harnesses stay unobserved."
      )
      .font(.subheadline).foregroundStyle(.secondary)
    }
    .padding(.vertical, 60).frame(maxWidth: .infinity, alignment: .leading)
  }

  private var waitingForIntervals: some View {
    Text(
      "The first measurements are saved. A few more refreshes will establish observed intervals and a time series."
    )
    .font(.subheadline).foregroundStyle(.secondary).frame(height: 160, alignment: .center)
    .frame(maxWidth: .infinity)
  }

  private func refreshComparison() async {
    guard model.dashboardVisible, page == .overview, comparePrevious, let report,
      let store = model.historyStore
    else {
      comparing = false
      previous = nil
      return
    }
    let interval = report.to.timeIntervalSince(report.from)
    comparing = true
    let comparison = try? await store.report(
      from: report.from.addingTimeInterval(-interval), to: report.from,
      timeZone: timeZone, harness: model.dashboardHarness)
    guard !Task.isCancelled else { return }
    previous = comparison
    comparing = false
  }
}
