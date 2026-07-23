# Build Langfuse Menubar

Build a polished, native macOS menu-bar application called **Langfuse Menubar**. It should give developers an at-a-glance view of their Langfuse usage and health, inspired by the compact experience of CodexBar.

## Product goal

The app should live in the macOS menu bar and answer these questions without opening Langfuse:

- How much have I spent today?
- How many tokens and observations have been recorded today?
- Is latency or the error rate unusually high?
- When was the most recent Langfuse activity?
- Which models are responsible for the most cost?

This is a read-only monitoring client. It must not modify or delete Langfuse data.

## Technical direction

- Use Swift and SwiftUI.
- Target macOS 14 or newer.
- Use `MenuBarExtra` for the menu-bar experience.
- Keep the application out of the Dock unless its settings window is open.
- Use `URLSession` and async/await for networking.
- Store secrets in macOS Keychain, never in `UserDefaults`, source files, or logs.
- Keep the architecture small and maintainable, with separate models, API client, app state, views, and secure credential storage.
- Avoid third-party packages unless they provide a clear advantage.

## Langfuse connection

The settings screen must accept:

- Display name
- Langfuse host URL
- Public key
- Secret key

Support Langfuse Cloud regions and self-hosted instances. Authenticate to the Langfuse Public API with HTTP Basic Authentication:

- Username: public key
- Password: secret key

Normalize the host URL and safely construct API paths. Never print keys, authorization headers, prompts, completions, trace inputs, or trace outputs.

Use the Langfuse Metrics API v2:

`GET {host}/api/public/v2/metrics`

Query the `observations` view for the current local day and retrieve:

- Sum of `totalCost`
- Sum of `totalTokens`
- Observation count
- Average latency
- P95 latency
- Cost grouped by model
- Count grouped by level, where available

Keep API query construction isolated so it can be tested. Return useful, human-readable errors for invalid URLs, authentication failures, unsupported server versions, rate limits, network failures, and malformed responses.

## Menu-bar interface

The menu-bar label should be configurable to show one of:

- Today’s cost, such as `$1.42`
- Today’s token count
- Observation count
- A simple Langfuse icon

The popover should include:

1. Connection name and status
2. Today’s cost
3. Today’s tokens
4. Observation count
5. Average and P95 latency
6. Error count or error-rate indicator when available
7. Top three models by cost
8. Last successful refresh time
9. Refresh button
10. “Open Langfuse” button
11. Settings and Quit actions

Use a compact, native visual style that works in light and dark mode. Include sensible loading, empty, stale-data, offline, and error states. Continue showing the last successful snapshot when a refresh fails, but clearly mark it as stale.

## Settings

Provide settings for:

- Connection credentials
- Test connection
- Refresh interval: 1, 5, 15, or 30 minutes
- Menu-bar metric
- Currency formatting
- Launch at login
- Optional warning thresholds for daily cost, P95 latency, and error rate

The initial setup should guide the user through adding credentials and testing the connection.

## Behavior

- Refresh immediately at launch and then on the configured interval.
- Prevent overlapping refreshes.
- Provide manual refresh.
- Cancel obsolete network tasks when appropriate.
- Use local calendar boundaries for “today,” converted to ISO 8601 UTC timestamps for the API.
- Format large token counts compactly, such as `12.4K` and `2.1M`.
- Format cost consistently and avoid displaying misleading zeroes when data is missing.
- Open the configured Langfuse host in the default browser.

## Project quality

- Include unit tests for URL normalization, Basic Auth creation, date-range calculation, metric-query encoding, response decoding, number formatting, and error mapping.
- Use dependency injection or protocols so the API client and Keychain access can be mocked.
- Add accessibility labels and keyboard navigation.
- Add a concise README with setup, build, authentication, privacy, and self-hosting instructions.
- Add a `.gitignore` suitable for Xcode and macOS.
- Do not include real credentials or sample secrets.

## Delivery sequence

1. Scaffold the Xcode project and confirm it builds.
2. Implement models, secure credential storage, and the API client.
3. Add API-client unit tests using mocked responses.
4. Build onboarding and settings.
5. Build the menu-bar popover and refresh lifecycle.
6. Add launch-at-login support and warning thresholds.
7. Run tests and a release build.
8. Document how to run the app.

Start by inspecting the project directory. Then create the smallest working vertical slice: a menu-bar app with settings, Keychain-backed credentials, a test-connection action, and one real “today’s cost” metric. Verify that slice before adding the remaining metrics.
