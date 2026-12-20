# Using Clips on macOS

[Download Clips](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip) &nbsp; [Back to the README](../README.md) &nbsp; [Руководство на русском](guide.md)

## First launch

Open the installer and drag Clips onto the blue folder, or press <kbd>Return</kbd>. The installer checks the archive and the app signature before copying it. If Clips already exists in Applications, the installer leaves it in place. If you cannot write to the system Applications folder, you can install the app for your account.

<p align="center">
  <img src="installer.png" width="496" alt="The Clips installer. Drag the app on the left onto the folder on the right.">
</p>

To install with Finder, open [Clips.dmg](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg), drag Clips to Applications and eject the disk image. You can also unzip [Clips.zip](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.zip) directly into Applications.

Open Clips from Applications and copy a few sample lines. Clips starts recording with the next copy. If macOS denies clipboard reading, recording pauses. Selecting an item replaces the contents of the clipboard.

## Automatic paste

In **General**, turn on **Paste automatically after selection**. Click **Open Settings** to open the permission screen in **Privacy & Security**.

On [macOS 27.3 or later](https://developer.apple.com/news/?id=oqng0zjk), open **System & App Protection Override**. Click **+**, choose Clips from Applications, then use **Choose Apps** to allow just the apps where you want to paste. You can return to this screen to change the list.

On earlier systems, enable Clips in **Accessibility** or **Device Control and Data Access**. If Clips is missing, click **+** and select it from Applications.

In an app without permission, select a result in Clips and press <kbd>⌘V</kbd> to paste. Clips keeps the original entry even if you used **Paste and delete**.

## Updating Clips

When updating **from 1.0.1**, check that **Clear on quit** is off in **History** if you want to keep those entries. Choose **Quit Clips** in the menu bar. Open the latest [Clips.dmg](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg), drag Clips to Applications and choose **Replace**. Eject the disk image and open Clips from Applications.

**From 1.0.2**, open **About** and click **Check for Updates**. If a newer version is available, **Download Update** downloads it, verifies it and restarts Clips. The About window shows the installed version. If you already have the latest release, Clips says **You’re up to date**.

Turn on **Install updates automatically** to check immediately and then daily while Clips is running. Clips waits for an active paste, import or snippet edit to finish before restarting in the background. Update restarts keep your history even if you normally clear it on quit.

Clips requests a signed release file from GitHub and checks the archive against it before unpacking. The request sends no clipboard entries, snippets or account credentials. Automatic updates are off by default.

Keep the app named `Clips.app` in a writable Applications folder. If macOS runs it from a [temporary read-only location](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror/providertranslocated), install it from the DMG with Finder. macOS may ask you to approve the app or allow Keychain access again.

Expand **Local folder checks** to look for newer copies of Clips in a trusted folder and reveal them in Finder.

## Shortcuts

Change global shortcuts in **Shortcuts**. If a shortcut conflicts with another app, choose a different combination. To use the standard menu with folders, turn off **Show search in shortcut menus** in General.

| Shortcut | Action |
| --- | --- |
| ⇧⌘V | Search history and snippets |
| ⌃⌘V | Open history |
| ⇧⌘B | Open snippets |
| ⌃⌥⇧⌘V | Open settings |
| ↑ or ↓ | Move through results |
| Return | Choose the selected item |
| ⌘Return | Use plain text with the default settings |
| ⌘C | Copy the selected item when no search text is selected |
| ⌘⌫ | Delete one history item when the search field is empty |
| Esc | Clear the search or close the panel |
| ⌘N or ⇧⌘N | Create a snippet or folder in the editor |

Right-click a result to see its actions. For an image with recognized text, you can copy the text separately. If you assign a shortcut to paste and delete, Clips keeps the original entry when automatic paste is unavailable. The destination app does not confirm whether it accepted the paste.

## Import from Clipy

Quit Clipy. Open **General** in Clips, find **Import from Clipy** and click **Choose database**. For Clipy 1.4.2, the usual database path is

```text
~/Library/Application Support/com.clipy-app.Clipy/sqlite.db
```

Import snippets alone to preserve folder order and disabled items. Include history only if you trust its contents. Older items may lack privacy markers.

If you need more than 30 entries, increase the history limit first. Clips considers up to 1,000 recent items per import and gives existing entries priority. It skips duplicates, confidential items, disabled formats and ambiguous groups of clipboard formats. The source database opens for reading only. Check the result before removing Clipy.

You can also import or export XML from **Edit snippets**. XML exports contain plain text, so keep them private. Direct import from older Realm databases is unavailable.

## Snippets

Choose **Edit snippets** from the menu bar and create a snippet. Clips creates the first folder for you and saves edits automatically. Enable **Substitutions** to use expressions in the snippet body.

| Expression | Result |
| --- | --- |
| `{{date:yyyy-MM-dd}}` | Today’s date |
| `{{date+1d}}` | Tomorrow’s date |
| `{{time}}` | Current time |
| `{{clipboard\|trim}}` | Clipboard text without surrounding whitespace |
| `{{history:1..3}}` | The first three entries on separate lines |
| `{{cursor}}` | Cursor position after automatic paste in supported fields |
| `{{uuid}}` | A new identifier |

Text from the clipboard or history is inserted literally. Clips does not evaluate expressions inside that text or automatically save the expanded result to history.

## Local storage

Clips encrypts history and snippets with AES-GCM before writing them to `~/Library/Application Support/dev.wstrl.Clips/library.sqlite`. Restoring this database requires the original Keychain key. XML exports are separate from the encrypted database.

The default limits are 30 items, 16 MiB per item and 128 MiB of history. Search indexes up to 10,000 characters per text item and per recognition result. Clips stores references to files, so moving a file may affect later pastes.

Clips checks for clipboard changes every 75 ms and may only capture the last of several rapid copies. Some apps omit source or privacy markers. Pause recording before copying secrets. Clearing history leaves snippets and the current clipboard intact.

## Build and test

Use Command Line Tools with the macOS 27.3 SDK or later to build Clips. Building the optional DMG also requires Python 3.11 or later and pip. The packaging tools install their pinned Python dependencies in a virtual environment under `build`.

| Command | Result |
| --- | --- |
| `make check` | Type-check the Swift sources |
| `make test` | Run tests with a separate clipboard and temporary data |
| `make update-check` | Test automatic and manual updates with two isolated builds and a temporary signing key |
| `make verify` | Build Clips and check both architectures and the code signature |
| `make preview` | Run interface checks with sample data and save screenshots |
| `make installer` | Build the standalone installer |
| `make installer-check` | Test installation in a temporary directory |
| `make package` | Build and verify the app archive, installer and DMG |

Maintainers can follow the [release signing instructions](releases.md).

When [reporting an issue](https://github.com/wastrel-g/Clips/issues), include the Clips and macOS versions, your Mac’s processor and steps to reproduce the problem using sample text. Keep personal history and Keychain data out of the report.
