# Swarmbell for iPhone

The iOS 17+ companion reads sessions and statistics from the free Swarmbell
Mac app. The Mac collects activity and opens conversations. Answer requests in
the original coding tool. This guide describes the 1.0 source while the
[App Store release](../../docs/app-store.md) is pending.

## Connect and review activity

Follow the [pairing instructions](../../docs/install.md#optional-iphone-companion)
on the same local network. Both devices store the approved credential in
Keychain. Keep invitations private. The phone reconnects in the foreground,
marks stale data and withholds live counts after 15 seconds without an update.

- **Agents** lists sessions needing input first, plus source coverage and
  details. **Agents → Offline reports** works without a Mac connection. Open a
  Swarmbell JSON file up to 4 MiB or choose **Explore a fictional week**.
  Neither feeds live counts. To create a file, use **Save week to Files** after
  receiving a weekly report, or run `swarmbell --stats --days 7 > week.json`
  on the Mac and transfer it privately. The phone export includes dates,
  summary figures and weekday totals. The CLI report can contain more detail.
- **Statistics** reads the Mac’s history over encrypted local transport.
  Current Macs support custom ranges up to 366 days, harness filters and
  comparisons. Older versions can supply week and month reports.

## Monitor a run

In **Away**, select a current run and choose how long to watch it (1–24 hours).
Set an alert delay and choose whether to get an alert when every selected turn ends.
Activity-only sources can’t detect requests for input. An ended turn can
include a failure or a stop. **Stop monitoring** clears the recap and leaves
the agents running.

One run is free. **Away → Swarmbell Away** offers a one-time unlock for up to
32 runs together, grouped alerts, saved duration and alert settings, and a
recap of requests, resumptions and ended turns. The planned US price is $1.99.
The app displays the local StoreKit price and includes **Restore Purchases**.

Local monitoring gives in-app feedback while the phone app stays open on the
Mac’s network. To test delivery away from home, use iCloud-enabled builds and
the same iCloud account on both devices. Pair using a fresh invitation, enable
**Allow Away via iCloud** in Mac Settings, then choose **Deliver using iCloud**
on iPhone. Try **Send test alert** and check for the notification. Tap
**Start monitoring** while both devices are still on the local network.
Keep the Mac awake and Swarmbell running. The alert
is generic. Open Away for the latest encrypted update. Timing depends on
iCloud and notification settings.

## Build and test

Generate the Xcode project with XcodeGen from this directory.

```sh
xcodegen generate
xcodebuild -project Swarmbell.xcodeproj -scheme Swarmbell \
  -destination 'generic/platform=iOS' -derivedDataPath ../../work/ios-device \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates build
```

The bundle identifier remains `dev.andeplane.AgentBeacon` for upgrade continuity.
The checked-in project leaves the team unset. Use a team authorized for the
bundle IDs, App Group and capabilities, or configure your own identifiers.
The default phone target uses `SwarmbellAway.entitlements` and needs CloudKit,
`iCloud.dev.andeplane.Swarmbell` and push notifications. For a local-only
phone build, pass both `SWARMBELL_PHONE_ENTITLEMENTS=Swarmbell.entitlements`
and `SWARMBELL_AWAY_CONTAINER=` to xcodebuild. App Groups still apply.
For a production iCloud-enabled Mac build, supply a matching Developer ID
Application identity in `SWARMBELL_SIGNING_IDENTITY` and the profile path in
`SWARMBELL_AWAY_PROFILE` to [build-app.sh](../../scripts/build-app.sh). Without
that profile the script builds a Mac app with local sharing only.

Use the **SwarmbellLocalStore** scheme for the bundled `Swarmbell.storekit`
catalog and **Swarmbell** for the actual storefront or sandbox. The local
catalog cannot verify App Store availability. Verify installation, two-device
pairing, sandbox purchases and off-network notifications separately. See
[protocol and validation](../../docs/iphone-companion.md).

## Widgets and Apple Watch

The project also builds `SwarmbellWidgets`, `SwarmbellWatch` and
`SwarmbellWatchWidgets`. They share only validated aggregate counts through
`group.dev.andeplane.swarmbell`. Pairing secrets remain in the phone Keychain.
Register all four bundle IDs and the App Group on your own development team,
then generate development profiles with App Groups enabled. Do not reuse
another product's App Group or provisioning profile.

Home Screen widgets support small and medium layouts. Lock Screen widgets and
Watch complications support circular, rectangular and inline layouts. After
installing, open the iPhone app to connect to your Mac, then add Swarmbell using
the system widget gallery or the watch-face complication picker. Apps cannot
silently add widgets or choose your watch face.

The Watch receives counts through WatchConnectivity from the phone. Context
updates coalesce while devices are apart. Delivery and complication refreshes
follow Apple's budgets. Both widgets and complications explicitly show last-known
counts. Missing data shows dashes. Forgetting a Mac
clears the phone cache and queues a clearing update for the Watch. All companion
surfaces are read-only.

See [shared schema and refresh behavior](../Shared/README.md).

For an existing manual provisioning setup, the generated targets also accept
`SWARMBELL_PHONE_PROFILE`, `SWARMBELL_WIDGET_PROFILE`, `SWARMBELL_WATCH_PROFILE`
and `SWARMBELL_COMPLICATION_PROFILE`. Pass your own profile names or UUIDs along
with `CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=YOUR_TEAM_ID`. These values are
local build inputs. Provisioning profiles and device identifiers are not shipped
in the repository.
