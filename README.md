# Mac Launcher

[中文版](README.zh-CN.md)

Mac Launcher is a native macOS app launcher built with Objective-C and AppKit. It shows installed apps in a Launchpad-style full-screen grid with their system icons. Search by display name, app filename, full pinyin, or pinyin initials. Discovery, search, and preferences stay on the Mac.

[Quickstart](#quickstart) · [Controls](#controls) · [Verification](#verification) · [Browser preview](#browser-preview)

Use `./build-macos.sh` for the native app. The browser preview is for layout work. Use the native build to check app discovery, launching and window behavior.

## Quickstart

Mac Launcher requires an Apple Silicon Mac with macOS 13.0 or later.

1. **Install and open.** Open an ARM64 DMG, drag `Mac Launcher.app` to **Applications**, then open it there. To build the app yourself, follow [Build from source](#build-from-source).
2. **Find and launch an app.** If Notes is displayed as `备忘录`, type `bwl`, `beiwanglu`, or `bei wang lu`. When the result is highlighted, press Return or click its icon.
3. **Reopen when needed.** With search empty, press Esc to hide the launcher, then click its Dock icon to reopen it. You can also enable a global shortcut in Settings.

### Build from source

Install the Xcode Command Line Tools, then run these commands from the repository root.

```bash
./build-macos.sh
open "build/Mac Launcher.app"
```

The build runs headless logic checks and lifecycle source checks before compiling the ARM64 app. It creates `build/Mac Launcher.app` and `build/Mac-Launcher-<version>-arm64.dmg`, using the version in [native/Info.plist](native/Info.plist). The output for 1.5.9 is `build/Mac-Launcher-1.5.9-arm64.dmg`.

The script applies an ad-hoc signature. On another Mac, macOS may prompt you to approve the first launch in **System Settings → Privacy & Security**.

## Screenshot

![Mac Launcher showing the full-screen app grid, search field, and settings button](docs/launcher-screenshot.png)

This preview uses the Sonoma wallpaper and a sample app order. The launcher uses your desktop wallpaper and saved order.

## Controls

| Action | Result |
| --- | --- |
| Type a name, pinyin, or initials | Search and highlight the best match |
| Arrow keys / Return | While editing, Left and Right move the caret. Press Down to navigate the grid. Return opens only a highlighted app |
| Click an icon | Request a launch immediately. After 300 ms you can pick another app. Waiting ends after 12 seconds |
| Wheel, trackpad, page dots, Page Up / Page Down | Change pages. A trackpad gesture turns at most one page |
| Drag an icon with an empty search field | Reorder apps. Each copy retains its position and visibility when reinstalled at its original path |
| Settings in the upper-right corner | Filter hidden apps, restore matching results and undo a bulk restore |
| `⌘K` | Focus the active search field |
| Global shortcut | Open on the display under the pointer and focus search. Off by default. Choose `⌃⇧Space`, `⌃⇧L`, or `⌃⌘L` in Settings |
| `Esc` or click empty space outside the grid | Esc stops waiting, clears a query, closes Settings or hides the launcher in that order. A submitted launch can still complete. Clicking empty space closes Settings or hides the launcher |
| Switch to another app with `⌘Tab` | Hide the launcher immediately and keep the global shortcut available |
| `⌘Q` | Quit the process |

## Architecture and performance

[The native implementation](native/LauncherApp.m) uses AppKit views for the search field, grid, and settings list. `AppDelegate` manages the window lifecycle, current page, and selection. Background workers scan app bundles and prepare bitmaps. Results are merged into the interface on the main thread.

```mermaid
flowchart LR
    Bundles["Local .app bundles"] --> Discovery["Discovery and FSEvents"]
    Discovery --> Model["LauncherApplication (metadata and pinyin fields)"]
    Model --> Search["Search and pagination"]
    Search -->|Current page| UI["AppKit views"]
    UI -->|Search text| Search
    Model -->|Paths and resource revisions| Icons["Icon loader and NSCache"]
    UI -->|Visible apps and display scale| Icons
    Icons -->|Update visible icons| UI
```

- **App discovery.** The first scan reads `/Applications`, `~/Applications`, and `/System/Applications` in the background. Up to two readers process bundles concurrently. FSEvents watches existing app directories only and filters changes in the background. Reopening checks for newly created directories. Reopening displays the in-memory list first and then processes changes accumulated while hidden. Directory structure changes or lost events trigger a full scan. When monitoring is unavailable, reopening can trigger a fallback scan at most once per minute.
- **Pinyin search.** `CFStringTransform` builds full pinyin and initials from each display name. Each candidate is scored once per query. Display names rank ahead of full pinyin and initials. Within each field, exact matches rank ahead of prefixes and substrings.
- **Icons.** A background queue processes up to four icons per batch, prioritizing the current page or visible settings rows. `NSWorkspace` supplies system icons, which are rasterized for the display scale. `NSCache` keys bitmaps by path, resource revision, and pixel size, with a 32 MiB soft cost budget and a 256-item count setting. Models hold weak image references, and visible views retain the images they display. Paging cancels queued work for the old page. Hiding stops queued icon work, and failed reads can be retried when the app's resource revision changes. Settings reuses available icons and rasterizes misses from a 38-point base size.
- **Grid and wallpaper.** The grid highlights icons on hover, uses seven columns and five rows where space permits, and reuses live views for page slides. Opening and hiding use fades. Display changes preserve the query, selection, and settings panel state. ImageIO downsamples the wallpaper to a maximum edge of 1536 pixels, and Accelerate blurs it in the background. Appearance and contrast changes update the overlay. Reduce Transparency uses an opaque background.
- **Launch and preferences.** `NSWorkspace` opens the selected app asynchronously. The launcher hides on success and shows a message on failure. Carbon registers the global shortcut, and `NSUserDefaults` persists the shortcut, hidden apps, and icon order.

## Verification

Run the default checks from the repository root.

```bash
./scripts/check-launcher-logic.sh
./scripts/check-lifecycle.sh
```

For AppKit layout constraints and drag previews, run `./scripts/check-launcher-logic.sh --layout` in a macOS graphical session.

Verification record for the local 1.5.9 source on 2026-12-27.

| Check | Status |
| --- | --- |
| Headless logic checks | Passed, 210 assertions |
| Lifecycle source checks | Passed, covering the hide and Dock reopen code paths |
| AppKit layout and drag previews | Passed, including tile bounds at nine display sizes |
| DMG install and first launch | Unverified in this verification |
| Cold startup and reopen latency | Unmeasured in this verification |

## Browser preview

The browser preview uses sample apps and simulates launches. Run the local server and open <http://localhost:4173>.

```bash
python3 -m http.server 4173
```

## Project layout

| Path | Purpose |
| --- | --- |
| [native/LauncherApp.m](native/LauncherApp.m) | AppKit interface, app discovery, search, and icon loading |
| [native/Info.plist](native/Info.plist), [native/Assets/](native/Assets/) | App metadata and paper-plane icon assets |
| [build-macos.sh](build-macos.sh) | Run checks, compile, sign, and package the ARM64 app |
| [scripts/](scripts/), [tests/](tests/) | Headless logic, lifecycle source, and optional layout checks |
| [index.html](index.html), [script.js](script.js), [styles.css](styles.css) | Browser preview |

## License

A project license has yet to be specified.
