# Security Policy

## Reporting a vulnerability

Please do not open a public issue for a vulnerability that could expose
credentials, private Langfuse data, or a user's Mac.

Use GitHub's private vulnerability reporting feature for this repository:

1. Open the repository's **Security** tab.
2. Choose **Report a vulnerability**.
3. Include the affected version, reproduction steps, and expected impact.

Do not include real Langfuse public keys, secret keys, authorization headers,
prompts, completions, trace inputs, or trace outputs in a report.

## Security boundaries

- Langfuse Menubar is a read-only monitoring client.
- Secret keys are stored in macOS Keychain.
- The app does not intentionally log credentials or trace content.
- Metrics and latest-activity requests use Langfuse Public API endpoints only.
- Local threshold alerts use macOS notifications and no push server.

Security fixes are prioritized for the latest release line. Older builds may be
asked to upgrade before a fix is evaluated.
