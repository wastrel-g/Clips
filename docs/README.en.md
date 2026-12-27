# Using Clips on macOS

[Download Clips](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip) &nbsp; [Back to the README](../README.md) &nbsp; [Руководство на русском](guide.md)

## First launch

Unzip the download, open **Clips Installer** and drag Clips onto the blue folder, or press <kbd>Return</kbd>. The installer checks the archive and the app signature before copying it. If Clips already exists in Applications, the installer leaves it in place. If you cannot write to the system Applications folder, choose **Install for Me**. The success screen shows the destination. Click **Show in Finder** to reveal the installed copy.

<p align="center">
  <img src="installer.png" width="496" alt="The Clips installer. Drag the app on the left onto the folder on the right.">
</p>

To install with Finder, open [Clips.dmg](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg), drag Clips to Applications and eject the disk image. You can also unzip [Clips.zip](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.zip) directly into Applications.

Open Clips from Applications and copy a few sample lines. Clips starts recording with the next copy. If macOS denies clipboard reading, recording pauses. In **General**, open **Clipboard access settings** and allow Clips under **Paste from Other Apps**. Selecting an item replaces the contents of the clipboard.

## Automatic paste

In **General**, turn on **Paste automatically after selection**. Click **Set up automatic paste** to open the permission screen in **Privacy & Security**.

On [macOS 27.3 or later](https://developer.apple.com/news/?id=oqng0zjk), open **System & App Protection Override**. Click **+**, choose Clips from Applications, then use **Choose Apps** to allow just the apps where you want to paste. You can return to this screen to change the list.

On earlier systems, enable Clips in **Accessibility** or **Device Control and Data Access**. If Clips is missing, click **+** and select it from Applications.

In an app without permission, select a result in Clips and press <kbd>⌘V</kbd> to paste. Clips keeps the original entry even if you used **Paste and delete**.

## Updating Clips

The standalone installer leaves existing copies untouched. For manual replacement, use the DMG instructions below.

**Why macOS might ask for a password.** In a writable folder, Clips can replace its app without administrator privileges. After restarting, it asks Keychain for the key that decrypts your history and snippets. macOS checks the password. Clips never receives it.

Starting with 1.1.2, releases use a stable local signing certificate. When upgrading from 1.1.1 or earlier, macOS may [ask for permission again](https://support.apple.com/guide/keychain-access/kyca1331/mac). If you initiated an update from a trusted source and the system dialog specifically asks for Clips to access the **Clips** item, [Always Allow](https://support.apple.com/guide/keychain-access/kyca1243/mac) remembers access for that signing identity. Allowing access once or locking Keychain may result in another prompt. Cancel unexpected prompts and keep the original key.

**Upgrading from 1.1.0 or earlier.** If you may need to go back, save a copy of the closed [library folder](#local-storage) and keep its original Keychain key before launching the new app. Clips moves existing snippets to the 1.1.1 storage format after confirming startup. An empty library switches when you save snippets. Versions before 1.1.1 can’t open the migrated database. Updating from 1.1.1 to 1.1.2 keeps the same storage format. If migration fails, the original data remains available. Check free space and Keychain access before retrying.

**In Clips 1.0.2 or later**, open **About** and click **Check for Updates**. Choose **Download Update** in 1.0.2 or **Install and Restart** in newer versions. Clips downloads and verifies the archive, installs it and reopens About with the new version. Click **Copy version** to include the build number in a support request. If you have the latest release, Clips says **You’re up to date**.

Automatic updates are off by default. Enable **Install updates automatically** in **About** to check immediately, then every day, week or 30 days while Clips runs. The default is daily. Clips shows the date and time of the last successfully verified release check. When a check fails, automatic mode retries after an hour. Manual checks remain available on any schedule. A background update waits for the current paste, import, edit or search to finish. Choose **Later** to defer a staged update. Restarting through the updater keeps your history even when **Clear on quit** is enabled.

Starting with updates initiated by 1.0.3, the previous copy stays available until the new process opens the library and confirms that it is ready. If startup fails or times out, Clips attempts to restore the previous version.

**Manual replacement, including 1.0.1**. To keep your history, first turn off **Clear on quit** in **History**. Then choose **Quit Clips** in the menu bar. Open the latest [Clips.dmg](https://github.com/wastrel-g/Clips/releases/latest/download/Clips.dmg), drag Clips to the same Applications folder and choose **Replace**. Eject the disk image and reopen Clips. If you chose **Install for Me**, use the Applications folder in your home directory.

Clips requests a signed release file from GitHub and checks the archive against it before unpacking. The request sends no clipboard entries, snippets or account credentials. Automatic updates are off by default.

Keep the app named `Clips.app` in a writable Applications folder. If macOS runs it from a [temporary read-only location](https://developer.apple.com/documentation/fileprovider/nsfileprovidererror/providertranslocated), install it from the DMG with Finder. macOS may ask you to approve the app again after manual installation.

Expand **Local folder checks** to look for newer copies of Clips in a trusted folder and reveal them in Finder.

## Shortcuts

In General, choose **Language** to switch immediately or select **System**. Clips and its installer support English, Russian, German, Italian, Japanese, Ukrainian, Brazilian Portuguese, Simplified Chinese and Persian. System uses the first supported language in macOS preferences and defaults to English. A manual selection is saved in Clips. The installer and system permission dialogs follow macOS.

Change global shortcuts in **Shortcuts**. Clips identifies inactive shortcuts. Free the combination in the other app and retry, or choose another key. Disabling a folder releases its shortcut. To use the standard menu with folders, turn off **Show search in shortcut menus** in General.

| Shortcut | Action |
| --- | --- |
| ⇧⌘V | Search history and snippets |
| ⌃⌘V | Open history |
| ⇧⌘B | Open snippets |
| ⌃⌥⇧⌘V | Open settings |
| ↑ or ↓ | Move through results |
| Return | Choose the selected item |
| ⌘Return | Use plain text with the default settings |
| ⇧F10 | Open the selected item’s context menu |
| ⌘F | Open filters and saved searches |
| ⌘+ and ⌘− | Adjust the text size and row height |
| ⌘0 | Reset the text size |
| ⌘C | Copy the selected item when no search text is selected |
| ⌘⌫ | Delete one history item when the search field is empty |
| F8 | Paste the selected entry and delete after verification |
| ⌘Z | Undo a recent deletion with an empty search field |
| Space | Preview an item outside text entry |
| Esc | Clear the search or close the panel |
| ⌘N or ⇧⌘N | Create a snippet or folder in the editor |

Right-click a result to see its actions. Named links offer separate commands for the label and the address. If a local file has moved, you can copy its old path, choose a new file or delete the entry. Number shortcuts select only fully visible numbered rows. When numbers are hidden you can type digits into search.

With automatic paste available, select one history result and press **F8** (**fn F8** on some keyboards) for **Paste and delete**. A failed delivery keeps the item in history.

For plain text up to 4 KiB in an external text area with an empty selection, Clips uses the app’s existing Accessibility access to check the caret, change in length and just the inserted range. Only an unpinned item eligible for undo can be removed automatically. If the result is uncertain, check the paste, then choose **Delete pasted item** in the Clips menu or the panel’s actions menu. The Clips editor checks the insertion directly.

For ten seconds after deletion you can restore an ordinary item that fits within 16 MiB and the current history limits. Confidential or larger entries require confirmation before permanent deletion.

### Cycling through copies and choosing a paste format

Assign **Cycle Through Copies** in **Shortcuts**. Hold the modifiers and press the key once for the latest copy. Press again to move back through recent items. Release to use the selection once, or press Esc to cancel. Start again if you change apps or copy something else. This shortcut is unassigned by default.

In **General**, expand **Advanced**, find **Paste Rules by App** and choose **Add Destination App**. For each destination, keep the default, use plain text, preserve the original format or just copy for manual paste. Rules use the app’s bundle identifier and apply to the queue too. An explicit command takes priority. Rules cannot enable automatic paste, grant permissions or bypass recording exclusions.

## Search and copy actions

In Clips 1.1, press **⌘F** in search or history to open **History filters**. Combine the source app (including unknown sources), format, date and pinned status. The last seven days include today. A custom range includes both dates in local time. Click the active conditions to reset a single filter or choose **Reset all**. Items hidden by a filter keep their selection order.

If the original query has no matches, Clips checks the same keys on English, Russian and Ukrainian layouts. For example, `руддщ` can find `hello`. The entered query stays intact. Suggestions pause during marked text input.

Results from the start of each item appear first. Clips searches the rest of long text and recognition results in the background. Typing a new query cancels the previous one. If an older entry kept only part of its recognized text, enable recognition and choose **Recognize Text Again** on the original image, if available.

Right-click an entry to add tags or collections. Use **⌘F** to filter by either. Choose **Save Search and Filters** to reuse a query with its conditions. Saved searches run against your current history. You can rename or remove them without deleting any entries. Other queries aren’t saved automatically.

In **Menu**, expand **Advanced** to set the font size, use a monospaced preview or toggle syntax highlighting and **Quick Cleanup**. Highlighting works locally on small samples of JSON, HTML, Python, Swift and JavaScript. Clips never runs the code or loads external resources. Preview colors don’t affect what you paste.

Choose **Edit before pasting** from a text item's context menu. The editable copy uses plain text. Return inserts a line break, ⌘Z undoes an edit and Esc cancels. Choose **Copy** or **Paste** (⌘Return). The original item and pin stay intact.

Right-click an image and choose **Read QR code**. Select the image within a group if needed. Recognition runs locally on demand. Pick a code from the list if there are several, then use **Copy** or ⌘Return. Clips never opens a decoded link automatically. If the clipboard changes while the window is open, start the action again.

### Item Actions

Right-click a result or press **⇧F10** and choose **Item Actions**. Pick a specific object in a group. The available commands depend on its format and may take a moment to appear. Review the output before copying, pasting or saving. Esc returns to your selection.

* Remove known advertising parameters from an HTTP or HTTPS link. Clips skips cleanup for ambiguous URLs and links that appear signed or protected. Opening the address requires a separate command.
* Make a QR code from a link or text up to 1,200 UTF-8 bytes. Copy the image or save a PNG. Shorter text produces a less dense code.
* Resize the first frame of an image, up to 8,192 pixels on the long side and 12 megapixels in total, without enlarging it. Choose PNG, WebP or JPEG. JPEG has adjustable quality and replaces transparency with white. If the result exceeds the copy limit, you can still save it as a file.
* Validate, format or compact JSON while preserving key order, repeated keys and number spelling. Check a color sample and convert between HEX, RGB and HSL.
* Change case, remove extra spaces, join broken lines or correct a keyboard layout between English, Russian and Ukrainian. When Mac and PC key positions produce different results, choose the keyboard in the preview. Some Ukrainian characters also have a Windows variant. This leaves your system input source unchanged. **Quick Cleanup** can clean up phone numbers, amounts, invisible characters and quotation marks, quote a CSV field or escape text for HTML. Check the result before using it, especially in a spreadsheet.
* Reveal a local file in Finder. Renaming changes the actual file in the same folder and updates history references. Check both names before confirming. Clips won’t overwrite an existing file.

Drag a text item, link, image or existing file from the panel to another app. To drag several, mark them with **⌘L** and start from a marked row. Clips offers a copy on the dragging pasteboard. Your files stay in place and the system clipboard stays unchanged. Press Esc to cancel. Accepted formats depend on the receiving app.

## Working with several items

These commands are available in Clips 1.0.4 and later. Press ⇧⌘V to open the panel. If you use the standard menu, choose **Search** or **Select multiple…**.

**Pin an item.** Select a history entry and press ⌘P or right-click it and choose **Pin**. Press ⌘P again to unpin. Pins appear at the top and in their own section in the standard menu. Pinning preserves history order for substitutions such as `{{history:1}}`.

Pins count toward both history limits and survive scheduled cleanup and clearing on quit. When history fills up, Clips removes older unpinned items first. If pins fill the available space, increase the limits or unpin some items. To remove everything, clear history manually and choose **Clear all, including pinned items**. Confidential items cannot be pinned or included in a selection.

**Join text.** Press ⌘L or click the checklist by the search field. Click items in the order you want to use them. The numbers show the order of your selection. You can search between selections and keep items that are currently filtered out.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="dark-selection-en.png">
  <img src="light-selection-en.png" width="458" alt="Three history items numbered in selection order, with a separator menu and a One by one button">
</picture>

| In selection mode | Action |
| --- | --- |
| Space with an empty query, or ⇧Space | Select or deselect an item |
| ⌘↑ and ⌘↓ | Move a marked item earlier or later |
| ⌘R | Reverse the order |
| ⌘I | Toggle the preview |
| Return | Paste together, or copy when automatic paste is off |
| ⌘C | Copy the result when no search text is selected |
| ⌥Return | Start the queue |
| Esc | Close the preview, clear the query or leave selection mode |

Choose a new line, blank line, space, comma and space, tab or no separator. The preview shows the first 16,000 characters. Joining uses the full plain text up to your per-item limit. For items without text, use the queue.

**One by one.** For example, focus the first field of a form, select a name, phone number and address, and choose **One by one**. Clips prepares the name immediately. Move to the next field and choose **Next** in the Clips menu or open the panel and press ⌘N. Repeat for the address. When pasting manually, press ⌘V after each step. You control when to switch fields.

You can assign a global shortcut for **Next queued item** in settings. It is unassigned by default. After switching apps, choose **Continue here** or return to the original app. **Cancel queue** keeps all original items. The queue lives in memory and stops on session lock, cleanup or removal or replacement of a pending item. Verify each field before submitting a form.

Choose **Collect into queue** in the Clips menu. The indicator shows the count. Copy a city twice and a street once. All three steps remain available even if history merges duplicates. Choose **Finish collecting**, focus the first field and choose **Next**. For existing entries, use ⌘L and ⌥Return as before.

The counter shows the current step. In manual mode a prepared clipboard cannot confirm a completed field. Use **Back**, **Repeat** or **Skip** and choose **Finish** after checking the last field. You move between fields and submit the form yourself. The app switch check cannot distinguish windows of the same app.

Collection allows up to 256 copies and 32 MiB total, subject to your per-item limit. Pausing, locking and canceling clear the queue. Copies saved in history follow your retention settings.

## Import from Clipy

Quit Clipy. Open **General** in Clips, find **Import from Clipy** and click **Choose database**. For Clipy 1.4.2, the usual database path is

```text
~/Library/Application Support/com.clipy-app.Clipy/sqlite.db
```

Import snippets alone to preserve folder order and disabled items. Include history only if you trust its contents. Older items may lack privacy markers.

If you need more than 30 entries, increase the history limit first. Clips considers up to 1,000 recent items per import and gives existing entries priority. It skips duplicates, confidential items, disabled formats and ambiguous groups of clipboard formats. Clips reads the source without modifying it. For a database in WAL mode, Clips reads a private temporary copy and removes it when the import ends. A journal with pending writes blocks the import. Check the result before removing Clipy.

The import preserves the separate creation and last-use order of accepted entries. If the source changes, quit Clipy and try again. Direct import from older Realm databases is unavailable.

In **Edit snippets**, choose **Import XML** or **Export XML**. For a large collection, select every file from the same export together. Review new and matching folders before importing. You can skip exact duplicates or keep copies. Enable shortcuts and substitutions only for trusted files. Exports contain plain text, including disabled snippets. Store them privately.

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

Select a snippet and click the keyboard icon below the text to assign, change or remove its shortcut. Disabling a snippet or its folder releases the shortcut. Duplicates start without a shortcut. Review imported substitutions and shortcuts before enabling them. Conflicting shortcuts are skipped.

Choose **New Subfolder** from a folder’s context menu. Move folders between levels in the same menu. Before deleting a branch, review the affected items and choose whether to transfer its contents. Disabling a parent hides its branch and releases its shortcuts. Standard XML keeps the hierarchy. **Export Flat XML for Clipy** includes the path in each folder’s name.

Preview uses sample text. The editor flags incomplete and unknown expressions. Search in the editor covers the selected folder. Disabling a snippet or folder hides it from menus and search, and keeps it available in the editor.

**Add selected snippets to history** includes ordinary snippets selected for copying or pasting. Text from the clipboard or history is inserted literally. A result that uses these sources is excluded from automatic recording.

## Transfer to Another Mac

1. In **General**, expand **Advanced**. Under **Transfer to Another Mac**, choose **Export Archive**. Save the file with the `.clips` extension.
2. Select sections and set a unique password of at least ten characters. Store it separately. A forgotten password cannot be recovered. Appearance, snippets, tags, collections and saved filters are selected by default. Select history or pins separately to include their contents.
3. On the other Mac, choose **Import Archive**, select the file and enter the password. Review counts, duplicates, conflicts and unmatched references. Choose sections to import. Allow shortcuts and substitutions only for archives you trust.
4. **Merge** adds missing data and keeps customized local settings. **Replace Selected** asks for confirmation. Save your own archive before replacing data. If the imported history won’t fit, raise the limits or select fewer sections. A wrong password or damaged archive leaves the library unchanged.

Clips encrypts and authenticates the archive. Files are limited to 192 MiB. Tags and collections without their entries attach to matching local copies. File references contain paths. Move the actual files separately. The archive excludes temporary and confidential history, the Keychain key, system permissions, app rules and privacy settings. Review your selection carefully. Ordinary copies and saved queries can contain personal data.

Plain XML is still available for snippets. An encrypted recovery copy of a damaged library requires its original Keychain key.

## Privacy and other devices

In **Privacy**, confirm **Keep History in Memory Only** to hide your encrypted disk history. New entries, pins, tags, collections and saved searches disappear when you quit, update or turn off this mode. If the mode stays on, your next session starts empty. Turn it off to return to disk history with its own limits and cleanup settings. Snippets still save to disk. Only appearance and snippets can be transferred in this mode. Clips doesn’t clear the system clipboard, control macOS virtual memory or remove files you save yourself.

The encrypted library is local. Apple’s [Universal Clipboard](https://support.apple.com/102430) can share the current clipboard between nearby devices. **Skip Universal Clipboard** filters incoming copies that carry the remote marker. **Keep copies from Clips on this Mac** applies to outgoing copies made by Clips. It uses [currentHostOnly](https://developer.apple.com/documentation/appkit/nspasteboard/contentsoptions/currenthostonly). Clips always requests this for items marked confidential. Other apps control their own copies.

Screenshot recording is optional. Spotlight may report a file after you switch apps. Such files have no reliable source app. Turn on **Skip screenshots with an unknown source** to skip them. Image recognition runs on this Mac for up to eight images within the size budget per copy. Right-click a group to copy text from a specific image. Turning off previews or recognition preserves previously stored results. Use **Remove thumbnails and recognized text** to clear them. Turn off both features to skip reading local images for either purpose.

## Local storage

Clips encrypts history and snippets with AES-GCM before writing them to `~/Library/Application Support/dev.wstrl.Clips/library.sqlite`. Restoring this database requires the original Keychain key. XML exports are separate from the encrypted database.

Since 1.1.3, Clips reorganizes older encrypted history once after a successful launch. This can temporarily require extra disk space. If storage runs out, Clips rolls back the transaction and retries on a later launch. The layout remains readable by 1.1.2. Memory-only mode defers this operation.

Since version 1.1.4, Clips has used SQLite write-ahead logging for the active history. Quit Clips before making a backup. Copy the entire library directory, including any remaining journal files, and keep the original Keychain key. After a rollback, 1.1.3 uses the system language if you chose Persian.

New installations start with 30 items, 64 MiB per copy and 128 MiB of history. Updates preserve existing limits. The copy limit adds up the bytes of all accepted representations. History size includes encrypted payloads and an estimate for metadata and thumbnails. For a 128 MiB copy, set the per-item limit to 128 MiB and allow more space for history, for example 256 MiB. A group is skipped if an entire object is unavailable or filtered out. Search checks the first 10,000 characters of text and recognition results immediately and loads the rest on demand. Clips stores references to files, so moving a file may affect later pastes.

In **History**, turn on **Reduce idle activity** to check every half second after 30 seconds without copying. Releasing the left mouse button or pressing the right one briefly restores fast polling for 1.5 seconds. This uses no keystrokes or extra permissions. A detected change, app switch or opening history restores the fast interval. Two quick copies after inactivity may leave only the second one in history. Keep the default setting or start queue collection before copying a batch.

When recording starts or resumes, Clips checks every 10 ms for about half a second, then every 75 ms. During a series of copies the interval follows the observed pace, from 10 to 50 ms. Three to five checks without a change restore the normal interval. While collecting into the queue it checks every 25 ms. Actual timing depends on system load. Only the last of several rapid changes may be available. Polling stops during a pause, sleep or screen lock. Clips checks the source of each item in a group and discards the whole snapshot if an item is excluded or the group changes during a read. If a declared source exceeds 1024 bytes in UTF-8, Clips rejects the copy so two long names cannot collapse into one. Some apps omit source or privacy markers. Pause recording before copying secrets. Clearing history leaves snippets and the current clipboard intact.

If a write fails, retry while the original copy is still current. History settings show any pending cleanup. If Clips detects a damaged entry, it can open the library read-only. Choose **Save encrypted copy** in **Recovery** and keep the original Keychain key. When preferences cannot be decoded, Clips sets them aside. Resetting preferences leaves recording paused so you can review storage and privacy settings before resuming.

## Build and test

Use Command Line Tools with the macOS 27.3 SDK or later to build Clips. Building the optional DMG also requires Python 3.11 or later and pip. The packaging tools install their pinned Python dependencies in a virtual environment under `build`.

| Command | Result |
| --- | --- |
| `make check` | Type-check the Swift sources |
| `make test` | Run tests with a separate clipboard and temporary data |
| `make test-release` | Repeat the suite with production compiler optimizations |
| `make measure` | Measure startup, opening the panel and libraries, search, typing, saves, paste, XML and images. TSV files go in `build/measure` |
| `make measure-long` | Run capture trials and a 30-minute alternating idle and active test. Avoid concurrent builds |
| `make update-check` | Exercise updates from the v1.0.2, v1.1.0, v1.1.1 and v1.1.2 tags, restart and recovery after failed launches |
| `make rollback-check` | Read a sample library before migration and preferences with v1.0.4 |
| `make ventura-check` | Build and verify both universal products for macOS 13 in a temporary directory |
| `make ventura-candidate` | Save both archives for [Intel Ventura validation](releases.md#intel-ventura-test-build) separately from distribution artifacts |
| `make verify` | Build Clips and check both architectures and the code signature |
| `make preview` | Run interface checks with sample data and save screenshots |
| `make installer` | Build the standalone installer |
| `make installer-check` | Test installation in a temporary directory |
| `make package` | Build and verify the app archive, installer and DMG |

Use `make preflight` in a logged-in macOS session for the standard release checks, including strict Swift concurrency and comparison against the screenshots in this repository. Clone the repository with tags for the historical tests. Run `make measure-long` separately. See [measurement details](releases.md) for parameters and output.

Maintainers can follow the [release signing instructions](releases.md).

When [reporting an issue](https://github.com/wastrel-g/Clips/issues), include the Clips and macOS versions, your Mac’s processor and steps to reproduce the problem using sample text. Keep personal history and Keychain data out of the report.
