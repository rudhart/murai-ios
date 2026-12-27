<div align="center">

<img src="docs/screenshots/icon.png" width="96" height="96" alt="">

# Murai

**An unofficial iPhone and iPad remote for [Magpie](https://github.com/yetone/magpie)**

Native SwiftUI · iOS 17+ · no third-party packages · English and Indonesian

<img src="docs/screenshots/overview.png" width="32%" alt="Overview with token, request and cost totals">
<img src="docs/screenshots/routing.png" width="32%" alt="Routing in dark mode, with moving threads from clients to providers">
<img src="docs/screenshots/providers.png" width="32%" alt="Provider list with logos">
<img src="docs/screenshots/provider-models.png" width="32%" alt="Model catalog with test buttons and weekly speed">
<img src="docs/screenshots/group-editor.png" width="32%" alt="Editing a routing group">
<img src="docs/screenshots/usage.png" width="32%" alt="Usage ledger with a failed request">

</div>

[Magpie](https://usemagpie.ai) pools your AI plans and API keys on your own machine and hands them to your agents. Murai lets you watch and control that server from your phone. The gateway and your provider credentials stay on the server; nothing runs in the background on iOS.

*Murai* is the Indonesian name of the magpie-robin. The people and models in the screenshots are made up.

## What it does

| Screen | |
| --- | --- |
| **Overview** | Tokens, requests, cost and cache reads for today, 7 days and 30 days, a token chart, what routing groups saved in 30 days, the most active models, and provider quotas with plan, expiring credit and last check-in. |
| **Routing** | Recent requests as moving threads from each client through Magpie to each provider. The request card is **live**: it shows which app asked, through which key and computer, and every provider and model the request tried or could go to next, sends **blue dots** out to the one in use and brings **red dots** back with the answer, and says why a conversation stayed or moved. Failed attempts, retries, duration, tokens and cost are one tap away. |
| **Usage** | The full request ledger, with filters for failures and source, and a plain-text reason for each failure. |
| **Sessions** | Read recorded agent conversations and filter the loaded ones by title or agent. |
| **Manage** | Turn providers, accounts, keys, agents and plugins on or off. Fetch a provider's model list, test one model or all of them, and see how long each took to answer. Create, edit, test and restore routing groups. |
| **Preferences** | Light, dark or system appearance, Face ID lock, hidden account names, and several saved servers. |

It follows the iPhone's language and stops all motion when Reduce Motion is on. It does not cover everything the web console does: adding providers, signing in to accounts and installing plugins still happen on the server.

## Install

There is no App Store or TestFlight version. Either way, you sign it yourself.

**Ready-made IPA:** download it from [Releases](https://github.com/rudhart/murai-ios/releases/latest) and install it with a sideloading tool such as AltStore, SideStore or iloader. The file is unsigned, so it will not install by tapping it. With a free Apple ID, the app has to be signed again every 7 days.

**With Xcode 16 or newer:** open `MagpieRemote.xcodeproj`, choose your team under **Signing & Capabilities**, change the bundle identifier if Xcode asks, and press **⌘R**.

To build the IPA yourself without a Mac, fork this repository and run **Actions → Build unsigned IPA**.

## Connect

1. Open the web console of your Magpie server and copy its **Web Key**. This is not a provider key or the gateway token.
2. In Murai, enter the **web address**, including the port or path, and the Web Key.

A phone needs an **HTTPS** address with a certificate it trusts, for example through a VPN or your own reverse proxy. Plain HTTP only works for `localhost`, which on a phone means the phone itself. Do not put a console without a key on the public internet.

Murai was written against Magpie **v0.1.6530**. Magpie's web API is internal and can change between versions; the calls used are listed in [docs/Web-API.md](docs/Web-API.md).

## Privacy and safety

- Web Keys are kept in the iOS Keychain on this device only, never in iCloud. Session cookies stay in memory.
- No analytics, no ads, no account, no third-party SDKs. The app talks only to the server you enter.
- Changes in **Manage** affect your real server. Each one shows the exact server and target before it is sent.

## Development

Text needs an Indonesian entry in `MagpieRemote/Localizable.xcstrings`; the test workflow fails without one. Tests use local fixtures, never a real server:

```bash
./scripts/test-ios.sh SIMULATOR_UDID
```

What has been tested, and what still needs a check on a real device, is in [docs/QA.md](docs/QA.md).

## Credits

- **[Magpie](https://github.com/yetone/magpie)** by [yetone](https://github.com/yetone) and its contributors: the server this app exists for. The bird logo is Magpie's own artwork, used and animated under its [MIT license](docs/art/MAGPIE-LICENSE.txt). [Artwork details](docs/art/README.md).
- **[magpie-remote](https://github.com/zxfccmm4/magpie-remote)** by [zxfccmm4](https://github.com/zxfccmm4): another iOS client for Magpie, used as a product reference. The code here was written independently.

Murai is an independent project. It is not made, endorsed or supported by the Magpie project. Provider names and logos belong to their owners; the app loads them from your own Magpie server and does not ship them.

## License

[MIT](LICENSE)
