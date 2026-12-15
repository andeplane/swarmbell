# Swarmbell for iPhone · 1.0

Submission draft for the US English storefront. The Mac download remains free. The iPhone download is free with one optional, non-consumable purchase. The figures below describe the offer to configure in App Store Connect. They do not confirm a live product or submission.

## App Store Connect

| Field | Value |
| --- | --- |
| App | Swarmbell |
| Subtitle | Track coding agents on Mac |
| Bundle ID | `dev.andeplane.AgentBeacon` |
| Category | Developer Tools |
| Price | Free |
| Marketing URL | https://swarmbell.ai/ |
| App Store Connect support URL | https://github.com/andeplane/swarmbell/issues |
| In-app support page | https://swarmbell.ai/support.html |
| Privacy policy URL | https://swarmbell.ai/privacy.html |
| Keywords | `monitor,developer,automation,workflow,programming,terminal,notifications,activity,parallel,widgets` |

### Promotional text

```text
Leave your Mac running and follow a coding task from your iPhone. Watch one run for free or unlock Swarmbell Away to follow several together.
```

### Description

```text
Which coding agents are still working? Which ones need you? Swarmbell brings your Mac’s running sessions together on iPhone so you can decide when to check back.

Follow your work
• Pair your iPhone with the free Swarmbell Mac app on the same local network.
• Find sessions by project, see requests for input first and check which tools report them.
• Compare working time and waiting time across days. Gaps show when the Mac couldn’t observe activity.
• Check the last recorded counts on your Home Screen, Lock Screen or Apple Watch.

Step away
Choose one run to monitor for free. On supported tools, an alert delay lets you handle short waits without a buzz. If you enable iCloud delivery, an optional notification lets you know there’s an update. Open Swarmbell for details. Answer questions and approve requests in the original coding tool.

Swarmbell Away is an optional one-time purchase. Follow several runs together, group alerts, save monitoring settings and see how many runs needed you, resumed or ended. There’s no subscription.

Explore reports offline
Open a saved Swarmbell JSON report in Files or explore a fictional week in the app. Compare weekdays and see how much active time agents spent waiting. No Mac connection is needed for offline reports.

Requirements
Live monitoring needs a Mac running Swarmbell and a supported coding tool. Keep the Mac awake. Local live views require the iPhone app to be open on the same network. Set up remote delivery nearby first. It requires compatible Swarmbell builds and the same iCloud account on both devices. Updates are encrypted before upload. Notification timing varies. Some tools show activity estimates and cannot report requests for input.
```

## In-App Purchase

| Field | Value |
| --- | --- |
| Reference name | Swarmbell Away |
| Product ID | `dev.andeplane.AgentBeacon.away` |
| Type | Non-consumable |
| US base price | $1.99 once |
| Display name | Swarmbell Away |
| Description | Group runs and alerts, then review a recap. |

Keep the price out of localized copy. The purchase sheet uses the storefront’s price. Attach the first non-consumable to the **same draft submission** as iPhone 1.0. Upload a separate private review screenshot of the offer with the product and purchase control visible. See [Apple’s purchase fields](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-information/) and [first submission instructions](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/).

### App Review notes

```text
Swarmbell is a read-only monitor. No Swarmbell account or sign-in is required. The QR code establishes trust with a nearby Mac. It grants no paid features. The app cannot run commands, respond to prompts or approve work.

1. On iPhone, open Agents > Offline reports and choose Explore a fictional week. Change Chart and Inspect to compare working and waiting time by weekday. The example is labeled Fictional data and stays separate from the live dashboard. Select “Open a JSON report” to read a Swarmbell report from Files.
2. To review the purchase, open Away > Swarmbell Away. Choose Unlock and complete the sandbox purchase. Restore Purchases is on the same offer screen. Following one run remains free.
3. For live sessions, download the free Mac app from https://swarmbell.ai/ on a Mac running macOS 13 or later. Use a supported coding tool with active sessions. Put the Mac and iPhone on the same local network. Open the Mac menu bar bell, then Settings > iPhone companion. Enable Share with paired iPhone and choose Pair iPhone.
4. On iPhone, open Connection > Scan pairing code. Allow Local Network and Camera, or skip the camera by selecting Copy pairing link on Mac and Use a pairing link on iPhone. If the six digits on both devices match, choose Pair this iPhone on Mac. Invitations expire after two minutes. Check Agents and Statistics on iPhone.
5. In Away, select an active run and start monitoring. Selecting multiple runs requires the one-time unlock. The Mac must remain awake with Swarmbell running. Availability of input requests depends on the coding tool. Activity-only sources cannot trigger an input alert.
6. Optional iCloud delivery requires both devices to use the same iCloud account. While on the same local network, turn on Settings > Away > Allow Away via iCloud on the Mac. On iPhone, before starting a watch, select a run under Away and enable Deliver using iCloud. Tap Send test alert and allow notifications to verify delivery. The Mac encrypts limited status data before uploading it to the user’s private CloudKit database. Notifications are optional. The iPhone shows details after opening. Apple Watch and widgets show cached counts with an observation time.
```

### In-App Purchase review notes

```text
On iPhone, open Away > Swarmbell Away. The offer explains the one-time purchase and includes Restore Purchases. Select Unlock to test in the sandbox. The purchase lets you monitor several runs together, group alerts, save settings and view a recap. A single run remains free. Pairing and encryption are free. There is no subscription or separate purchase on Mac or Apple Watch.
```

## Release checks

The [iPhone review workflow](../.github/workflows/review-iphone.yml) captures the medium iPhone display on pushes. Choose `iPhone-17-Pro-Max` in Run workflow for the large display. Download the `iphone-review` artifact from each run. Use the sixth image only for private purchase review because it includes a test price.

- Check the existing app record, next build number, rights holder, age rating, territories, seller details and private App Review contact in App Store Connect. Keep personal details and credentials out of the repository. Confirm the account holder’s [Paid Apps Agreement](https://developer.apple.com/help/app-store-connect/manage-agreements/sign-and-update-agreements/), tax and banking status.
- Publish the [support](../website/support.html) and [privacy](../website/privacy.html) pages and check both HTTPS URLs from outside the development environment. The store support URL and the contact link on the in-app support page both route to public GitHub issues. Verify an approved, monitored public contact and include any direct contact details required by [Apple’s support URL instructions](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) and local rules before submission. Confirm the in-app privacy link is easy to find per [§5.1.1](https://developer.apple.com/app-store/review/guidelines/#privacy).
- Verify the final build’s [app privacy answers](https://developer.apple.com/app-store/app-privacy-details/), privacy manifests and [export compliance](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/). Check what the developer or partners can access beyond immediate requests. Distinguish local and private encrypted data, Apple’s own processing, support reports, and any diagnostics. Reassess on changes to telemetry or delivery.
- Exercise a fresh install, an upgrade, offline import, permission denial, pairing, per-phone removal, a single monitored run and the paid group flow. Verify live pricing, purchase, cancellation, pending approval, restore and revocation in Apple’s sandbox with the real product record. A local StoreKit catalog tests UI only.
- For iCloud delivery, verify the signed Mac download, a signed iPhone build, the production CloudKit schema and an alert on a locked iPhone off Wi-Fi. Test data expiry, interrupted coverage, an offline Mac and cleanup. Confirm paid features remain useful with notifications disabled. Remove unsupported promises from the listing and review notes if the shipped build differs.
- Capture the actual app in use with fictional or sanitized sessions. Include a medium Dynamic Island iPhone image (1206 × 2622 or 1179 × 2556 portrait), a large iPhone image (for example 1320 × 2868) and an Apple Watch image (for example 416 × 496). Show Agents, Statistics, an offline report, and a clearly identified paid feature if included. Exclude real QR codes, links, project names, secrets and personal data. Use [Apple’s current screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) and [§2.3](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata).
- Walk through the reviewer instructions on the exact release build. Supply working review resources for any hardware-dependent features, including the matching signed Mac download and a sanitized walkthrough of both devices if needed. Confirm the offer can be found and reviewed without an existing purchase.
- Verify the public store listing, Mac download and purchase availability before adding a live App Store link or starting advertising.
