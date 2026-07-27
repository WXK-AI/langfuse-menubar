# Releasing Langfuse Menubar

The repository has two GitHub Actions workflows:

- **CI** runs on pushes to `main`, pull requests, and manual dispatch. It
  regenerates the Xcode project, runs the full test suite, and performs a
  universal Release build with code signing disabled.
- **Release** runs on every push to `main`, manually, and for tags matching
  `vX.Y.Z`. It runs the same build and tests, creates a universal ZIP, and
  publishes either an ad-hoc-signed build or a Developer ID–signed, notarized,
  and stapled build.

## Automatic latest build

Every successful Release workflow run for `main` moves the `continuous` tag to
that commit and creates or updates a public prerelease:

- Release: `https://github.com/WXK-AI/langfuse-menubar/releases/tag/continuous`
- Stable asset:
  `https://github.com/WXK-AI/langfuse-menubar/releases/download/continuous/LangfuseMenubar-latest-macos.zip`

The filename and URL remain stable while the contents and SHA-256 checksum are
replaced with the latest verified build.

If Apple signing secrets are unavailable, the public build is ad-hoc signed and
the release is marked as a prerelease. macOS may require
**Control-click → Open**, and Launch at Login may not behave like the final
signed application.

## Manual package

1. Open **Actions → Release → Run workflow**.
2. Enter a numeric version such as `0.1.0`.
3. Choose whether to create a GitHub Release.
4. Download the workflow artifact, or the GitHub Release when publishing is
   enabled.

## Optional repository variable

Set this Actions variable under **Settings → Secrets and variables → Actions →
Variables**:

| Variable | Purpose |
|---|---|
| `MACOS_BUNDLE_IDENTIFIER` | Release bundle identifier. Defaults to `com.local.LangfuseMenubar`. |

Use a stable reverse-DNS identifier before distributing the app.

## Apple signing and notarization secrets

Set all of the following Actions secrets to enable the signed path:

| Secret | Value |
|---|---|
| `MACOS_CERTIFICATE_P12_BASE64` | Developer ID Application certificate and private key exported as `.p12`, then base64 encoded as one line. |
| `MACOS_CERTIFICATE_PASSWORD` | Password used when exporting the `.p12`. |
| `MACOS_SIGNING_IDENTITY` | Full identity name, such as `Developer ID Application: Example (TEAMID)`. |
| `APPLE_ID` | Apple Account used for notarization. |
| `APPLE_TEAM_ID` | Ten-character Apple Developer team identifier. |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password created for the Apple Account. |

The workflow imports the certificate into a temporary keychain, signs the app
with hardened runtime and the project entitlements, submits it to Apple
notarization, staples the ticket, packages the app, and removes the temporary
keychain. Secrets are never committed to the repository.

If any required secret is missing, the signed path is skipped and the ad-hoc
artifact is published as a clearly labelled prerelease. This keeps downloads
available while avoiding any claim that an unsigned build is notarized.

## Create a release

### Tag-driven release

After the manual product checks pass:

```bash
git tag v0.1.0
git push origin v0.1.0
```

The tag starts the Release workflow. With all Apple secrets configured, the
workflow publishes the signed and notarized ZIP as a normal release. Without
them, it publishes the ad-hoc build as a public prerelease.

### Manual release

Run the Release workflow manually and enable **Publish the package as a GitHub
Release**. The workflow creates tag `v<version>` at the selected commit if it
does not already exist.

## Local release package

Requirements:

- macOS 14 or newer
- Xcode
- XcodeGen

Run:

```bash
VERSION=0.1.0 BUILD_NUMBER=1 scripts/package-release.sh
```

Optional environment variables:

| Variable | Default | Purpose |
|---|---|---|
| `RUN_TESTS` | `1` | Set to `0` only when tests already passed in the same source state. |
| `OUTPUT_DIR` | `build/release` | Destination for ZIP and checksum. |
| `DERIVED_DATA_PATH` | `build/DerivedData` | Isolated Xcode derived-data directory. |
| `BUNDLE_IDENTIFIER` | `com.local.LangfuseMenubar` | Bundle identifier override. |

The local script builds both `arm64` and `x86_64`, applies an ad-hoc signature,
verifies that signature, and creates a ZIP plus SHA-256 checksum.

## Manual checks before a signed release

1. Connect to a real Langfuse Cloud or self-hosted project.
2. Confirm all metrics, latest activity, stale/offline states, and manual
   refresh.
3. Verify the menu-bar template icon in light and dark mode.
4. Trigger the first threshold breach and verify the notification permission
   prompt and delivered notification.
5. Verify launch at login using the Developer ID–signed build.
6. Check the app icon at common Finder and Applications sizes.
7. Download the final GitHub artifact on a clean Mac and open it.
