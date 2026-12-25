# AI Limits

**See your AI subscription limits at a glance.**

AI Limits is a native SwiftUI app and WidgetKit companion for iPhone, iPad, and Mac that keeps track of your AI subscription usage quotas, reset countdowns, and remaining capacity in one clean dashboard.

- **Beta & Support Site:** [majorbobaut.github.io/AILimits](https://majorbobaut.github.io/AILimits/)
- **Privacy Policy:** [majorbobaut.github.io/AILimits/privacy.html](https://majorbobaut.github.io/AILimits/privacy.html)
- **Bug Reports & Feedback:** [GitHub Issues](https://github.com/MajorBobAUT/AILimits/issues)

---

## Supported Providers

| Provider | Plans / Scope | Status |
|---|---|---|
| **Claude** | Claude Pro &amp; Max (`five_hour` session &amp; `seven_day` weekly windows) | Supported |
| **Google Gemini** | Google AI Pro (`GXU_FIVE_HOURLY` &amp; `GXU_WEEKLY` pools) | Supported |
| **Antigravity** | Google Antigravity (5-hour &amp; weekly limits per model group) | Supported |
| **ChatGPT** | Codex usage limits of ChatGPT plans (5-hour, weekly or monthly windows, as reported for the plan); not chat message limits | Supported (new in Build 5) |

---

## Features

- **Native Dashboard:** Displays remaining percentage bars per usage window with traffic-light status colors (`< 75%` used green, `75–89%` orange, `>= 90%` red) and live reset countdowns.
- **Liquid Glass Controls:** Floating bottom filter pills (`All` and `Critical` with badge count) plus quick manual refresh (`Cmd+R` on Mac).
- **Small &amp; Medium Widgets:** Home Screen and Desktop widgets backed by a shared App Group snapshot (`AILimitsWidget`) with background timeline refreshes and one-tap interactive reload (`RefreshLimitsIntent`).
- **Demo Mode:** Enabled by default before signing in so you can test the dashboard and widgets with realistic sample data right away.
- **Localized:** Available in **English** (`en`) and **German** (`de`).
- **Universal Native App:** Runs on iPhone, iPad, and Mac.

---

## Privacy & Architecture

AI Limits is designed with strict on-device privacy:

- **Zero Developer Servers &amp; Zero Tracking:** No backend infrastructure, no user accounts, no third-party analytics or ad SDKs, and no tracking.
- **In-App Sign-In &amp; On-Device Session Storage:** You sign in directly on each provider's official web page via `WKWebView`. Session cookies are kept locally on-device in the persistent WebKit data store (`WKWebsiteDataStore.default()`) and provider-domain cookies are copied to the Apple Data Protection Keychain (`kSecAttrAccessibleAfterFirstUnlock`), shared exclusively between the app and widget extension via the App Group (`group.com.oleksandrchernysh.ailimits`).
- **Local On-Device Cache:** App settings are stored in `UserDefaults` and the latest fetched snapshot is cached locally in `limits-snapshot.json` inside the App Group container.
- **Direct Provider Requests:** HTTPS requests go directly from your device to the providers you sign in to (`claude.ai`; `chatgpt.com`; `accounts.google.com` / `gemini.google.com`; `accounts.google.com` / `myaccount.google.com` / `antigravity.google.com` / `aicode.clients6.google.com`), plus any provider-chosen subresource hosts loaded by their web sign-in pages.
- **Instant Sign-Out:** Signing out of a provider in Settings deletes its Keychain session and removes matching `WKWebsiteDataStore` website data. Gemini and Antigravity share one Google session, so Google website data is removed once neither is signed in.

See the full [Privacy Policy](https://majorbobaut.github.io/AILimits/privacy.html) for details.

---

## Requirements

- **Platforms:** iOS 26 / iPadOS 26 / macOS 26
- **Toolchain:** Xcode 27 (Swift 5)

---

## Disclaimer

AI Limits is an independent project by Oleksandr Chernysh and is not affiliated with, endorsed by, or sponsored by Anthropic, OpenAI, or Google.
