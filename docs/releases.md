# Publishing Clips updates

Clips pins the public Ed25519 key in [Info.plist](../Resources/Info.plist). The updater verifies the release metadata and checks the signed size and SHA-256 digest of `Clips.zip` before unpacking it. Each user’s library has a separate encryption key.

## Before signing

1. Use a Git checkout with tags `v1.0.2`, `v1.0.4`, `v1.1.0`, `v1.1.1`, `v1.1.2`, `v1.1.3` and `v1.1.4`. Increase both `CFBundleShortVersionString` and `CFBundleVersion`. The client accepts three decimal version components and an increasing integer build number.
2. Run `make preflight` in a logged-in macOS session with the macOS 27.3 SDK or later, Python 3.11 or later and pip. This runs lint, normal and strict type checking, debug and optimized tests, the short measurement suite, manifest tests, update and rollback checks, installer checks, universal packaging and a comparison of ten screenshots.
3. Review any visual differences in `build/preview` before replacing individual images in `docs`. Check the panel, settings and editor with the keyboard and VoiceOver in all nine languages and both appearances. Confirm clipboard access and automatic paste in allowed and unapproved apps using disposable data.
4. The update fixture compiles the original clients and storage code from the 1.0.2, 1.1.0, 1.1.1, 1.1.2, 1.1.3 and 1.1.4 tags and the current updater. It uses a temporary feed key, database and bundle identifiers. It checks manual and automatic updates, deferral, launch failure, a stalled process and recovery with the original database. The 1.1.4 case covers manual and automatic upgrades from build 10 to 11, an existing 64 MiB limit, pinned history, a snippet shortcut and rollback before acknowledgement. The 1.1.3 case covers build 9 to 10, the saved 32 MiB limit, manual and automatic relaunch, and rollback before acknowledgement. The 1.1.2 case exercises builds 8 to 9 and checks that the original database stays byte-identical up to acknowledgement. It checks rollback, existing size limits and the new table after handover. The 1.1.1 case covers automatic and manual updates from build 7 to 8, including pinned history, a snippet shortcut and rollback before acknowledgement. The 1.1.0 case uses build 6 and a separate process. Keep the v1 database intact until the replacement confirms readiness and the old process has relinquished control. At that point a transaction creates a separate rowid table, writes the encrypted snippet manifest and individual records, reads them back and commits version 2. A missing, extra or unreadable row puts the library into read-only recovery. Failure before handover must restore the previous app and original data. Releases older than 1.1.1 cannot open a v2 library.

In 1.1.5, verify that large-folder edits survive a failed transaction, rapid changes to different snippets and an intervening move. Confirm that delayed media processing drains after the decoder window fills and is cancelled on lock. Test groups with different source markers on the first and last item. Include two origins that first differ beyond 255 characters. Each new source marker must fit the 1024-byte archive limit. Verify later exclusions after relaunch. The 1.1.4 client predates per-item source lists. On downgrade, keep the backup and avoid replaying a mixed-source group with older clients.

Since 1.1.4 the live store enables WAL on the first accepted write after handover. Keep synchronous FULL and a single transaction for each change. Test a quit during a transaction and an abrupt exit after commit, then reopen the disposable library from both 1.1.3 and 1.1.4. Check F8, undo, protected destinations and the confirmation fallback. Switch between Persian and English with the same panel and verify both directions.

The history table rebuild in 1.1.3 changes only physical layout. It uses the store queue after handover, verifies bodies and OCR, copies ciphertext, compares every row and commits the swap in one SQLite transaction. Existing v1 and v2 markers keep their meaning. A storage error rolls back the transaction. Temporary history and read-only recovery skip the rebuild.

`make rollback-check` also tests the 1.0.4 decoder against temporary preferences, pinned history and a snippet with a shortcut before migration. It runs in preflight without a signing key.

The release targets macOS 13 on Apple silicon and 14 on Intel. `Tools/CheckPlatforms.sh` checks each Mach-O slice against its bundle minimum. To evaluate Intel 13, run `make ventura-check` with a local Xcode selected through `DEVELOPER_DIR` if needed. Both binaries must link with fatal warnings and the required Swift libraries. Before lowering the Intel minimum, align the Makefile, Info.plist, installer and updater checks, then test installation, launch, history, paste, Keychain access, OCR, QR, languages and updating on an Intel Mac running Ventura. Rosetta on a newer system cannot validate this target.

## Intel Ventura test build

Use `make ventura-check` with a toolchain containing the Intel compatibility library. If Command Line Tools only provide Apple silicon slices, obtain the [Swift 6.3.2 macOS package](https://download.swift.org/swift-6.3.2-release/xcode/swift-6.3.2-RELEASE/swift-6.3.2-RELEASE-osx.pkg) from [Swift.org](https://www.swift.org/install/macos/). Keep the package on disk without installing it. Allow several GB of temporary space.

```sh
SWIFT_VENTURA_PKG="$HOME/Downloads/swift-6.3.2-RELEASE-osx.pkg" make ventura-candidate
```

The script checks the package digest and installer signature, expands it in a temporary directory and verifies the digest and architecture slices of `libswiftCompatibilityPacks.a`. A temporary Swift resource tree uses that one archive with the active compiler and SDK. The script runs both release build recipes with ad hoc signatures in an isolated copy and checks the bundle and Mach-O minimums. The updater reads the bundle minimum for each architecture. The candidate archives stay under `build/ventura-*`, separate from the update feed. Never publish them as a routine update. Record the Intel hardware tests above before changing distribution targets.

## Reproducible measurements

Use the same Mac, OS, SDK and power settings for both revisions. Pause heavy builds during timing. The measurements use the host architecture with `-Osize -whole-module-optimization`, private pasteboards, temporary SQLite databases, random test keys and synthetic data. They work offline without Clipy or the comparison directory.

- `make measure` runs the quick suite. It separates opening the panel, searching in memory, typing until a row is selected, pasting into a private pasteboard, editing and saving. The launch probe times a new test process through AppKit and an empty disposable session. It excludes login, Keychain prompts and app installation. The image test warms up Vision before counting decodes and OCR requests. For 100, 1,000 and 8,000 snippets, compare a one-character encrypted write with writing the affected folder. For each layout, time opening an encrypted library and verify every value outside the timing interval. The `.disk` row reports the closed database size in bytes. Reopen the alternative store as well. The large-folder case keeps all 8,000 in one folder.
- `make measure-long` runs the capture series, timer checks and a 30-minute test. Each of ten cycles has two minutes idle and one minute collecting and searching. The separate paced test runs three samples per mode with 80 copies spaced 250 ms apart. It records CPU and wakeups for equal work without polling for the arrival of each copy. The capture phases start at 15, 91, 179 and 313 ms. Each sends 20 copies 40 or 120 ms apart, or eight copies 600 ms apart. Both enabling collection after startup and starting with it enabled are exercised. The idle experiment waits for the bounded start-up polling period to end and exercises the 75 and 500 ms timers at eight offsets with single copies and pairs spaced 120 ms apart. A separate 91-second test verifies the real 30-second transition, idle CPU, wakeups and return to 75 ms. CPU counters do not measure battery life.
- The two commands print summaries and write numeric TSV files in `build/measure` with the scenario, unit, count, median, nearest-rank p95 for 20 or more samples, and comma-separated samples. Quick timings normally use one warm-up and 21 measured iterations. System files record the model, OS, architecture, SDK, compiler, power source and active power mode when available. Timings from different power profiles are not compared. If the power source is unavailable or the profile at the end of a run differs from the start, repeat the run under steady conditions. Interrupt wakeups and idle package wakeups are separate. CPU is a percentage of one core. Physical footprint, resident memory and process-lifetime peak use MiB. The billed-energy counter uses raw system units and cannot predict battery life.
- On successive quick runs with matching system information, `trends.tsv` flags a median more than 15% above the preceding median and above its p95 for review. A flag prompts a repeat. Check every correctness failure, including extra thumbnail generation, lost updates, queue bounds and selection order. Rerun noisy timings and investigate reproducible slowdowns on comparable hardware. Raw latency limits from a single Mac are unsuitable as release gates.

## Manual distribution

A manual release can be distributed without touching the signed channel. Run `make preflight` and package only `Clips-Installer.zip`, `Clips.dmg`, `Clips.zip` and their three-line `SHA256SUMS`. Use a clean staging directory. Never include a previous build’s feed. Keep the existing signed release as GitHub’s “Latest” so the stable feed URL still resolves. Link manual downloads by their exact tag. Include the **Clear on quit** warning and migration boundary, then verify every public archive, digest and signature described below. A manually installed newer version ignores an authenticated channel entry only when its version and build are both older. Verification errors and inconsistent version pairs still fail.

### Promoting an existing manual release

Use the original tested checkout and packages. Compare all three public downloads byte for byte with the preflight outputs and run `Tools/Package.sh verify`. Repackaging changes the ZIP digest. If the application has changed, prepare a new version and build instead.

For identical packages, run `make build/sign-update build/verify-feed`, then `build/sign-update build/Clips.app/Contents/Info.plist build/Clips.zip build/Clips-update.json` and `make checksums verify-checksums`. Upload only the signed feed and the new checksum file. Verify the versioned downloads before changing Latest. Update the release notes, switch Latest and check the public feed with the previous client.

## Signed release files

On the release Mac, run `make update-feed`. It runs preflight with the stable local code signing identity pinned by the public certificate fingerprint `RELEASE_IDENTITY` in the Makefile. It checks both archived bundles with `make verify-release-identity` before signing the final update metadata with the existing Ed25519 key in Keychain and generating `SHA256SUMS`. Missing identities, ad hoc archives and a mismatched release key stop the process. Development builds use ad hoc signing by default.

### Keep Keychain access stable

Starting with 1.1.2, the local distribution uses the same self-signed **Clips Local Code Signing** certificate and bundle identifier across builds. macOS can recognize the application through its [designated requirement](https://developer.apple.com/library/archive/technotes/tn2206/_index.html). The app requests the existing library key as before. Transitioning from an ad hoc build may require [one more authorization](https://support.apple.com/guide/keychain-access/kyca1331/mac). A one-time grant or a locked keychain can prompt again. Local code signing does not confer Developer ID status or Apple notarization.

Keep the certificate and its private key backed up securely on the release Mac. Never replace the identity as part of a routine build, change system trust settings or put private material in the repository. Both the app and installer need the same certificate. Use `codesign -d -r-` to compare the app’s designated requirement across releases. Test two distinct builds with the same signer on a disposable account using synthetic history, including a denied access case and a successful restart. For a switch to Developer ID use the separate notarization target and plan for a new consent prompt.

Run `make verify-checksums` to validate the exact four names, the digests, the pinned feed signature and the app archive. Any change to the app archive requires a new signed feed. If only the outer installer or disk image changes, run `Tools/Package.sh verify`, then `make checksums` and `make verify-checksums`.

The five release assets are `Clips-Installer.zip`, `Clips.dmg`, `Clips.zip`, `Clips-update.json` and `SHA256SUMS`. Keep the app ZIP byte for byte identical to the one embedded in the installer.

## Developer ID distribution

For a notarized build, use a Mac with a valid **Developer ID Application** identity and a saved [notarytool Keychain profile](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). Set `SIGN_IDENTITY` to the full identity name and `NOTARY_PROFILE` to that profile name. Keep account credentials in Keychain.

Run `Tools/Notarize.sh check` to check the identity and tools. Use `make notarized-update-feed` for this distribution. This target submits the app to Apple, staples its ticket, rebuilds the containers around that app, submits the installer and signed DMG, verifies the tickets and runs Gatekeeper assessment. It then signs the final feed and verifies the checksums. The ordinary `make update-feed` target does not submit anything to Apple.

## Publishing

1. Tag the tested commit with a `v` prefix. Create a draft release in English and attach all five assets. State the actual code-signing and notarization status. Include the warning about **Clear on quit** before any manual replacement instructions.
2. Compare the uploaded digests and sizes to the local files, then publish the release as the latest stable version. Verify anonymous downloads from the [public feed](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-update.json) and versioned release.
3. In the directory of downloaded assets run `shasum -a 256 -c SHA256SUMS`. From the trusted checkout run `build/verify-feed Resources/Info.plist /path/to/downloads`. Extract the archives, compare the embedded ZIP, verify both code signatures with `codesign --verify --strict --all-architectures` and verify the disk image with `hdiutil verify`.
4. Check first launch, relaunch, updating from the previous release, Keychain access and preserved sample history on clean Apple silicon and Intel Macs. Use normal browser downloads and keep macOS security checks enabled. Check both directions of Universal Clipboard on a paired test device.

## Signing key

Back up the **Clips release signing** Keychain item securely. Only the public key belongs in the repository. Losing the private key requires a manual installation to establish a new key.

For an independent distribution, use a separate bundle identifier, Keychain service and release URLs. Set your own certificate fingerprint in the Makefile and corresponding bundle identifiers in `Tools/VerifyReleaseIdentity.sh`. Build the signing tool with `make build/sign-update` and run `build/sign-update --create-key` once for that distribution. Put the printed public key in `ClipsUpdatePublicKey`. Run `build/sign-update --public-key` to check the existing key.
