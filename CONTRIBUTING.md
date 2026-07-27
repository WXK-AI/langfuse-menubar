# Contributing to Langfuse Menubar

Thanks for helping improve Langfuse Menubar.

## Before opening a change

- Search existing issues and pull requests.
- Keep changes focused and preserve the app's read-only security boundary.
- Never commit API keys, credentials, authorization headers, prompts,
  completions, trace inputs, or trace outputs.
- Avoid third-party packages unless they provide a clear maintenance benefit.

## Development setup

Requirements:

- macOS 14 or newer
- Xcode with an Xcode 16 SDK
- XcodeGen

```bash
brew install xcodegen
xcodegen generate
open LangfuseMenubar.xcodeproj
```

## Validation

Before submitting a pull request, run:

```bash
xcodegen generate
xcodebuild \
  -scheme LangfuseMenubar \
  -destination 'platform=macOS' \
  test
xcodebuild \
  -scheme LangfuseMenubar \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  build
```

Add or update tests for URL handling, API queries and decoding, formatters,
state transitions, and other deterministic behavior affected by the change.

## Pull requests

Explain:

- what changed;
- why it changed;
- how it was tested;
- whether it affects credentials, networking, API request volume, signing, or
  release packaging.

For UI changes, include light- and dark-mode screenshots using fictional data.
Use [SECURITY.md](SECURITY.md) instead of a public issue for vulnerabilities.
