import SwiftUI
import UniformTypeIdentifiers

struct OfflineReportView: View {
  let report: AnalyticsReport?

  @State private var importing = false
  @State private var reading = false
  @State private var exporting = false
  @State private var document: OfflineReport?
  @State private var opened: Reading?
  @State private var failure: String?

  private struct Reading: Identifiable {
    let id = UUID()
    let data: OfflineReport
    let example: Bool
  }

  var body: some View {
    List {
      Section {
        Button("Open a JSON report", systemImage: "folder") { importing = true }
        Button("Explore a fictional week", systemImage: "chart.bar.xaxis") {
          opened = Reading(data: .example(), example: true)
        }
        if reading { ProgressView("Reading report…") }
      } header: {
        Text("Review agent activity")
      } footer: {
        Text(
          "Compare working time and waits by weekday, even without a paired Mac. Reports stay separate from your live sessions, widgets and Watch."
        )
      }
      if let report {
        Section {
          Button("Save week to Files", systemImage: "square.and.arrow.down") {
            do {
              document = try .week(report)
              exporting = true
            } catch {
              failure = "This weekly report is incomplete. Try again after the next Mac update."
            }
          }
          Text("Generated \(report.generatedAt.formatted(date: .abbreviated, time: .shortened))")
            .font(.subheadline).foregroundStyle(.secondary)
        } header: {
          Text("Last week received from your Mac")
        } footer: {
          Text(
            "The JSON file includes dates, summary statistics and weekday totals. Session names, paths and request text stay out of the file."
          )
        }
      }
      Section {
        Text(
          "Save a week here when connected, or run this command with the Swarmbell command-line tool on your Mac."
        )
        Text(verbatim: "swarmbell --stats --days 7 > week.json")
          .font(.callout.monospaced()).textSelection(.enabled)
        Text("Transfer the file to this iPhone, then open it here. Choose a file up to 4 MB.")
      } header: {
        Text("Create a report")
      }
    }
    .disabled(reading)
    .navigationTitle("Offline reports")
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          failure = "Couldn’t open this file. Check that it’s available in Files and try again."
        }
      case .success(let url):
        read(url)
      }
    }
    .fileExporter(
      isPresented: $exporting, document: document, contentType: .json,
      defaultFilename: "Swarmbell-week"
    ) { result in
      if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
        failure = "Couldn’t save the report. Try another folder in Files."
      }
    }
    .alert(
      "Report unavailable",
      isPresented: Binding(
        get: { failure != nil }, set: { if !$0 { failure = nil } }
      )
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
    .sheet(item: $opened) { reading in
      NavigationStack {
        OfflineReportInspector(data: reading.data, example: reading.example)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { opened = nil }
            }
          }
      }
    }
  }

  private func read(_ url: URL) {
    reading = true
    Task {
      defer { reading = false }
      do {
        let data = try await Task.detached(priority: .userInitiated) {
          try OfflineReport.read(url)
        }.value
        opened = Reading(data: data, example: false)
      } catch OfflineReport.ReadError.tooLarge {
        failure = "Choose a report up to 4 MB. Try a shorter range on the Mac."
      } catch {
        failure = "Choose a Swarmbell JSON report saved here or created with swarmbell --stats."
      }
    }
  }
}

extension OfflineReport: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }

  init(configuration: ReadConfiguration) throws {
    guard let bytes = configuration.file.regularFileContents else { throw ReadError.invalid }
    self = try Self.decode(bytes)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: try encoded())
  }
}

struct OfflineReportInspector: View {
  let data: OfflineReport
  let example: Bool
  @State private var mode: PhoneHistogramMode = .agentTime
  @State private var weekday = 0

  private var day: AnalyticsBucket? { data.weekdays.first { $0.index == weekday } }

  private func date(_ value: Date) -> String {
    var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
    style.timeZone = TimeZone(identifier: data.timeZoneID) ?? .current
    return value.formatted(style)
  }

  var body: some View {
    List {
      Section {
        if example { Label("Fictional data", systemImage: "info.circle").font(.headline) }
        Text("\(date(data.from)) – \(date(data.to))")
        Text("Generated \(date(data.generatedAt)) · \(data.timeZoneID)")
          .font(.caption).foregroundStyle(.secondary)
        Picker("Chart", selection: $mode) {
          ForEach(PhoneHistogramMode.allCases) { item in Text(item.label).tag(item) }
        }
      }
      PhoneStatisticsHistogram(
        title: "By weekday", bins: data.weekdays, mode: mode, hourly: false)
      detail
      Section {
        PhoneStatisticsRow(
          "Period observed",
          value: PhoneStatisticsFormat.percent(
            data.summary.observedSeconds / data.summary.requestedSeconds))
        PhoneStatisticsRow(
          "Complete source coverage",
          value: PhoneStatisticsFormat.percent(data.summary.completeCoverageFraction))
        PhoneStatisticsRow(
          "Mean wait",
          value: data.summary.meanObservedWaitSeconds.map(PhoneStatisticsFormat.duration)
            ?? "Unavailable")
        PhoneStatisticsRow(
          "95th percentile wait",
          value: data.summary.p95ObservedWaitSeconds.map(PhoneStatisticsFormat.duration)
            ?? "Unavailable")
      } header: {
        Text("Whole report")
      } footer: {
        Text(
          "Gaps in monitoring are excluded. Wait averages include only requests whose start and resolution were both observed. Some tools can report activity without detecting requests."
        )
      }
    }
    .navigationTitle(example ? "Fictional week" : "Saved report")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var detail: some View {
    let observed = day?.observedSeconds ?? data.summary.observedSeconds
    let work = day?.workingAgentSeconds ?? data.summary.workingAgentSeconds
    let wait = day?.waitingAgentSeconds ?? data.summary.waitingAgentSeconds
    let requests = day?.attentionEpisodes ?? data.summary.attentionEpisodes
    return Section {
      Picker("Inspect", selection: $weekday) {
        Text("All days").tag(0)
        ForEach(data.weekdays) { bin in Text(bin.label).tag(bin.index) }
      }
      if observed > 0 {
        if work + wait > 0 {
          PhoneStatisticsRow(
            "Share of active time waiting",
            value: PhoneStatisticsFormat.percent(wait / (work + wait)))
        }
        PhoneStatisticsRow("Working", value: PhoneStatisticsFormat.duration(work))
        PhoneStatisticsRow("Waiting", value: PhoneStatisticsFormat.duration(wait))
        PhoneStatisticsRow("Observed time", value: PhoneStatisticsFormat.duration(observed))
      } else {
        Text("No observed intervals for this selection.").foregroundStyle(.secondary)
      }
      PhoneStatisticsRow("Requests observed", value: requests.formatted())
    } header: {
      Text("Working and waiting")
    } footer: {
      Text(
        "Weekday totals combine every occurrence in the report. Two agents working for one hour count as two hours of work."
      )
    }
  }
}
