<div align="center">

<img src="docs/icon.png" width="128" alt="Notie icon" />

# Notie

**A tiny notepad that lives in your macOS menu bar.**

Click **✏️ Notie**, type, and your text is saved automatically — as a plain `.txt` file you can open with any app.

![macOS 27+](https://img.shields.io/badge/macOS-27%2B-1d1d1f?style=flat-square&logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-F05138?style=flat-square&logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-f5a623?style=flat-square)

</div>

<br />

<p align="center">
  <img src="docs/installer.png" alt="The Notie installer window: drag Notie into Applications" width="100%" />
</p>

## Why I built it

I wanted a place to jot something down without opening an app, a window or a Dock icon — one click (or one shortcut) from anywhere, and the note is just a text file.

## Download

Get **Notie-1.0.8.dmg** from the [latest release](https://github.com/nikolicfi/Notie/releases/latest), then:

1. Open the `.dmg` and drag **Notie** into **Applications**.
2. Right-click **Notie** in Applications and choose **Open**. The app isn't notarized, so this is only needed the first time.
3. If macOS says it's "damaged", run this once in Terminal and open it again:

   ```sh
   xattr -cr /Applications/Notie.app
   ```

4. Click **✏️ Notie** in the menu bar and start typing.
5. Allow access to your Documents folder when macOS asks — that's where the note is kept.

Requires **macOS 27+**. The app isn't notarized, so steps 2–3 are only needed once.

## Shortcuts

| Shortcut | What it does |
| :---: | :--- |
| <kbd>⌘⌥N</kbd> | Open or close Notie from anywhere. |
| <kbd>⌘⌥V</kbd> | Add the text on your clipboard to the note without opening it. |

Right-click the menu bar item to choose whether <kbd>⌘⌥V</kbd> adds to the bottom (default) or the top, to turn on **Launch at Login**, and for the other options.

## Features

- **One click away** — a small popover with your note, a character count, and Clear / Undo.
- **Saved automatically** — every change is written to disk a moment after you type.
- **Plain text on disk** — edit the note in Finder, TextEdit or any editor; Notie picks up outside edits live.
- **Clear with Undo** — Clear turns into Undo until you type again.
- **Quick capture** — <kbd>⌘⌥V</kbd> drops your clipboard into the note and flashes **✓ Saved** in the menu bar.
- **Your note in the menu bar** — show the title, the first row of the note, or a custom icon.
- **Scrolling text** — optional smooth ticker that scrolls the first line or the whole note across the menu bar.
- **Adjustable visibility** — set the popover's opacity from 100 % down to 50 %.
- **Lives in the menu bar** — no Dock icon, and an optional **Launch at Login**.

## Where your note lives

`~/Documents/Notie/Notie.txt` — plain text. Right-click → **Show Note in Finder** takes you straight to it.

## Build & run

Open `Notie.xcodeproj` in Xcode and press <kbd>⌘R</kbd> (always open the `.xcodeproj`, not the folder).

Requires **macOS 27+**. The deployment target is set in Xcode's build settings — lower it there if you want to build for an older macOS.

## Make a DMG

No paid developer account needed:

```sh
./scripts/build-dmg.sh
```

The result is `dist/Notie-<version>.dmg` plus a `.sha256` file. See the comments at the top of the script for details.

## Icons

- **App icon** — `Notie/Assets.xcassets` → `AppIcon`.
- **Menu bar icon** — `Notie/Assets.xcassets` → `NotieIcon`. Choose it via right-click → **Status Bar Shows → Icon**.
- **Installer background** — `dmg/background.png` and `dmg/background@2x.png` (660 × 400 at 1× and 2×).

## Privacy

- **Local only** — your note stays in one text file in your Documents folder. Notie makes no network requests and logs nothing.
- **Clean builds** — `build-dmg.sh` builds on a temporary copy of the source, signs ad-hoc (no Apple ID, team ID or certificate), and scans the finished app for user names, home paths, e-mail addresses and secret-looking strings. If it finds any, it aborts and writes nothing.

## Good to know

- Global shortcuts use Carbon hot keys, so they work from any app without extra permissions.
- The app isn't sandboxed so it can read and write `~/Documents/Notie/`. It only touches that one folder.
- **About Notie** in the right-click menu opens this page on GitHub.

<br />

<p align="center"><sub>© nikolicfi</sub></p>
