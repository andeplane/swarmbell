# Install Swarmbell for Mac

The Mac app is free. It requires macOS 13 or newer.
The universal download supports Apple silicon and Intel Macs. Get it from
[swarmbell.ai](https://swarmbell.ai) or the [GitHub release](https://github.com/andeplane/swarmbell/releases).

1. Unzip the download and move `Swarmbell.app` to Applications.
2. Open Swarmbell from Applications. The app lives in the menu bar.
3. Click the bell to view agents. Control–Option–Space opens the quick switcher.
   To track Cursor, Gemini CLI, GitHub Copilot CLI, Factory Droid or Windsurf,
   install the corresponding observer in Settings and start a new session.
   See [observer setup and limitations](hook-events.md).

The build is Developer ID signed and notarized by Apple. The GitHub release
includes a SHA-256 checksum for the ZIP. You can also build from source.

## Updating Swarmbell

If you have 0.7.1 or earlier, download the latest build once to get update prompts.
Starting with 0.8.0, the Mac app checks GitHub for the latest stable release once
a day while running. A small badge appears on the menu bar bell when a newer
version is available. Source warnings take priority over the badge. The update
itself appears at the bottom of the menu and never changes your agent counts.

- **Download** opens the version-specific ZIP in your browser. Quit Swarmbell,
  unzip the download, replace the existing app in the same folder and reopen it.
  Keeping the same path preserves the links used by your installed observers.
- **Skip Version** hides the prompt until the next release. The download and
  release notes remain available in **Settings → Software updates**.
- **Check Now** works even with **Check for updates daily** turned off.

The app asks GitHub for public release information without an account. GitHub
receives ordinary network information including your IP address. The request
contains no session information, history or project data. Offline checks keep
the last known offer and retry after an hour. The app never downloads files
in the background, replaces itself or restarts your coding tools.

## Updating an existing Agent Beacon installation

Quit the older app before starting Swarmbell so only one collector runs.
Swarmbell deliberately preserves existing storage, bundle identifiers, Keychain
services and local-network transport identifiers. Your measurement history and
pairing material remain in their existing locations. The renamed command-line
helper is `swarmbell`; reinstall its Cursor observer from Settings after moving
the app so hooks point to the new absolute path. The local upgrade may retain a compatibility alias at the older app/helper path for existing read-only consumers. Do not run both app copies.

## Optional iPhone companion

The iPhone 1.0 release is pending. The Mac works on its own. If you’re testing
the [iPhone source](../apps/ios/README.md), use matching Mac and iPhone builds
on the same local network. Keep Swarmbell open on both devices.

1. On the Mac, open **Settings → iPhone companion**, enable **Share with paired
   iPhone** and choose **Pair iPhone…**. If an update requires Keychain access,
   choose **Authorize sharing…** and review the macOS prompt.
2. On iPhone, open **Connection → Scan pairing code**. Allow Local Network
   access. To skip camera access, choose **Copy pairing link** on the Mac,
   paste it under **Use a pairing link** on iPhone and tap **Pair with this Mac**.
3. Compare the six digits on both devices. Choose **Pair this iPhone** on the
   Mac only if they match. Choose **New code** if the two-minute invitation
   expires. Older Mac builds use a shared code. Update both apps for individual
   device approval.

To revoke one phone, match its **Connection → Pairing ID** to the Mac’s list
and choose **Remove…**. **Reset all pairings…** also revokes older shared
codes. **Forget this Mac** clears the phone’s saved connection.

## Feedback

Report problems in [GitHub issues](https://github.com/andeplane/swarmbell/issues).
Avoid posting private agent titles, paths, pairing codes or links, credentials
or full transcripts.
