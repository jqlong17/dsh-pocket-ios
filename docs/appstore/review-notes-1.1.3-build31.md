# App Review Information → Notes（1.1.3 build 31）

> 这是提交时填在 “App Review Information → Notes” 的正文，按 docs/appstore/review-notes.md 的六段结构写。

## What this build (1.1.3) changes

- Adds an explicit in-app consent screen before any content is sent (data types, recipients, purposes; withdraw any time in Settings → Data & Privacy).
- Adds per-address delete with 3-second undo, a fixed-domain (named Cloudflare tunnel) option, and clearer connection diagnostics.
- Fixes: two DSH instances on the same computer are no longer merged into one host; table content can be selected and copied.

## Product positioning (please read first)

DSH Pocket is a client for **DeepSeek Harness (DSH)**, an open-source AI agent that **the user runs on their own computer**. The app has **no account system and no server**: it connects directly to the user's own machine (local network, or a tunnel the user creates) using a pairing QR code and an access PIN the user sets. **We never receive user content.** If the user's DSH is configured with a model provider (e.g. DeepSeek), that provider is chosen and configured by the user on their own machine.

## How reviewers can test everything without a computer

1. Launch the app → the **Data & Privacy** consent screen appears (this build). Tap **Agree and continue**.
2. On the connect screen, tap **Try demo mode** ("体验演示模式"). **Demo mode uses built-in sample data. It never connects to a network and never sends any content.**
3. Demo mode shows the full UI: session list, conversation with Markdown tables, code blocks, images, and the settings sheet (hosts, connection modes, Data & Privacy).

A real connection is optional and requires the user's own computer with the DSH Pocket plugin installed; instructions are in the app ("使用说明") and at https://dsh-pocket-ios.pages.dev/.

## Permissions and data (5.1.1 / 5.1.2)

| Permission | When requested | What it is used for | Where data goes |
| --- | --- | --- | --- |
| Camera | only when the user taps “Scan QR code” | read the pairing QR code | never leaves the device |
| Photo library (add-only) | when the user saves an image | save the image to their library | never leaves the device |
| Photo picker | when the user attaches an image | send it to **their own** DSH host | only to that host |
| Local network / notifications | when the user connects | reach their host, notify on task completion | only to that host |

No advertising, no tracking (no IDFA), no third-party analytics SDK, no data sale. We operate no server and store nothing about the user's content.

## Consent screen (new in this build)

First launch shows “Data & Privacy” with four sections: **what data is sent / who it is sent to / AI processing afterwards / what we store**, plus “Agree and continue” and “Not now” (the app cannot send anything until agreed). Consent can be withdrawn in Settings → Data & Privacy. Privacy policy: https://dsh-pocket-ios.pages.dev/privacy

## Metadata / trademark note

“DeepSeek Harness” and “DeepSeek” are used only to describe the open-source software the app connects to; the app is an independent client and is not affiliated with DeepSeek.

## App Privacy / data collection statement (for reviewers)

**“App Privacy: No, we do not collect data from this app.”**

Under Apple's definition, “collect” means transmitting data off the device so that **the developer
or the developer's third-party partners** can access it beyond servicing the request in real time.
Here that is not the case:

- We (the developer) operate no server; we never receive user data.
- The app contains **no analytics, advertising, or third-party SDK** of any kind.
- Content is sent **only to the DSH host the user runs and controls** (paired by QR code, an
  address the user provides). Any model provider used afterwards is configured by the user on
  their own machine — it is not a partner of ours and its code is not in the app.

For the same reason the app declares no tracking (no IDFA) and no advertising identifiers.
