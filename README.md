# Langfuse Menubar

Native macOS menu-bar app for at-a-glance Langfuse usage (today’s cost). Read-only monitoring client.

**Requirements:** macOS 14+, Xcode 15+, [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Build & run

```bash
# Install XcodeGen once
brew install xcodegen

# Generate the Xcode project
cd /path/to/langfuse-menubar
xcodegen generate

# Open in Xcode
open LangfuseMenubar.xcodeproj

# Or build from the CLI
xcodebuild -scheme LangfuseMenubar -configuration Debug build
xcodebuild -scheme LangfuseMenubar -destination 'platform=macOS' test
```

Run the app from Xcode (⌘R). It appears in the menu bar (no Dock icon by default — `LSUIElement`).

## Langfuse credentials

1. Open your Langfuse project → **Settings → API Keys**.
2. Create or copy a **public key** and **secret key**.
3. Host URL examples:
   - EU Cloud: `https://cloud.langfuse.com`
   - US Cloud: `https://us.cloud.langfuse.com`
   - Self-hosted: your base URL, e.g. `https://langfuse.example.com` (no trailing path required)

On first launch, enter display name, host, public key, and secret key, then **Test Connection**.

## Authentication

Requests use **HTTP Basic Auth**:

- Username = public key  
- Password = secret key  

Metric data comes from Metrics API v2:

`GET {host}/api/public/v2/metrics?query=<json>`

## Privacy & security

- **Secret key** is stored only in the macOS **Keychain** (never `UserDefaults`, logs, or source).
- Public key and host live in app preferences; secret is Keychain-backed.
- The app never logs authorization headers, keys, prompts, completions, or trace I/O.
- Network access is read-only (metrics queries only).

## Self-hosted

Point the host URL at your instance base URL. The app appends `/api/public/v2/metrics`. Ensure public API keys are enabled and Metrics API v2 is available on your Langfuse version.

## Architecture (vertical slice)

| Layer | Role |
|--------|------|
| Models | Connection config, usage snapshot, errors |
| Services | Keychain, URL normalize, date range, metrics query, API client, settings |
| State | `AppModel` — refresh lifecycle, stale snapshot, test connection |
| Views | Menu bar label, popover, settings, onboarding |

## License

Use and modify freely for your own projects. Not affiliated with Langfuse.
