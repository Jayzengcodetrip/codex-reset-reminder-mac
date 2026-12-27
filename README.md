# Codex Reset Reminder (CodexNotch)

A free, native Mac app that shows your Codex quota, weekly reset countdown, reset-credit expiry times, and public announcements of temporary resets.

[**Download the latest Mac release**](https://github.com/Jayzengcodetrip/codex-reset-reminder-mac/releases/latest) · [简体中文](README.zh-CN.md)

**Requirements:** macOS 14 or later, Apple Silicon (`arm64`), and a local Codex sign-in. This community app is not an official product of OpenAI, Codex, X, or NextReset.

## What it shows

- Each dated preview shows a single countdown. For a post that says “Tuesday”, it counts down to Tuesday at midnight in Los Angeles, then through Tuesday to Wednesday at midnight. The card leaves the home panel after that day, and its history entry remains available for confirmation. These calendar boundaries are estimates. When a post gives an exact time, the countdown uses that time.
- Undated previews share a compact card with the latest post excerpt. When the original publication time is known and has passed, **Posted … ago** counts up from that time. An orange dot on the collapsed panel stays lit while any active preview is visible on the home panel.
- New announcements and material updates can trigger a macOS notification even after five minutes without input. Once the Mac is awake and unlocked, the first successful check combines updates from your time away into one notification. Click it to open **Reset updates**. The initial history import stays quiet.
- Open **Reset updates** for a history ordered by publication time. Choose **All** for the full history or **Pending** for the previews currently on the home panel. Additional source details for a known delivery are saved quietly.
- A provider's standalone forecast without an official source post is not a reset announcement. It does not block announcement checks or create a countdown; malformed real announcements still fail validation.
- Remaining weekly quota, its reset time, available five-hour quota when returned by the account API, and each available reset credit's expiry when provided.
- Hover at the top of the screen to expand the panel. Press **Option–Command–N** to hide or restore it. The collapsed panel uses less CPU when idle. Clicking a preview brings Reset updates to the current desktop.
- Native macOS window behavior temporarily hides the panel in Mission Control, while preserving its desktop and full-screen hover participation. Real Mission Control transitions and hover re-entry have not yet completed manual validation; see the [v0.2.15 release notes](docs/releases/v0.2.15.md).

The app checks the public source on launch and roughly every **two minutes** while running. Its first check establishes a quiet baseline for older announcements. It uses [NextReset](https://nextreset.net/) for public announcements, [Codex Resets](https://codex-resets.com/) for official post text, and [NextReset.org](https://nextreset.org/) for linked event evidence. No paid X API key is needed. Delivery depends on the third-party source, connectivity, and polling; **a five-minute alert after an original X post is not guaranteed**. Los Angeles is an app reference time zone, not an official reset time zone. The Tuesday start and end boundaries are estimates, not published execution times; the first countdown is measured from the original post time even if the source is checked later. Passing either estimate does not prove that a reset has completed. A failed check appears in red on the home panel and in Reset updates. Previously saved announcements remain available.

When the official post announces that a direct reset or banked-reset distribution has started, the matching countdown ends. With no other active preview, the card says **“No new reset announcements (reset delivered today)”** until Los Angeles midnight. The elapsed time since the latest credible delivery is a separate live signal, including when newer previews remain visible and when a credit arrives today with no new preview; it updates every second as `HH:mm:ss` or `Nd HH:mm:ss`. A public rollout origin means only that official distribution has started, not that every account has received it. The account reset-credit API can also provide a past, exact `granted_at`; the app then labels the clock as time since **this account** received a reset credit (with the manual-redemption note in its hover tooltip) and keeps the elapsed row on a single compact line. It displays the newer of the supported delivery times and invents no elapsed value without either. Short official completion replies such as “Done and dusted” also count only when their link points to a known, primary-verified scheduled reset announcement of a compatible type. Bare completion phrases are not reset evidence. Explicit source relations take precedence. Otherwise, only a unique compatible dated announcement on the same Los Angeles target day can be matched; details disclose this inference. Ambiguous matches or targeted compensation are not used to close a broad preview. Expiry only hides the card; weekly quota refreshes, credit-count changes, future grant times, and account receipt alone do not establish public delivery or close an announcement in the ledger. Stored evidence survives auxiliary-source failures.

If a reset has happened but automatic detection has not caught up, click **Confirm reset** beside the preview time. This locally completes only that original-post identity and restarts the elapsed timer at the click time, with the manual confirmation recorded in history. The confirmation applies only to local history and the timer. Your account and the official post keep their original state. Undated and expired pending previews can be confirmed individually in history. The change takes effect only after saving succeeds, survives restart and refresh, and can be undone in history. Subsequent revisions to that manually completed post are retained silently; independent new previews still follow normal notification rules. A later official completion explicitly linked to the same event does not move the manual start time.

Without a preview, use **Restart timer** beside the elapsed clock to start counting from your click. The time is saved locally and survives refreshes and restarts. This action does not complete a preview, redeem a credit or change usage. A later independent confirmed reset can advance the clock again.

Account quota recovery is an additional completion signal, separate from preview recognition. The app persists a per-account weekly-quota baseline and requires a real nonzero used percentage to reach zero, then a second valid sample to confirm recovery. It reads actual credit redemption timestamps rather than guessing from credit counts, checks the previous weekly deadline, and can correlate a unique compatible official direct reset within the preceding 24 hours or up to 30 minutes after first detection (never a future-dated message). Missing history, simultaneous causes or ambiguous evidence remain unconfirmed without replacing the last confirmed timer or showing an unconfirmed banner on the home panel. Later evidence can correct the cause. Hovering over the single-line elapsed timer identifies a manual credit redemption, ordinary weekly reset, or recovery during an official temporary reset; a manual redemption uses its recorded completion time, while the other personal observations use first detection time, not an invented exact server execution time. Public announcement recognition remains active. Account recovery updates the personal timer separately from the public announcement history and notifications. First launch only establishes a baseline; it cannot reconstruct a reset that occurred before monitoring began. A reset and subsequent usage entirely between checks may not be detected by the zero-percentage rule.

An older undated preview may leave the home summary after a later credible official delivery with compatible scope and reset type. Its unresolved history entry remains available and says “A later reset occurred · Link unconfirmed” (Chinese UI: “后续已有重置 · 本条关联未确认”). A later compatible credit grant to this account can also remove only that older undated preview from home; history instead shows “This account received a reset credit · Link unconfirmed” and its exact grant time, without inventing an official post link. Neither case declares the preview completed or matches it to a particular delivery. A newer preview remains visible, and an older post that later gains a date returns as an independent countdown. Relative phrases such as “tomorrow” in excerpts refer to the original post time, never the current check time. The bounded announcement area leaves the weekly quota, its reset clock and reset-credit expiry accessible.

To remove a preview from the home panel, choose **Hide** on the card or **Hide preview** in its details. The reset timer continues from its existing start time. Find the preview under **Reset updates → All** and choose **Restore to home** to undo this, even after restarting the app.

## Install

1. Open [the Releases page](https://github.com/Jayzengcodetrip/codex-reset-reminder-mac/releases/latest) and download the `macOS-arm64` **DMG**, or the matching ZIP as an alternative.
2. Drag `CodexNotch.app` from the DMG into **Applications**. For a ZIP, unzip it first and then move the app into **Applications**.
3. Sign in to Codex on that Mac, then launch the app. It reads `~/.codex/auth.json` by default; a nonstandard Codex directory can be selected with `CODEX_HOME` before launch.
4. Allow notifications if you want desktop banners. The app offers a test notification. Launch at login is enabled by default and can be turned off in its settings; macOS may require approval under **System Settings → General → Login Items & Extensions**.

If you run the upstream CodexNotch or an earlier local build, quit it before launching this edition to avoid duplicate reminders. This edition has its own bundle identifier, so display preferences and login-item settings may need to be set again.

No Xcode or Swift installation is required for the downloaded app.

The current build is **ad-hoc signed, not Apple Developer ID signed or notarized**. If macOS blocks the first launch, verify that the file came from this repository's Release (the release includes `.sha256` checksums), try opening it, then use **System Settings → Privacy & Security → Open Anyway** and confirm. Do not disable macOS security checks globally. See [Apple's instructions](https://support.apple.com/en-gb/102445).

## Data and trust boundary

The app reads your local `CODEX_HOME/auth.json` token and sends it only to ChatGPT's usage and reset-credit endpoints (`chatgpt.com/backend-api/wham/usage` and `/rate-limit-reset-credits`). The public announcement requests to `https://nextreset.net/api/status` and `/api/resets`, plus `https://codex-resets.com/api/v1/resets?limit=100` and `https://nextreset.org/api/v1/events.json`, do **not** include that token. It reads local Codex session data for task activity and brief conversation titles. Public announcement history, manual confirmations, hidden previews and the manual timer start are stored at `~/Documents/Codex/QuotaReminderState/announcements.json`, without account tokens or quota responses. The account's exact reset-credit grant time and optional title/description are kept locally at `~/Library/Application Support/CodexNotch/account-reset-receipts.json`, under a hash of the account ID rather than the raw ID; no token is stored there or sent to an announcement provider. To verify a short completion reply, the app may resolve up to four `https://t.co/` links per check using anonymous HEAD requests with bounded timeouts; it accepts only a redirect to an official `thsottiaux` post and does not request the destination page. No account credentials, cookies or account data accompany these requests. Account recovery baselines and evidence are stored separately in `~/Library/Application Support/CodexNotch/account-quota-recoveries.json`, with account and credit IDs hashed and no tokens or raw account IDs. A manual update check reads public GitHub Release metadata.

ChatGPT usage endpoints are internal and may change. NextReset is an independent, third-party source that can lag or fail. Never post your `auth.json`, tokens, account ID, or private conversations in an issue.

## Build and license

On macOS 14+ with Xcode 15 / Swift 5.9 or newer:

```sh
swift test
./scripts/build_app.sh
./scripts/release.sh
```

The release script creates DMG and ZIP archives plus SHA-256 files. Script checks are not Apple notarization or a substitute for real-device notification and window testing.

This project is based on [fengdwx/codex-notch](https://github.com/fengdwx/codex-notch) **v0.1.16** and retains the original MIT copyright and license. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
