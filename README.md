# Mac Launcher

[中文版](README.zh-CN.md)

Mac Launcher is a native, macOS-style application launcher built with AppKit. It presents the applications installed on the local Mac in a full-screen interface, with real application icons, fast search, paging animations, and persistent visibility settings.

This project recreates the classic macOS application launcher experience as a modern native implementation.

> **Pinyin search is a highlight feature:** Chinese applications can be found with full pinyin (`beiwanglu`), spaced pinyin (`bei wang lu`), or initials (`bwl`).

## Screenshot

![Mac Launcher application screenshot](docs/launcher-screenshot.png)

## Features

- Discovers applications from `/Applications`, `~/Applications`, and `/System/Applications`.
- Updates the initial app list incrementally using FSEvents filesystem notifications; reopening reuses the in-memory list and processes changes accumulated while hidden.
- Displays the real icon and display name for each local application.
- Rasterizes icons at the display scale, reuses unchanged icons, and prioritizes the current page.
- Provides a focused, left-aligned search field with a dark translucent native-style appearance.
- Filters applications as you type, including Chinese names entered as full pinyin, compact pinyin, or initials.
- Ranks search results by relevance, placing exact names and name prefixes ahead of pinyin and initials.
- Moves the highlight across apps and pages with the arrow keys and opens the selected app with Return; searches highlight the best match automatically.
- Supports paging with the mouse wheel, trackpad scrolling, page dots, and horizontal slide animations.
- Reuses live page views for transitions and coalesces rapid paging requests without taking page screenshots.
- Bakes a downsampled Gaussian-blurred wallpaper in the background and responds to appearance and accessibility changes.
- Adjusts the layout when displays change while preserving search, selection, and settings panel state.
- Uses fade-in and fade-out transitions when opening and dismissing the launcher.
- Opens an application when its icon is clicked.
- Highlights icons on hover and supports persistent drag-to-reorder when search is empty.
- Dismisses when you click outside the application grid or press `Esc`.
- Keeps the launcher process running after dismissal so it can be reopened from the Dock.
- Exits completely only when you choose `Command-Q`.
- Includes a settings panel for searching and persistently hiding selected applications.
- Uses the custom paper-plane application icon from `native/Assets/Launched.png`.

## Controls

| Action | Result |
| --- | --- |
| Type a name, pinyin, or initials | Search and highlight the best match |
| Arrow keys / Return | Move the highlight across pages / open the selected app |
| Wheel, trackpad, page dots, Page Up / Page Down | Change pages |
| Drag an icon | Reorder apps and save automatically when search is empty |
| `Command-K` | Focus the active search field |
| `Esc` | Close settings or hide the launcher |
| `Command-Q` | Quit |

## Performance and caching

- **Discovery:** the first scan runs in the background; subsequent updates reread changed paths. FSEvents replaces a persistent Spotlight query. Directory structure changes or lost events trigger reconciliation; unavailable monitoring falls back to a full scan at most once per minute.
- **Icon scheduling:** requests use visible apps and their current file revisions, with at most four reads per batch. Paging cancels offscreen work that has not started. Hiding stops follow-up requests, and a failed file revision is not retried indefinitely.
- **Icon memory:** icons are resampled to actual display pixels instead of only changing their logical `NSImage` size. The app's `NSCache` uses a 32 MiB bitmap-cost soft budget and a 256-item limit. Models hold weak image references so evicted icons can be released and reloaded on demand. Visible views retain their displayed images; this is not a process-wide memory cap.
- **Search:** each candidate is scored once per query, and sorting reuses that score. Exact names, prefixes, and substrings rank ahead of pinyin and initials.
- **Background:** an untinted Gaussian-blurred image is baked in the background with a maximum edge of 1536 pixels. Appearance and contrast changes redraw only the scrim without decoding or blurring again. Reduce Transparency uses an opaque background.
- **Pages and layout:** transitions move and reuse live page views; icon results update visible images directly. Display changes adjust constraints while preserving search, selection, and settings state.

## Requirements

- macOS 13.0 or later
- Apple Silicon Mac
- Xcode Command Line Tools (`clang`, `codesign`, and `hdiutil`)

## Build the DMG

Run the build script from the project directory:

```bash
./build-macos.sh
```

The script runs headless logic and lifecycle checks, compiles the native AppKit application with `-Os -Wall -Wextra -arch arm64`, embeds the icon and bundle metadata, applies an ad-hoc signature, and creates the disk image. Building does not launch the app.

The output is:

```text
build/Mac-Launcher-1.5.6-arm64.dmg
```

Open the DMG and drag `Mac Launcher.app` to the `Applications` folder. The build is ad-hoc signed and is not notarized with an Apple Developer ID. On another Mac, macOS may ask you to approve the first launch in **System Settings → Privacy & Security**.

## Run the application directly

To compile the app and launch the resulting bundle:

```bash
./build-macos.sh
open "build/Mac Launcher.app"
```

The initial scan runs in the background. Subsequent reopens show the cached list before processing accumulated changes. Directory structure changes or lost events trigger a full reconciliation. If filesystem monitoring cannot start, reopening performs a fallback reconciliation at most once per minute.

## Logic checks

Default checks create neither `NSApplication` nor windows. They cover search score counts, keyboard selection, drag order, incremental discovery, stale-icon retries, loading priority, cache eviction, paging state, screen geometry, and wallpaper blur:

```bash
./scripts/check-launcher-logic.sh
./scripts/check-lifecycle.sh
```

To also check real AppKit constraints and drag previews, run this separately in a macOS graphical session:

```bash
./scripts/check-launcher-logic.sh --layout
```

`--layout` creates window objects for layout checks and is excluded from default checks and builds. Frame rate and energy use require separate measurements; logic checks do not measure runtime performance.

## Browser preview

The repository also contains a lightweight browser preview of the launcher layout. It does not have access to the Mac's installed applications or native launch services.

```bash
python3 -m http.server 4173
```

Then open <http://localhost:4173> in a browser.

## Project structure

```text
native/LauncherApp.m       Native AppKit launcher implementation
native/Info.plist          Application bundle metadata
native/Assets/              Application icon assets
scripts/check-lifecycle.sh Regression checks for hide/reopen/quit behavior
scripts/check-launcher-logic.sh Headless checks by default; optional --layout AppKit checks
tests/LauncherLogicTests.m Native logic regression tests
tests/LauncherLayoutTests.m Optional layout and drag preview checks
build-macos.sh             Build, sign, and package script
index.html                 Browser preview entry point
script.js                  Browser preview behavior
styles.css                 Browser preview styles
```

## License

No license has been specified for this project yet.
