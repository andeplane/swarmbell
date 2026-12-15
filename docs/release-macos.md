# Release Swarmbell for macOS

Push a version tag such as `v0.5.2` on a commit already on `main`. Match the tag to
`CFBundleShortVersionString` in `scripts/build-app.sh` and increment
`CFBundleVersion`. To publish an existing tag, dispatch **Release macOS app**
from the `main` branch with that tag. Select **Build, sign, notarize, and verify
without publishing** to test credentials against any existing release tag.
If GitHub cannot assign an Apple silicon runner, dispatch the same tag from
`main` with **Use an Intel Mac runner** selected. Both hosts produce the same
universal package and run the same signing and verification steps.

The workflow builds the app and its bundled CLI for Apple silicon and Intel,
signs them with Developer ID, submits the ZIP for notarization, and staples
Apple's ticket. It checks the extracted ZIP before publishing the release and
its SHA-256 checksum. The website uses GitHub's latest-release download URL, so
shipping a newer Mac version updates the download without a separate site
deployment. An existing public release is left as published.

## GitHub Actions configuration

Use the `macos-release` environment. Configure these environment secrets.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | Base64-encoded, password-protected PKCS#12 containing the Developer ID Application certificate and its private key |
| `DEVELOPER_ID_P12_PASSWORD` | Password for the PKCS#12 |
| `APPLE_NOTARY_KEY` | Contents of an App Store Connect team API key (`.p8`) with the Developer role |
| `SWARMBELL_AWAY_PROFILE_BASE64` | Base64 of the Developer ID provisioning profile for `local.agentbeacon.mac` with production CloudKit for `iCloud.dev.andeplane.Swarmbell`. Required for iCloud delivery. |

Before publishing a build with Away delivery, verify the production CloudKit
schema and check that the build log confirms the production profile. A download
without the profile supports local sharing only. Never commit a provisioning
profile. For a local signed build, set `SWARMBELL_AWAY_PROFILE` to the file path
and `SWARMBELL_SIGNING_IDENTITY` to the matching certificate fingerprint.

Set the environment variables `DEVELOPER_ID_SHA1` to the certificate's SHA-1
fingerprint and `APPLE_NOTARY_KEY_ID` and `APPLE_NOTARY_ISSUER` to the App Store
Connect key ID and issuer ID. Limit the environment to `main` and version tags.

For a failed notarization, check the Actions run for the Apple submission ID
and diagnostic log. To retry an unpublished release, rerun the workflow for the
same tag. GitHub draft releases remain private until both verified assets have
uploaded.

## Mac update prompts

Swarmbell 0.8.0 and newer check the public GitHub Releases API for this
repository. The release must be the latest stable release, use a numeric
`vMAJOR.MINOR.PATCH` tag and include an uploaded, nonempty
`Swarmbell-macOS-universal.zip`. Publish only after verifying the signed
archive. Keep the tag in sync with `CFBundleShortVersionString` and the
version in `CodexProvider.swift`. The app constructs download and release
notes links from the validated version. No appcast, additional signing key
or website deployment is required for subsequent updates.
