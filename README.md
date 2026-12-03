# TowerTap

<img src="design/towertap-icon.png" width="128" alt="TowerTap broadcast tower">

TowerTap is an independent native iPhone and Apple TV client for network-connected legacy Tablo DVRs. It browses live channels and guide listings, streams live and recorded TV, groups recordings by show, and offers single-airing and series scheduling.

## Build locally

Generate the project with `xcodegen generate`, then open `TowerTap.xcodeproj`. The iOS scheme is `TabloApp`; the tvOS scheme is `TabloTV`. Enter the DVR’s private IPv4 address in the app’s **Settings → DVR Connection** and select **Connect**. To supply a build-time default, pass `TABLO_DVR_HOST=YOUR_DVR_IP` to `xcodebuild`. Leave your device-specific settings out of version control. For physical devices, use your own development team and signing settings.

The apps use the legacy DVR API over your local network. Compatibility was tested with a legacy Tablo QUAD on firmware 2.2.60.

## Commercial review experiment

The optional [Docker service](commercial-backend/README.md) analyzes finished recordings and saves candidate break timestamps for review. It leaves the original recording on the DVR and has no mount for DVR storage.
