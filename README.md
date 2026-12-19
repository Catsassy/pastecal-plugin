# PasteCal

Clipboard history and calendar side by side in the MacBook notch, as a [DynamicLake Pro](https://dynamiclake.com) plugin.

## Features

| Left: Clipboard | Right: Calendar |
|---|---|
| History of copied text, files and images | Events of the selected day, from every calendar in Calendar.app |
| Copy button puts an item back on the clipboard (turn on *Paste After Copy* to paste it too) | Month view: change month, jump back to today, click a day to see its events (blue mark = has events) |
| Right-click: Copy, Pin, Delete. Drag items out. | Click the colored dot to open the event in Calendar. Right-click: Open, Copy details. |
| Trash button clears unpinned items | Ongoing events show a status ring; past events are greyed out |

PasteCal also adds a **DynaGlance** button (`rectangle.split.2x1`) showing the 3 latest clips and the next 3 events.

## Settings

- Clipboard History: 5 to 20 items
- Events Shown: 2 to 10 events under the calendar
- Paste After Copy: closes the lake and presses Cmd+V in the front app

## Requirements

- macOS 13 or later, Apple Silicon or Intel
- DynamicLake Pro

## Permissions

Permissions are granted to DynamicLake, not to the plugin.

| Permission | Used for |
|---|---|
| Calendar | Calendar side. Asked on first run. |
| Accessibility | Only for Paste After Copy |

## Privacy

- Clipboard history stays on your Mac in `~/Library/Application Support/PasteCal/`. Nothing is written into the plugin bundle.
- Items that apps mark as concealed or transient (for example passwords from a password manager) are not saved.
- PasteCal makes no network requests.

## Install

Download `PasteCal-<version>.zip` from [Releases](../../releases), unzip it, then in DynamicLake Pro go to Settings > Plugins > **Install Local** and pick `PasteCal.dynamiclakeplugin`. To open it from the notch, set Left Click Lake, Right Click Lake or On Hover Behavior to **Plugins > PasteCal**.

## Build from source

Requires the Xcode Command Line Tools (`xcode-select --install`).

```sh
./build.sh
```

This compiles a universal binary (arm64 + x86_64) into `PasteCal.dynamiclakeplugin/`, ad-hoc signs it and writes `build/PasteCal-<version>.zip`. After changing the code, bump `version` in `plugin.json` and install again.

## Files

| File | Purpose |
|---|---|
| `Sources/main.swift` | All plugin code (Swift, no DynamicLakeKit needed) |
| `build.sh` | Builds the universal binary and the zip |
| `PasteCal.dynamiclakeplugin/plugin.json` | Plugin manifest |
| `PasteCal.dynamiclakeplugin/icon.png` | Plugin icon |

## License

[MIT](LICENSE)
