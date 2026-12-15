# Monitoring Pi and OpenCode

Swarmbell reads local activity without starting either CLI, opening a server, or sending an API request. Both sources report estimates. A quiet operation can disappear after three minutes without a new event. Neither source detects approval requests or opens an original thread. You can copy a session ID from Swarmbell.

## Pi

Swarmbell checks `~/.pi/agent/sessions` for [Pi session files](https://docs.pi.dev/latest/session-format). An absolute `PI_CODING_AGENT_SESSION_DIR` takes precedence over `PI_CODING_AGENT_DIR/sessions` when Swarmbell inherits those variables. In-memory sessions leave no file.

The reader checks the session directory and one level of project directories. It limits each scan to 8,192 entries, the 128 most recently modified eligible files, and an 8 KiB header plus a 128 KiB tail per file. Pi logs can contain conversation text. Swarmbell decodes session metadata, timestamps, roles and [stop reasons](https://docs.pi.dev/latest/message-types). Its records omit prompts, tool data and reply text.

A user message, tool result or assistant tool call suggests work. Final output, cancellation and errors end that estimate. Pi can buffer events, and a large record can exceed the read limit. Swarmbell counts Pi sessions as agents because a parent link can also indicate a fork or clone.

## OpenCode

Swarmbell opens the [local SQLite database](https://opencode.ai/docs/cli/providers) in read-only mode. The default is `~/.local/share/opencode/opencode.db`. An absolute `OPENCODE_DB` overrides the database path and an absolute `XDG_DATA_HOME` overrides the base data directory. Check that Swarmbell receives the same settings as your CLI. If the database uses [write-ahead logging](https://www.sqlite.org/wal.html#read_only_databases), macOS may require the companion WAL and shared-memory files for read-only access. Keep OpenCode running if Swarmbell reports that its session tables are unavailable.

In the [v2 session table](https://github.com/anomalyco/opencode/blob/dev/packages/core/src/session/sql.ts), the current execution claim and the most recent idle timestamp identify running and completed turns. A child session with a parent ID counts as a subagent. Swarmbell checks the latest message timestamp for continued activity. When both schemas exist, Swarmbell reads both and skips legacy IDs that have already migrated to v2.

For legacy databases, Swarmbell reads the latest [v1 message state](https://github.com/anomalyco/opencode/blob/dev/packages/schema/src/v1/session.ts) per recent session. The query returns only IDs, workspace paths, child flags, times and states for up to 256 sessions. It skips archived sessions and never queries account or credential tables.
