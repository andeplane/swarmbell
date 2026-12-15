import CoreFoundation
import Darwin
import Foundation

/// Updates the harness's own user hook file only after explicit setup.
public enum HarnessHookInstaller {
  private typealias Files = CursorHookInstaller
  private typealias Object = [String: Any]
  private static let flag = "--swarmbell-observer"

  public static func configure(
    _ harness: Harness, install: Bool, executableURL: URL,
    home: URL = FileManager.default.homeDirectoryForCurrentUser, eventDirectory: URL? = nil
  ) throws -> CursorInstallationResult {
    let configuration = try configurationURL(harness, home: home)
    let directory = eventDirectory ?? HarnessHookProvider.defaultDirectory(for: harness)
    let events = HarnessHookEvent.events(for: harness)
    try Files.validateLocalURL(configuration)
    try Files.validateLocalURL(directory)
    try Files.validateLocalURL(executableURL)
    if install, !FileManager.default.isExecutableFile(atPath: executableURL.path) {
      throw SwarmbellError("The Swarmbell hook helper is missing or is not executable")
    }

    let parent = configuration.deletingLastPathComponent()
    try rejectLink(parent)
    if harness == .copilot || harness == .windsurf {
      try rejectLink(parent.deletingLastPathComponent())
    }
    try rejectLink(directory)
    let marker = directory.appendingPathComponent(Files.markerFileName)
    try rejectLink(marker)
    let lock = try Files.ConfigurationLock(configuration: configuration)
    defer { lock.unlock() }
    if install {
      let previous = try Files.Configuration.readDocument(marker)
      if previous.bytes != nil,
        previous.root["owner"] as? String != "local.agentbeacon.mac"
          || previous.root["configurationPath"] as? String != configuration.path
      {
        throw SwarmbellError("The observer directory already belongs to a different configuration")
      }
    }
    let original = try Files.Configuration.readDocument(configuration)
    var root = original.root
    if harness == .copilot {
      if original.bytes == nil {
        if install { root["version"] = 1 }
      } else {
        guard let version = root["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1
        else { throw SwarmbellError("Expected a version 1 Copilot hook file") }
      }
    }
    if harness == .droid, install {
      try checkDroidSettings(parent, original: original, events: events)
    }

    let source: Any = harness == .droid ? root : (root["hooks"] ?? Object())
    guard var hooks = source as? Object else {
      throw SwarmbellError("Expected an object under hooks")
    }
    let helper = Files.shellQuote(executableURL.path)
    for event in events {
      let command =
        helper + " --observe-hook " + harness.rawValue + " --hook-event " + event
        + " --event-directory " + Files.shellQuote(directory.path) + " " + flag
      guard var entries = (hooks[event] ?? [Object]()) as? [Object] else {
        throw SwarmbellError("Invalid hook entries for " + event)
      }
      let previousCount = entries.count
      entries = try removingObserver(from: entries, harness: harness, event: event)
      if install {
        switch harness {
        case .copilot: entries.append(["type": "command", "bash": command])
        case .windsurf: entries.append(["command": command, "show_output": false])
        default: entries.append(["hooks": [["type": "command", "command": command]]])
        }
      }
      if !entries.isEmpty {
        hooks[event] = entries
      } else if previousCount > 0 {
        hooks.removeValue(forKey: event)
      }
    }
    if harness == .droid {
      root = hooks
    } else if install || root["hooks"] != nil {
      root["hooks"] = hooks
    }

    var changed = !NSDictionary(dictionary: root).isEqual(to: original.root)
    var backup: URL?
    if changed {
      let bytes = try Files.serialized(root)
      guard bytes.count <= 1_048_576 else {
        throw SwarmbellError("Updated hook configuration exceeds the 1 MiB limit")
      }
      let backups = home.appendingPathComponent(
        "Library/Application Support/AgentBeacon/\(harness.rawValue)-hook-backups")
      backup = try original.backup(to: backups)
      try Files.atomicWrite(
        bytes, to: configuration, permissions: original.permissions, expected: original.bytes)
    }
    if install {
      try Files.writeReadyMarker(
        configuration: configuration, executable: executableURL, eventDirectory: directory)
    } else if try Files.removeReadyMarker(configuration: configuration, eventDirectory: directory) {
      changed = true
    }
    return .init(
      configurationURL: configuration, eventDirectory: directory, backupURL: backup,
      changed: changed, installedHookCount: install ? events.count : 0)
  }

  private static func configurationURL(_ harness: Harness, home: URL) throws -> URL {
    switch harness {
    case .gemini: return home.appendingPathComponent(".gemini/settings.json")
    case .copilot:
      if home == FileManager.default.homeDirectoryForCurrentUser,
        let path = ProcessInfo.processInfo.environment["COPILOT_HOME"], path.hasPrefix("/")
      {
        return URL(fileURLWithPath: path).appendingPathComponent("hooks/swarmbell.json")
      }
      return home.appendingPathComponent(".copilot/hooks/swarmbell.json")
    case .droid: return home.appendingPathComponent(".factory/hooks.json")
    case .windsurf: return home.appendingPathComponent(".codeium/windsurf/hooks.json")
    default: throw SwarmbellError("This harness does not use the shared hook installer")
    }
  }

  private static func rejectLink(_ url: URL) throws {
    var info = stat()
    if Darwin.lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
      throw SwarmbellError("Hook setup preserves symbolic links. Check " + url.path)
    }
  }

  // A standalone Droid hooks file shadows the legacy file and individual settings
  // entries. Refuse a setup that could silence a user's existing integrations.
  private static func checkDroidSettings(
    _ parent: URL, original: Files.Configuration, events: [String]
  ) throws {
    if original.bytes == nil {
      let legacy = parent.appendingPathComponent("hooks/hooks.json")
      if try Files.Configuration.readDocument(legacy).bytes != nil {
        throw SwarmbellError("Migrate the legacy Droid hooks file with /hooks before setup")
      }
    }
    guard original.root["hooks"] == nil, original.root["hooksDisabled"] as? Bool != true else {
      throw SwarmbellError("Droid hooks are disabled or use an unsupported format")
    }
    for name in ["settings.json", "settings.local.json"] {
      let settings = try Files.Configuration.readDocument(parent.appendingPathComponent(name))
      guard let value = settings.root["hooks"] else { continue }
      guard let hooks = value as? Object, hooks["hooksDisabled"] as? Bool != true else {
        throw SwarmbellError("Check Droid hook settings in " + name)
      }
      if name == "settings.json",
        events.contains(where: { original.root[$0] == nil && hooks[$0] != nil })
      {
        throw SwarmbellError("Move overlapping Droid settings hooks to hooks.json before setup")
      }
    }
  }

  private static func removingObserver(from entries: [Object], harness: Harness, event: String)
    throws -> [Object]
  {
    let key = harness == .copilot ? "bash" : "command"
    func owned(_ item: Object) -> Bool {
      guard let command = item[key] as? String else { return false }
      return command.hasSuffix(" " + flag)
        && command.contains(
          " --observe-hook \(harness.rawValue) --hook-event \(event) --event-directory ")
    }
    if harness == .copilot || harness == .windsurf { return entries.filter { !owned($0) } }
    return try entries.compactMap { entry in
      guard let commands = entry["hooks"] as? [Object] else {
        throw SwarmbellError("Invalid hook group for " + event)
      }
      let kept = commands.filter { !owned($0) }
      if kept.count == commands.count { return entry }
      if kept.isEmpty { return nil }
      var group = entry
      group["hooks"] = kept
      return group
    }
  }
}
