# Release RamRaider on the Mac App Store

The Mac App Store build is an Apple Silicon menu bar utility for macOS 14 and later. It shows memory headroom, pressure, swap, alerts, and loaded models reported by Ollama or LM Studio when their local APIs are available. Ollama provides model memory sizes. LM Studio can report loaded model names with memory size shown as unknown. App Sandbox limits process inspection, so the store build omits Top Apps, process-based model discovery, and MCP. Use this edition for App Store screenshots, release notes, and review.

## Build in DevGlow

Use the RamRaider entries pointing to this checkout.

| Action | Terminal equivalent | Output |
| --- | --- | --- |
| RamRaider 1 — Check Mac App Store Build | `/bin/bash scripts/mac-app-store.sh check` | Unit tests, sandboxed ad-hoc archive, live memory smoke test |
| RamRaider 2 — Build Signed Mac App Store Package | `/bin/bash scripts/mac-app-store.sh package` | Signed archive and locally verified App Store installer package |

DevGlow prints the per-run folder under `build/app-store/`. The package action reveals the verified installer in Finder. Each run has its own folder, so you can keep or compare earlier outputs. Neither action uploads a build, changes a version, or installs an app.

## Set up signing once

1. In Xcode, sign in under **Settings → Accounts** with the Apple Developer Program account that will sell the app. In **Certificates, Identifiers & Profiles**, set up the explicit bundle ID `app.ramraider.RamRaider` for that team. Create the matching macOS app record in App Store Connect.
2. In Xcode, select the **RamRaiderStore** scheme and its target. Set up automatic signing for your team. If the terminal build lacks a profile or certificate, archive and export once in Xcode Organizer to complete signing setup. Select **App Store Connect → Export** for a local package. A Developer ID certificate is for direct distribution. The App Store export needs App Store distribution signing and installer signing.
3. Put your 10-character Apple Developer Team ID on one line in `build/app-store/team-id`, or set `RAMRAIDER_APP_STORE_TEAM_ID` in your shell. The file is ignored by Git. The package action uses the team from that input, so it works from DevGlow without inheriting your terminal environment.
4. The first store version is `1.0.0 (1)`. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` on the `RamRaiderStore` target in `project.yml`. Increase the build number for each upload and run `xcodegen generate` after editing the source project specification. Commit both the spec and generated project.

[Apple’s distribution preparation guide](https://developer.apple.com/documentation/Xcode/preparing-your-app-for-distribution)

## Sell the first release

1. In **App Store Connect → Business**, the Account Holder accepts the Paid Apps Agreement and completes banking and tax information. In the app record, choose your price and availability.
2. Run both DevGlow actions. Upload the verified package with Apple’s Transporter or upload the equivalent archive through Xcode Organizer.
3. Install the processed build through TestFlight. Check the menu bar item, popover, Settings and alerts. Test with Ollama and LM Studio running, and with neither running. Try launch at login on an installed copy and verify behavior after signing back in.
4. Add screenshots from the store build, a description, support and privacy policy URLs, app privacy answers, and review notes. Include where to find the menu bar item and explain that the local model servers are optional. Select the processed build, choose manual release if you want to control the launch date, and submit to App Review.

[App Store Connect workflow](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-workflow) · [Apple App Review guidelines](https://developer.apple.com/app-store/review/guidelines/)
