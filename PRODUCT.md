# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

Native macOS menu bar app, read-only iPhone companion, widgets and Apple Watch.

## Stack

Swift 6 core and command-line tools, an AppKit menu bar shell, SwiftUI views and Swift Charts. SQLite stores refresh measurements locally. The iPhone app uses StoreKit for the optional purchase. Compatible builds can deliver encrypted updates through the user’s private CloudKit database.

## Users

Developers run several coding agents in parallel across tools such as Claude Code, Codex and Cursor. They need to know which runs are still working and which need their input, especially when they step away from the Mac.

## Product Purpose

Show active-agent and needs-you counts in the macOS menu bar. A global shortcut opens a searchable panel with needs-you sessions first. Return to the original conversation where the tool supports it. Track how much time agents spend working or waiting. On iPhone, follow selected runs and decide when to return to the Mac.

## Operating Context

The Mac observes existing sessions about every five seconds while awake. The iPhone shows live sessions and requests reports on the same local network while open. Widgets and Watch show dated counts. Selected runs can continue to report through iCloud on compatible builds when explicitly enabled before leaving the network.

## Capabilities and Constraints

Monitor sessions and identified subagents across [ten tools](README.md#current-source-coverage). Record each refresh and keep gaps visible in statistics. Pair locally with explicit confirmation on the Mac, allow revoking individual phones and keep remote delivery optional. The Mac encrypts limited status and recap data before sending it to iCloud. No Swarmbell account or operator-hosted relay is required.

## Launch experiment

Keep the [Mac download](https://swarmbell.ai) and [source](https://github.com/andeplane/swarmbell) free. Offer iPhone 1.0 as a free download with monitoring for one run, reports, pairing and encryption included. Test whether people running several agents will pay US$1.99 once for **Swarmbell Away** to follow a group, combine alerts, save settings and review what changed. There is no subscription. Try advertising only after the Mac download, iPhone release and purchase are publicly available. See the [store submission draft](docs/app-store.md).

## Evidence on Hand

Native Mac app and live Claude/Codex polling verified. Codex desktop observation uses a versioned private interface and remains partial. Cursor lifecycle contracts and safe setup are implemented. Attention detection and original-chat activation vary by tool. Statistics uses real collected measurements and retains uncertainty. Earlier physical iPhone testing confirmed local agents. The [companion verification notes](docs/iphone-companion.md) separate that result from iPhone 1.0 pairing, purchase and delivery checks. Willingness to pay remains unproven.

## Product Principles

- Counts must say when source coverage is incomplete.
- Distinguish a question or approval from ordinary idle state.
- Keep the original harness responsible for interaction and execution.
- Keep routine monitoring local and small.
