# Publishing Clips updates

Clips pins the public Ed25519 key in [Info.plist](../Resources/Info.plist). The updater verifies the release metadata and checks the signed size and SHA-256 digest of `Clips.zip` before unpacking it. Each user’s library has a separate encryption key.

## Before signing

1. Use a Git checkout with the `v1.0.2` tag. Increase both `CFBundleShortVersionString` and `CFBundleVersion`. The client accepts three decimal version components and an increasing integer build number.
2. Run `make preflight` in a logged-in macOS session with the macOS 27.3 SDK or later, Python 3.11 or later and pip. This runs lint, normal and strict type checking, debug and optimized tests, manifest tests, update and installer checks, universal packaging and a comparison of ten screenshots. Run `make measure` for the larger search and XML workloads.
3. Review any visual differences in `build/preview` before replacing individual images in `docs`. Check the panel, settings and editor with the keyboard and VoiceOver in all eight languages and both appearances. Confirm clipboard access and automatic paste in allowed and unapproved apps using disposable data.
4. The update fixture compiles the original client and storage code from the 1.0.2 tag, followed by isolated tests of the current updater. It uses a temporary feed key, database and bundle identifiers. It checks manual and automatic updates, deferral, launch failure, a stalled process and recovery with the original database. Keep migrations readable by the retiring binary until the new session acknowledges readiness.

Run `make rollback-check` with the `v1.0.4` tag to test the old decoder against temporary preferences, pinned history and a snippet with a shortcut. Keep this check separate from publishing.

The release targets macOS 13 on Apple silicon and 14 on Intel. `Tools/CheckPlatforms.sh` checks each Mach-O slice against its bundle minimum. To evaluate Intel 13, run `make ventura-check` with a local Xcode selected through `DEVELOPER_DIR` if needed. Both binaries must link with fatal warnings and the required Swift libraries. Before lowering the Intel minimum, align the Makefile, Info.plist, installer and updater checks, then test installation, launch, history, paste, OCR, QR, languages and updating on an Intel Mac running Ventura. Rosetta on a newer system cannot validate this target.

## Release files

On the release Mac, run `make update-feed`. The command repeats preflight, packages the universal app, signs the final update metadata in Keychain and generates `SHA256SUMS`. It stops on a public key mismatch. The default build uses local ad hoc code signing.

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

For an independent distribution, use a separate bundle identifier, Keychain service and release URLs. Build the signing tool with `make build/sign-update` and run `build/sign-update --create-key` once for that distribution. Put the printed public key in `ClipsUpdatePublicKey`. Run `build/sign-update --public-key` to check the existing key.
