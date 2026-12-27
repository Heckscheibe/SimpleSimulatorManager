# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository

- Product: macOS `MenuBarExtra` SwiftUI app for inspecting and managing apps installed in local Apple simulators
- Target: **macOS 15.0+** — the app target and `LSMinimumSystemVersion` are both 15.0; the project-level `MACOSX_DEPLOYMENT_TARGET` of 14.0 is only an inherited default the targets override, so don't quote it as the requirement
- Not an iOS app; visionOS simulators appear in the UI but app discovery differs by platform

## Commands

Build and test via Xcode/xcodebuild (scheme: `SimulatorManager`, project: `SimulatorManager.xcodeproj`):

```bash
# Build
xcodebuild -project SimulatorManager.xcodeproj -scheme SimulatorManager build

# Run the app's tests (the scheme does not include the SimulatorCore package's tests)
xcodebuild -project SimulatorManager.xcodeproj -scheme SimulatorManager test

# Run a single test (Swift Testing framework)
xcodebuild -project SimulatorManager.xcodeproj -scheme SimulatorManager test \
  -only-testing:SimulatorManagerTests/DeviceViewModelTests

# Run the SimulatorCore package tests — always run these too; the command above skips them
swift test --package-path Packages/SimulatorCore
```

Formatting/linting run automatically as Xcode build phases (SwiftFormat then SwiftLint), but can be run manually:

```bash
swiftformat .
swiftlint
```

Release build (signed, notarized, requires `.env` with signing/notarization secrets — see [FASTLANE_README.md](FASTLANE_README.md)):

```bash
./build.sh          # wraps `bundle exec fastlane release`
bundle exec fastlane build    # unsigned debug build only
```

## Architecture

Lightweight MVVM with service-based filesystem logic, split across modules:

- **`SimulatorCore`** (local Swift package in `Packages/SimulatorCore`, linked into the app): models, discovery, `DeviceManager`, reset/cleanup/UserDefaults-export/snapshot services and folder monitoring. Foundation, Combine and CoreServices only — **never import AppKit, SwiftUI or Carbon there**; it is shared with consumers that have no UI (the MCP server, #100, and App Intents, #70). Declarations the app uses are `public`; implementation details stay internal and tests reach them via `@testable import SimulatorCore`. Package tests: `swift test --package-path Packages/SimulatorCore`
- **App target** (`SimulatorManager/`): views, view models, `Settings`, global shortcut, and the AppKit seams (`FolderOpening`, `PasteboardWriting`, `UserFacingErrorReporting`, `DestructiveActionConfirming`)
- **MCP server** (same package): library `SimulatorMCPServer` (`SimulatorQueryService` façade, `ToolRegistry`, DTOs) plus executable `simple-simulator-mcp` (thin `main.swift`). Only these depend on `modelcontextprotocol/swift-sdk` (exact pin); the app links `SimulatorCore` alone. Tools reuse SimulatorCore services and take identifiers, never paths. **stdout belongs to the protocol** — no `print` under `Packages/` (enforced by the `no_print_in_packages` SwiftLint rule); log with `os_log`. `SimulatorMCPServer.version` must equal `MARKETING_VERSION` (fastlane's `release` lane rewrites it; a test checks it). Package tests share fixtures through the `SimulatorCoreTestSupport` target
- **Shipped MCP server**: the Xcode command line tool target `simple-simulator-mcp` (`SimulatorManagerMCP/main.swift`) builds the same server from `SimulatorMCPServer.runCommandLine(arguments:)`, and the app embeds it at `Contents/Helpers/simple-simulator-mcp` (Code Sign On Copy, `SKIP_INSTALL = YES`). Launch flags and the executable name live in `SimulatorCore`'s `MCPServerLaunch`, so the app's Preferences section (`AgentIntegrationViewModel`, `MCPClientConfiguration`) can build client configs without linking the MCP SDK

- **App entry**: `SimulatorManagerApp` wires shared state and dependencies (`DeviceManager`, `SimulatorResetService`, `Settings`)
- **One menu bar surface**: the searchable `.menuBarExtraStyle(.window)` panel. The original `NSMenu` variant (the `LEGACY_MENU_BAR` compilation condition, `MenuBarPresentation` and the per-view menu hierarchy) has been removed
- **Why a panel at all**: a real `NSMenu` cannot filter its items as the user types, and no API makes it do so
- **`MenuNode` / `MenuTreeBuilder`**: the panel's menu is described as a **tree of data** — actions, submenus, section headers, informational rows, dividers — built from the view models and `Settings`. The panel renders that tree; selection, drill-down and search filtering all operate on it, so none of them is reimplemented per view. Node identity is derived from the thing a row represents (device UDID, bundle identifier) and never from an array index, so a device refresh cannot make the selection jump. A row that keeps its identity while the thing behind it is replaced (a recent app that is reinstalled) carries a `revision`, which is what makes a row on screen take over the new actions. Add menu entries by extending the builder, not by adding views
- **`MenuPanelViewModel`**: the open path and keyboard state (selection, arrow movement, the two-step guard on destructive rows). The path is kept as identifiers resolved against a freshly built tree on every render, which is what lets FSEvents-driven changes land in an open panel — and in any flyout hanging off it
- **`MenuSearchService`** (behind `MenuSearching`) + **`MenuSearchViewModel`**: type-to-filter search. The index is built from devices, recent apps and `Settings.visiblePlatforms`, follows those publishers, and never touches the filesystem; strings are normalised once at index time because matching runs per keystroke
- **Submenus are flyouts, not drill-down**: hovering a submenu row opens its children in a window beside the panel, and the chain nests. The open path *is* the chain — one flyout per `pathIdentifiers` entry — so the keyboard model from the drill-down did not have to change, only the rendering
- **`MenuFlyoutPresenter`** (behind `MenuFlyoutPresenting`) owns the windows, **`MenuFlyoutController`** owns the timing, **`MenuFlyoutGeometry`** owns the arithmetic. Splitting them is what makes placement and the safe triangle testable without putting anything on screen. A flyout is a `.nonactivatingPanel` ordered `.above` its parent and **never made key**: the panel dismisses itself when it loses key, and the search field has to keep first responder or typing stops filtering. It is ordered in transparent and faded in once its contents report a size, because SwiftUI does not lay out a view that was never in a visible window
- **`MenuBarMenuPresenter`** (behind `MenuBarMenuPresenting`): opens and closes the panel through the status item's button, found by class name in `NSApp.windows`, and hands out the panel's window for the flyouts to hang off. Up to macOS 26 it clicks the button. From macOS 27 `MenuBarExtra` is the item's `expandedInterfaceDelegate`, and a click only toggles the button's state. The presenter instead requests an expanded interface session through two private selectors (`_statusItem`, `_requestExpandedInterfaceSession`, both checked with `responds(to:)`) and closes with the public `session.cancel()`. The panel then appears asynchronously, so focusing waits for it. The one place that depends on `MenuBarExtra` internals — keep it isolated there
- **`DeviceManager`**: central coordinator/source of truth for simulator devices, device types, and recent installed apps; delegates disk reads to `DeviceLoader`. Constructing it only schedules the first load on its serial `refreshQueue` (it is built on the main thread at launch); `isLoadingInitialDevices` stays `true` until that load publishes, and the panel shows a "Loading simulators…" row meanwhile. Tests await `waitForInitialLoad()` instead of asserting straight after `init`. `refreshDevice` diffs the refreshed device against the published one and applies the changes to recent apps itself, whoever triggered the refresh, and publishes nothing when nothing changed. The folder monitor only sees installs, so what an app writes later (its first preferences) is found by rescanning the simulators that are not off when the panel opens `refreshDeviceList` merges simulators created, deleted or changed outside the app into the published list, keeping the instances of unchanged devices
- **`DeviceLoader`**: pure, `Sendable` disk loading of devices (with or without their apps) — use it directly where publishers are not needed
- **`RecentApps`**: the shared recent-apps rule (sort by most recent, cap at 20, dedupe by bundle identifier + device UDID) — reuse it rather than re-deriving the list. When apps go away, `DeviceManager` refills the list from the published devices, so it only stays short when there are no more apps
- **`AppDiscoveryService`**: scans simulator folders, reads plist metadata (via `CustomPropertyListDecoder`), constructs app and app-group models
- **`DeviceAppMonitoringService`**: main-actor service managing per-device `AppFolderMonitor` instances (built on `FolderMonitor`, which uses FSEvents); updates recent apps when simulator app containers change, debounced 3s; an app only counts as updated when its `contentModifiedAt` moved forward. It also watches the devices directory itself for simulators coming, going or changing state, filtered to its top two levels because a booted simulator writes constantly below them
- **Install age**: `SimulatorApp.bundleModifiedAt` (the `.app` bundle's date) is the "installed" signal; `contentModifiedAt` (newer of bundle and container) stays the change-detection signal and must not be shown as an install date. `AppInstallAgeFormatter` turns it into a `MenuNode.age`, and `MenuTreeBuilder+InstallAge` adds the row age and, at the bottom of an app's submenu, the written-out dates. The builder takes `now` so the tree stays pure; `MenuPanelView` reads the clock when it builds the tree and re-renders once a minute (the tick must not change state while the panel is first laid out, or the panel never reaches its size). `AppChange.replacedBundle` says whether an update touched the bundle or only the container, so only the former is shown as "updated"
- **`Device`**: reference type with mutable `@Published` state for apps/app groups — do not convert to a value type without a clear architectural reason
- **`AppSnapshotService`** (`SimulatorCore`): captures, restores and diffs an app's containers behind `AppSnapshotting`. Its purpose is database migration testing — keeping the data an older build left behind so a new build (or a downgrade) can be run against it again and again; the MCP tools and Save Snapshot to Folder exist for that, and their wording should say so. The layer is internal to the package until a consumer (the panel, #90; the MCP server) needs it — make public only what that consumer calls. The layout of `~/Library/Application Support/SimulatorManager/Snapshots` belongs to `AppSnapshotStore`, the filesystem walk and copy to `SnapshotContainerFiles`, and comparison to `SnapshotComparison` / `SnapshotDefaultsDiffer` — keep those seams. A restore terminates the app through `SimulatorAppActionServing`, has the simulator flush its preferences cache (`cfprefsd` keeps UserDefaults in memory and would write the old ones back over the restored file) and always takes a safety snapshot first; version and OS mismatches are *returned* as warnings for the caller to confirm, never decided in the service
- **Auto-update (Sparkle 2, the app target's only third-party dependency)**: `SparkleAppUpdater` owns the one `SPUUpdater` for the app's lifetime, created in `SimulatorManagerApp` — never from a view, because `MenuBarExtra` rebuilds its content on every open. The menu is built against the `AppUpdating` protocol (mock: `MockAppUpdater`); the Sparkle-free decisions behind the user-driver delegate live in `UpdatePresentationCoordinator`. The app is `LSUIElement`, so Sparkle's windows need explicit activation and a scheduled update found while the user is elsewhere becomes a menu reminder instead of a window. Sparkle owns `SUEnableAutomaticChecks` in the *standard* `UserDefaults` — do not mirror it into `Settings`. Feed URL, public key and the pre-answered automatic-check flag are in `Info.plist`; the release flow is in [FASTLANE_README.md](FASTLANE_README.md). `GithubService` only opens the project page
- **`SimulatorPaths`**: centralizes CoreSimulator directory path derivation — reuse instead of re-hardcoding paths
- **`Settings`**: centralizes user preferences via a `UserDefaults` suite; add new prefs here rather than scattering `UserDefaults` access
- App sandbox is intentionally disabled (`com.apple.security.app-sandbox = false` in `SimulatorManager.entitlements`) — required for direct filesystem access to CoreSimulator directories under `~/Library`. Do not re-enable sandboxing.

### Patterns to follow

- Two observation patterns coexist by layer — follow the one that matches where you are:
  - **View models** (`SimulatorManager/ViewModels/`) are `@MainActor @Observable` classes (Swift Observation), held by views with `@State`. Mark injected dependencies and non-UI state `@ObservationIgnored` (see `SimulatorManagerViewModel`)
  - **Model and service layer** (`DeviceManager`, `Device`, `Settings`, `SparkleAppUpdater`, `DeviceAppMonitoringService`) is `ObservableObject` with `@Published` and Combine, consumed by views via `@StateObject`/`@ObservedObject`
- Wherever Combine is used, store subscriptions in `Set<AnyCancellable>` (`@ObservationIgnored` inside an `@Observable` view model) and `.receive(on: DispatchQueue.main)` before assigning observed state
- Keep views thin/presentation-only; discovery, monitoring, reset, and filesystem logic belongs in services/managers
- Container shortcuts come from `AppContainerShortcut` / `AppGroupShortcut`, not from hand-written lists — `MenuTreeBuilder` reads those enums, so a new shortcut appears in the panel without any view change, and a shortcut whose URL cannot be resolved is never offered
- Recent Apps is filtered by `Settings.visiblePlatforms`, like the device-type sections and search. Note `DeviceManager` caps the list at 20 **before** that filter runs, so hidden-platform entries have already consumed slots
- The panel gets nothing for free that `NSMenu` used to supply. Arrow navigation, `↩`, submenu traversal, dismissal and **accessibility labels** are all hand-written — a new row kind needs its own selectability, its VoiceOver label and its keyboard behaviour, or it silently becomes unreachable
- Both the panel and a flyout draw their rows through `MenuNodeRowsView` and `MenuRowHandlers`. They are separate windows and cannot share a view hierarchy, so the behaviour is passed in rather than reimplemented — a change to how a row hovers or activates belongs there, not in one of the two callers
- New services used by view models should be defined behind a protocol when they need mocking (see `DeviceManaging`, `DeviceAppMonitoring`), with constructor injection
- Blocking filesystem or `simctl` work goes on a dedicated `DispatchQueue`, never `Task.detached` — that shares the Swift concurrency cooperative pool, and a multi-second directory walk there starves unrelated async work (see `SimulatorCleanupService.workQueue`, `AppSnapshotService.workQueue`); bridge back into async/await with `DispatchQueue.perform` (`Extensions.swift`) rather than a hand-rolled continuation per service
- Never derive a container path a second time: reuse what `AppDiscoveryService` found, and the app/app-group association rule in `AppGroup.belongs(to:)` — it matches the app's real `com.apple.security.application-groups` entitlement (read once per load by `MachOEntitlementsReader` from the executable's `__TEXT,__entitlements` section into `SimulatorApp.applicationGroupIdentifiers`) and falls back to the group-name rule only when that could not be read
- Handle missing files/folders/decode failures defensively; log recoverable failures with `os_log` instead of crashing; filter out `.DS_Store` and similar noise
- Recent-apps behavior in `DeviceManager` / `RecentApps` must stay: dedupe by bundle identifier + device UDID, sort by most recent timestamp, cap list size; when comparing app changes, diff bundle identifiers and treat an app as updated only if its `contentModifiedAt` moved forward
- AppKit usage is fine for Finder/system integration; don't leak iOS-only assumptions into shared code
- Preserve the layer split above rather than unifying it: don't convert a view model to `ObservableObject`, and don't convert the model/service layer to `@Observable`, without a clear architectural reason

## Issue, branch and worktree workflow

**Every feature branch and every git worktree must be named after the GitHub issue it implements.** This is mandatory, not a preference.

Use GitHub's own issue-branch format — `<issue-number>-<slugified-issue-title>`, lowercase, hyphen separated:

```
49-configurable-global-keyboard-shortcut-to-open-the-menu-bar-menu
50-epic-type-to-filter-search-in-the-menu-bar-menu
```

This matches the branches GitHub generates from "Create a branch for this issue" and the existing convention in this repo (`32-add-advanced-simulator-utilities`, `33-add-per-device-simulator-actions`).

Rules:

- Work on a feature is **never** committed directly to `develop` — branch first
- A worktree uses the **same name** as its branch; do not use generated or random names
- If no issue exists for the work, **create the issue first**, then branch from its number
- The issue is the spec: it must carry everything needed to **implement and verify** the change — context, the required behaviour for each part, knock-on effects elsewhere in the app, an explicit verification checklist, and what is deliberately out of scope
- Maintainers additionally add the issue to the project board and set its Status:
  `gh project item-add 1 --owner Heckscheibe --url <issue-url>`. Outside contributors skip this — the board is not writable by them
- Prefer creating the branch with `gh issue develop <number> --base develop`, which derives the name automatically and links branch to issue
- Some older branches use a `feature/` prefix (`feature/27-add-confirmation-dialogue-…`); for new work use the bare `<number>-<slug>` form
- Exceptions, which keep their tool-generated names: `dependabot/*` and `release/*`

Pull requests:

- Open against `develop`, never `main`, with `Closes #<number>` in the body so the issue and board item close with the merge
- A PR's head branch **cannot be changed after it is opened** — a wrongly named branch means closing the PR and reopening it from a correctly named one, so get the branch right before the first push
- `.github/pull_request_template.md` pre-fills the description; fill in the verification section rather than deleting it

## Testing

- Uses **Swift Testing** (`@Suite`, `@Test`, `#expect`), not XCTest
- Mocks live in `SimulatorManagerTests/Mocks`, test data factories in `SimulatorManagerTests/Helpers/TestDataHelpers`
- Combine-driven tests need to await async propagation (e.g. `try? await Task.sleep(...)`) before asserting on `@Published` state
- When changing `DeviceManager` or view models, cover sorting, deduplication, and edge cases
- `MenuBarPanelIntegrationTests` runs inside the host app against the **real** status item and panel, so it catches a SwiftUI change that would otherwise leave the shortcut silently doing nothing, or a macOS release where a flyout dismisses the panel it hangs off. Every suite that drives the panel is nested inside it, because that outer `.serialized` is what stops two of them opening and closing the one panel at the same time. Open the panel there through `MenuBarPanelTestSupport.openSettledPanel(with:)`: a panel closed in the turn it appeared makes macOS 27 drop the next open request, which fails whichever test comes after it
- Full testing conventions and rationale: [SimulatorManagerTests/README.md](SimulatorManagerTests/README.md)

## Change guidance

- Favor minimal, localized changes that preserve the current architecture; fix issues at the service/manager layer, not by patching views
- Don't remove protocol seams used for tests
- Don't replace the Combine-based flows in the model/service layer with a different state management approach unless explicitly requested
