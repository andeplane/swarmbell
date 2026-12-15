# Swarmbell

A native Mac menu bar app that tracks coding agents and subagents across ten tools. Use the Statistics window to find unused overnight hours, see how long work waited for input and compare activity across tools. Collection and reporting stay on your Mac.

Formerly Agent Beacon. The app, Swift modules and command-line tools are now Swarmbell. Existing bundle identifiers, local storage, Keychain entries and transport identifiers remain compatible with earlier installations.

## Download the test build

[Download Swarmbell for macOS](https://github.com/andeplane/swarmbell/releases/latest/download/Swarmbell-macOS-universal.zip) — macOS 13+, Apple silicon and Intel. Free during testing. The build is Developer ID signed and notarized by Apple; [read the installation and upgrade instructions](docs/install.md).

From 0.8.0, Swarmbell checks GitHub for new releases once a day. Open the bell to download an update or skip that version. **Settings → Software updates** lets you check manually or disable daily checks. You choose when to replace the app.

Try the browser demo at [swarmbell.ai](https://swarmbell.ai). It uses labelled example data, never a visitor's local agents.

## Build and run

Requires macOS 13+ and a Swift 6 toolchain. Dependencies are system frameworks and SQLite.

```sh
git clone https://github.com/andeplane/swarmbell.git
cd swarmbell
./scripts/build-app.sh
open "dist/Swarmbell.app"
```

Look for the bell and two counts in the menu bar. The first includes working and waiting agents and identified subagents. The second counts sessions that need you. An ≈ symbol indicates that some sources use recent events to estimate activity. Counts are shown without a plus suffix. When Codex status is unavailable, a warning icon appears and the popover shows the error. With no confirmed activity, the menu bar shows a dash. The tooltip and Limited coverage section explain source uncertainty. Click it for the session list, Statistics, Settings, and Quit.

Control–Option–Space opens a searchable quick switcher. Arrow keys move, Return activates the selected row, and Escape closes. The shortcut can be changed or disabled in Settings. Statistics is also accessible from the switcher. Command-W or the dashboard's Close button closes Statistics while collection continues. Command-Q quits the app, including collection. Hold Command and drag the menu bar item to reposition it.

The downloadable test build is Developer ID signed and notarized by Apple. See [installation instructions](docs/install.md). It has no permanent Dock icon and does not install a login item automatically.

## iPhone companion

The source includes an iPhone app with the live agent list, needs-you grouping, source details and full read-only statistics. Custom dates, harness filters and comparisons query the Mac’s persisted history; older Macs retain week/month reports. The Mac remains the only collector. The iPhone is a read-only companion on the same local network; it does not run coding agents or answer approvals.

In the Mac's Settings, enable **Share with paired iPhone** and choose **Pair iPhone…**. On the phone, open **Connection → Scan QR code** and scan the private code. Allow Local Network access and camera access when requested. Pairing is stored in each device's Keychain. Closing the Mac app or putting the phone app in the background ends the connection; stale counts are not displayed as live. Reset pairing on the Mac to invalidate earlier phones.

Home Screen and Lock Screen widgets show last-known active and needs-you counts with observation age. A read-only Apple Watch app and watch-face complications receive those aggregates through the phone. Apple controls background refresh timing; these surfaces do not claim continuous live updates.

A locally installed Mac bundle may be placed at `~/Applications/Swarmbell.app`. The iPhone project and physical-device build steps are in [apps/ios](apps/ios/README.md). See [the companion protocol and validation](docs/iphone-companion.md).

## Current source coverage

The Mac and CLI automatically discover local Grok Build, OpenCode and Pi session stores. Use **Settings** to install a lifecycle observer for Cursor, Gemini CLI, GitHub Copilot CLI, Factory Droid or Windsurf Cascade. No hooks are installed automatically. Start a new session after setup. [Hook instructions](docs/hook-events.md) · [Weekly compatibility checks](docs/compatibility.md)

| Source | Implementation | Limits |
|---|---|---|
| Claude Code | `claude agents --json --all` polling and read-only Lets profile discovery | Live working, blocked, idle and background states from the CLI. Swarmbell also reads status from Claude's process registrations for live Lets sessions. Claude Desktop conversations resolve through verified process ownership and local metadata. Lets rows offer session ID copying. |
| Codex desktop | Passive observation of existing desktop thread streams | Working states verified live. Pending asynchronous user questions are projected from bounded question/reply identifiers, including accepted-answer clearing. Private protocol pinned to installed package 26.1103.60933; discovers 64 recent candidate IDs plus live announcements. Only an existing owner can supply runtime state. Independent CLI/cloud hosts may be outside scope. |
| Codex shared daemon | Read-only app-server proxy fallback | No daemon is started or resumed. Its default socket is currently absent on this Mac. |
| Codex local sessions | Read-only activity estimate when both connections fail | Checks up to 256 recently updated sessions and the last 128 KiB of each log. Completion and cancellation end activity. Quiet turns expire after three minutes. Approval and question status is unavailable. |
| Cursor | Passive lifecycle observer helper, safe hook setup in Settings | Running/completion events only for emitting sessions. Native approvals/questions and existing local-chat activation remain unverified. No event means unavailable, not a successful zero. |
| [Grok Build](docs/grok.md) | Local session events | Recent turns, permission requests and explicit child sessions. Quiet turns expire after three minutes. |
| [OpenCode](docs/pi-opencode.md) | Read-only local SQLite database | Recent session state, including parent links. Activity is estimated. |
| [Pi](docs/pi-opencode.md) | Bounded reads of local session logs | Recent activity is estimated. Forks are not counted as subagents. |
| Gemini CLI | Optional local hooks | Agent and tool lifecycle events and tool permission notifications. |
| GitHub Copilot CLI | Optional local hooks | Turn activity and child agents with an explicit agent ID. |
| Factory Droid | Optional local hooks | Turn events, notifications and identified child sessions. |
| Windsurf Cascade | Optional Cascade hooks | Prompt, tool and response events. Applies to the Cascade format only. |

Codex rows use the desktop's observed `codex://threads/...` route. Verified Claude Desktop rows use its existing-conversation route; live acceptance selected the correct conversation. Both are versioned private integrations. Sessions without an exact route explicitly copy the session ID and keep the menu open with feedback. No row starts a second writer by resuming a busy conversation or launches an empty Terminal.

## Agents and subagents

The menu lists subagents alongside the other sessions and labels each one. Codex reports parent and source metadata. Claude sessions explicitly marked as subagents are counted separately. Cursor hooks currently report conversation activity without the role split. Internal Codex guardian checks and known Claude memory observers are excluded.

If the desktop stream and shared daemon are unavailable, Swarmbell reads the last 128 KiB of up to 256 recently updated local Codex logs to estimate activity from event types and timestamps. These files can contain conversation text. Processing stays on the Mac and no transcript is saved by Swarmbell. This fallback cannot detect Codex approvals and may miss quiet sessions.

## History and statistics

The dashboard opens to **Overview** with a weekday heatmap and an overnight breakdown for midnight to 6 am in Europe/Oslo. Working and waiting are cumulative agent-hours. Observed time counts each monitored second once. Activity across several agents can exceed the time observed. Use **Agent activity**, **Work patterns**, **Waiting on you** and **Sources** for detail. Blank coverage stays unknown.

The website uses the app’s SwiftUI views with a synthetic report. On a Mac, run `scripts/capture-statistics.sh "$PWD/work/captures"` to reproduce the five Statistics pages. The capture tool has no connection to a personal session store.

Codex rows also show source-reported cumulative token totals when available, with exact input/output/cache counts in accessible help text. Cached and reasoning subsets are not added a second time. Unknown usage is shown as `— tokens`; actual dollar spend is unavailable. Memory-plugin observer sessions are excluded by their known private working directory, while real coding sessions remain visible. See [usage and internal-session semantics](docs/usage.md).

Every completed refresh records overall and per-provider collection latency, counts, source health and compact state-transition metadata in `~/Library/Application Support/AgentBeacon/history.sqlite`. The monitor polls every five seconds while the Mac can run; sleep, outages and stopped collection remain gaps. Prompts, transcripts, tool arguments/results, titles and navigation commands are not stored in measurement history.

Open **Statistics** from the menu bar or quick switcher. Start on **Overview** to see hourly activity and how much work ran between midnight and 6 am. **Agent activity**, **Work patterns**, **Waiting on you** and **Sources** let you investigate what changed. The [website gallery](https://swarmbell.ai/#statistics) uses these SwiftUI views with fictional data. Render the same examples on a Mac with `scripts/capture-statistics.sh work/captures`.

- Last 24 hours, 7 days, 30 days or a custom range, with optional harness filtering and previous-period comparison.
- Stacked agents and subagents or working and needs-you time series, average and peak concurrency, working and waiting agent-time.
- Hour-of-day and weekday histograms, plus a weekday×hour heatmap in Europe/Oslo.
- Observed attention episodes, resolved waits, reasons and latency percentiles.
- Source coverage and refresh diagnostics, with errors shown if persistence fails.

Agent-time adds simultaneous agents together. It is not human effort, productivity, cost, or precise response time. Only adjacent observations at most 15 seconds apart receive duration credit. Unknown sessions cannot erase another known session's valid measurements. Waits already open when first observed, interrupted by a gap, or still open are censored from exact resolved-wait comparisons. Charts use bounded minute-based aggregates; selected-range edges are clipped to actual intervals.

History format 3 excludes the affected early prototype duration/episode estimates; original raw samples and older tables remain for inspection. No demonstration history is inserted. Read [statistics semantics](docs/statistics.md) and [validation](docs/validation.md).

## Cursor setup

Settings provides Install and Remove for the Cursor lifecycle observer. Installation merges only Swarmbell's six lifecycle commands, preserves other plugin hooks and unknown fields, and keeps an exact private backup. Removal deletes only owned entries, preserving later edits from other tools. Malformed settings and symlinks are rejected.

The bundled helper can also be used directly:

```sh
"dist/Swarmbell.app/Contents/MacOS/swarmbell" --install-cursor-observer
"dist/Swarmbell.app/Contents/MacOS/swarmbell" --remove-cursor-observer
```

Helper paths are absolute. If moving the app bundle, reinstall the observer from the new location. Hook events are private atomic metadata files under `~/Library/Application Support/AgentBeacon/cursor-events/`; transcript/prompt content is discarded. The initial setup in this workspace preserved existing Orca and claude-mem hooks and verified its backup.

## Command-line tools

`swarmbell --read-current` reads the existing app collector's private snapshot cache without launching another collector. The Mac app publishes this cache, including optional source-reported usage. Missing data fails explicitly and old observations are labeled stale. See [the versioned read contract](docs/current-snapshot.md).

```sh
swift run -j 2 swarmbell --watch
swift run -j 2 swarmbell --stats --days 7
swift run -j 2 swarmbell --stats --days 30 --harness claudeCode
```

Default prints one JSON snapshot; `--watch --samples 3` stops after three. Every real refresh is timed and recorded unless `--no-history` is requested. `--history PATH` chooses an isolated database. `--no-codex-desktop` limits Codex to the documented shared-daemon adapter. Explicit CLI/socket paths and timezones are supported; see `--help`.

## Development

```sh
swift test -j 2
swift format format -i -r Package.swift Sources Tests
swift format lint --strict -r Package.swift Sources Tests
```

`SwarmbellCore` is an in-process Swift library. The CLI is a diagnostic/collection harness; the native app uses the same monitor and store. See [the implementation plan](docs/implementation-plan.md), [integration evidence](docs/integrations.md), and [design direction](DESIGN.md).

## License

Swarmbell is open source under the [MIT License](LICENSE). The website’s bundled [DM Sans](website/assets/fonts/dmsans-OFL.txt) and [Fraunces](website/assets/fonts/fraunces-OFL.txt) fonts retain their SIL Open Font Licenses.
