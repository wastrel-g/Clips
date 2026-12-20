# Publishing Clips updates

Clips accepts updates signed with the release key whose public half is pinned in `Resources/Info.plist`. The app uses CryptoKit to verify the Ed25519 signature on the release data and checks the downloaded ZIP against the signed size and SHA-256 digest. The update key is separate from the key that protects each user’s history.

## Before publishing

1. Increase both `CFBundleShortVersionString` and `CFBundleVersion`. Use a three-part version number such as `1.0.3` and a higher integer build number.
2. Run `make lint check test`, `make update-check` and `make preview`. The update test builds two apps with a temporary identity, sample data and an in-memory signing key. It checks automatic updates, manual updates, rollback, relaunch and data retention.
3. On the release Mac, run `make update-feed`. The signing tool uses the **Clips release signing** item in the login Keychain. It stops if the public key in the app does not match.
4. Tag the tested commit as `v` followed by the version number. Create a draft release and attach `Clips.zip`, `Clips-update.json`, `Clips.dmg`, `Clips-Installer.zip` and `SHA256SUMS`. Keep the signed ZIP unchanged. Regenerate checksums if you repack the outer installer archive.
5. Check every uploaded file against its local copy. Publish the release as the latest stable version. Verify that [the public feed](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-update.json) and the versioned app archive download without authentication.

## Signing key

Back up the release key securely. Only the public key belongs in the repository. Losing the private key requires a manual installation to establish a new key.

For an independent distribution, use a separate bundle identifier, Keychain service and release URLs. Build the signing tool with `make build/sign-update` and run `build/sign-update --create-key` once for that distribution. Put the printed public key in `ClipsUpdatePublicKey`. Run `build/sign-update --public-key` to check the existing key.
