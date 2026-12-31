# Publishing a Powerline update

Every stable GitHub release from 2.10.0 onward needs an asset named `appcast.xml`. Powerline checks [the latest release feed](https://github.com/mweingartner/powerline/releases/latest/download/appcast.xml). The feed points to the versioned DMG, so a later release cannot silently change the file expected by a running update.

## Build and sign

1. Increase both `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`. Sparkle compares build numbers. Run `xcodegen generate` and run the [tests](../README.md#development-and-tests).
2. Archive the universal Release build with Developer ID signing and the hardened runtime. Use Xcode’s Developer ID distribution flow to notarize and export the app. Check the exported app with `xcrun stapler validate`, `codesign --verify --deep --strict` and `syspolicy_check distribution`.
3. Package the exported Powerline.app in a read-only disk image named `Powerline-X.Y.Z.dmg`. Include an Applications shortcut and preserve framework symlinks. Mount it, copy the app to a fresh folder and repeat the signature checks. Complete any disk image signing and stapling before creating the feed.
4. Write a short HTML fragment for the update window. Use the Sparkle tools from the pinned Swift package to generate the feed and checksum. With Derived Data in `.build/Release`, run the following command from the repository root, substituting your filenames.

```sh
Scripts/prepare-update.zsh \
  .build/Release/SourcePackages/artifacts/sparkle/Sparkle/bin \
  /path/to/Powerline-X.Y.Z.dmg /path/to/notes.html
```

The script reads the Powerline signing identity from the macOS Keychain account `com.mweingar.Powerline`. Keep a secure backup of the signing key. Only the public key belongs in the project. The script checks the public key against [Info.plist](../Powerline/Info.plist), signs the feed and DMG with Sparkle, and verifies both signatures. Editing either file afterward invalidates its signature.

## Publish and verify

Tag the tested commit as `vX.Y.Z`. Attach the final DMG, its `.dmg.sha256` checksum and `appcast.xml` together to the stable release. Keep prereleases separate. Make the release latest only when all files are present. Download the feed through the latest link above, verify its signature using Sparkle’s `sign_update --verify` with the same account and test **Check for Updates…** from an installed copy.
