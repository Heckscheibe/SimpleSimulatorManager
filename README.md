<div align="center">

<img width="128" height="128" alt="Simple Simulator Manager app icon" src="https://github.com/user-attachments/assets/750cc48f-0d71-49d2-bbb0-28b9a1d9d2ae" />

# Simple Simulator Manager

**A macOS menu bar app that gets you straight to the files inside your Xcode simulators.**

Type to find any simulator or app, then open its data container, `.app` package, Documents folder,
`UserDefaults` or shared App Group in Finder — without hunting through CoreSimulator UUIDs. Snapshot
an app's database to test a migration, let a coding agent query your simulators, and clean up the
dead simulators and runtimes quietly eating your disk.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg?style=flat)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-15.0%2B-lightgrey?style=flat&logo=apple)](#requirements)
[![In development since October 2023](https://img.shields.io/badge/in%20development%20since-October%202023-6a737d?style=flat)](#history)
[![Sponsor](https://img.shields.io/badge/Sponsor-%E2%9D%A4-db61a2?style=flat&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/Heckscheibe)
[![Swift for Swifts](https://img.shields.io/badge/SWIFT-FOR%20SWIFTS-F6AF41?style=flat&labelColor=476B64&logo=swift&logoColor=F6AF41)](https://swiftforswifts.org)

</div>

```bash
brew install --cask heckscheibe/tap/simple-simulator-manager
```

<img width="620" alt="Animated tour: opening the panel, hovering an app, and browsing its Copy Path, Copy UserDefaults as JSON and Save Snapshot to Folder options" src="Screenshots/usage.gif" />

---

## The problem

Inspecting a simulator app's database, cache or preferences means finding it first:

```
~/Library/Developer/CoreSimulator/Devices/<device-UUID>/data/Containers/Data/Application/<app-UUID>/
```

Both UUIDs are opaque, and the app one changes on reinstall. Xcode gives you no UI for this, so you
end up in Terminal or clicking through Finder every time.

Simple Simulator Manager puts it two clicks from the menu bar.

## Features

**Find it by typing**
- The panel opens with its search field focused: type to filter devices and apps by name, bundle
  identifier or OS version, and press **↩** to open the top hit
- A global shortcut opens it from anywhere — **⌃⌥⌘S** by default
- Submenus open as flyouts beside the panel, like a native menu

**Reach any app's files**
- Every installed simulator, grouped by device type and OS version
- Per app: **App Folder**, **Documents Folder**, **App Package** and **User Defaults**
- Per app group: **Group Folder** and **Group UserDefaults**
- **Simulator Folder** for the device's own directory
- **Copy Path** puts a container's folder path on the clipboard, with spaces escaped so it pastes
  straight into a terminal
- **Copy UserDefaults as JSON** copies an app's or app group's preferences, for all domains at once
  or a single one

**Recent apps**
- The most recently installed and updated apps across *all* simulators, with device context
- Each row shows how long ago the app was installed, and installs older than a threshold are
  flagged as stale (7 days by default, adjustable in Settings…)
- Updates live as you build and install — no manual refresh
- UI test runner apps are hidden by default; Recent Apps itself can be hidden too

**Snapshots for database migration testing**
- **Save Snapshot to Folder…** copies an app's data — everything, only its database (SQLite, Core
  Data, SwiftData, GRDB, Realm), only its UserDefaults, or both — so you keep exactly what an older
  build left behind. It shows progress in the menu and reveals the result in Finder
- Built for testing migrations: save the old build's database before installing the new build, and
  the migrated one before trying a downgrade
- With the [MCP server](#use-with-ai-agents-mcp), an agent captures, restores and diffs the data
  itself, so it can run a migration, a relaunch or a downgrade again and again from the same data

**Use with AI agents (MCP)**
- A built-in [MCP server](#use-with-ai-agents-mcp) lets Claude Code, VS Code Copilot, Codex or Cursor
  list your simulators and apps, find their containers and clean up. Reading UserDefaults,
  destructive actions and snapshots stay off until you opt in
- **Settings… → Agent Integration (MCP)** gives you a ready-to-paste config for each agent

**Cleanup**
- **Cleanup Simulators** detects unavailable, orphaned and otherwise invalid simulators, and shows
  the deletion reason, disk usage and last boot time before you remove anything. Delete
  individually, grouped by OS version, or all at once
- **Cleanup Runtimes** offers stale simulator runtimes for removal: unusable ones, ones superseded
  by a newer build, and ones unused for 90 days. Deletion is always confirmed and shows the space
  freed

**Reset**
- Erase a single simulator from its own menu
- Bulk **Reset All Simulators** with progress and a confirmation step

**Keyboard and settings**
- The whole panel works from the keyboard: arrow keys move and enter or leave submenus, **↩**
  activates, **⌘↩** and **⌥↩** run a row's secondary action, and **esc** clears the search before it
  closes the panel
- Destructive rows, such as erasing a simulator, need a second **↩** to confirm
- **Settings…** opens a window to rebind or clear the shortcut, choose which platforms and sections
  the menu shows, set the install-age threshold, pick where snapshots are saved and switch automatic
  update checks on or off

**Other**
- Only platforms you actually have simulators for appear
- Updates itself: **Check for Updates…** in the menu, plus a background check about once a day that you can switch off in Settings…

## Requirements

- macOS 15.0 or later
- Xcode with at least one installed simulator runtime

> [!NOTE]
> visionOS simulators appear in the list and can be managed, but app discovery inside them is not
> supported — the platform stores app containers differently.

## Installation

Homebrew:

```bash
brew install --cask heckscheibe/tap/simple-simulator-manager
```

Once installed, the app updates itself (see below), so there is nothing to run later — the cask is
marked `auto_updates true`, which makes `brew upgrade` leave a self-updated app alone.

Or download the latest notarized build from [Releases](https://github.com/Heckscheibe/SimpleSimulatorManager/releases)
and move `Simulator Manager.app` to your Applications folder.

## Updates

The app updates itself with [Sparkle](https://sparkle-project.org). **Check for Updates…** at the
bottom of the menu checks right away and shows the release notes before anything is installed;
the update is downloaded, its signature verified, and the app relaunches once you confirm.

- **Automatic checks are on by default** — about once a day, in the background. The first-run
  "check automatically?" prompt is deliberately skipped (`SUEnableAutomaticChecks` in `Info.plist`):
  this is a menu bar app, so that prompt would open behind whatever you are working in.
  Turn it off under **Settings… → Updates → Automatically check for updates**.
- **Nothing is installed without asking.** Automatic *downloading and installing* is off.
- A background check that finds an update while you are elsewhere never steals focus. The menu shows
  **Update Available** instead; choose it to see the update.
- Every update is signed with an EdDSA key whose public half is in the app (`SUPublicEDKey`);
  an update signed with any other key is rejected.

## Usage

The app lives in the menu bar — there is no main window.

1. Click the menu bar icon — or press **⌃⌥⌘S** from anywhere. The search field is focused, so you
   can start typing right away, or browse your simulators, grouped by platform and device.
2. Hover a simulator for **Simulator Folder**, **Apps**, **AppGroups** and **Erase Simulator**.
3. Hover an app for **App Folder**, **Documents Folder**, **App Package** and **User Defaults**, or
   for **Copy Path**, **Copy UserDefaults as JSON** and **Save Snapshot to Folder…**. The folders
   open directly in Finder — point a tool like [DB Browser for SQLite](https://sqlitebrowser.org/)
   at the result. The bottom of the submenu says when the app was installed and when it was last
   active.
4. **Recent Apps** at the top of the menu tracks what you've most recently installed or rebuilt.
5. **Cleanup Simulators** scans for invalid simulators and shows why each one qualifies, plus its
   disk usage, before you delete it. **Cleanup Runtimes** does the same for stale runtimes.
6. **Settings…** — or ⌘, while the menu is open — opens a window where you can record a different
   global shortcut, choose which sections the menu shows, and set up the MCP server for your agent.

<img width="620" alt="An app's submenu next to the panel, listing Documents Folder, App Package, User Defaults, Copy Path, Copy UserDefaults as JSON and Save Snapshot to Folder…, with when the app was installed and last active" src="Screenshots/app-flyout.jpeg" />

**Copy Path** puts a container's folder path on the clipboard, with spaces escaped so it pastes
straight into a terminal. **Copy UserDefaults as JSON** copies an app's preferences, for all domains
at once or a single one.

<img width="620" alt="The Copy Path submenu next to an app's submenu, offering Documents Folder, App Package and User Defaults" src="Screenshots/copy-path.jpeg" />

<img width="620" alt="An app's submenu with Copy UserDefaults as JSON highlighted" src="Screenshots/copy-userdefaults.jpeg" />

Typing filters devices and apps as you go; **↩** opens the top hit.

<img width="340" alt="The panel filtered by the search term ultra, showing the matching Apple Watch simulators" src="Screenshots/search.jpeg" />

**Save Snapshot to Folder…** asks what to keep: everything, the database and UserDefaults, only the
database, or only UserDefaults. The snapshot is a folder named after the device, OS, app and time,
holding a `manifest.json` and the app's container data. It is saved to `~/Downloads` unless you
choose another folder in **Settings…**, and Finder opens on it when it is done.

<img width="620" alt="The Save Snapshot to Folder submenu offering Everything, Database and UserDefaults, Database, and UserDefaults" src="Screenshots/snapshot-menu.jpeg" />

Cleanup lists what it found, grouped by OS version, with an explanation of each reason. Nothing is
deleted until you confirm.

<img width="620" alt="The Cleanup Simulators submenu offering Cleanup All Simulators with a count, a group per OS version, Refresh Cleanup Scan and an explanation of each deletion reason" src="Screenshots/cleanup.jpeg" />

**Cleanup Runtimes** reports how many runtimes it checked, and why a runtime counts as stale.

<img width="500" alt="The Cleanup Runtimes submenu reporting that no stale runtimes were found, with Refresh Runtime Scan and an explanation of unusable, superseded and unused runtimes" src="Screenshots/cleanup-runtimes.jpeg" />

<img width="460" alt="The Settings window, showing the Global Shortcut, Menu Contents, Install Age, Updates and Snapshots sections" src="Screenshots/settings.png" />

## Use with AI agents (MCP)

`simple-simulator-mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server that
gives coding agents such as Claude Code, VS Code Copilot, Codex or Cursor the same knowledge the
menu has: simulators, installed apps, their data, bundle and app-group containers, recent installs
and cleanup candidates. Its main job beyond that is **database migration testing**: it snapshots,
diffs and restores an app's data, so an agent can run a migration again and again from exactly the
same old-build data (see [Testing a migration](#testing-a-migration)). It runs over stdio as a
subprocess of the agent, works whether or not the menu bar app is running, and opens no network
port. Tools take UDIDs, bundle identifiers and other identifiers — never file paths.

It is read-only by default, plus `shutdown_all_simulators`, which loses no data. Three launch
flags, set per agent in its MCP config, opt into more:

- `--allow-user-defaults` enables `read_user_defaults` (UserDefaults can hold tokens or personal
  data), and adds UserDefaults values to `diff_snapshot`
- `--allow-destructive` enables `erase_device`, `erase_all_simulators` and `delete_cleanup_candidate`
- `--allow-snapshots` enables `capture_snapshot`, `diff_snapshot`, `restore_snapshot` and
  `delete_snapshot`, without unlocking the destructive tools

| Tool | Available |
|---|---|
| `list_devices`, `list_apps`, `find_app`, `get_app_containers`, `list_app_groups`, `list_recent_apps`, `list_cleanup_candidates` | always (read-only) |
| `shutdown_all_simulators` | always |
| `read_user_defaults` | with `--allow-user-defaults` |
| `erase_device`, `erase_all_simulators`, `delete_cleanup_candidate` | with `--allow-destructive` |
| `list_snapshots` | always (read-only) |
| `capture_snapshot`, `diff_snapshot`, `restore_snapshot`, `delete_snapshot` | with `--allow-snapshots` |

Results are kept short enough for an agent to read. Apps and app groups list their first ten
UserDefaults domains and count the rest (`list_apps` and `list_app_groups` take `max_domains` and
`domain_filter`), `list_devices` filters by `name`, `platform` and `state`, and `read_user_defaults`
refuses to return every domain at once when that is over 100,000 characters.

> **Privacy:** `read_user_defaults` hands an app's preferences to the agent, and from there possibly
> to a model provider. UserDefaults often hold tokens, user identifiers or other personal data, so
> enable it only for agents you trust with that data. Snapshots copy whatever the app stored,
> unencrypted, to `~/Library/Application Support/SimulatorManager/Snapshots`; the agent only sees
> file names and sizes, and defaults values only with `--allow-user-defaults`.

### Testing a migration

This is what the snapshot tools are for. With `--allow-snapshots`, an agent can freeze the database
an old build left behind and run the new build against exactly that data as often as it takes:

```
find_app → capture_snapshot (old build, contents: "databases")
  → build and install the new build, launch it (xcodebuild / simctl — not this server)
  → diff_snapshot against_live (what did the migration change?)
  → restore_snapshot (accept_warnings: true) → diff_snapshot against_live (old data back?) → repeat
```

The same tools cover the rest of an upgrade and downgrade check:

| Scenario | How |
|---|---|
| Migrate the old data with the new build, repeatedly | restore the old-build snapshot, launch the new build, read the result, repeat |
| Relaunch the new build on data it already migrated | launch it again without restoring; `diff_snapshot` against a snapshot of the migrated data |
| Downgrade: the old build on migrated data | capture the migrated data, reinstall the old build and launch it; `diff_snapshot` shows whether it touched the database |
| Back to the new build after a downgrade | reinstall the new build and launch it; restore the migrated snapshot to start over |

`capture_snapshot` terminates the app first so the database and its `-wal` are copied in a
consistent state. `restore_snapshot` terminates it too and reports in `appTermination` whether that
worked, takes a safety snapshot whose id it returns (the newest five per app are kept), and with
`contents: "databases"` or `"userDefaults"` replaces only those files, so logs and other files in
the container keep what every launch wrote. A database snapshot holds the app's own databases only,
not the ones iOS keeps in the container (URLSession's cookie store, WebKit data, URLCache). A restore onto another app or OS version, or
with an app group only one side has, returns warnings and writes nothing until
`accept_warnings: true` — a version difference is expected when testing a migration. A restore that
fails partway puts the previous data back. Snapshots take disk space: `list_snapshots` reports `byteSize`, `delete_snapshot` removes
one.

### Setup

The server ships inside the app at
`/Applications/Simulator Manager.app/Contents/Helpers/simple-simulator-mcp`, signed and notarized
with it. The Homebrew cask also puts it on your `PATH` as `simple-simulator-mcp`.

The easiest way to set it up is **Settings → Agent Integration (MCP)**. Choose your agent, tick
the flags you want, and copy the ready-made config.

<img width="460" alt="The Agent Integration (MCP) section of Settings, showing the server path, toggles for reading UserDefaults, destructive actions and app snapshots, an agent picker and a copyable Claude Code command" src="Screenshots/settings-agent-integration.png" />

To set it up by hand instead:

**Claude Code**

```bash
claude mcp add --scope user simple-simulator -- "/Applications/Simulator Manager.app/Contents/Helpers/simple-simulator-mcp"
```

**VS Code (GitHub Copilot)**: add to `.vscode/mcp.json`, or to your user configuration via
*MCP: Open User Configuration*. The tools then show up in Copilot Chat's Agent mode.

```json
{
  "servers": {
    "simple-simulator": {
      "type": "stdio",
      "command": "/Applications/Simulator Manager.app/Contents/Helpers/simple-simulator-mcp",
      "args": []
    }
  }
}
```

**Codex**: add to `~/.codex/config.toml`:

```toml
[mcp_servers.simple-simulator]
command = "/Applications/Simulator Manager.app/Contents/Helpers/simple-simulator-mcp"
args = []
```

**Cursor, Claude Desktop and other clients**: add to the client's `mcpServers` config, for example
`~/.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "simple-simulator": {
      "command": "/Applications/Simulator Manager.app/Contents/Helpers/simple-simulator-mcp",
      "args": []
    }
  }
}
```

Put `--allow-user-defaults`, `--allow-destructive` and/or `--allow-snapshots` into `args` (or after
the path, for Claude Code) to opt in.

To run it from a checkout instead, build it with SwiftPM:

```bash
swift build -c release --package-path Packages/SimulatorCore --product simple-simulator-mcp
```

## Security and privacy

Simple Simulator Manager runs with the [App Sandbox](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.app-sandbox)
**disabled**. It has to: reading the CoreSimulator directories under `~/Library` is the entire point
of the app, and a sandboxed app cannot do it.

That is a powerful entitlement, and it's why this app can never ship on the Mac App Store. It is
also why the full source is in this repository. With an entitlement like this, being auditable is
the only reasonable basis for trust — you can read exactly what it touches.

The global shortcut is registered through Carbon's `RegisterEventHotKey`, which the system resolves
before the keystroke reaches any app. It is not a keyboard monitor: the app never sees your other
keystrokes and needs no Accessibility permission.

The app works entirely offline apart from its update check: [Sparkle](https://sparkle-project.org)
fetches `appcast.xml` from this repository on GitHub, and downloads the release from GitHub only
when you accept an update. You can switch the automatic check off in **Settings…**. Nothing is
collected, and nothing is sent anywhere.

## Building from source

Requires Xcode. SwiftFormat and SwiftLint run automatically as build phases.

```bash
xcodebuild -project SimulatorManager.xcodeproj -scheme SimulatorManager build
```

Run the tests ([Swift Testing](https://developer.apple.com/xcode/swift-testing/)):

```bash
xcodebuild -project SimulatorManager.xcodeproj -scheme SimulatorManager test
```

Signed and notarized release builds go through fastlane and need a `.env` with signing secrets —
see [FASTLANE_README.md](FASTLANE_README.md).

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build, test
and submit changes; testing conventions are documented in
[SimulatorManagerTests/README.md](SimulatorManagerTests/README.md).

## License

[MIT](LICENSE) © 2024–2026 Nicolas Hiller

## History

Simple Simulator Manager has been in development since **October 2023**. It exists because
[XSimulatorMngr](https://github.com/wcb133/XSimulatorMngr) — the tool I relied on for exactly this —
was discontinued, and nothing replaced it. I used it for years and it helped me a lot.

It was written by hand, before AI coding agents existed, and it has grown through daily use rather
than in one push: the cleanup view exists because I ran out of disk space, and the live recent-apps
list exists because I got tired of re-navigating after every rebuild.

> [!NOTE]
> The commit history in this repository begins in August 2025. Development started earlier, as the
> `Created by` headers in the source files show.

> Simple Simulator Manager makes local testing faster — but still test on real devices before you
> ship. 😉
