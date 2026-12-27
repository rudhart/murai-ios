# Verification

## What is and isn't verified

The project was assembled in Linux, without Apple's SDK, Xcode, or a device. Builds and simulator tests run on GitHub Actions. No signing result, TestFlight link or on-device performance number is implied. The checked-in Xcode project has an app and a hosted unit-test target in the shared MagpieRemote scheme. Source validation is not a substitute for a build.

App and hosted-test targets are at **build number 13** (`CURRENT_PROJECT_VERSION = 13`). On 2026-12-27 commit `c985a7d` built an unsigned IPA (Actions run 52061712535), and commit `e4cdaff`, which only changes a test time limit, passed all 112 tests on an iOS simulator in English, the screenshot tests again in Indonesian, and the check that every text has an Indonesian translation (run 52061982822). Behavior on a physical iPhone has not been verified. Server interactions were compared with the upstream handlers named in [Web-API.md](Web-API.md). No personal credentials or running production gateway were used.

## V8 release gate: manual GitHub Actions

The checked-in `.github/workflows/ios-check.yml` is intentionally manual only. In a GitHub repository with Actions enabled:

1. Open **Actions → iOS build and offline tests → Run workflow** on the intended branch. GitHub must first discover the workflow on the default branch.
2. The GitHub-hosted macOS 26 image supplies Xcode; the job requires Xcode 16 or newer, selects an installed and available iPhone/iOS 17+ simulator using its UDID, and runs the shared `MagpieRemote` Debug scheme's `test` action. The simulator build disables signing and uses no Magpie server credentials.
3. Inspect the job outcome and, when available, download its diagnostics artifact (Xcode version, selected simulator, build/test log and zipped `.xcresult`, retained for 14 days subject to repository policy). A failure must be fixed before release; do not treat a syntax check or an artifact upload as passing tests.

The workflow grants only repository contents read access, does not persist checkout credentials, uses pinned official actions and never publishes, signs, distributes, deploys or changes a Magpie server. Private repositories may have billed runner minutes. The manual trigger lets the owner decide when to run it.

## Simulator build and offline tests

1. With Xcode selected on macOS, run `xcodebuild -list -project MagpieRemote.xcodeproj`.
2. Run `xcrun simctl list devices available` and copy the identifier of an iOS 17+ Simulator.
3. Run `./scripts/test-ios.sh SIMULATOR_UDID` or select the same destination in Xcode and choose **Product → Test**. Use a disposable simulator without any real saved Magpie profile; the hosted app can attempt its normal restore at startup.
4. Exercise both iPhone and iPad layouts. A simulator passing is not a substitute for testing the iPhone’s route and TLS trust to the actual host.

The source includes hosted XCTest suites (`MagpieContractTests`, `RoutingModelsTests`, `ManageCatalogTests`, `ConnectionSecurityTests`, `ModelTestTests`, `ProviderIconTests`, `RoutingMotionTests`, and `ScreenshotTests`). They passed for build 13 on the simulator. The network tests use local URLProtocol fixtures, not a live Magpie server. They cover JSON and missing fields, HTTPS restrictions, sign-in cookie propagation, disconnected calls, invalid endpoint paths, unexpected HTML, non-2xx JSON error sanitization (with 401 unchanged and connection-form errors free of raw server text), `patient` POST and `/api/model-speeds` session handling, model test projection/request bodies/cancellation, millisecond/result/batch/weekly-speed formatting, `Fetch models` commands and outcome summaries, provider model exposed/context/`modelTest` projection, ledger failure/retry/probe explanations, plugin short names, guarded masked API key labels, Manage account masking/search, startup auto-reconnect backoff/pause/stop, and app-lock disable authentication. The routing projection fixtures use synthetic JSON (not live-account data) to verify available/idle vs. unavailable, actual vs. planned attempts, 429 fallback, ambiguous account matches, canceled and waiting requests, unknown quota, and static group/member order.

## Targeted build 12 and 13 checklist (not yet checked by hand)

- [ ] Scroll every page to its end: the last row must stop above the dock, also with the keyboard open and in landscape.
- [ ] Compare provider logos in Manage and Quotas with the web console, in light and dark.
- [ ] Watch the request card during real traffic: blue dots go out, red dots come back, a failed or canceled request gets no red dots, and the same request does not replay on every poll. With Reduce Motion on it stays still.
- [ ] Install over the old "Magpie Remote" app: the name changes to Murai and saved servers remain.

## Targeted build 11 checklist (not yet checked by hand)

- [ ] Set the iPhone to Indonesian, English and one other language: verify the app shows Indonesian, English and English, including the Face ID and local network prompts. Change only this app's language in iOS Settings and verify it follows.
- [ ] In Indonesian, turn an installed plugin off and on and save a routing group on a staging server. The request fields must stay in English.
- [ ] Compare the token chart and **Saved by routing** with the web Usage page for the same period. A server without `/api/groups/saved` must simply hide the savings card.
- [ ] On Quotas, compare the plan, failure reason, expiring credit and last check-in with the web.

## Targeted V9 feature checklist (not yet checked by hand)

Run these against synthetic fixtures, a disposable simulator, or a separately authorized staging server running Magpie v0.1.6530+.

### Provider model fetch, weekly speeds, and model testing

- [ ] On an enabled provider, verify **Fetch models** appears in Actions; on a paused provider (`off: true`), verify it does not. Confirm the review sheet shows the exact server address, explains that Magpie asks the provider for its current model list and removes picked models no longer listed, and uses a non-destructive confirm button.
- [ ] Trigger **Fetch models** against a slow staging reply (up to 30 s) and verify the 190 s `patient` limit allows it to complete without timing out at 20/45 s. Confirm the post-refresh alert omits zero delta parts, caps dropped pick names at 5 followed by `and N more`, and updates the model list.
- [ ] Open a provider's **Model catalog**. Verify models split into **Shown to agents** and **Not shown**, search filters by display name and model ID while respecting **Hide account names**, and each row shows display name, model ID only when different, context size, and 7-day weekly speed (`First token … · … tok/s · … replies this week`, omitting missing fields).
- [ ] Pull to refresh on **Model catalog** and confirm both provider state and `/api/model-speeds` reload. Simulate `/api/model-speeds` failing (HTTP 500 or 404): verify the model catalog stays visible with weekly speed lines simply omitted.
- [ ] Verify each testable row has a visible 44 pt **Test** button and a **Rename** action in both the trailing menu and swipe actions, reachable with VoiceOver and legible at Accessibility Dynamic Type sizes. Confirm **Rename** opens the Manage review sheet with exact server address.
- [ ] Run a single-model test and check all result presentations use icon + words (never color alone): spinner + `Testing…`, `Answered in 840 ms` (and `Answered in 2.4 s` at 1.0 s and above), `Queued by the provider`, and `Failed · HTTP 429 · …`. Verify the footer explains that the time is how long the model took to answer, not a network ping.
- [ ] Tap **Test all shown to agents (N)**: verify the confirmation dialog states it sends one tiny real request to each of N models and may use a little quota or cost. Confirm at most 3 models run at once, results and the summary line (`9 answered · 1 failed`) update as replies arrive, an already-running model is never started twice, and **Stop** cancels in-flight requests and stops the rest.
- [ ] Verify leaving the screen, locking the app, or switching/disconnecting the active server cancels running model tests, dismisses the confirmation dialog, and prevents starting tests while locked.
- [ ] Open **Model catalog** for a paused provider and for a provider with a `modelTest` restriction: verify the unavailability reason is shown instead of **Test** and **Test all** buttons.

### Moving threads on Routing

- [ ] Send requests from two clients: verify the thread counts match the retained trace, comets travel client → Magpie → provider, and a request in progress brightens its own threads and sends rings from the logo. The names and numbers must match without looking at colour.
- [ ] Verify the motion stops when the feed is stale, the app is in the background, the drawer or another tab is open, the card is scrolled away, or Reduce Motion is on. At Accessibility text sizes a text list replaces the threads.
- [ ] Leave the screen open for ten minutes on a phone and check heat and battery use.

### Routing groups editing and history

- [ ] Create, edit (name, strategy, member order/addition/removal, manual pick), delete/hide, give back (`refind`), test individual members, and view/restore version history on a disposable staging group. Verify conflict detection aborts saves if the group changed on the server and unknown configuration fields survive a save untouched.

## Targeted V8 audit regression checklist

Run these against synthetic fixtures, a disposable simulator or a separately authorized staging server; do not use a personal production pool merely to test a mutation. Check and record each result rather than inferring it from the presence of code.

### Connection, credentials and privacy

- [ ] Inject Keychain read/write/delete failure during disconnect and forget. A local authenticated session and its pending requests must be closed first; no workspace should remain available under that client. An unsuccessful credential deletion must be reported without printing the Web Key.
- [ ] While saved-key deletion remains pending, force quit and relaunch. The forgotten/disconnected profile must not reconnect silently. Retry after Keychain access is restored; verify the correct saved record disappears, unrelated profiles remain, and successful retry clears the pending marker.
- [ ] Switch between two server addresses sharing the same hostname but different port or mount path. Verify the mutation confirmation identifies exactly the intended server and resource, changing the active connection before confirmation prevents the stale submission, and cancellation sends nothing.
- [ ] With staged responses, reject arbitrary JSON presented as /api/state, reject an invalid key and an HTML proxy login, and ensure that deliberately using an empty Web Key is an explicit mode, not an accidental fallback. Verify safe, actionable timeout, unreachable and TLS errors without raw response text.
- [ ] Enable the optional app lock on a device or a simulator supporting Local Authentication. Test successful authentication, cancellation/failure, unavailable credentials, background/relaunch, immediate relock on background, and turning the lock off (must require authentication and keep the toggle on if cancelled or failed). Verify cold launch with lock on mounts nothing sensitive until first unlock, while subsequent locks preserve navigation state under the opaque shield with no hit testing, accessibility access, keyboard focus, animation, polling, or alerts/sheets/dialogs above the lock. Exercise VoiceOver and Reduce Motion with the lock active.
- [ ] Launch with a saved server offline or timing out: verify automatic foreground reconnect backs off up to 30 s, pauses when backgrounded or locked, retries immediately on return to active, stops permanently on Stop, typing, connecting, forgetting, disconnecting or cancelling, never disables or clears the connection form while editing, and never auto-retries sign-in, TLS, address, or Keychain errors.
- [ ] Toggle **Hide account names** in Preferences → Privacy. Verify quota accounts and Manage signed-in account rows use masked labels, other quota/Manage captions mask e-mail addresses, Manage search does not match hidden names, and the Manage mutation review sheet still shows the exact account.
- [ ] Verify the opt-in/out settings, system Face ID/Touch ID/passcode prompt when applicable, and the app-switcher cover with both a sensitive transcript and a Manage confirmation sheet visible. Check privacy-sensitive presentation content on the actual OS; a source overlay is not proof of OS snapshot behavior.
- [ ] Inspect the packaged application privacy manifest (source: MagpieRemote/PrivacyInfo.xcprivacy), Face ID usage declaration and Xcode archive privacy report before App Store distribution. Reason CA92.1 covers the app-only UserDefaults preference/UUID markers per [Apple’s reason-code documentation](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons); this is a declared source reason, not an approved privacy label or archive validation.

### Data integrity and usability

- [ ] Supply empty, wholly malformed, partially malformed and unavailable trace responses; ensure none except genuine empty valid data looks idle. A partial response explains which information is incomplete, and stale or failed reads do not imply live activity.
- [ ] In a routing group with more candidates than its compact preview, exercise a successful fallback to a low-ranked candidate. Actual attempted/pinned outcomes and relevant HTTP/cancel/failure state remain visible and distinguishable; untouched candidates are never animated.
- [ ] Exercise quota open versus explicit refresh and any explicitly supported refresh-all action. Check query flags and X-Magpie-Reading behavior against staging, including pending/refreshing/cached responses. No background loop may repeatedly refresh all upstream vendors.
- [ ] Select each usage source/time-range combination and compare summary and ledger scope to the desktop console. Verify ordinary 200 rows do not show a bare `HTTP 200`, failed/retried/Magpie-check rows explain themselves in 1–2 plain-text lines in the list and full selectable plain text in detail (with attempts, handed-on status, and Magpie check state). A response with unread data must indicate incompleteness without exposing host filesystem paths. Exercise failed refreshes and pagination without leaking data across hosts/periods or incorrectly turning unknown values into zero.
- [ ] In Manage, verify installed plugins show `ownName`/`name`/`packageName`/`package` or a short name derived from `spec` without directories, hosts or owners; unnamed API keys show guarded `masked` values else `Key N`; and failed Manage actions carry sanitized server JSON `error` text into the "Change not confirmed" alert alongside refresh advice.
- [ ] Retest the three-icon dock's alignment/pill, More as an action, full-height opaque gradient drawer, icon hints and VoiceOver focus restoration. Exercise the official Magpie mark, routing result summaries, large Dynamic Type, minimum tap size, light/dark/system appearances, detail-back gestures, and iPad split view.
- [ ] Run the complete offline fixture suite including URLProtocol transport/cookie/header behavior, injected Keychain failures and simulated relaunch, state/target identity, routing projections, scope and quota freshness, and stable session merging. CI and staging/device results remain separate release evidence.

## Routing data contract and scenarios

The routing projection is deliberately read-only. It reads the pinned Magpie [trace handler](https://github.com/yetone/magpie/blob/abbe69d7ee5dcd922328745d8811a90b88544da0/internal/gui/trace.go) and [gateway trace types](https://github.com/yetone/magpie/blob/abbe69d7ee5dcd922328745d8811a90b88544da0/internal/gateway/trace.go) with `GET /api/gateway/trace`. It also reads `GET /api/groups` for configured topology; that configuration alone does not signal traffic. A trace's `order` records the planned candidates, while `tries` records observed attempts. The gateway keeps a bounded recent trace (normally up to 60 routes; it may retain more unfinished routes), not a complete request history. The live view reads the whole retained trace once, then asks for changes with `after=<seq>&wait=1`: the server holds that request for up to 25 seconds and answers as soon as a route changes. A held request that hears nothing for 35 seconds makes the view stale. After a failure (eight to twenty seconds of backoff), a pause or a pull to refresh, it reads the whole trace again. A server that answers at once with nothing new is asked every four seconds. The Groups segment reads configuration about every thirty seconds and never animates its paths.

Validate the following against a disposable staging gateway and compare with Magpie's own Routing view:

- [ ] A reachable gateway with an empty trace shows idle, not a synthetic flow. An unavailable gateway or a malformed payload does not look idle or imply a successful request.
- [ ] For an unfinished request that has no unfinished attempt, no provider-specific flow is implied. A planned candidate is never made active solely because of rank, current group membership, or account readiness.
- [ ] When a real attempt fails and a second one starts, the active indicator follows the observed attempt. Account IDs shared by different models are matched by model and fixed effort as well as by ID; ambiguous observations are not attached to a guessed provider.
- [ ] Completed, failed and canceled requests have distinguishable non-animated states. Unknown quota remains unknown; known usage is a decision-time percentage, not a continuously refreshed balance.
- [ ] Observe a successful poll, then interrupt the connection. Any last visible trace is marked stale and has no live wire animation; backgrounding, switching views and switching hosts stop old polling. Resume produces fresh evidence before animating.
- [ ] Reduce Motion preserves route status and navigation but suppresses travelling indicators. VoiceOver can obtain the same status without reading a visual line or relying solely on color.

## Mascot and header

The header uses 25 small bundled transparent template masks at matching 192 × 192 dimensions; frame 12 is the unchanged original Magpie mark. A local SwiftUI timeline is capped at 24 updates per second. Tail sway and float are decorative and must not trigger or represent API requests.

- [ ] Verify centered logo/name capsule placement and readable title/settings in all five root screens and disconnected onboarding, including compact iPhone widths and iPad split view. Push detail screens and confirm navigation is unobstructed.
- [ ] Confirm the movement stops on hidden tabs, detail navigation, preferences, background, and when Reduce Motion is enabled. Check both themes and VoiceOver. Use Instruments to confirm the surrounding workspace does not repeatedly redraw or regress scroll performance.

## Minimal dock and navigation drawer

- [ ] On iPhone, open from the top-left button and from a deliberate horizontal drag starting at the left edge. Ordinary vertical scrolling, text selection, list gestures, and detail navigation back swipes must retain native behavior.
- [ ] Verify Home opens Overview, the official center mark opens Routing, and More opens the full drawer; the selected pill highlights the relevant destination without changing inaccessible tabs. Check that no native tab bar, duplicate dock, obscured list row, or home-indicator collision appears.
- [ ] In dark appearance the fully opened sidebar gradient ends in opaque black, and in light appearance it ends in opaque white. No underlying route content or bottom dock should show through.
- [ ] Dismiss using the explicit close control, swipe left, an outside tap, and VoiceOver escape. Confirm focus does not move behind the open drawer. Automatic return focus to the original opener is not explicitly implemented yet; check native behavior and address it if needed.
- [ ] Check every shortcut against its original screen using the same connected host. Verify back navigation after selecting both a direct view link and a typed sidebar shortcut, the three-icon dock and all five workspace routes, narrow-width and landscape layouts, the iPad sidebar, both themes, and Reduce Motion. Switching hosts must discard earlier navigation state.
- [ ] On live routing, opening the drawer pauses motion and polling; closing it triggers fresh evidence before motion resumes. No drawer action should change a server setting by itself.

## Device & release checklist

- [ ] On a physical iPhone, connect to a **staging** HTTPS Magpie Web console with a valid Web Key, an invalid key, an unreachable URL, and a TLS trust failure. Verify each has a distinct, recoverable user flow.
- [ ] Switch between two named staging profiles. Confirm no first-host list or in-flight response appears under the second host. Disconnect, relaunch, forget a profile, and verify its credentials and restored state follow the user's choice.
- [ ] Compare the same time range in the desktop console. Verify empty vs. missing values, paged usage and error filters, optional quota fields, paged sessions, and explicit transcript reading.
- [ ] For each write-enabled Manage action, verify **Cancel** has no effect and **Confirm** changes the same item on the host. Use a disposable routing group/provider and check stale state/network timeouts. Never test against a production pool without permission.
- [ ] Check light, dark, system theme changes, Reduce Motion, VoiceOver order/labels, large Dynamic Type, and a split-width iPad. Check switcher privacy while a transcript and a sheet are each visible.
- [ ] Measure a Release build on the oldest supported device with Instruments **Animation Hitches** and **Time Profiler** while switching tabs, searching, scrolling a populated page, viewing several simultaneous live attempts and switching connections. Look for repeat hitches or network/JSON work blocking the main thread; record device, OS, workload, and trace before making any FPS claim.
- [ ] Before distribution, review the bundle ID, developer team, app icon, version, privacy declaration and signing; archive and validate with the intended Apple account.
