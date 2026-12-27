# Magpie Remote

A native iPhone and iPad control panel for **your existing Magpie server**. Check whether the provider pool is healthy, see what counted toward usage, read a session, or change a route without opening the desktop console. The proxy and its provider credentials stay on the host. This project does not run providers or a background proxy on iOS.

## Open it

1. On a Mac with **Xcode 16 or newer**, open `MagpieRemote.xcodeproj`. Select the **MagpieRemote** scheme and an iPhone or iPad simulator running iOS 17 or later.
2. Press **⌘R**. There are no third-party app packages, generated source steps, or API credentials to configure at build time.
3. On a physical device, select your own team in **Signing & Capabilities**, change the bundle identifier if required, and select the device before running. This repository is source, not a signed IPA or TestFlight build.

## Connect to your server

Open the Web Console for your Magpie instance first. In the app, add its **Web base address**, including the port or reverse-proxy path if applicable. Enter its **Web Key**, not a provider API key and not the OpenAI-compatible gateway token. The app requires a Web Key for a remote console unless you deliberately opt in to independent access control on a private HTTPS endpoint. Local loopback development can be keyless when explicitly permitted. It validates the shape of Magpie state before saving a connection. If a saved server is temporarily offline at launch, the app retries in the foreground with backoff up to 30 seconds until it connects, you stop it, or you edit/choose another server (never auto-retrying sign-in, TLS, address, or Keychain errors).

For a phone or tablet, use a reachable **HTTPS** URL with a certificate trusted by the device, for example your existing private HTTPS/VPN endpoint. The phone's `localhost` is the phone, not your Mac. Plain HTTP is deliberately restricted to exact loopback names/addresses for local testing. Do not expose a keyless administrative console to the public internet to connect this app.

## Inside

| Screen | What you can do |
| --- | --- |
| Overview | Compare token, request, cost and cache-read totals for today, 7 days and 30 days; see tokens per hour or day and what routing groups saved in 30 days; review gateway-only request, error, token and estimated cost totals, reported connection/reading status and incomplete-data warnings; open provider quotas (plan, why a provider could not be read, expiring credit, last check-in) and the matching ledger. |
| Routing | Recent requests as moving threads from each client through Magpie to each provider, the path from client through Magpie to the account that answered, with duration, tokens and cost, failed attempts in order, unused candidates folded into one row, a compact history with details on tap, stale/partial indicators, and a separate configured-groups view. |
| Usage | Page through the request ledger, choose gateway-only or all sources, filter to failures, and open individual records with plain-text failure reasons, retry counts, hand-off state, and Magpie check indicators. Missing metrics stay missing, and partial/stale readings are labeled. |
| Sessions | Search loaded titles/agents, load older sessions in bounded increments, and explicitly open paged user/assistant transcripts. Tool traces are not displayed. |
| Manage | Inspect providers, accounts, masked or named API keys, model catalogs (fetch lists, view 7-day speeds, and test models), routing groups (create, edit, test members, and restore versions), host agents, installed plugins (short names without host paths or origins), and discovery settings. Available actions depend on the selected item and the server. |
| Preferences | Follow system appearance or choose light/dark; control the app-switcher cover; opt in/out of device authentication; hide account names on screen; switch or forget saved connections. |

The app follows the iPhone language: Indonesian or English, with English for every other language. iOS also offers a per-app choice under **Settings → Apps → Magpie Remote → Language**. Text that comes from the server stays as the server sent it. New text needs an Indonesian entry in `Localizable.xcstrings`; the test workflow fails without one.

The original Magpie logo sits at the center of the root navigation bar, with a compact Magpie name capsule beneath it. Its tail feathers sway gently while the silhouette floats, with adaptive monochrome appearance. The motion is decorative, local, and pauses outside the active root screen or when Reduce Motion is enabled. [Artwork and attribution](docs/art/README.md).

The iPhone uses a minimal icon-only dock with three choices: Home (Overview), the Magpie mark (Routing), and More (the full left drawer). All five workspace destinations and the existing shortcut screens remain accessible. A one-time dismissible hint identifies the Routing icon for new users; at larger accessibility text sizes, labels and the drawer adapt instead of adding more dock icons. Open it with the top-left menu button or a horizontal swipe starting at the left edge of a root screen; dismiss it with the close control, swipe left, or tap outside. When open, the drawer uses an opaque left-to-right gradient that ends in pure black (dark appearance) or white (light appearance); the underlying screen is completely hidden. Shortcuts open the existing provider quota, management, preferences, and connection screens. The iPad uses a native sidebar when the window is wide enough. Native lists, bounded request pages, and short transitions keep the interface focused. Routing animates only an observed unfinished attempt while the trace is fresh. It polls the visible Live view approximately every four seconds after a successful read, backs off after failures, and pauses animation when stale or inactive. The Groups view is static configuration rather than evidence of traffic. Reduce Motion follows iOS settings.

## Privacy and boundaries

- The iOS Keychain stores saved server connection credentials for this device, not iCloud. Session cookies are kept in memory. Disconnect closes the local authenticated client first and attempts to remove its saved profile and Web Key. If deletion fails, the app reports the failure and blocks reconnection until you retry; an opaque profile UUID marker, not the key or address, is stored locally across launches. Other saved profiles remain until you forget them.
- Optional app lock uses the OS device authentication policy (Face ID, Touch ID or device passcode as available) to unlock and to turn the lock off. At cold launch nothing sensitive mounts before the first unlock; subsequent locks keep your current screen mounted underneath the opaque shield while dismissing open sheets, alerts, dialogs, keyboard focus, animations, and polling. It does not replace the Magpie Web Key or revoke server credentials. **Hide account names** masks account labels and e-mail captions in quotas and Manage (including Manage search) while keeping mutation review sheets exact. Privacy shielding also covers sensitive presentations when enabled. Session text and provider data can be sensitive. No third-party analytics, SDKs, or account registration are part of this project.
- Server operations change the real host. Review the full address (including port and mount path) and intended target in the confirmation before applying any change. When an action fails and Magpie returns a JSON `error` string, the alert includes that sanitized message alongside advice to refresh first rather than resending a mutation.
- This is an independently written remote client, not a fork or an official Magpie release. It does not claim every feature of the desktop console or the reference iOS app. Use the host console for initial provider onboarding, plugin installation, and other unsupported administration.

## Verify

Once the source is placed in a private GitHub repository, the manual **iOS build and offline tests** workflow is available under Actions. It uses a macOS Xcode runner to build and test the shared iOS Simulator scheme without developer signing, private server credentials, or deployment. It never starts automatically. The latest result is in [QA](docs/QA.md).

Run **Product → Test (⌘U)** on a disposable iOS Simulator with no private profiles saved, or use `scripts/test-ios.sh SIMULATOR_UDID`. The included XCTest fixtures intercept requests locally; they need neither a private server nor real credentials. Full build, device, accessibility, live compatibility, and release checks are listed in [QA](docs/QA.md).

[Upstream Magpie](https://github.com/yetone/magpie) · [iOS reference](https://github.com/zxfccmm4/magpie-remote) · [Pinned Web API contract](docs/Web-API.md)
