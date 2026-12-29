# Trio

[简体中文](README.zh-CN.md) · [Documentation Website](https://kzwrime.github.io/Trio/) · [Changelog](https://kzwrime.github.io/Trio/changelog.html) · [Security Policy](SECURITY.md)

Trio is a native macOS menu bar utility integrating a window switcher, clipboard history, screenshot capture and annotation, scrolling capture, and region screen recording. Built with Swift and AppKit with zero third-party dependencies.

- **Platform**: macOS 14.0 or later (universal binary: `arm64` and `x86_64`)
- **Verified Environment**: macOS 26.6 (Apple silicon)
- **Footprint**: approximately 4.7 MB, menu bar only (`LSUIElement`)
- **Network Isolation**: kernel sandbox disables network access and subprocess creation in the main process

## Download

- **[Download Trio 1.1.1 (`Trio-1.1.1-universal.zip`, 1.8 MB)](https://github.com/kzwrime/Trio/releases/latest/download/Trio-1.1.1-universal.zip)**
- [SHA256SUMS.txt](https://github.com/kzwrime/Trio/releases/latest/download/SHA256SUMS.txt) (`6e19737237a97520a479f563872d72734b181ab2d706b8eb3afb94b3f895b2b0`)
- [Changelog](CHANGELOG.md) ([Online](https://kzwrime.github.io/Trio/changelog.html))
- [All Releases](https://github.com/kzwrime/Trio/releases/latest)

Because this release is signed with a local self-signed certificate and is not notarized by Apple, clear the quarantine attribute before first launch:

```zsh
shasum -a 256 -c SHA256SUMS.txt
ditto -x -k Trio-1.1.1-universal.zip /Applications/
xattr -dr com.apple.quarantine /Applications/Trio.app
open -a /Applications/Trio.app
```

## Documentation

Full user documentation — installation, Gatekeeper handling, system permissions, keyboard shortcuts, security boundaries, and uninstallation — is published in Chinese and English at:

**[https://kzwrime.github.io/Trio/](https://kzwrime.github.io/Trio/)**

## Build from Source

Requires Xcode Command Line Tools (`xcode-select --install`).

```zsh
git clone https://github.com/kzwrime/Trio.git
cd Trio

# Run core logic unit tests
./Scripts/test.sh

# Build universal Trio.app to ./dist/Trio.app
./Scripts/build.sh

# Install and launch
ditto ./dist/Trio.app /Applications/Trio.app
open -a /Applications/Trio.app
```

Build caches and a local self-signed code-signing keychain are stored under `./.build-work` by default (override with `TRIO_WORK_DIR`). The `signing/` directory contains private key material and is excluded by `.gitignore`. **Never commit or distribute `.build-work/signing`.**

## Required Permissions

1. **Accessibility** (`Privacy_Accessibility`) — window switching, automatic scrolling capture, and pasting clipboard entries.
2. **Screen Recording** (`Privacy_ScreenCapture`) — screenshots, window thumbnails/previews, scrolling capture, and recording. Relaunch Trio after granting.
3. **Paste from Other Apps** (`Privacy_Pasteboard`) — recommended to set to *Allow* to prevent repeated system prompts.

## Repository Layout

| Path | Description |
| --- | --- |
| `Sources/TrioCore` | Pure logic without AppKit dependencies (window ranking/search, stitching, clipboard policy/encryption, annotation rendering) |
| `Sources/CSystem` | Dynamic lookup wrapper for the process sandbox and private window management interfaces |
| `Sources/Trio` | AppKit UI, global hotkeys, capture overlay, recording, and system integration |
| `Tests/TrioCoreTests` | Unit tests for `TrioCore` |
| `Scripts/` | Build, test, signing, release, and harness scripts |
| `docs/` | Bilingual static documentation site deployed to GitHub Pages |

## Default Shortcuts

| Action | Shortcut |
| --- | --- |
| Switch windows (add `⇧` to reverse) | `⌥Tab` |
| Switch windows of current app | ``⌥` `` |
| Clipboard history | `⌥V` |
| Capture screenshot | `⌥A` |
| Capture and pin to screen | `⌥S` |
| Delayed capture (press again to cancel) | `⌥⇧A` |
| Record screen / stop recording | `⌥R` |
| Pin current clipboard content | `⌥P` |

All global shortcuts can be customized in Settings.

## Distribution Notice

Local builds are signed with a self-signed certificate (`Trio Local Signing`) and are not notarized by Apple. Users running a prebuilt copy downloaded from outside the App Store must remove the quarantine attribute before first launch or build directly from source. For public notarized releases using a Developer ID Application certificate, see `Scripts/release.sh`.

Trio dynamically uses a small set of private macOS window interfaces (isolated inside `Sources/CSystem`) for window IDs, Spaces, and direct window focus. Because no equivalent public API exists, Trio is not eligible for the Mac App Store and may require updates after major macOS releases.
