# Lifecycle hook coverage

Swarmbell reads a JSON object from the harness on standard input. The registered command identifies the harness and event. The decoder checks any supplied event name against the registration and ignores unknown events, missing IDs and invalid child identities. Receipt time on the Mac determines freshness. Support applies to sessions that emit these hooks after setup.

Hooks can receive prompts, responses and tool inputs or results. Swarmbell keeps a session identifier, role, absolute workspace path when available, state, receipt time and a fixed description of any request for input. It discards message content and rejects inputs over 1 MiB. The observer never supplies an approval or edits a prompt. A missed event, cancellation, long tool call or an oversized response can leave a session’s current status uncertain.

The following are the upstream formats used to design the fixtures. Release references identify the documentation review, without implying a live run of every version.

## Set up one observer

In the Mac app, go to **Settings → Additional lifecycle observers**. Choose **Install** beside Gemini CLI, GitHub Copilot CLI, Factory Droid or Windsurf Cascade. Start a new session in that tool, submit a prompt and check Swarmbell’s list. A configured source without any observed events is marked unavailable. Quiet active sessions stop contributing to current counts after three minutes. Use **Update** if you move Swarmbell to a new folder.

For the same operation in Terminal, replace `gemini` with `copilot`, `droid` or `windsurf` as needed.

```sh
SWARMBELL=/Applications/Swarmbell.app/Contents/MacOS/swarmbell
"$SWARMBELL" --install-observer gemini
"$SWARMBELL" --stats --days 7 --harness gemini
```

To remove the observer, use **Remove** in Settings or run `"$SWARMBELL" --remove-observer gemini`. The command reports the configuration path and any backup it made. Removal preserves unrelated hooks and previously recorded measurements. Cursor has its own Settings section and uses `--install-cursor-observer` and `--remove-cursor-observer`.

Swarmbell refuses to overwrite a symbolic link or malformed configuration. If Droid still uses the legacy `~/.factory/hooks/hooks.json`, migrate it with Droid’s `/hooks` command before setup. An event defined by `hooks.json` overrides the same event in Droid’s `settings.json`. Swarmbell stops installation if adding an event would hide an existing setting.

## Gemini CLI

[Gemini hook reference](https://geminicli.com/docs/hooks/reference/) · [v0.73.0](https://github.com/google-gemini/gemini-cli/releases/tag/v0.73.0)

In `~/.gemini/settings.json`, the `hooks` object maps events to groups of command hooks. The decoder groups events by `session_id`. `BeforeAgent`, `BeforeTool` and `AfterTool` indicate work. A `Notification` with `notification_type` equal to `ToolPermission` indicates a pending tool permission. `AfterAgent` ends the turn and `SessionEnd` ends the session. No separate child role is inferred.

## GitHub Copilot CLI

[Copilot hook reference](https://docs.github.com/en/copilot/reference/hooks-reference) · [v1.0.126](https://github.com/github/copilot-cli/releases/tag/v1.0.126)

The version 1 files in `~/.copilot/hooks/` use command hooks with a `bash` field on macOS. The camelCase event names select the `sessionId` payload format. `userPromptSubmitted` and `postToolUse` indicate work. `agentStop` ends a turn. `sessionEnd` distinguishes completion, cancellation, timeout and error. A permission hook can fire before automatic approval, so Swarmbell does not treat it as a question.

Swarmbell separates a child from its parent only when `agentId` is present. A `subagentStart` with just a role name cannot identify concurrent children. A subsequent tool event with an ID can identify one. `subagentStop` finishes only the named child. Some built-in agents omit these events.

## Factory Droid

[Droid hook reference](https://docs.factory.com/harness/hooks) · [Droid CLI v1.33.0 changelog](https://docs.factory.com/changelog/release-notes)

The standalone `~/.factory/hooks.json` has event names at its root. A normal `SessionStart` can mean an idle session opening. A startup with a distinct `calling_session_id` indicates a child, whose own `session_id` tracks its work. `UserPromptSubmit`, `PreToolUse` and `PostToolUse` indicate work. `Notification` distinguishes permission requests and structured input dialogs from idle reminders. `Stop`, `SubagentStop` and `SessionEnd` end activity. Swarmbell ignores legacy child stops that lack a caller ID because those events may refer to the parent.

## Windsurf Cascade

[Windsurf Cascade hook reference](https://docs.windsurf.com/de/windsurf/cascade/hooks) · [Current Devin Local documentation](https://docs.devin.ai/desktop/devin-local/customizations)

These events target the Cascade format in `~/.codeium/windsurf/hooks.json`. The `hooks` object maps each event to commands. Swarmbell follows the conversation’s `trajectory_id` across turns. `pre_user_prompt`, `pre_run_command` and `pre_write_code` indicate work. `post_cascade_response` indicates completion and can arrive asynchronously. There is no reliable child or approval signal in these events. Devin Local uses a different configuration and lifecycle protocol.
