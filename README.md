<h1 align="center">
  <img src="docs/icon.png" width="104" height="104" alt="">
  <br>
  Clips
</h1>

<p align="center">Clipboard history and text snippets for macOS</p>

<p align="center">
  <strong><a href="https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip">Download Clips for Mac</a></strong>
  <br>
  <sub>macOS 13 or later on Apple silicon, macOS 14 or later on Intel</sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark-panel-en.png">
    <img src="docs/light-panel-en.png" alt="Clips search panel showing recent text, a link, a color and a file" width="458">
  </picture>
</p>

To find a link you copied earlier, press <kbd>⇧⌘V</kbd> and type part of the address. Select the link with the arrow keys and press <kbd>Return</kbd>. If automatic paste is off, press <kbd>⌘V</kbd> in the app where you want the link.

## Installation

1. Unzip [Clips-Installer.zip](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip) and open **Clips Installer**.
2. Drag Clips onto the Applications folder on the right, or press <kbd>Return</kbd>.
3. Open Clips from Applications. A clipboard icon will appear in the menu bar.

The installer follows your Mac’s language and keeps any existing copy in place. Clips 1.1 supports English, Russian, German, Italian, Japanese, Ukrainian, Brazilian Portuguese and Simplified Chinese. Choose a language in General or follow macOS.

**In-app updates** are available from version 1.0.2. Open **About** and click **Check for Updates**. In 1.0.2 click **Download Update**. From 1.0.3 click **Install and Restart**. Both buttons install the update and reopen Clips. You can also enable [daily background updates](docs/README.en.md#updating-clips).

**Replacing Clips manually?** To keep your history, first turn off **Clear on quit** in **History**. Quit Clips and [replace the app in Finder](docs/README.en.md#updating-clips). Use this method for version 1.0.1.

Allow clipboard reading if macOS asks. To set up [automatic paste](docs/README.en.md#automatic-paste), go to **General** in Clips, turn on **Paste automatically after selection** and click **Set up automatic paste**. You can always paste manually with <kbd>⌘V</kbd>.

The app and installer are signed locally without a Developer ID certificate or Apple notarization. See [Apple’s guidance on unverified apps](https://support.apple.com/guide/mac-help/mh40616/mac) if macOS displays a warning. The [release page](https://github.com/wastrel-g/Clips/releases/latest) includes SHA-256 checksums and a standalone app archive.

## Search and snippets

In Clips 1.1, press <kbd>⌘F</kbd> in search to filter history by app, type or date. Right-click a result to edit a copy or read a QR code. You can also [collect consecutive copies into a queue](docs/README.en.md#working-with-several-items) and assign a shortcut to an individual snippet.

| Shortcut | Action |
| --- | --- |
| <kbd>⇧⌘V</kbd> | Search clipboard history and snippets |
| <kbd>⌃⌘V</kbd> | Open clipboard history |
| <kbd>⇧⌘B</kbd> | Choose a snippet |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Use plain text |
| <kbd>Esc</kbd> | Clear the search or close the panel |

Search works across text, links and filenames. You can also find a copied screenshot by typing a few words from it. Clips recognizes text in images on your Mac.

Press <kbd>⌘P</kbd> in the search panel to pin a history item. Press <kbd>⌘L</kbd> to [select several items](docs/README.en.md#working-with-several-items), join their text or paste them one at a time.

Save email replies, signatures and addresses as snippets. Turn on **Substitutions** to insert the current date, the contents of the clipboard or several recent entries at once.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark-editor-en.png">
    <img src="docs/light-editor-en.png" alt="Clips snippet editor showing an email reply alongside folders and saved snippets" width="820">
  </picture>
</p>

Moving from Clipy? Quit Clipy, open **General** in Clips and click **Choose database** under **Import from Clipy**. You can [bring over snippets alone or include clipboard history](docs/README.en.md#import-from-clipy).

## Privacy

Clips encrypts history and snippets on your Mac and stores the key in Keychain. By default, Clips keeps 30 entries, skips items marked as confidential and excludes several password managers. Some apps leave sensitive text unmarked. Pause recording before copying secrets.

The library stays on this Mac. Apple’s [Universal Clipboard](https://support.apple.com/102430) can share the current copy with nearby devices. In **Privacy**, choose **Keep copies from Clips on this Mac** to limit what Clips writes to the system clipboard.

Automatic updates are off by default. Checking for updates fetches a signed file from GitHub. The request contains no clipboard history or snippets.

## Build from source

With Command Line Tools and the macOS 27.3 SDK or later, run these commands from the repository root.

```sh
make test
make verify
```

The app is built at `build/Clips.app`. Run `make installer` to create `build/Clips-Installer.zip`.

[User guide](docs/README.en.md) &nbsp; [Русский](docs/README.ru.md) &nbsp; [Report an issue](https://github.com/wastrel-g/Clips/issues)

<p align="center"><sub>Created by <a href="https://github.com/wastrel-g">wstrl</a></sub></p>
