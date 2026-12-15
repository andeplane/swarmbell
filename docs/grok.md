# Grok Build

Swarmbell detects the local Grok Build CLI when its sessions directory exists. The default is `~/.grok/sessions`. If you set `GROK_HOME`, launch Swarmbell with the same environment. No hook or API key is required.

Swarmbell reads the most recent 64 KiB of each selected session’s `events.jsonl`. Schema 1.x records describe turn activity, permission requests, permission decisions and completion. A permission request can show up as **Needs you**. Swarmbell never grants permission. Other questions, remote-only sessions and chat navigation are outside this integration.

The local estimate expires after three quiet minutes. A long-running task or unanswered prompt may disappear. Each poll considers up to 4,096 directory entries and reads at most 128 recent event logs. Missing or incompatible event streams can leave coverage unavailable. The newest incomplete line is ignored while Grok is writing it.

For a session with recent events, Swarmbell reads up to 64 KiB of `summary.json` for the workspace and session kind. The shell may label a child turn as primary, so a `subagent` session kind also counts as a child. A parent ID alone can mean a fork or restored session. Summaries may contain generated titles, which Swarmbell discards. Swarmbell never opens Grok’s conversation files.

## Upstream contracts

- [Session directory layout](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-pager/docs/user-guide/17-sessions.md)
- [Event writer and JSONL framing](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-session-events/src/log.rs)
- [Lifecycle events, phases and outcomes](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-session-events/src/types.rs)
- [Session kind and summary fields](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-shell/src/session/persistence.rs)

The fixtures in `GrokProviderTests.swift` exercise this contract without a live account or model call. They do not certify a particular installed CLI version.
