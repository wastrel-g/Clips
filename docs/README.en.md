<h1 align="center">
  <img src="icon.png" width="104" height="104" alt="">
  <br>
  Clips
</h1>

<p align="center">Clipboard history and text snippets for macOS</p>

<p align="center">
  <strong><a href="https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg">Download Clips for Mac</a></strong>
  <br>
  <sub>macOS 13 or later on Apple silicon, macOS 14 or later on Intel</sub>
</p>

Copied a link, then copied something else? Press <kbd>⇧⌘V</kbd>, type part of the address and choose a result with the arrow keys. Press <kbd>Return</kbd> to select it. If automatic paste is unavailable, press <kbd>⌘V</kbd> in the destination app.

## Installation

1. Open [Clips.dmg](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg) and drag Clips into Applications.
2. Eject the disk image and open Clips from Applications. Look for the clipboard icon in the menu bar.
3. Allow clipboard reading if macOS asks. To enable automatic paste, grant Clips Accessibility access in General settings. Manual paste works without it.

The app uses the system language and supports English and Russian. The [release page](https://github.com/wastrel-g/Clips/releases/latest) also includes a standalone installer in Russian, an app archive and SHA-256 checksums. These builds are signed locally, without a Developer ID certificate or Apple notarization. See [Apple’s guidance about unverified apps](https://support.apple.com/guide/mac-help/mh40616/mac) if macOS displays a warning.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| <kbd>⇧⌘V</kbd> | Search clipboard history and snippets |
| <kbd>⌃⌘V</kbd> | Open history |
| <kbd>⇧⌘B</kbd> | Browse snippets |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Use plain text |
| <kbd>Esc</kbd> | Clear the search or close the panel |

Search matches text, links, filenames and text recognized in copied images. Image recognition runs on your Mac. Save recurring replies as snippets and enable substitutions to insert a date, the current clipboard or earlier entries.

To migrate from Clipy, quit Clipy and open General in Clips. Choose the Clipy database and import snippets alone or include clipboard history. The original database is opened for reading only.

## Privacy

Clips encrypts history and snippets locally and stores the key in Keychain. By default it keeps 30 entries, skips items marked as confidential and excludes several password managers. Some apps leave sensitive text unmarked. Pause recording before copying secrets.

## Build from source

Run these commands from the repository root on a Mac with Command Line Tools installed.

```sh
make test
make verify
```

The app is built at `build/Clips.app`. Run `make installer` to build the standalone installer. Packaging the optional DMG also requires Python 3.11 or later and pip.

[Русский](../README.md) &nbsp; [Report an issue](https://github.com/wastrel-g/Clips/issues)

<p align="center"><sub>Created by <a href="https://github.com/wastrel-g">wstrl</a></sub></p>
