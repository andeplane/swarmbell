# Watching for harness changes

[Harness compatibility](https://github.com/andeplane/swarmbell/actions/workflows/harness-compatibility.yml) runs every Monday at 05:23 UTC on the default branch. Use **Run workflow** for an immediate check. A failing check does not change a release, install hooks on a developer Mac or update the app.

The Linux job builds an image from [the package list](../compatibility/harnesses.json) with the latest published npm versions. It starts real CLI processes against a loopback HTTP server with fixed responses. Docker disables external networking for the entire run. Each CLI uses a new home and a project with a synthetic prompt. The container runs as a non-root user with no host mounts, developer credentials or signing material.

The macOS job runs the Swift test suite and replays the Linux captures through Swarmbell’s own providers. It compares the active and finished states for the same session at the times of capture, so the normal three-minute expiry still applies. The jobs run independently enough to show results for the other harnesses if a single CLI breaks.

## What each check exercises

| Harness | Evidence checked by the workflow |
| --- | --- |
| [Codex](https://developers.openai.com/codex/config-reference/) | A real CLI turn, its SQLite index and JSONL lifecycle records. This tests the local estimate, excluding the Mac desktop IPC connection. |
| [Grok Build](https://docs.grok.com/build/settings/reference) | Upstream [event schema](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-session-events/src/types.rs), CLI session event logs and summary metadata. |
| [Pi](https://docs.pi.dev/latest/cli) | A second turn in a real local session after Pi has flushed its first answer. |
| [OpenCode](https://opencode.ai/docs/providers/) | The real session database while a turn is running and after it finishes. SQLite backups include pending WAL writes. |
| [Gemini CLI](https://geminicli.com/docs/hooks/reference/) | Command hooks at the start and end of a turn using the [custom endpoint setting](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/configuration.md). |
| [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/use-hooks) | Prompt and completion hooks from a turn with a [local provider](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference). |
| Claude Code | Decode the real output of `claude agents --json --all`. The empty-home result may contain no agents. |
| [Factory Droid](https://docs.factory.com/droid-exec/ci-and-locked-down-environments) | CLI version and presence of `exec`. Authenticated turns require credentials, so hooks have Swift fixture coverage only. |
| Cursor and Windsurf | Swift fixtures only. The Docker report marks both editor sessions as untested. |

A successful Docker probe means the expected files or CLI output were produced. Check the macOS job for actual detection. This workflow does not cover all permission prompts, child agents, GUI navigation or vendor authentication. Test release candidates on a Mac with the applicable harnesses installed.

## Reproduce locally

Run these commands from the repository root on a Docker host. The capture destination must be new. Package downloads and the Grok schema refresh during image construction. For local debugging only, set `SWARMBELL_REUSE_PROBE_CACHE=1` to allow reuse of existing layers.

```sh
compatibility/run.sh "$PWD/work/captures"
cat work/captures/report.json
```

On a Mac with Swift 6, use a fresh copy of the capture directory or the extracted `harness-captures` artifact. The relocation step rewrites only absolute Codex session paths in the copied test database. Never point it at personal session data.

```sh
export SWARMBELL_COMPAT_DIR="$PWD/work/captures"
python3 compatibility/rebase.py "$SWARMBELL_COMPAT_DIR"
swift test --filter Compatibility
```

For a failure, compare the package versions in the workflow summary with the preceding successful run. Check the recorded CLI failure or missing event before changing any decoder. If capture succeeded and replay failed, reproduce against the artifact, add a minimal regression fixture and rerun both jobs. The workflow retains only test captures and its JSON reports for seven days.
