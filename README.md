# OTAirloom

<img src="design/otairloom-icon.png" width="128" alt="OTAirloom broadcast tower">

OTAirloom is an independent native iPhone and Apple TV client for network-connected legacy Tablo DVRs. It browses live channels and guide listings, streams live and recorded TV, groups recordings by show, and offers single-airing and series scheduling.

## Build locally

Generate the project with `xcodegen generate`, then open `OTAirloom.xcodeproj`. The iOS scheme is `TabloApp`; the tvOS scheme is `TabloTV`. In **Settings → DVR Connection**, select **Find a Tablo** to look up candidates using Tablo’s discovery service and verify them on your LAN. For offline setup, enter the DVR’s private IPv4 address and select **Connect**. To supply a build-time default, pass `TABLO_DVR_HOST=YOUR_DVR_IP` to `xcodebuild`. Leave your device-specific settings out of version control. For physical devices, use your own development team and signing settings.

The apps use the legacy DVR API over your local network. Compatibility was tested with a legacy Tablo QUAD on firmware 2.2.60.

## TestFlight deployment

OTAirloom uses one App Store Connect record for both iOS and tvOS. Both platforms use the same registered bundle ID. The registered identifier for the Chris Blazek team is `rip.whatalongstranget.OTAirloom`.

Create a GitHub Actions environment named `testflight` and restrict deployments to `main`. Set the environment variables `APP_BUNDLE_ID` and `APPLE_TEAM_ID`. Add these environment secrets using credentials from the same Apple team.

| Secret | Value |
| --- | --- |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect team API key ID and issuer ID |
| `ASC_PRIVATE_KEY_BASE64` | Base64-encoded App Store Connect team API key (`.p8`) |
| `DISTRIBUTION_CERT_BASE64`, `DISTRIBUTION_CERT_PASSWORD` | Base64-encoded Apple Distribution certificate and private key export (`.p12`) and its password |
| `IOS_APP_STORE_PROFILE_BASE64`, `TVOS_APP_STORE_PROFILE_BASE64` | Base64-encoded App Store distribution profiles for each platform and the shared bundle ID |

Run **Actions → OTAirloom TestFlight → Run workflow** on `main` and enter the marketing version. The workflow archives and uploads both platforms with the same build number and clears the build-time DVR address. Once Apple processes the builds, assign each one to your internal testers in TestFlight.

## Commercial review experiment

The optional [Docker service](commercial-backend/README.md) analyzes finished recordings and saves candidate break timestamps for review. It leaves the original recording on the DVR and has no mount for DVR storage.
