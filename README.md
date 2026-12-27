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
2. Drag Clips onto the Applications folder, or press <kbd>Return</kbd>.
3. Open Clips from Applications. A clipboard icon will appear in the menu bar.

The installer follows your Mac’s language and keeps any existing copy in place. Clips supports English, Russian, German, Italian, Japanese, Ukrainian, Brazilian Portuguese, Simplified Chinese and Persian. Choose a language in General or follow macOS.

**Updating Clips** In Clips 1.0.2 or later, open **About → Check for Updates**. Choose **Install and Restart** (**Download Update** in 1.0.2). Clips checks the signature and archive before installing. [Update instructions and manual installation](docs/README.en.md#updating-clips) cover older copies and the DMG.

Starting with 1.1.2, release builds use a stable local signing certificate. When upgrading from 1.1.1 or earlier, macOS may ask once to let Clips use the encryption key for your history and snippets. [Learn about Keychain access](docs/README.en.md#updating-clips).

If you’re running 1.1.0 or earlier and may need to roll back, back up your closed library and keep its Keychain key before updating. Those versions cannot open the migrated snippet store. For manual replacement, turn off **Clear on quit** in **History** before quitting to keep your entries.

Allow clipboard reading if macOS asks. To set up [automatic paste](docs/README.en.md#automatic-paste), go to **General** in Clips, turn on **Paste automatically after selection** and click **Set up automatic paste**. You can always paste manually with <kbd>⌘V</kbd>.

The app and installer are signed locally without a Developer ID certificate or Apple notarization. See [Apple’s guidance on unverified apps](https://support.apple.com/guide/mac-help/mh40616/mac) if macOS displays a warning. The [release page](https://github.com/wastrel-g/Clips/releases/tag/v1.1.5) includes SHA-256 checksums and a standalone app archive.

## What’s new in 1.1.5

Clips adapts its checks during a burst of copies. It keeps each item’s source when a group comes from several apps and discards an incomplete group. Two copies that replace one another between checks can still leave only the last item in history.

The history menu can reuse an unchanged list. Search checks large text in blocks and still looks past the preview. Editing an individual snippet in a large folder can save just that change. If many images arrive at once, Clips queues the remaining previews by entry ID and checks that each copy is still current before processing it.

## Previously in 1.1.4

On a new installation, Clips accepts up to 64 MiB per copy. Existing limits stay in place. With automatic paste enabled, press **F8** on a history result to paste and delete. If Clips cannot verify the insertion, it keeps the entry for confirmation. You can undo eligible deletions for ten seconds. See the [guide](docs/README.en.md#local-storage) for storage and idle polling.

## Search and snippets

Right-click a result or press <kbd>⇧F10</kbd> and choose **Item Actions**. Clean a link, create a QR code, resize an image, format JSON or fix a keyboard layout. Check the preview and copy the result. The original stays in history. Drag a result directly into another app to leave your clipboard untouched.

Use <kbd>⌘F</kbd> to filter history by app, type, date, pin, tag or collection. Save a search only when you want to reuse it. Press <kbd>⌘+</kbd> or <kbd>⌘−</kbd> to resize the text and <kbd>⌘0</kbd> to reset it.

| Shortcut | Action |
| --- | --- |
| <kbd>⇧⌘V</kbd> | Search clipboard history and snippets |
| <kbd>⌃⌘V</kbd> | Open clipboard history |
| <kbd>⇧⌘B</kbd> | Choose a snippet |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Use plain text |
| <kbd>Esc</kbd> | Clear the search or close the panel |

Search works across text, links and filenames. You can also find a copied screenshot by typing a few words from it. Clips recognizes text in images on your Mac.

Press <kbd>⌘P</kbd> in the search panel to pin a history item. Press <kbd>⌘L</kbd> to [select several items](docs/README.en.md#working-with-several-items), join their text or paste them one at a time.

Organize replies, signatures and addresses in nested snippet folders. Turn on **Substitutions** to insert the current date, the contents of the clipboard or several recent entries at once.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark-editor-en.png">
    <img src="docs/light-editor-en.png" alt="Clips snippet editor showing an email reply alongside folders and saved snippets" width="820">
  </picture>
</p>

Moving from Clipy? Quit Clipy, open **General** in Clips and click **Choose database** under **Import from Clipy**. You can [bring over snippets alone or include clipboard history](docs/README.en.md#import-from-clipy).

**Optional controls**. In Shortcuts, assign **Cycle Through Copies**. Hold its modifiers, press the key to step through recent copies, then release to use the selection. In **General → Advanced**, set **Paste Rules by App** for destinations that need plain text or manual paste.

## Privacy

Clips encrypts history and snippets on your Mac and stores the key in Keychain. By default, Clips keeps 30 entries, skips items marked as confidential and excludes several password managers. Some apps leave sensitive text unmarked. Pause recording before copying secrets.

Enable **Keep History in Memory Only** in Privacy to hide the disk history temporarily. New entries disappear when you leave this mode, quit or update. Snippets still save to disk. To move selected data with a password, open [Transfer to Another Mac](docs/README.en.md#transfer-to-another-mac) in **General → Advanced**.

The library stays on this Mac. Apple’s [Universal Clipboard](https://support.apple.com/102430) can share the current copy with nearby devices. In **Privacy**, choose **Keep copies from Clips on this Mac** to limit what Clips writes to the system clipboard.

Automatic updates are off by default. Checking for updates fetches a signed file from GitHub. The request contains no clipboard history or snippets.

## Build from source

With Command Line Tools and the macOS 27.3 SDK or later, run these commands from the repository root.

```sh
make test
make verify
make measure
```

The app is built at `build/Clips.app`. Run `make installer` to create `build/Clips-Installer.zip`.

[User guide](docs/README.en.md) &nbsp; [Русский](docs/README.ru.md) &nbsp; [Report an issue](https://github.com/wastrel-g/Clips/issues)

<p align="center"><sub>Created by <a href="https://github.com/wastrel-g">wstrl</a></sub></p>
